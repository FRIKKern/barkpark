defmodule Barkpark.Content.Forms do
  @moduledoc """
  Form ↔ content coercion for the Studio Classic editor.

  Owns the schema-driven mapping between a flat form params map and a
  document's `content` map: `doc_to_form/2` (read side), `build_content/2`
  (write side, with `coerce_field_value` type coercion), and `upsert_draft/6`
  (the autosave/save entry point). The data-loss guard `classic_save_content`
  (Exp-P3.2) preserves FREE blocks + block ORDER byte-identical when a doc has
  been opened in the Beta block editor.

  Extracted from `Barkpark.Content`, which keeps a thin delegating facade so
  every external caller (StudioLive native editor pane, pane_builder) is
  unchanged.

  Depends on `Barkpark.PortableDoc.{Projection, Synthesis}` (block engine),
  `Barkpark.Content.{DraftId, Labels}` (already extracted), and the
  still-on-facade write spine (concern E) via `Barkpark.Content.{validate_document,
  upsert_document}`.
  """

  alias Barkpark.Content
  alias Barkpark.Content.Forms.ObjectRebase
  alias Barkpark.Content.Forms.PickedReference
  alias Barkpark.Content.Forms.Unset
  alias Barkpark.Content.PortableText.ParseMemo

  alias Barkpark.Content.{
    CanonicalShapes,
    Document,
    DraftId,
    Labels,
    PatchLock,
    PortableText,
    SchemaDefinition,
    SlugValue,
    TextRebase,
    Writer
  }

  alias Barkpark.PortableDoc.{Projection, Synthesis}

  # Set on a field of a plugin-owned type: keep the value's stored shape
  # (owner rulings #42/#43 exempt them; `CanonicalShapes`).
  @keep_shape "__keep_stored_shape"

  @doc """
  Build a form map from a document and its schema. Returns a map keyed
  by field name, with a baseline `"title"` from the document row. Returns
  `%{}` when `doc` is nil.
  """
  @spec doc_to_form(map() | nil, map() | nil) :: map()
  def doc_to_form(nil, _schema), do: %{}

  def doc_to_form(doc, schema) do
    base = %{"title" => doc.title || ""}
    content = doc.content || %{}

    if schema do
      Enum.reduce(schema.fields, base, fn field, acc ->
        key = field["name"]

        raw = Map.get(content, key)

        val =
          cond do
            key == "title" ->
              Map.get(acc, key)

            # A `richText` field that opted into the block editor is read by
            # the field canvas as its block array, not as flattened HTML — it
            # has no form input, so this map never reaches a form param.
            Barkpark.PortableDoc.FieldVocabulary.blocks_field?(field) ->
              raw

            # A plain richText field stores Portable Text (owner ruling #44);
            # the Classic contenteditable edits it as HTML. So does a `body`
            # that holds Portable Text, as an imported Sanity body does.
            portable_text_field?(field, raw) ->
              PortableText.to_html(raw)

            # An `image` value decoded into a map at the save boundary rides
            # back to the picker as its JSON wire string (Gyldendal parity E1).
            field["type"] == "image" and is_map(raw) ->
              Jason.encode!(raw)

            # A datetime rides to a `datetime-local` input, which accepts ONLY
            # `YYYY-MM-DDTHH:MM`; see datetime_form_value/1.
            # A STRUCTURED stored value is handed through as-is so the input
            # layer renders it read-only (FieldInputs' structured-value clause)
            # and the save never posts it.
            field["type"] == "datetime" and (is_binary(raw) or is_nil(raw)) ->
              datetime_form_value(raw)

            # A `{current}` slug (the canonical shape, owner ruling #43) is
            # edited as its text in the slug input.
            field["type"] == "slug" and is_map(raw) and is_binary(SlugValue.text(raw)) ->
              SlugValue.text(raw)

            true ->
              classic_form_value(raw, field, content, key)
          end

        Map.put(acc, key, val)
      end)
    else
      base
    end
  end

  @doc """
  The value a stored `datetime` hands the Classic datetime field's hidden
  input (owner ruling #46). The browser hook `BarkparkDatetimeField` shows it
  in the editor's local time and writes back a UTC instant ("...Z").

  An instant (offset or `Z`) is handed over as its UTC instant with seconds,
  so an untouched value posts back equal and is kept byte-identical. A value
  with no zone (written before #46) keeps its wall time at minute precision.

  Stranger walk (2026-09-30): a datetime written as ISO-8601 with an offset —
  `2026-01-01T12:00:00Z`, what `bp seed`, the API and the SDK write — showed an
  empty input, and because the Classic save treats a submitted `""` as "cleared",
  editing ANY other field then erased it. An offset value is shown in UTC; a
  naive value keeps its wall time; a bare date shows midnight; a value this
  input cannot represent at all shows `""` (and `preserve_datetime_values/3`
  keeps it on save).
  """
  @spec datetime_form_value(term()) :: String.t()
  def datetime_form_value(raw) when is_binary(raw) do
    cond do
      raw == "" ->
        ""

      Regex.match?(~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/, raw) ->
        raw

      # An instant (offset or Z) rides to the hidden input as its UTC
      # instant; the browser hook shows it in the editor's local time (owner
      # ruling #46). Seconds are kept so an untouched value posts back equal.
      match?({:ok, _, _}, DateTime.from_iso8601(raw)) ->
        {:ok, dt, _} = DateTime.from_iso8601(raw)
        dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      match?({:ok, _}, NaiveDateTime.from_iso8601(raw)) ->
        {:ok, ndt} = NaiveDateTime.from_iso8601(raw)
        Calendar.strftime(ndt, "%Y-%m-%dT%H:%M")

      match?({:ok, _}, Date.from_iso8601(raw)) ->
        raw <> "T00:00"

      true ->
        ""
    end
  end

  def datetime_form_value(_), do: ""

  @doc """
  The value a stored `date` hands the Studio's date picker: the "YYYY-MM-DD"
  day (task-cf45242ef3477fba). A stored "YYYY-MM-DD" is handed over as is, so
  an untouched field posts back equal. A longer ISO value shows its day, and
  anything else shows `""`; either way an untouched field keeps the stored
  text (`form_image/2`).
  """
  @spec date_form_value(term()) :: String.t()
  def date_form_value(raw) when is_binary(raw) do
    case Regex.run(~r/^(\d{4}-\d{2}-\d{2})(?:$|[T ])/, String.trim(raw)) do
      [_, day] -> if match?({:ok, _}, Date.from_iso8601(day)), do: day, else: ""
      _ -> ""
    end
  end

  def date_form_value(_), do: ""

  # The other half of the datetime round-trip: a posted datetime that EQUALS
  # what datetime_form_value/1 showed for the stored value was not edited, so
  # the stored value is kept byte-identical (its offset and seconds included)
  # instead of being replaced by the input's minute-precision wall time — or,
  # for a value the input could not show, erased by the posted `""`.
  defp preserve_datetime_values(params, base_content, %{fields: fields})
       when is_map(params) and is_list(fields) do
    Enum.reduce(fields, params, fn
      %{"type" => "datetime", "name" => key}, acc when is_binary(key) ->
        stored = Map.get(base_content, key)

        case Map.fetch(acc, key) do
          {:ok, posted} when is_binary(stored) and stored != "" ->
            if posted == datetime_form_value(stored),
              do: Map.put(acc, key, stored),
              else: Map.put(acc, key, same_instant_format(posted, stored))

          _ ->
            acc
        end

      # An OPTIONAL select whose stored value matches no option renders the
      # "Select…" placeholder (value "") — the only choice that posts "". So a
      # posted "" beside a non-empty stored value means "never touched": keep
      # the stored value instead of letting an edit of ANOTHER field erase it.
      # Sanity's `options: {list: […]}` draws the same <select>.
      %{"type" => "select", "name" => key, "options" => opts}, acc
      when is_binary(key) and (is_list(opts) or is_map(opts)) ->
        stored = Map.get(base_content, key)
        valid = Barkpark.Content.SelectOptions.values(Barkpark.Content.SelectOptions.list(opts))

        case Map.fetch(acc, key) do
          {:ok, ""} when is_binary(stored) and stored != "" ->
            if stored in valid, do: acc, else: Map.put(acc, key, stored)

          _ ->
            acc
        end

      # A REFERENCE stored as an object (`{"_ref": id, …}` — what `bp seed`, the
      # SDK and `--set 'author:={"_ref":…}'` write) renders through the picker's
      # hidden input as the bare id (`FieldInputs.reference_id/1`) and posts it
      # back. The save stored that bare string, so editing ONLY the title of a
      # seeded post rewrote `author: {"_ref": "seed-author-3"}` to
      # `"seed-author-3"` and every `post.author?._ref` reader dropped the post.
      # An untouched `{_ref}` reference keeps its stored value byte-identical;
      # an EDITED one keeps its object, pointed at the new document
      # (`PickedReference`).
      # A bare-id stored value is rewritten as `{_ref}` on this save (owner
      # ruling #42: `coerce_field_value/2` + `restore_untouched/3`); a cleared
      # ("") post is left exactly as before.
      %{"type" => "reference", "name" => key} = field, acc when is_binary(key) ->
        case {Map.fetch(acc, key), Map.get(base_content, key)} do
          {{:ok, posted}, %{"_ref" => _} = stored} when is_binary(posted) and posted != "" ->
            Map.put(acc, key, PickedReference.put(field, stored, posted))

          _ ->
            acc
        end

      # A NUMBER or BOOLEAN stored in a field whose Classic input is a string
      # control (string/slug/text/url/…) renders as its string form and posts
      # it back unchanged — and the save stored that string, flipping `42` to
      # "42" and `true` to "true" on an edit of ANOTHER field (stranger walk,
      # 2026-09-30: slug 42 / body true on a post, after typing in the title).
      # A posted value equal to the stored scalar's rendering was not edited:
      # keep the stored value, type and all. `number`/`boolean` fields already
      # coerce at the save boundary, so this changes nothing for them.
      %{"name" => key}, acc when is_binary(key) ->
        stored = Map.get(base_content, key)

        case Map.fetch(acc, key) do
          {:ok, posted} when is_number(stored) or is_boolean(stored) ->
            if posted == to_string(stored), do: Map.put(acc, key, stored), else: acc

          _ ->
            acc
        end

      _, acc ->
        acc
    end)
  end

  defp preserve_datetime_values(params, _base_content, _schema), do: params

  # An EDITED datetime is written in the stored value's format
  # (task-cf45242ef3477fba). The picker posts a UTC instant with seconds,
  # `2026-10-29T15:30:00Z`; a value Sanity wrote carries milliseconds,
  # `2026-10-29T14:00:00.000Z`, so the edit keeps them. Any other pair is left
  # as posted.
  defp same_instant_format(posted, stored) when is_binary(posted) do
    if Regex.match?(~r/\.\d{3}Z\z/, stored) and
         Regex.match?(~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/, posted),
       do: String.replace_suffix(posted, "Z", ".000Z"),
       else: posted
  end

  defp same_instant_format(posted, _stored), do: posted

  # ── THE UNTOUCHED-FIELD RULE, generalised (Run-4 save-path matrix) ────────
  #
  # Runs 1–3 fixed this class one cell at a time — 42→"42", true→"true",
  # erased datetimes, `{_ref}` → bare id — each clause above pinning ONE shape.
  # The general statement: the Classic form posts EVERY rendered input, so a
  # field the author never touched arrives as its FORM IMAGE (what the input
  # showed for the stored value), not as the stored value. A posted value whose
  # coerced form equals the coerced form image of the stored value was not
  # edited, and the stored value — whatever shape `bp seed`, the API or the SDK
  # wrote — is kept byte-identical. This decides no value contract: an EDITED
  # field is written exactly as before.
  #
  # Recursive where the form is: inside an edited composite every untouched
  # subfield keeps its stored value (and a stored key the form never rendered
  # survives), and inside an edited arrayOf of the same length every untouched
  # row does. A wholly untouched top-level field is DROPPED from the params, so
  # both save branches leave it alone (the merge branch keeps keys it was not
  # given; the bound-block branch leaves the block unpatched). A field ABSENT
  # from storage whose post is only the input's empty state — an unchecked
  # checkbox's "false", an empty list — stays absent instead of gaining a
  # phantom default. Pinned cell by cell by
  # `test/barkpark_web/save_path_untouched_field_matrix_test.exs`.
  defp preserve_untouched_fields(params, base_content, %{fields: fields})
       when is_map(params) and is_map(base_content) and is_list(fields) do
    Enum.reduce(fields, params, fn
      %{"name" => key} = field, acc when is_binary(key) and key != "title" ->
        case {Map.fetch(acc, key), Map.fetch(base_content, key)} do
          {{:ok, posted}, {:ok, stored}} when not is_nil(stored) ->
            restored = restore_untouched(field, posted, stored)
            if restored === stored, do: Map.delete(acc, key), else: Map.put(acc, key, restored)

          {{:ok, posted}, _absent} ->
            case absent_post(field, posted) do
              :absent -> Map.delete(acc, key)
              {:value, value} -> Map.put(acc, key, value)
            end

          _ ->
            acc
        end

      _, acc ->
        acc
    end)
  end

  defp preserve_untouched_fields(params, _base_content, _schema), do: params

  defp restore_untouched(field, posted, stored) do
    coerced = coerce_field_value(field, posted)

    cond do
      coerced === stored ->
        stored

      # An array of select values is a checkbox list: it draws the stored
      # values as text, in option order, and a post says only which are
      # ticked. A post that ticks the stored values is untouched, so the
      # store keeps their order and types (task-1f922079ee439e18). A stored
      # string the list draws as one tick (an old bug wrote such strings,
      # task-9c069dfef8b99cb3) is kept the same way until it is edited.
      select_list?(field) and (is_list(stored) or is_binary(stored)) and
          same_ticks?(posted, List.wrap(stored)) ->
        stored

      # Plain rich text stored as HTML becomes Portable Text blocks on its
      # next save, touched or not (owner ruling #44).
      plain_rich_text?(field) and is_binary(stored) and is_list(coerced) ->
        coerced

      # A reference stored as a bare id is rewritten in the canonical
      # `{_ref}` shape on its next save, touched or not (owner ruling #42).
      field["type"] == "reference" and is_binary(stored) and is_map(coerced) ->
        coerced

      # The same rule row by row for a reference list, so a `{_ref}` row keeps
      # its sibling keys (`_key`) while a bare-id row is rewritten.
      field["type"] == "arrayOf" and reference_descriptor?(field["of"]) and is_list(coerced) and
        is_list(stored) and length(coerced) == length(stored) and
          Enum.any?(stored, &is_binary/1) ->
        coerced
        |> Enum.zip(stored)
        |> Enum.map(fn {p, s} -> restore_untouched(field["of"], p, s) end)

      # A slug stored as a plain string is rewritten in the canonical
      # `{current}` shape on its next save, touched or not (owner ruling #43).
      field["type"] == "slug" and is_binary(stored) and is_map(coerced) ->
        coerced

      # An edited `{current}` slug keeps its sibling keys.
      field["type"] == "slug" and is_map(stored) and is_map(coerced) and
          coerced["current"] != SlugValue.text(stored) ->
        Map.put(stored, "current", coerced["current"])

      # A plugin-owned type keeps a `{current}` slug an object when edited
      # (`@keep_shape`: its text was not coerced).
      field["type"] == "slug" and is_map(stored) and is_binary(coerced) and coerced != "" and
          coerced != SlugValue.text(stored) ->
        Map.put(stored, "current", coerced)

      image_post?(field, posted, coerced, stored) ->
        stored

      # Edited Portable Text is rebuilt from the posted HTML against the
      # stored blocks, so a block the edit did not touch is kept verbatim and
      # a mark the editor has no UI for survives. A plugin-owned type
      # (`@keep_shape`) posts HTML that was not coerced; it gets blocks too.
      portable_text_field?(field, stored) and is_binary(posted) and String.trim(posted) != "" ->
        PortableText.from_html(posted, stored, field: field)

      # A legacy `body` holding Portable Text, cleared to `[]` (the
      # gyldendal twin's shape, decision 0007): A's next words are blocks
      # too (task-1dd8caaf8ce31309). A post with no words reads as `[]`.
      stored == [] and portable_text_body?(field) and is_binary(posted) ->
        PortableText.from_html(posted, [], field: field)

      field["type"] == "composite" and is_map(coerced) and is_map(stored) ->
        restore_composite(field, coerced, stored, posted)

      # Each row is restored against the stored row it is (`stored_rows/3`), so
      # an untouched row keeps its stored bytes after a reorder, an insert or a
      # removal elsewhere in the list (task-e24e33a2a1a4fe10).
      field["type"] == "arrayOf" and is_list(coerced) and is_list(stored) ->
        rows = posted_rows(posted, coerced)
        found = stored_rows(field, coerced, stored)

        [coerced, with_line_breaks(field, rows, found), found]
        |> Enum.zip()
        |> Enum.map(fn
          {row, raw, {:ok, was}} -> restore_positional_row(field, row, raw, was)
          {row, _raw, :error} -> row
        end)

      true ->
        coerced
    end
  end

  # A reference picker fills a keyed placeholder by posting only the target id.
  defp restore_positional_row(
         %{"of" => %{"type" => "reference"}},
         %{"_ref" => ref, "_type" => "reference"} = picked,
         _raw,
         %{"_key" => key, "_type" => "reference"} = blank
       )
       when is_binary(ref) and is_binary(key) and not is_map_key(picked, "_key") and
              not is_map_key(blank, "_ref"),
       do: Map.merge(blank, picked)

  # An image row posted empty (`image_row/2`): its image was taken away. A row
  # that was drawn empty stays as it is stored.
  defp restore_positional_row(%{"of" => %{"type" => "image"}}, _row, raw, stored)
       when raw in [nil, "", "{}"] do
    image? = if is_binary(stored), do: String.trim(stored) != "", else: is_map(stored)
    if image? and stored != %{}, do: nil, else: stored
  end

  # A reference taken away leaves its row, empty, as an image does: `""` in its
  # place took the `_key`, and the list read as one without keys.
  defp restore_positional_row(
         %{"of" => %{"type" => "reference"}},
         _row,
         "",
         %{"_key" => _, "_ref" => _} = stored
       ),
       do: Map.take(stored, ["_key", "_type"])

  defp restore_positional_row(field, row, raw, stored) do
    of = array_row_field(field, row)
    if untouched_row?(of, raw, stored), do: stored, else: restore_untouched(of, raw, stored)
  end

  # A row whose kind has no input of its own (a rich text, a slug, a file) is
  # drawn in a one-line text box (`ArrayField`), a list or an object as its
  # JSON. Posted as it was drawn, no one touched it. Read as the row's words, a
  # rich text became its own JSON, once more at every save of any field.
  defp untouched_row?(_of, posted, row)
       when is_binary(posted) and (is_list(row) or is_map(row)),
       do: posted == Jason.encode!(row)

  # Its HTML too. A slug or a reference stored as a text is rewritten when the
  # list is saved (rulings #42, #43).
  defp untouched_row?(%{"type" => "richText"}, posted, row),
    do: is_binary(posted) and posted == row

  defp untouched_row?(_of, _posted, _row), do: false

  # A one-line box holds a rich text stored as HTML without its line breaks. A
  # row posted so gets them back. A list with a line break in a row was not
  # posted by a page: it is a move of the server's own, and each row is as it is.
  defp with_line_breaks(%{"of" => %{"type" => "richText"}}, rows, found) do
    if Enum.any?(rows, &(is_binary(&1) and one_line(&1) != &1)) do
      rows
    else
      Enum.zip_with(rows, found, fn
        row, {:ok, html} when is_binary(row) and row != "" and is_binary(html) ->
          if row == one_line(html), do: html, else: row

        row, _found ->
          row
      end)
    end
  end

  defp with_line_breaks(_field, rows, _found), do: rows

  defp one_line(text), do: String.replace(text, ["\r", "\n"], "")

  # The rows as posted, beside the coerced ones, so a row is restored from what
  # the form sent (a richText subfield's HTML, see `posted_rich_text/3`). When
  # the post does not line up row for row, the coerced rows stand in.
  defp posted_rows(posted, coerced) do
    case indexed_map_to_list(posted) do
      rows when is_list(rows) and length(rows) == length(coerced) -> rows
      _ -> coerced
    end
  end

  # The shape one row of an `arrayOf` is restored against: its member by
  # `_type` when `of` is a list of members, else the single `of`.
  defp array_row_field(%{"of" => members}, row) when is_list(members) do
    type = if is_map(row), do: row["_type"]

    case member_for(members, type) do
      %{} = member -> member
      nil -> %{}
    end
  end

  defp array_row_field(field, _row), do: Map.get(field, "of") || %{}

  @doc """
  The stored row each row of a list is: `{:ok, row}`, or `:error` for none.
  The save, the form and the references of a post (`PostedReferences`) all ask
  here. A row read against another row takes that row's custom blocks, objects
  and links by their keys, so in doubt it is none (#37435 review).

  By `_key` when every row on both sides has one of its own. Else by place,
  when both lists have the same keys in the same places (none counts as the
  same): nothing was moved, added or taken out that a key can show. And never
  a row of another `_type`.

  A row that is no object (a word, a reference, a picture, a language text)
  holds no blocks, and its input may post no `_key`: by place, as before.
  """
  @spec stored_rows(map(), list(), list()) :: [{:ok, term()} | :error]
  def stored_rows(field, rows, stored) do
    {keys, was} = {Enum.map(rows, &row_key/1), Enum.map(stored, &row_key/1)}
    keyed? = own_keys?(keys) and own_keys?(was)

    found =
      cond do
        keyed? ->
          by_key = Map.new(Enum.zip(was, stored))
          Enum.map(keys, &Map.fetch(by_key, &1))

        length(rows) == length(stored) ->
          Enum.map(stored, &{:ok, &1})

        true ->
          Enum.map(rows, fn _row -> :error end)
      end

    sure? = keyed? or keys == was

    Enum.zip_with(rows, found, fn row, one ->
      cond do
        array_row_field(field, row)["type"] != "composite" -> one
        sure? and same_type?(row, one) -> one
        true -> :error
      end
    end)
  end

  defp row_key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp row_key(_row), do: nil

  defp own_keys?([]), do: false
  defp own_keys?(keys), do: nil not in keys and Enum.uniq(keys) == keys

  # A post may name no `_type` for a list of one member: that changes none.
  defp same_type?(%{"_type" => type}, {:ok, %{"_type" => was}})
       when is_binary(type) and is_binary(was),
       do: type == was

  defp same_type?(_row, _one), do: true

  # Only a select the page draws as a checkbox list (`ArrayField`): one whose
  # options read as a list. Without them it is a row list, whose order and
  # duplicates are the person's edits.
  defp select_list?(%{"type" => "arrayOf", "of" => %{"type" => "select"} = of}),
    do: Barkpark.Content.SelectOptions.normalize(of["options"]) != []

  # An array of strings with `options.list` is a checkbox list too, as
  # TanStack's `Fields.tsx` draws it (task-5935f433650841be).
  defp select_list?(%{"type" => "arrayOf", "options" => %{"list" => list}} = field)
       when is_list(list),
       do: string_items?(field)

  defp select_list?(_field), do: false

  defp string_items?(%{"of" => %{"type" => "string"}}), do: true
  defp string_items?(%{"of" => [%{"type" => "string"}]}), do: true
  defp string_items?(_field), do: false

  # The ticked values of a checkbox list, as the form draws them (text; a
  # blank is never a tick), for the post and for the stored list alike.
  defp same_ticks?(posted, stored) do
    case indexed_map_to_list(posted) do
      list when is_list(list) -> ticks(list) == ticks(stored)
      _ -> false
    end
  end

  defp ticks(values),
    do: values |> Enum.map(&tick/1) |> Enum.reject(&(&1 == "")) |> MapSet.new()

  defp tick(nil), do: ""
  defp tick(value) when is_binary(value), do: value
  defp tick(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp tick(value), do: Jason.encode!(value)

  defp reference_descriptor?(%{"type" => "reference"}), do: true
  defp reference_descriptor?(_), do: false

  defp restore_composite(field, coerced, stored, posted) do
    subs =
      case Map.get(field, "fields") do
        list when is_list(list) -> list
        _ -> []
      end

    # A subfield posted as the unset marker (`unset/0`) is taken off: the
    # desk writes it for a language field left with no text, as TanStack's
    # `write()` unsets it. A stored null is not the marker and is kept.
    unset =
      for %{"name" => name} <- subs, match?({:ok, %Unset{}}, Map.fetch(coerced, name)), do: name

    coerced = Map.drop(coerced, unset)

    restored =
      Enum.reduce(subs, coerced, fn sub, acc ->
        name = Map.get(sub, "name")

        case is_binary(name) && {Map.fetch(acc, name), Map.fetch(stored, name)} do
          {{:ok, p}, {:ok, s}} when not is_nil(s) ->
            Map.put(acc, name, restore_untouched(sub, posted_rich_text(sub, posted, p), s))

          # The top-level rule one level down: a subfield ABSENT from storage
          # whose post is only what its input shows for absence (an untouched
          # checkbox, an empty list, a nested object of those) stays absent,
          # so an untouched page-builder item does not gain
          # `"showPrice": false` (task-e24e33a2a1a4fe10) and an untouched
          # object of switches does not gain three `false` values
          # (task-d89926b8afd3dcb9).
          {{:ok, p}, :error} ->
            case absent_post(sub, p) do
              :absent -> Map.delete(acc, name)
              {:value, value} -> Map.put(acc, name, value)
            end

          _ ->
            acc
        end
      end)

    # A stored key the form never rendered (a read-only structured subfield, an
    # undeclared key) is absent from the post — keep it.
    Map.merge(Map.drop(stored, Map.keys(restored) ++ unset), restored)
  end

  # A richText subfield is restored from the HTML the editor posted, not from
  # the blocks the composite coercion already made of it: only the HTML can be
  # matched against the stored blocks, so an edit keeps their `_key`s
  # (task-eba86f7ba252cb20). So are the rich texts in a list or an object
  # inside the object: from the coerced blocks, one word typed in one took its
  # custom blocks out. Everything else in there stays as coerced.
  defp posted_rich_text(%{"type" => type, "name" => name} = sub, %{} = posted, coerced_sub)
       when type in ["composite", "arrayOf"] and is_map_key(posted, name),
       do: posted_html(sub, coerced_sub, posted[name])

  defp posted_rich_text(%{"type" => "richText", "name" => name}, %{} = posted, coerced_sub) do
    case Map.get(posted, name) do
      html when is_binary(html) -> html
      _ -> coerced_sub
    end
  end

  defp posted_rich_text(_sub, _posted, coerced_sub), do: coerced_sub

  # A post that coerces to what the input showed for `stored`. A rich text
  # post byte-equal to the HTML its editor drew is that image, with no parse
  # of it (task-6a5c3e075299d4bc: a 50k-object post's drawn image was parsed
  # on every autosave of an untouched field). Any other post is compared as
  # before (#29288 r1 review: a "stored read" compare instead rewrote two
  # blocks of one `_key` on a post that only differed in its quoting).
  defp image_post?(%{"type" => "richText"} = field, posted, coerced, stored)
       when is_binary(posted) and is_list(stored) do
    image = form_image(field, stored)

    posted == image or coerced === coerce_field_value(field, image)
  end

  defp image_post?(field, _posted, coerced, stored),
    do: coerced === coerce_field_value(field, form_image(field, stored))

  # What the Classic input showed for a stored value — the value the browser
  # posts back when the author does not touch it.
  defp form_image(%{"type" => "reference"}, %{"_ref" => ref}) when is_binary(ref), do: ref
  # A keyed placeholder with no target yet (`{_key, _type}`): an empty search.
  defp form_image(%{"type" => "reference"}, %{} = v) when not is_map_key(v, "_ref"), do: ""
  defp form_image(%{"type" => "datetime"}, v) when is_binary(v), do: datetime_form_value(v)
  defp form_image(%{"type" => "date"}, v) when is_binary(v), do: date_form_value(v)

  defp form_image(%{"type" => "richText"} = field, v) when is_list(v) do
    if portable_text_field?(field, v), do: PortableText.to_html(v), else: v
  end

  defp form_image(%{"type" => "slug"}, %{} = v), do: SlugValue.text(v) || ""
  defp form_image(_field, v) when is_number(v) or is_boolean(v), do: to_string(v)
  defp form_image(_field, nil), do: ""
  defp form_image(_field, v), do: v

  # A field ABSENT from storage, posted by the form. The form shows an absent
  # field as its input's empty state, and a boolean as its declared `default`
  # (`FieldInputs` and `CompositeField` render the switch from it). A post
  # equal to that image was not touched, so the field stays absent
  # (`:absent`). Otherwise the field is written, and inside an object only
  # the subfields the editor changed are written: a sibling still showing its
  # absence image is left out (task-d89926b8afd3dcb9).
  defp absent_post(field, posted) do
    coerced = coerce_field_value(field, posted)

    case prune_absent(field, coerced) do
      :absent ->
        :absent

      {:value, _} = written ->
        if field["type"] == "composite", do: written, else: {:value, posted}
    end
  end

  defp prune_absent(_field, %Unset{}), do: :absent

  defp prune_absent(%{"type" => "composite"} = field, %{} = value) do
    pruned =
      Enum.reduce(value, %{}, fn {k, v}, acc ->
        case composite_sub(field, k) do
          %{} = sub ->
            case prune_absent(sub, v) do
              :absent -> acc
              {:value, kept} -> Map.put(acc, k, kept)
            end

          # A key the schema does not declare is kept as posted.
          nil ->
            Map.put(acc, k, v)
        end
      end)

    if map_size(pruned) == 0, do: :absent, else: {:value, pruned}
  end

  defp prune_absent(field, value) do
    if absent_image?(field, value), do: :absent, else: {:value, value}
  end

  defp absent_image?(%{"type" => "boolean"} = field, value) when is_boolean(value),
    do: value == boolean_default(field)

  defp absent_image?(_field, value), do: value in ["", nil, []] or value == %{}

  @doc """
  The value a boolean input shows when the stored document has no value for
  it: its declared `default` when that is a boolean, else `false`. The Classic
  switch renders from it, and the save treats a post equal to it as untouched.
  """
  @spec boolean_default(map()) :: boolean()
  def boolean_default(%{"default" => d}) when is_boolean(d), do: d
  def boolean_default(_field), do: false

  defp composite_sub(%{"fields" => subs}, name) when is_list(subs) do
    Enum.find(subs, fn
      %{"name" => ^name} -> true
      _ -> false
    end)
  end

  defp composite_sub(_field, _name), do: nil

  # A field's projected content value, flattened to the SCALAR the Classic form
  # input expects. A `body` REGION projects to a body map (`%{"blocks" => …,
  # "html" => …}` — Projection.project_body/2); the Classic richText/text input
  # is a string editor, so surface the rendered HTML string. This is the Classic
  # read side of the lossless Beta↔Classic toggle (Exp-P3.2): both views read
  # the ONE projected content, each presenting it in its own shape — no
  # conversion of the underlying block list. Non-map (scalar) values pass through
  # unchanged; nil becomes "".
  defp classic_form_value(
         %{"blocks" => blocks} = body,
         %{"type" => "richText"},
         content,
         "body"
       )
       when is_list(blocks) do
    if historical_nested_blocks?(content) do
      render_classic_body(blocks)
    else
      case body do
        %{"html" => html} when is_binary(html) -> html
        _ -> ""
      end
    end
  end

  defp classic_form_value(
         %{"blocks" => _malformed} = body,
         %{"type" => "richText"},
         _content,
         "body"
       ) do
    case body do
      %{"html" => html} when is_binary(html) -> html
      _ -> ""
    end
  end

  defp classic_form_value(blocks, %{"type" => "richText"}, content, "body")
       when is_list(blocks) do
    if historical_nested_blocks?(content) do
      render_classic_body(blocks)
    else
      ""
    end
  end

  defp classic_form_value(%{"html" => html}, _field, _content, _key) when is_binary(html),
    do: html

  defp classic_form_value(nil, _field, _content, _key), do: ""
  defp classic_form_value(value, _field, _content, _key), do: value

  defp historical_nested_blocks?(content) do
    not Map.has_key?(content, "blocks") and block_maps?(Projection.read_blocks(content))
  end

  defp block_maps?(blocks), do: is_list(blocks) and Enum.all?(blocks, &is_map/1)

  defp render_classic_body(blocks) do
    {_bound, free} = Projection.partition(blocks)
    Projection.project_body(free, %{style: :article})["html"]
  end

  @doc """
  Build a `content` map from a form params map by reducing schema
  fields. The document row supplies `"title"`. Empty strings are dropped.
  Returns `%{}` when `schema` is nil. Used by StudioLive's native
  editor pane — consolidated in Task #11 WI3 (the plugin BookEditor
  that originally shared this helper was removed in Goal `barkpark-zdy`).
  """
  @spec build_content(map(), map() | nil) :: map()
  def build_content(_params, nil), do: %{}

  def build_content(params, schema) do
    schema = CanonicalShapes.for_type(schema, nil)

    Enum.reduce(schema.fields, %{}, fn field, acc ->
      key = field["name"]
      val = Map.get(params, key, "")

      if key == "title" or val == "" do
        acc
      else
        Map.put(acc, key, coerce_field_value(field, val))
      end
    end)
  end

  # Schema `"number"` fields arrive from the Classic form as STRINGS (the
  # numeric field renders as a text input with inputmode="numeric"), but
  # the API contract stores numbers — e.g. the task validator's
  # integer-0..4 `priority` check hard-rejects the string and fails the
  # save. Coerce at the save boundary so the API contract stays the
  # source of truth: integer parse first, float fallback. An unparseable
  # value is kept AS-IS so the schema/kind validator rejects it loudly
  # instead of the save path silently corrupting it. Empty strings never
  # reach here (build_content/2 drops them — the existing field-clearing
  # semantics). Non-binary values (API callers already sending numbers)
  # pass through unchanged.
  defp coerce_field_value(_field, %Unset{} = unset), do: unset

  defp coerce_field_value(%{"type" => "number"}, val) when is_binary(val) do
    trimmed = String.trim(val)

    case Integer.parse(trimmed) do
      {int, ""} ->
        int

      _ ->
        case Float.parse(trimmed) do
          {float, ""} -> float
          _ -> val
        end
    end
  end

  # Schema `"boolean"` fields arrive from the Classic form as the STRINGS
  # "true"/"false" (the checkbox + hidden-false pair) — found live 2026-06-12
  # by clicking the Studio switch and reading the draft back: `featured`
  # stored as the string "true", a silent JSONB type flip under every typed
  # consumer (the same bug class the TUI/CLI typed saves fixed client-side).
  # Coerce at the save boundary; any other string is kept AS-IS so a schema
  # validator rejects it loudly rather than this path guessing.
  defp coerce_field_value(%{"type" => "boolean"}, "true"), do: true
  defp coerce_field_value(%{"type" => "boolean"}, "false"), do: false

  # Schema `"image"` fields arrive from the picker as a STRING: a bare URL, or
  # a JSON object {url, assetId, alt?, focalX?, focalY?} (Gyldendal parity E1
  # added the last three). Storing the JSON as a string-in-a-string made every
  # consumer re-parse it ad hoc; decode it here so `content.cover.focalX` is a
  # number. A bare URL stays a string (it never was an object), and a string
  # that only LOOKS like JSON but does not parse is kept as-is.
  defp coerce_field_value(%{"type" => "image"}, val) when is_binary(val) do
    trimmed = String.trim(val)

    if String.starts_with?(trimmed, "{") do
      case Jason.decode(trimmed) do
        {:ok, %{} = map} -> map
        _ -> val
      end
    else
      val
    end
  end

  # ── Gyldendal friction 65/66 — the Classic form's NESTED shapes ──────────
  #
  # The editor names an `arrayOf` row `doc[featuredPublications][0]`, and
  # `Plug.Conn.Query.decode/1` nests a bracket-INDEX segment as a MAP keyed by
  # the index string — `%{"0" => "pub-…", "1" => "pub-…"}` — never as a list
  # (only a bare `[]` suffix yields a list). Every whole-form `phx-change` and
  # `phx-submit` therefore posted the customer's reference arrays as
  # index-keyed maps, and with no coercion here they were STORED that way: the
  # twin's Forside draft on 2026-09-10 carried `featuredPublications` as
  # `{"0": …}` and the site could not read it as a list. The same post carries
  # a composite row's `image` subfield as the picker's JSON STRING, which the
  # top-level `image` clause above decodes but a nested one never reached.
  #
  # Coerce by the DECLARED element/subfield type, recursively: an index-keyed
  # map becomes a list in index order, every element is coerced as `of` says,
  # and every composite subfield present in the posted row is coerced as its
  # own declaration says. A value already in storage shape passes through
  # unchanged (a list stays a list, a map image stays a map), so the API
  # callers that already send typed values see byte-identical writes.
  # Several named member types (`of` is a list, Sanity's page-builder array):
  # each row is coerced by the member its `_type` names, and keeps `_type`,
  # `_key` and any other key its member does not declare. A row whose `_type`
  # names no member passes through unchanged (task-e24e33a2a1a4fe10).
  # A checkbox list of strings whose `of` is a list of one string member:
  # read as that member, so its leading "" is dropped below.
  defp coerce_field_value(
         %{"type" => "arrayOf", "of" => [%{"type" => "string"} = of], "options" => %{"list" => l}} =
           field,
         val
       )
       when is_list(l),
       do: coerce_field_value(Map.put(field, "of", of), val)

  # Do not deduplicate `_key` rows here: `Forms` does not see the stored form
  # buffer and would drop pre-existing shared `_key` rows. Studio enforces
  # per-list `_key` deduplication in `StudioLive.KeyOnce.only_once/2`.
  defp coerce_field_value(%{"type" => "arrayOf", "of" => members}, val) when is_list(members) do
    case indexed_map_to_list(val) do
      list when is_list(list) -> Enum.map(list, &coerce_member_row(members, &1))
      other -> other
    end
  end

  defp coerce_field_value(%{"type" => "arrayOf"} = field, val) do
    of = Map.get(field, "of") || %{}

    case indexed_map_to_list(val) do
      # The checkbox list of an array of select values posts a leading ""
      # so an empty selection still reaches the save (task-b8bce68623e758ae).
      # "" is never a value of a select, so it is dropped here.
      list
      when is_list(list) and is_map_key(of, "type") and :erlang.map_get("type", of) == "select" ->
        list |> Enum.reject(&(&1 == "")) |> Enum.map(&coerce_field_value(of, &1))

      # So does the checkbox list of an array of strings with `options.list`.
      list when is_list(list) ->
        if select_list?(field),
          do: list |> Enum.reject(&(&1 == "")) |> Enum.map(&coerce_field_value(of, &1)),
          else: Enum.map(list, &(of |> coerce_field_value(kept_row(of, &1)) |> image_row(of)))

      other ->
        other
    end
  end

  defp coerce_field_value(%{"type" => "composite", "fields" => subs}, %{} = val)
       when is_list(subs) do
    Enum.reduce(subs, drop_unused(val), fn sub, acc ->
      name = Map.get(sub, "name")

      case is_binary(name) and Map.fetch(acc, name) do
        {:ok, v} -> Map.put(acc, name, coerce_field_value(sub, v))
        _ -> acc
      end
    end)
  end

  # A reference is stored as `{"_ref": id, "_type": "reference"}` (owner
  # ruling #42, task-fcb752b43e11df9b). The Studio picker posts the bare id;
  # this is the one place it becomes the canonical object, for a top-level
  # field, an `arrayOf` row and a composite subfield alike. Readers still
  # accept a bare id (`Edges.reference_target/1`, `FieldInputs.reference_id/1`,
  # `?expand`). A plugin-owned type keeps its stored shape
  # (`CanonicalShapes.exempt_types/0`; the field carries `@keep_shape`).
  defp coerce_field_value(%{"type" => "reference"} = field, val)
       when is_binary(val) and not is_map_key(field, @keep_shape) do
    case String.trim(val) do
      "" -> val
      id -> PickedReference.new(field, id)
    end
  end

  # A slug is stored as `{"_type": "slug", "current": text}` (owner ruling
  # #43). The Studio slug input and Generate post the text; this is where it
  # becomes the canonical object. Readers accept a plain string too
  # (`Barkpark.Content.SlugValue.text/1`).
  defp coerce_field_value(%{"type" => "slug"} = field, val)
       when is_binary(val) and not is_map_key(field, @keep_shape) do
    case String.trim(val) do
      "" -> val
      text -> SlugValue.canonical(text)
    end
  end

  # A plain richText field is stored as Portable Text blocks (owner ruling
  # #44, task-db56e998e0a5ab3b). The Classic contenteditable posts HTML; this
  # is where it becomes blocks. A value already in block form passes through.
  defp coerce_field_value(%{"type" => "richText"} = field, val)
       when is_binary(val) and not is_map_key(field, @keep_shape) do
    if plain_rich_text?(field) and String.trim(val) != "",
      do: PortableText.from_html(val, [], field: field),
      else: val
  end

  defp coerce_field_value(_field, val), do: val

  # An empty image row is `nil`, as Add makes it, never an empty text beside
  # the images. One with a `_key` posts itself (`bpEmptyRow`, bp-media-picker.js).
  defp image_row(row, %{"type" => "image"}) when row == "" or row == %{}, do: nil
  defp image_row(row, _of), do: row

  # A stored row the editor has no input for (an object or a list in a list of
  # plain values) is posted back as its JSON under `_json`, and saved as it
  # was (`ArrayField`'s kept row, task-7655868c8b346c43). Inside an object the
  # input's name is dotted (`doc[box].notes[0][_json]`), and the dot-path fold
  # writes `_json` into the stored row it seeded: the JSON is still the row.
  defp kept_row(%{"type" => type}, %{"_json" => json} = row)
       when type in ~w(string text number boolean url email date datetime) and is_binary(json) do
    case Jason.decode(json) do
      {:ok, stored} when is_map(stored) or is_list(stored) -> stored
      _ -> row
    end
  end

  defp kept_row(_of, row), do: row

  defp coerce_member_row(members, %{} = row) do
    row = drop_unused(row)

    case member_for(members, row["_type"]) do
      %{} = member -> coerce_field_value(member, row)
      nil -> row
    end
  end

  defp coerce_member_row(_members, row), do: row

  @doc """
  The member of a several-type `arrayOf` (`of` is a list) that a row's `_type`
  names. Match `name` first, then inlined `namedType`, then `type`.
  `nil` when none is.
  """
  @spec member_for(list(), term()) :: map() | nil
  def member_for(members, type) when is_list(members) and is_binary(type) and type != "" do
    Enum.find_value(~w(name namedType type), fn key ->
      Enum.find(members, fn
        %{} = member -> member[key] == type
        _ -> false
      end)
    end)
  end

  def member_for(_members, _type), do: nil

  @doc """
  The declared `default` of each field, nested objects included (Sanity's
  `initialValue`), as the value a new object starts from. Only declared
  defaults: a new item stores what the editor sets and nothing else. A nested
  object without any default is left out.
  """
  def declared_defaults(fields) when is_list(fields) do
    Enum.reduce(fields, %{}, fn
      %{"name" => n, "default" => d}, acc when is_binary(n) ->
        Map.put(acc, n, d)

      %{"name" => n, "type" => "composite", "fields" => subs}, acc when is_binary(n) ->
        case declared_defaults(subs) do
          empty when map_size(empty) == 0 -> acc
          nested -> Map.put(acc, n, nested)
        end

      _, acc ->
        acc
    end)
  end

  def declared_defaults(_), do: %{}

  @doc """
  What a new array member starts with: its subfields' declared defaults, then
  the member's own `initialValue` map over them (Sanity's member
  `initialValue`, task-4a676e4c83835f8f). Tokens such as `"$today"` are left
  for the caller to resolve in its workspace (`Content.Today`).
  """
  @spec member_start(map()) :: map()
  def member_start(%{} = member) do
    start = if is_map(member["initialValue"]), do: member["initialValue"], else: %{}
    Map.merge(declared_defaults(member["fields"]), start)
  end

  @doc """
  The value of an object (a page-builder item, a custom Portable Text block)
  edited in a form, in storage shape. `posted` is what the form holds, already
  folded into a map; `stored` is the object as stored. The same untouched rule
  the document save uses applies: a subfield the form shows as it is stored
  keeps its stored bytes, and a stored key the form never rendered (`_key`,
  `_type`, `_weak`) survives.
  """
  @spec object_from_form(map(), map(), map() | nil) :: map()
  def object_from_form(%{} = member, %{} = posted, stored) do
    stored = if is_map(stored), do: stored, else: %{}

    case restore_untouched(Map.put(member, "type", "composite"), posted, stored) do
      %{} = value -> value
      _ -> stored
    end
  end

  # The fields #44 covers: a `richText` whose format is Portable Text
  # (`RichTextFormat`). That is a declared `"format": "portableText"`, or no
  # format on a field without the block editor whose name is not `body` or
  # `blocks` (the legacy PortableDoc body region, whose stored list is read by
  # `Projection.read_blocks/1`). A new or empty field of this format saves the
  # editor's HTML as a Portable Text array.
  defp plain_rich_text?(%{"type" => "richText"} = field),
    do: Barkpark.Content.RichTextFormat.portable_text?(field)

  defp plain_rich_text?(_), do: false

  # A richText field whose STORED value is Portable Text and which Classic
  # edits as HTML: a plain richText field (#44), or a `body` richText that
  # holds Portable Text instead of a PortableDoc block list. Sanity bodies keep
  # that shape (the gyldendal.no twin, decision 0007); read as PortableDoc,
  # every block rendered as "invalid block" and a Classic save dropped the edit.
  defp portable_text_field?(field, value) do
    PortableText.value?(value) and (plain_rich_text?(field) or portable_text_body?(field))
  end

  defp portable_text_body?(%{"type" => "richText", "name" => "body"} = field),
    do: Barkpark.Content.RichTextFormat.format(field) == :legacy

  defp portable_text_body?(_), do: false

  # `%{"0" => a, "2" => c, "1" => b}` → `[a, b, c]`. Only a map whose EVERY key
  # is a non-negative integer string qualifies; anything else is returned
  # untouched so a genuinely map-shaped value is never guessed into a list.
  defp indexed_map_to_list(%{} = map) do
    map = drop_unused(map)
    keys = Map.keys(map)

    if keys != [] and Enum.all?(keys, &index_key?/1) do
      keys
      |> Enum.sort_by(&String.to_integer/1)
      |> Enum.map(&Map.get(map, &1))
    else
      map
    end
  end

  defp indexed_map_to_list(other), do: other

  defp index_key?(k) when is_binary(k), do: k != "" and String.match?(k, ~r/^\d+$/)
  defp index_key?(_), do: false

  # LiveView's client marks every input the author has not interacted with by
  # posting a SIBLING key with the `_unused_` prefix on its last segment — an
  # untouched `doc[keywords][0]` also posts `doc[keywords][_unused_0]`
  # (Phoenix.Component.used_input?/1 reads it). It is form bookkeeping, never a
  # value. Left in, it made the row map `%{"0" => "", "_unused_0" => ""}` fail
  # the all-index-keys test above, so an arrayOf field with one untouched row
  # was STORED as that map the moment the author typed in ANY other field —
  # the list was gone on reload and publish refused "expected a list"
  # (task-b9f103b5b2666124, stranger walk, 2026-09-30). Dropped before the
  # shape decision, at every nested level this coercion walks.
  defp drop_unused(%{} = map) do
    map
    |> Enum.reject(fn {k, _} -> is_binary(k) and String.starts_with?(k, "_unused_") end)
    |> Map.new()
  end

  @doc """
  Coerce the Classic form's posted params into STORAGE shape by the schema —
  the same per-field coercion `build_content/2` applies, without dropping
  anything. The editor merges the posted params into its form buffer after a
  save; merging the RAW params put an index-keyed map where the renderer
  expects a list, so the very next render iterated a map and the buffer
  drifted from what had just been written. Keys the schema does not declare
  pass through untouched; a nil schema returns the params as-is.
  """
  @spec coerce_params(map(), map() | nil) :: map()
  def coerce_params(params, nil), do: params

  def coerce_params(params, schema) when is_map(params) do
    schema = CanonicalShapes.for_type(schema, nil)

    Enum.reduce(schema.fields || [], params, fn field, acc ->
      key = field["name"]

      case is_binary(key) and Map.fetch(acc, key) do
        {:ok, ""} -> acc
        {:ok, val} -> Map.put(acc, key, coerce_field_value(field, val))
        _ -> acc
      end
    end)
  end

  def coerce_params(params, _schema), do: params

  @doc """
  `coerced` (from `coerce_params/2`, of `raw`) with each rich text, at any
  depth, read against the blocks in `seen`, the content the person last saw,
  as a save reads it (task-80969198796a51dd).

  `coerce_params/2` reads the HTML alone. It only names a custom block, an
  inline object or a mark, so those were not in the result, and the form that
  took it drew an editor without them: the next post stored the text so.
  A legacy `body` stays HTML, as the form holds it.
  """
  @spec with_seen_blocks(map(), map(), map(), map() | nil) :: map()
  def with_seen_blocks(coerced, raw, seen, %{fields: _} = schema)
      when is_map(coerced) and is_map(raw) and is_map(seen) do
    posted = with_posted_rich_text(coerced, raw, schema)

    Enum.reduce(CanonicalShapes.for_type(schema, nil).fields || [], coerced, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        read =
          if text_box_rows?(field) and not is_nil(seen[name]),
            do: as_saved(field, posted[name], seen[name]),
            else: seen_blocks(field, acc[name], raw[name], seen[name])

        html? = is_binary(acc[name]) and is_list(read)
        Map.put(acc, name, if(html?, do: PortableText.to_html(read), else: read))

      _field, acc ->
        acc
    end)
  end

  def with_seen_blocks(coerced, _raw, _seen, _schema), do: coerced

  # Whether there is a list in `field` whose rows are drawn in text boxes
  # (`untouched_row?/3`). The form holds what the save makes of such a field: of
  # anything else, the next post is an edit no one made.
  @own_input ~w(string text number boolean url email date datetime image reference codelist) ++
               ~w(localizedText)

  defp text_box_rows?(%{"type" => "arrayOf", "of" => %{"type" => type} = of}),
    do: type not in ["composite", "arrayOf" | @own_input] or text_box_rows?(of)

  defp text_box_rows?(%{"type" => "arrayOf", "of" => members}) when is_list(members),
    do: Enum.any?(members, &(&1["type"] == "composite" and text_box_rows?(&1)))

  defp text_box_rows?(%{"type" => "composite", "fields" => subs}) when is_list(subs),
    do: Enum.any?(subs, &text_box_rows?/1)

  defp text_box_rows?(_field), do: false

  # As `preserve_untouched_fields/3` and `build_content/2`: a field with no edit
  # is as stored, one with an edit is in storage shape throughout.
  defp as_saved(field, posted, stored) do
    restored = restore_untouched(field, posted, stored)
    if restored === stored, do: stored, else: coerce_field_value(field, restored)
  end

  # A rich text named `body` or `blocks` with no declared format is not read
  # so inside an object or a row: the form takes the HTML posted, as the save
  # coerces it.
  defp seen_inside(%{"type" => "richText"} = field, coerced, raw, seen) do
    if Barkpark.Content.RichTextFormat.format(field) == :legacy,
      do: coerced,
      else: seen_blocks(field, coerced, raw, seen)
  end

  defp seen_inside(field, coerced, raw, seen), do: seen_blocks(field, coerced, raw, seen)

  defp seen_blocks(%{"type" => "richText"} = field, coerced, html, seen) when is_binary(html) do
    if portable_text_field?(field, seen) and String.trim(html) != "",
      do: PortableText.from_html(html, seen, field: field),
      else: coerced
  end

  defp seen_blocks(%{"type" => "composite", "fields" => subs}, %{} = coerced, %{} = raw, seen)
       when is_list(subs) and is_map(seen) do
    Enum.reduce(subs, coerced, fn
      %{"name" => name} = sub, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        Map.put(acc, name, seen_inside(sub, acc[name], raw[name], seen[name]))

      _sub, acc ->
        acc
    end)
  end

  defp seen_blocks(%{"type" => "arrayOf"} = field, coerced, raw, seen)
       when is_list(coerced) and is_list(seen) do
    [coerced, posted_rows(raw, coerced), stored_rows(field, coerced, seen)]
    |> Enum.zip()
    |> Enum.map(fn
      {row, posted, {:ok, was}} -> seen_inside(array_row_field(field, row), row, posted, was)
      {row, _posted, :error} -> row
    end)
  end

  defp seen_blocks(_field, coerced, _raw, _seen), do: coerced

  @doc """
  The top-level rich texts of `form`, a form buffer, as blocks: `name =>
  blocks`, each read against its value in `seen`. A text as `seen` draws it is
  that value.
  """
  @spec seen_rich_texts(map(), map(), map() | nil) :: %{String.t() => [map()]}
  def seen_rich_texts(form, seen, %{fields: _} = schema) when is_map(form) and is_map(seen) do
    for %{"type" => "richText", "name" => name} = field <-
          CanonicalShapes.for_type(schema, nil).fields || [],
        stored = seen[name],
        portable_text_field?(field, stored),
        value = form[name],
        is_list(value) or is_binary(value),
        into: %{} do
      cond do
        is_list(value) -> {name, value}
        value == PortableText.to_html(stored) -> {name, stored}
        true -> {name, PortableText.from_html(value, stored, field: field)}
      end
    end
  end

  def seen_rich_texts(_form, _seen, _schema), do: %{}

  @doc """
  `coerced` (from `coerce_params/2`) with every richText value put back to the
  HTML the editor posted in `raw`, at the top level and inside objects and
  list rows (task-eba86f7ba252cb20).

  `coerce_params/2` turns that HTML into Portable Text without the stored
  blocks, so the blocks get new keys and a custom block or inline object the
  HTML only names by `_key` is lost. The save converts the HTML against the
  stored value instead (`restore_untouched/3`), which keeps every block the
  edit did not change and the `_key` of the one it did.
  """
  @spec with_posted_rich_text(map(), map(), map() | nil) :: map()
  def with_posted_rich_text(coerced, raw, %{fields: fields})
      when is_map(coerced) and is_map(raw) and is_list(fields) do
    posted_html(%{"type" => "composite", "fields" => fields}, coerced, raw)
  end

  def with_posted_rich_text(coerced, _raw, _schema), do: coerced

  defp posted_html(%{"type" => "richText"}, _coerced, raw) when is_binary(raw), do: raw

  defp posted_html(%{"type" => "composite", "fields" => subs}, %{} = coerced, %{} = raw)
       when is_list(subs) do
    Enum.reduce(subs, coerced, fn
      %{"name" => name} = sub, acc when is_binary(name) ->
        case {Map.fetch(acc, name), Map.fetch(raw, name)} do
          {{:ok, c}, {:ok, r}} -> Map.put(acc, name, posted_html(sub, c, r))
          _ -> acc
        end

      _, acc ->
        acc
    end)
  end

  defp posted_html(%{"type" => "arrayOf"} = field, coerced, raw) when is_list(coerced) do
    case indexed_map_to_list(raw) do
      rows when is_list(rows) and length(rows) == length(coerced) ->
        coerced
        |> Enum.zip(rows)
        |> Enum.map(fn {c, r} -> posted_row(array_row_field(field, c), c, r) end)

      _ ->
        coerced
    end
  end

  defp posted_html(_field, coerced, _raw), do: coerced

  # The box of a slug row may hold the JSON it was drawn with, which
  # `coerce_params/2` made the text of a slug (`untouched_row?/3`).
  defp posted_row(%{"type" => "slug"}, _coerced, "{" <> _ = json), do: json
  defp posted_row(of, coerced, raw), do: posted_html(of, coerced, raw)

  # ── Exp-P3.2 — Classic-save content (the data-loss guard) ─────────────────
  #
  # A document THAT HAS content["blocks"] (it has been opened in the Beta block
  # editor) must NOT be saved by overwriting content from the flat Classic form
  # map — that would drop every FREE block and content["blocks"] itself. Instead
  # the submitted fields are mapped onto the matching BOUND blocks' values, the
  # block list is re-projected, and FREE blocks + block ORDER survive
  # byte-identical. A document WITHOUT blocks (legacy, never Beta-edited) keeps
  # the existing build_content/2 field-map behavior unchanged.
  #
  # TWO documents, on purpose (Run-4 concurrent-writer matrix). `base_doc` is
  # the SNAPSHOT the form was rendered from — "did the author touch this
  # field?" is answered against it. `current_doc` is what the store holds NOW,
  # and everything the author did not touch is merged onto IT. Merging onto the
  # snapshot wrote the mount-time value of every untouched field back, so a
  # Classic save silently reverted any other writer's change that landed after
  # the editor mounted (20/20 rounds against a concurrent REST patch).
  # `scope` is the save's workspace/project. It binds reference titles in the
  # re-rendered body HTML to the document's own workspace; with no scope the
  # dataset resolved to the Default workspace's, so another workspace's saved
  # HTML showed Default's titles (task-af1a7cc9cd523586).
  #
  # `whole` is the posted fields written exactly as posted, nulls and empty
  # subfields included: an undo or redo's whole value (`field_bases` marks
  # them `:whole`), which the store held before and must hold again.
  #
  # `off` is the object keys a caller found gone under the lock
  # (`:params_under_lock`): taken off after the rebase.
  defp classic_save_content(
         base_doc,
         current_doc,
         whole,
         params,
         schema,
         dataset,
         {scope, seen, off}
       ) do
    snapshot = Map.get(base_doc, :content) || %{}
    base_content = Map.get(current_doc, :content) || %{}

    # An object field writes only the subfields the post changed
    # (`ObjectRebase`), onto what the store holds now.
    params =
      params
      |> edits(snapshot, schema)
      |> ObjectRebase.onto(snapshot, base_content, schema, seen)
      |> take_off(off)
      |> Map.merge(whole)

    blocks = Map.get(base_content, "blocks")
    base_content = whole_body(base_content, whole, blocks)

    cond do
      not is_list(blocks) or Writer.declares_ordinary_blocks_array?(schema) ->
        classic_save_without_top_level_blocks(base_content, params, schema, dataset, scope)

      block_maps?(blocks) ->
        classic_save_top_level_blocks(base_content, blocks, params, schema, dataset, scope)

      true ->
        classic_save_preserving_ambiguous_body(base_content, params, schema)
    end
  end

  # A `body` written whole (Review changes' Revert, an undo) replaces the
  # stored one. The save reads a body's blocks from the store and drops a
  # posted `body`, so without this the revert wrote nothing (#26990). A
  # block body (`{blocks, html}` or a bare PortableDoc block list, empty
  # included) is the body's authority from now on; any other value (none,
  # plain HTML) takes the stored blocks away, so the post is what is
  # written. A document with top-level `blocks` keeps those as its
  # authority.
  defp whole_body(content, %{"body" => body}, blocks) when not is_list(blocks) do
    case historical_body_blocks(%{"body" => body}) do
      {:ok, _blocks, _source} -> Map.put(content, "body", body)
      _ -> Map.delete(content, "body")
    end
  end

  defp whole_body(content, _whole, _blocks), do: content

  # The posted content fields the save reads as edits: a field whose post is
  # only what the form drew for `snapshot` is dropped.
  # One parse per distinct posted rich text (`PortableText.ParseMemo`).
  defp edits(params, snapshot, schema) do
    ParseMemo.around(fn ->
      params
      |> preserve_datetime_values(snapshot, schema)
      |> preserve_untouched_fields(snapshot, schema)
      |> drop_unset()
    end)
  end

  @doc """
  The marker the desk writes into a post for a key it unsets inside an
  object (TanStack's `write()`): the save takes the key off. No stored or
  posted data can hold it, so a stored null is never mistaken for it.
  """
  @spec unset() :: Unset.t()
  def unset, do: %Unset{}

  @doc """
  `value` with every unset marker in it made nil: the form buffer's view.
  Every path that puts posted values into the buffer goes through it
  (`PostedEdits.put/2`).
  """
  @spec unset_as_nil(term()) :: term()
  def unset_as_nil(%Unset{}), do: nil

  def unset_as_nil(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, unset_as_nil(v)} end)

  def unset_as_nil(list) when is_list(list), do: Enum.map(list, &unset_as_nil/1)
  def unset_as_nil(value), do: value

  # Each key in an object at `path` taken off; a path through no object, or
  # through an array row, takes nothing off.
  defp take_off(params, paths) do
    Enum.reduce(paths, params, fn
      [_, _ | _] = path, acc -> take_off_at(acc, path)
      _path, acc -> acc
    end)
  end

  defp take_off_at(%{} = map, [key]) when not is_struct(map) and is_binary(key),
    do: Map.delete(map, key)

  defp take_off_at(%{} = map, [seg | [_ | _] = rest])
       when not is_struct(map) and is_binary(seg) do
    case Map.fetch(map, seg) do
      {:ok, %{} = inner} when not is_struct(inner) -> Map.put(map, seg, take_off_at(inner, rest))
      _ -> map
    end
  end

  defp take_off_at(value, _path), do: value

  # A marker the composite restore did not take (the object was gone from
  # storage) is taken off here, so it is never written.
  defp drop_unset(%{} = map) when not is_struct(map),
    do: for({k, v} <- map, not is_struct(v, Unset), into: %{}, do: {k, drop_unset(v)})

  defp drop_unset(list) when is_list(list), do: Enum.map(list, &drop_unset/1)
  defp drop_unset(value), do: value

  @doc """
  The keys of `params` that a save from `base_doc` reads as edits: the ones
  `upsert_draft/6` writes. Every other posted value is what the form drew for
  `base_doc`, and the save keeps what the store holds for it.

  The Studio puts only these into its form buffer after a save
  (`BarkparkWeb.Studio.StudioLive.PostedEdits`), so the buffer and the store
  take the same fields from a post.
  """
  @spec edited_keys(map(), String.t() | nil, map() | nil, map()) :: [term()]
  def edited_keys(base_doc, type, schema, params) when is_map(base_doc) and is_map(params) do
    params
    |> drop_undeclared_status(schema)
    |> Map.reject(fn {key, posted} ->
      key == "title" and posted == Map.get(base_doc, :title)
    end)
    |> edits(Map.get(base_doc, :content) || %{}, CanonicalShapes.for_type(schema, type))
    |> Map.keys()
  end

  defp classic_save_top_level_blocks(base_content, blocks, params, schema, dataset, scope) do
    values = classic_field_values(params, schema)
    new_blocks = Synthesis.patch_bound_values(blocks, values)

    # A submitted field with NO bound block must still persist (e.g. an image
    # field on a doc whose block list never bound it). Merge those onto content
    # with the same semantics as the non-blocks branch.
    bound_names =
      blocks
      |> Enum.map(& &1["fieldName"])
      |> Enum.filter(&(is_binary(&1) and &1 != ""))

    unbound_params = Map.drop(params, bound_names)

    base_content
    |> Map.drop(Map.keys(unbound_params))
    |> Map.delete("title")
    |> Map.merge(build_content(unbound_params, schema))
    |> Map.put("blocks", new_blocks)
    # Name the screen surface here as defence in depth. Writer re-projects this
    # same write with its scoped article render options before persistence.
    |> Projection.project(
      new_blocks,
      Map.put(Labels.render_opts(dataset, scope), :style, :article)
    )
  end

  # Historical Portable Docs may retain their authoritative block list only in
  # `content["body"]["blocks"]` (or the older bare body-list form). Keep that
  # representation nested: promoting it to top-level `content["blocks"]` would
  # make Writer re-project the document and replace the complete body envelope,
  # dropping metadata it does not own. We still apply bound-field values and
  # refresh the derived article HTML, while preserving the exact authored block
  # tree and every unknown body key.
  defp classic_save_without_top_level_blocks(base_content, params, schema, dataset, scope) do
    case base_content |> historical_body_blocks() |> cleared_body(schema, params) do
      {:ok, blocks, body_source} ->
        classic_save_historical_blocks(
          base_content,
          blocks,
          body_source,
          params,
          schema,
          dataset,
          scope
        )

      :malformed_top_level_blocks ->
        # A present top-level key is authoritative even when malformed. Never
        # fall through to a second block list and mutate the wrong document.
        classic_save_preserving_ambiguous_body(base_content, params, schema)

      :block_editor_body ->
        {:error, :rich_text_into_block_body}

      :malformed_historical_body ->
        # A body envelope that declares a malformed block authority is not a
        # legacy scalar field. Preserve it byte-for-byte instead of replacing
        # it with the submitted rich-text string.
        classic_save_preserving_ambiguous_body(base_content, params, schema)

      :none ->
        # Merge over the existing content instead of replacing it: a key
        # PRESENT in the submitted params is form-managed — its new value
        # (or its removal, via build_content/2's empty-string drop) wins.
        # A key ABSENT from params is one the form does not manage — v1
        # "array"/"object" fields render read-only with no input (the task
        # schema's `dependencies`/`claim`), and non-schema keys like the
        # task substrate's `labels`/`papers` never render at all. Those
        # survive a Classic save byte-identical instead of being silently
        # dropped. (The blocks branch above already preserves base_content.)
        base_content
        |> Map.drop(Map.keys(params))
        |> Map.delete("title")
        |> Map.merge(build_content(params, schema))
    end
  end

  defp classic_save_historical_blocks(
         base_content,
         blocks,
         body_source,
         params,
         schema,
         dataset,
         scope
       ) do
    bound_names =
      blocks
      |> Enum.map(& &1["fieldName"])
      |> Enum.filter(&(is_binary(&1) and &1 != ""))

    if Enum.any?(bound_names, &(&1 in ["body", "blocks"])) do
      reserved = bound_names |> Enum.filter(&(&1 in ["body", "blocks"])) |> Enum.uniq()
      {:error, {:ambiguous_historical_block_bindings, reserved}}
    else
      values = classic_field_values(params, schema)
      new_blocks = Synthesis.patch_bound_values(blocks, values)

      # `body` is backed by the authoritative nested block list, not by the
      # submitted scalar rich-text value. Other unbound Classic fields retain
      # the established merge/clear semantics.
      unbound_params = params |> Map.drop(bound_names) |> Map.drop(["body", "blocks"])

      projected =
        base_content
        |> Map.drop(Map.keys(unbound_params))
        |> Map.delete("title")
        |> Map.merge(build_content(unbound_params, schema))
        |> Projection.project(
          blocks,
          new_blocks,
          Map.put(Labels.render_opts(dataset, scope), :style, :article)
        )

      projected_body = Map.fetch!(projected, "body")

      preserved_body = historical_body_value(body_source, new_blocks, projected_body["html"])

      Map.put(projected, "body", preserved_body)
    end
  end

  defp historical_body_blocks(%{"blocks" => blocks}) when not is_list(blocks),
    do: :malformed_top_level_blocks

  defp historical_body_blocks(%{"blocks" => _blocks}), do: :none

  defp historical_body_blocks(%{"body" => %{"blocks" => blocks} = body} = content)
       when is_list(blocks) do
    if block_maps?(blocks) do
      {:ok, Projection.read_blocks(content), {:map, body}}
    else
      :malformed_historical_body
    end
  end

  defp historical_body_blocks(%{"body" => %{"blocks" => _blocks}}),
    do: :malformed_historical_body

  # A Portable Text body is a field value, not a PortableDoc block authority.
  defp historical_body_blocks(%{"body" => blocks} = content) when is_list(blocks) do
    cond do
      PortableText.value?(blocks) -> :none
      block_maps?(blocks) -> {:ok, Projection.read_blocks(content), :list}
      true -> :malformed_historical_body
    end
  end

  defp historical_body_blocks(_content), do: :none

  # A cleared Portable Text `body` is stored as `[]`, which reads as an empty
  # PortableDoc block list: the save kept it, and A's next words were dropped
  # with no banner (task-2e5deec3fa974d15). For a body the schema declares
  # Portable Text, `[]` is the empty field value. A legacy `body` (no
  # format) keeps its reading unless the post gives it Portable Text
  # (`restore_untouched/3` reads A's words on a `[]` as blocks): the field
  # value then, as on the gyldendal twin (task-1dd8caaf8ce31309).
  #
  # A body declared PortableDoc is drawn as the block canvas, which posts no
  # `doc[body]`: words posted for it as HTML are a stale or forged post. Kept
  # as `[]`, they were dropped with no banner; the save is refused instead,
  # and the page says why (task-6fc0bad8ca9562da).
  defp cleared_body({:ok, [], :list} = found, %{fields: fields}, params) when is_list(fields) do
    body = Enum.find(fields, &(&1["name"] == "body"))

    cond do
      plain_rich_text?(body) -> :none
      PortableText.value?(Map.get(params, "body")) -> :none
      block_editor_body?(body) and posted_words?(Map.get(params, "body")) -> :block_editor_body
      true -> found
    end
  end

  defp cleared_body(found, _schema, _params), do: found

  defp block_editor_body?(%{"type" => "richText"} = field),
    do: Barkpark.Content.RichTextFormat.format(field) == :portable_doc

  defp block_editor_body?(_field), do: false

  # HTML with something in it beyond empty paragraphs and line breaks.
  defp posted_words?(html) when is_binary(html),
    do: Enum.any?(PortableText.from_html(html), &(&1["_type"] != "block" or words?(&1)))

  defp posted_words?(_value), do: false

  defp words?(%{"children" => spans}) when is_list(spans),
    do: Enum.any?(spans, &(&1["_type"] != "span" or String.trim(&1["text"] || "") != ""))

  defp words?(_block), do: false

  defp historical_body_value({:map, body}, blocks, html) do
    body
    |> Map.put("blocks", blocks)
    |> Map.put("html", html)
  end

  defp historical_body_value(:list, blocks, _html), do: blocks

  defp classic_save_preserving_ambiguous_body(base_content, params, schema, bound_names \\ []) do
    safe_params = Map.drop(params, ["body", "blocks" | bound_names])

    base_content
    |> Map.drop(Map.keys(safe_params))
    |> Map.delete("title")
    |> Map.merge(build_content(safe_params, schema))
  end

  # The field => submitted-value map a Classic save patches onto bound blocks.
  # Keyed by the SCHEMA's declared field names plus the row-level "title" field
  # (post's layout binds title), so only fields the schema knows about can
  # touch a bound block. Values come from the submitted params. A field
  # absent from the post leaves its bound block untouched.
  defp classic_field_values(params, schema) do
    names =
      case schema do
        %{fields: fields} when is_list(fields) ->
          Enum.map(fields, & &1["name"]) ++ ["title"]

        _ ->
          ["title"]
      end

    names
    |> Enum.uniq()
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(%{}, fn name, acc ->
      case Map.fetch(params, name) do
        {:ok, value} -> Map.put(acc, name, value)
        :error -> acc
      end
    end)
  end

  # task-324b4d00706a6cfb: N callers racing the SAME never-yet-drafted
  # published doc converge one at a time once the draft-fork retry (below)
  # kicks in — each round, every loser re-reads the latest row and re-merges,
  # so at most one of the remaining contenders can land per round. A bound of
  # 5 (the old rev_mismatch-only budget, sized for ordinary contention between
  # a couple of editors) starves a wider race before every field lands.
  @max_attempts 30

  @doc """
  The most write attempts one `upsert_draft/6` makes while its fenced write
  keeps losing the rev race (#26161): the bound a Studio autosave is held to.
  """
  def max_attempts, do: @max_attempts

  @doc """
  Upsert a draft for the document being edited. Builds attrs from the
  form params + schema, runs informational validation, calls
  `upsert_document/3`, and returns the saved doc together with the
  validation errors map (drafts save with warnings; only publish blocks).

  `opts` is forwarded to `upsert_document/4` so callers can supply
  lifecycle-hook context (`:source`, `:user_id`).

  Returns `{:ok, saved_doc, validation_errors_map}` on success or
  `{:error, term}` on a DB upsert failure. The `{:error, {:halted,
  reason}}` shape from a halting `before_save` hook is passed through
  unchanged. Consolidated in Task #11 WI3 from prior duplicate bodies
  in StudioLive (`handle_event "autosave"`, `save_doc/3`, and the
  `handle_info :autosave_form` removed with the legacy pickers).
  """
  @spec upsert_draft(Document.t(), String.t(), map() | nil, map(), String.t(), keyword()) ::
          {:ok, Document.t(), map()} | {:error, term()}
  def upsert_draft(base_doc, type, schema, params, dataset, opts \\ []) do
    # The per-document advisory lock (task-324b4d00706a6cfb, shared with
    # `mutations.ex`'s SDK `patch` ops — same lock class/key, so the two
    # serialize against EACH OTHER too). Held for the whole read-merge-write
    # sequence below, including every retry: the second caller racing this
    # document waits here until the first commits or rolls back, so it always
    # merges onto the real result, never a snapshot the first is still
    # writing over. Without this, two callers can both see no draft, both
    # merge onto the same published base, and the later write wins outright —
    # or, if the race lands between THIS function's read and
    # `Content.upsert_document`'s own internal re-read, the second caller's
    # write can take an UNFENCED update branch and silently overwrite the
    # first caller's fields with no error from either side.
    #
    # A live-edit type (gh-27014) publishes what this writes, in the same
    # transaction and under every publish gate (`Content.LiveEdit.write/4`).
    Barkpark.Content.LiveEdit.write(type, dataset, opts, fn ->
      PatchLock.with_lock(base_doc.doc_id, dataset, opts, fn ->
        upsert_draft_attempt(base_doc, type, schema, params, dataset, opts, @max_attempts)
      end)
    end)
  end

  # Read the CURRENT draft (else the published row, else the snapshot), merge
  # the author's changes onto it, and write fenced on the rev just read. A
  # writer that lands between the read and the write moves the rev, the fence
  # refuses, and the merge is redone on top of it — so a concurrent change to a
  # field this save did not touch is never overwritten.
  defp upsert_draft_attempt(base_doc, type, schema, params, dataset, opts, attempts) do
    {current, write_opts} = current_doc(base_doc, type, dataset, opts)

    # A free-text field written from an older value than the store now holds
    # keeps both editors' words (task-35956a566dd2c862). Redone on every
    # attempt, so a writer that landed in between is merged in too.
    {bases, write_opts} = Keyword.pop(write_opts, :field_bases, %{})
    {expect, write_opts} = Keyword.pop(write_opts, :field_expect, %{})
    {over, write_opts} = Keyword.pop(write_opts, :saved_over, [])
    {seen, write_opts} = Keyword.pop(write_opts, :text_seen, %{})
    {row, write_opts} = Keyword.pop(write_opts, :if_row)
    {under_lock, write_opts} = Keyword.pop(write_opts, :params_under_lock)
    params_now = TextRebase.rebase(params, bases, text_values(current), seen)
    {params_now, off} = params_under_lock(under_lock, params_now, current)
    write_opts = Keyword.put(write_opts, :whole_fields, for({key, :whole} <- bases, do: key))
    write_opts = Keyword.put(write_opts, :taken_off, off)

    case same_row(row, current, write_opts) || expected(expect, current) ||
           upsert_draft_once(base_doc, current, type, schema, params_now, dataset, write_opts) do
      {:error, {:rev_mismatch, _}} when attempts > 1 ->
        upsert_draft_attempt(base_doc, type, schema, params, dataset, opts, attempts - 1)

      # The draft-fork race (task-324b4d00706a6cfb): `current` above read NO
      # draft (a first patch on a published doc), so this attempt's INSERT
      # carried the author's change merged onto the PUBLISHED snapshot. A
      # second caller racing the SAME fork won the insert in between —
      # `Content.upsert_document`'s unique-constraint error on `doc_id` is
      # the only signal of that, there being no row to rev-fence against yet.
      # Re-reading `current` now finds the winner's draft, so the retry
      # re-merges this author's change ONTO IT (not a blind overwrite of it)
      # via the SAME `classic_save_content` merge every retry already runs.
      {:error, %Ecto.Changeset{} = changeset} when attempts > 1 ->
        if draft_fork_conflict?(changeset) do
          upsert_draft_attempt(base_doc, type, schema, params, dataset, opts, attempts - 1)
        else
          {:error, changeset}
        end

      {:ok, %Document{} = doc, errs} ->
        {:ok, saved_over(doc, current, over), errs}

      other ->
        other
    end
  end

  # `:params_under_lock` (#26958): a caller's change recomputed on the row
  # this attempt read under the lock, as a tag press is, so a writer that
  # landed after the caller read the row is changed, not written over.
  # The fun may return `{params, off}`: `off` the object keys it found gone
  # under the lock, taken off after `ObjectRebase`, which keeps a key
  # another editor changed since the form was drawn (#26958 r4 review).
  defp params_under_lock(fun, params, current) when is_function(fun, 2) do
    case fun.(params, current) do
      {%{} = params, off} when is_list(off) -> {params, off}
      params -> {params, []}
    end
  end

  defp params_under_lock(_fun, params, _current), do: {params, []}

  # `:admit_new_row` rides in `write_opts` to the writer, which runs it on
  # the insert itself: `current` above can be a draft a publish (which takes
  # no `PatchLock`) removes before the writer reads the row and inserts.

  # `:saved_over` (task-2f3af2d2f7f56811): the named top-level fields as the
  # row this attempt merged onto, and so the write landed over, held them.
  defp saved_over(doc, _current, []), do: doc

  defp saved_over(doc, current, keys) do
    now = text_values(current)
    %{doc | saved_over: Map.new(keys, &{&1, Map.get(now, &1)})}
  end

  # Whether a changeset's error is the `(doc_id, type, dataset_id)`
  # unique constraint `Document.changeset/2` names
  # (`documents_doc_id_type_dataset_id_index`) — the shape a losing
  # concurrent draft fork produces, and the only one worth a merge-and-retry.
  # Any other changeset error (a real validation failure) passes through.
  defp draft_fork_conflict?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn
      {:doc_id, {_msg, opts}} -> Keyword.get(opts, :constraint) == :unique
      _ -> false
    end)
  end

  # The first draft over a published row is announced as an `update` from that
  # row's rev (`:forked_from_rev`), so a client chaining revs off the listen
  # stream keeps its chain (task-1bbff112e31873ff).
  defp current_doc(base_doc, type, dataset, opts) do
    published = DraftId.published_id(base_doc.doc_id)
    read_opts = Keyword.take(opts, [:workspace_id, :project_id])

    case Content.get_document(DraftId.draft_id(published), type, dataset, read_opts) do
      {:ok, %Document{} = draft} ->
        {draft, opts}

      _ ->
        case Content.get_document(published, type, dataset, read_opts) do
          {:ok, %Document{} = pub} ->
            {Map.put(pub, :rev, nil),
             Keyword.merge(opts, forked_from_rev: pub.rev, forked_from: pub)}

          _ ->
            {Map.put(base_doc, :rev, nil), opts}
        end
    end
  rescue
    _ -> {Map.put(base_doc, :rev, nil), opts}
  end

  # `:field_expect` (task-61c8a3663106486b): the value each named top-level
  # field must still hold for the write to land. It is checked against the row
  # read above, under the lock, on every attempt, so a writer that landed after
  # the caller read the field is never written over. nil when every one holds;
  # else the refusal, naming the fields that moved. Nothing is written.
  defp expected(expect, current) when is_map(expect) and map_size(expect) > 0 do
    now = text_values(current)

    case for({key, value} <- expect, Map.get(now, key) != value, do: key) do
      [] -> nil
      moved -> {:error, {:field_changed, Enum.sort(moved)}}
    end
  end

  defp expected(_expect, _current), do: nil

  # `:if_row` (task-5e1d9392f218d146): the `{doc_id, rev}` of the row the
  # caller read (the draft, else the published row) before it built this
  # write. Checked against the row read above, under the lock, on every
  # attempt: a writer that landed in between moved it, and nothing is
  # written (`{:error, {:row_moved, doc_id}}`, not retried).
  defp same_row({id, rev}, current, write_opts) do
    now = {current.doc_id, current.rev || Keyword.get(write_opts, :forked_from_rev)}
    if now == {id, rev}, do: nil, else: {:error, {:row_moved, id}}
  end

  defp same_row(_row, _current, _write_opts), do: nil

  # The top-level text values the store holds: the title column and content.
  defp text_values(%{title: title} = current) do
    content = Map.get(current, :content)
    Map.put(if(is_map(content), do: content, else: %{}), "title", title)
  end

  defp text_values(_current), do: %{}

  defp drop_undeclared_status(%{"status" => _} = params, schema) do
    if SchemaDefinition.declares_field?(schema, "status"),
      do: params,
      else: Map.delete(params, "status")
  end

  defp drop_undeclared_status(params, _schema), do: params

  defp title_for_save(params, base_doc, current) do
    base_title = Map.get(base_doc, :title)
    current_title = Map.get(current, :title)

    case Map.fetch(params, "title") do
      {:ok, ^base_title} -> current_title || base_title
      {:ok, posted} -> posted
      :error -> current_title
    end
  end

  defp upsert_draft_once(base_doc, current, type, schema, params, dataset, opts) do
    {whole, opts} = Keyword.pop(opts, :whole_fields, [])
    {off, opts} = Keyword.pop(opts, :taken_off, [])
    {seen, opts} = Keyword.pop(opts, :rich_text_seen, %{})
    params = drop_undeclared_status(params, schema)

    with content when is_map(content) <-
           classic_save_content(
             base_doc,
             current,
             Map.take(params, whole),
             params,
             CanonicalShapes.for_type(schema, type),
             dataset,
             {Keyword.take(opts, [:workspace_id, :project_id]), seen, off}
           ) do
      new_title = title_for_save(params, base_doc, current)

      attrs = %{
        "doc_id" => DraftId.draft_id(DraftId.published_id(base_doc.doc_id)),
        "title" => new_title,
        "status" => Map.get(current, :status) || "draft",
        "content" => content
      }

      opts =
        case current do
          %{rev: rev} when is_binary(rev) and rev != "" -> Keyword.put(opts, :if_rev, rev)
          _ -> opts
        end

      # Validate against the schema the caller RESOLVED (the Studio's scoped
      # lookup), not an unscoped `get_schema/2` re-read: in a non-default
      # workspace that re-read answers not_found and validation silently never
      # ran (Gyldendal parity E1.6 — the same unscoped-lookup class as the
      # editor's own not-found card). A caller without a schema keeps the
      # dataset lookup.
      validation_errors =
        case schema do
          nil ->
            case Content.validate_document(type, new_title, content, dataset) do
              {:error, errs} -> errs
              _ -> %{}
            end

          schema ->
            case Barkpark.Content.Validation.validate(content, new_title, schema) do
              {:error, errs} -> errs
              _ -> %{}
            end
        end

      case Content.upsert_document(type, attrs, dataset, opts) do
        {:ok, doc} -> {:ok, doc, validation_errors}
        {:error, _} = err -> err
      end
    else
      {:error, _reason} = error -> error
    end
  end
end
