defmodule BarkparkWeb.Studio.StudioLive.RefusedSave do
  @moduledoc """
  A save the store refused: which field, why, and the rest of the form still
  saves (task-a0debf39daa6137d).

  The browser posts the whole form on every change. So one value the store
  refuses rode along with every later edit, each of those saves was refused
  too, the footer said only "Save failed", and a reload lost them all.

  `write/4` wraps the editor's one write (`Shared.do_autosave/3`):

  1. The whole post is tried first, as before. When it lands, nothing here
     does anything, and a field held earlier that was in it is released.
  2. Refused: the post is tried again without the fields held earlier (other
     than the one being changed now).
  3. Still refused, and the caller named the field being changed
     (`target/2`, or a post of one field): only that field is posted.
  4. Still refused: that field is held. Its value stays in the form buffer,
     and the reason is kept with it.

  A refusal for a moved revision skips 2 and 3: leaving fields out cannot
  win a rev race, and each post already retried it `Forms.max_attempts/0`
  times. So one autosave makes at most that many write attempts (#26161).

  A post from the explicit Save button is never cut down over a refusal: it
  lands whole or says why not (but see text in a number field below).

  Only the field being changed is ever blamed or posted alone. Every other
  posted value is what the browser showed, which can be older than what the
  store took from another editor (#25946 review).

  A held field is shown from the assigns, not stored in them twice:
  `marks/2` adds "Not saved: <reason>" under the field, `status/1` names the
  held fields in the save region, `token/1` is the save token the desk's
  tab-close guard reads, `keys/1` are the fields a remote save must not
  replace. A held field whose form value is no longer the refused one (a
  reload, another document, a new value) counts for nothing.

  With no field to name, `status/1` adds the reason to "Save failed".

  ## A refused clear leaves free text blank on screen and the stored value intact

  In the desk, a change that takes text away from the stored value is a
  clear: the field or a key in it unset (`Forms.unset/0`, or "" over a
  value), a language or a key left out, or emptied, also inside an array
  row. Keeping a refused clear in the buffer let the next edit to another
  field persist the clear. Undo then restored only that other field
  (task-48b10c6eb7ec20c5, task-8513709a4e52f781).

  The buffer keeps the stored value instead (a pick puts its form in the
  buffer before the write; that is set back), and `editor_refused_clears`
  keeps the field with the reason. While the buffer still holds that value:
  the field reads "Not saved: <reason>" and is named in the save region, as
  a held field is, and a later post of another field, the explicit Save
  too, leaves it out. Free text stays empty on the page even after focus
  moves (`display_form/1`). A change of the field itself is a
  new try. A reload, or another document, drops it.

  A change made while the connection was down and never sent is called not saved
  the same way (`tell/2`).

  ## Text in a number field is taken out before the write

  Text that is not a number (`Forms.NumberText`) never reaches the store
  (task-10e123c846032ec6). The rest of the post is written, by an explicit
  Save too, and the field is held with what was typed and the reason. Inside
  an object only the number waits; a list with such a text in a row waits
  whole, as it is saved whole. A number not typed to its end (`-`, `1.`) is
  held without a mark on the field: the save region alone names it. Text
  the document already holds is left as it is, and so is a value the server
  puts back whole (an undo, a Revert).
  """
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.Component, only: [assign: 2, assign: 3]

  alias Barkpark.Content
  alias Barkpark.Content.Forms
  alias Barkpark.Content.Forms.NumberText
  alias BarkparkWeb.Studio.SaveStatus
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.PostedEdits
  alias BarkparkWeb.Studio.StudioLive.PostPath
  alias BarkparkWeb.Studio.StudioLive.Shared

  @failed ["Save failed", "Save cancelled"]
  @reason_max 300

  @doc """
  Names the top-level fields the next `write/4` is a change of, and `path`,
  the input changed inside one of them (`["meta", "code"]`), when known.
  """
  def target(socket, keys, path \\ nil) when is_list(keys),
    do: assign(socket, editor_save_target: keys, editor_save_path: path)

  @doc """
  Codelist fields whose post was not a code (`Forms.CodelistShape.split/2`)
  and was not written: the form buffer takes the stored value back, so the
  page draws what the store holds, and each field is held over it with the
  reason. So the field reads "Not saved: Not a code (kept as stored)" and the
  save region names it, until the buffer gets another value (a code typed or
  picked, a reload).
  """
  def not_codes(socket, []), do: socket

  def not_codes(socket, keys) when is_list(keys) do
    stored =
      socket.assigns[:editor_doc]
      |> Forms.doc_to_form(socket.assigns[:editor_schema])
      |> Map.take(keys)

    socket = PostedEdits.put(socket, Map.merge(Map.new(keys, &{&1, nil}), stored))
    form = socket.assigns[:editor_form] || %{}
    reason = gettext("Not a code (kept as stored)")
    doc_key = doc_key(socket.assigns)

    held =
      case socket.assigns[:editor_refused] do
        {^doc_key, held} -> held
        _ -> %{}
      end

    held = Enum.reduce(keys, held, &Map.put(&2, &1, {Map.get(form, &1), reason}))
    assign(socket, editor_refused: {doc_key, held})
  end

  @doc """
  The refusal branch of the write: the save token and the reason, as words.
  A changeset, a hook's own text or a known tag; never an inspected term.
  """
  def failed(socket, token, reason) do
    assign(socket,
      save_status: token,
      editor_save_error: reason_text(reason),
      editor_save_error_fields: by_field(reason),
      editor_save_refused: refused_fields(reason),
      editor_save_race: match?({:rev_mismatch, _}, reason)
    )
  end

  @doc """
  Runs `writer.(socket, params, trigger)`, and when the store refuses it,
  saves what can be saved and holds the field being changed (see the
  moduledoc).
  """
  def write(socket, params, trigger, writer) when is_map(params) and is_function(writer, 3) do
    keys = target_keys(socket, params)
    posted = params
    texts = number_texts(socket, posted)
    params = without_texts(params, texts, keys, Lifecycle.base_doc(socket))
    {socket, params} = drop_refused_clears(socket, params, keys)
    {socket, params} = drop_told(socket, params, keys, trigger)

    socket =
      assign(socket,
        editor_save_target: nil,
        editor_save_path: nil,
        # The field this write is a change of, for `PostedEdits`, and the
        # input inside it (`Lifecycle.post_base/1`).
        editor_post_target: keys,
        editor_post_path: socket.assigns[:editor_save_path],
        editor_save_error: nil,
        editor_save_error_fields: nil,
        editor_save_refused: nil,
        editor_save_race: false,
        editor_saved_beside: []
      )

    # Nothing but the text was posted: nothing is written.
    if texts != [] and params == %{},
      do: hold_texts(socket, posted, texts),
      else: socket |> try_write(params, trigger, keys, writer) |> hold_texts(posted, texts)
  end

  def write(socket, params, trigger, writer), do: writer.(socket, params, trigger)

  defp try_write(socket, params, trigger, keys, writer) do
    out = writer.(socket, params, trigger)

    cond do
      not failed?(out) ->
        release(out, params)

      trigger == :save ->
        out

      true ->
        posted_keys = Enum.filter(keys, &Map.has_key?(params, &1))
        fall_back(socket, out, params, trigger, posted_keys, writer)
    end
  end

  # The post's texts in number fields that the document does not hold, but
  # for a field the server puts back whole (`Fields.autosave_built/2`).
  defp number_texts(%{assigns: %{editor_doc: %{} = own}} = socket, params) do
    bases = socket.assigns[:editor_field_bases] || %{}
    typed = Map.reject(params, fn {key, _value} -> Map.get(bases, key) == :whole end)

    stored =
      for %{content: %{} = content} <- [own, Lifecycle.base_doc(socket)], uniq: true, do: content

    NumberText.new(typed, socket.assigns[:editor_schema], stored)
  end

  defp number_texts(_socket, _params), do: []

  # The post without `texts`. A top-level field is left out. So is an object
  # the post is not a change of: what it carries beside the text was saved
  # by its own change. In the object that was changed, or a Save's, the text
  # gives way to the stored value.
  defp without_texts(params, texts, keys, base) do
    stored = if is_map(base), do: Map.get(base, :content) || %{}, else: %{}

    texts
    |> Enum.map(& &1.unit)
    |> Enum.uniq()
    |> Enum.reduce(params, fn [top | inside] = unit, acc ->
      cond do
        not is_map_key(acc, top) -> acc
        inside == [] or (keys != [] and top not in keys) -> Map.delete(acc, top)
        true -> acc |> PostPath.put(stored, unit) |> drop_emptied(top, stored)
      end
    end)
  end

  # An object the document does not have, with nothing posted but the text.
  defp drop_emptied(params, top, stored) do
    if params[top] == %{} and is_nil(stored[top]), do: Map.delete(params, top), else: params
  end

  # `texts` go back into the form where they were typed, each field held with
  # its reason. The field is unsaved, so a Save's reload keeps it.
  defp hold_texts(socket, _posted, []), do: socket

  defp hold_texts(socket, posted, texts) do
    by_top = Enum.group_by(texts, &hd(&1.unit))
    tops = Map.keys(by_top)
    typed = posted |> Map.take(tops) |> PostedEdits.shape(socket) |> Forms.unset_as_nil()

    form =
      Enum.reduce(texts, socket.assigns[:editor_form] || %{}, &PostPath.put(&2, typed, &1.unit))

    unsaved = socket.assigns[:editor_unsaved_keys] || MapSet.new()

    socket
    |> keep(Map.take(form, tops), &text_reason(by_top[&1]))
    |> assign(
      editor_unsaved_keys: MapSet.union(unsaved, MapSet.new(tops)),
      editor_saved_beside: saved_beside(socket, texts)
    )
  end

  # The object whose changed input landed while a number in it waits.
  defp saved_beside(socket, texts) do
    path = socket.assigns[:editor_post_path] || []
    waits? = Enum.any?(texts, &List.starts_with?(path, &1.unit))
    if waits? or failed?(socket), do: [], else: Enum.take(path, 1)
  end

  @doc """
  The held fields whose changed input was not written: `keys/1` without an
  object where only a number beside that input waits.
  """
  def not_written(socket), do: keys(socket) -- (socket.assigns[:editor_saved_beside] || [])

  defp text_reason(texts) do
    case Enum.reject(texts, &NumberText.unfinished?(&1.text)) do
      [] ->
        :unfinished

      wrong ->
        words = BarkparkWeb.StudioLocale.validation_message("Must be a number")

        wrong
        |> Enum.map_join(" · ", fn %{unit: unit, where: where} ->
          if unit == [where], do: words, else: "#{where}: #{words}"
        end)
        |> clip()
    end
  end

  # Each cut-down post is tried from the socket as it was before the refused
  # attempt, so a landed one carries no flash from the refusal. A post that
  # lost the rev race through all its retries ends the fall-back: a smaller
  # post loses it too (#26161).
  #
  # A write of several fields at once (Paste document, #27096) first tries
  # without the ones the refusal names. Left out, one refusal can uncover
  # another (the schema check's field, then a title over its column), so
  # each try leaves out every field named so far, until the rest land in one
  # save or nothing is left. Each named field is held with its own refusal's
  # words.
  defp fall_back(socket, out, params, trigger, keys, writer) do
    held_keys = Map.keys(live(socket.assigns)) -- keys
    try = &writer.(socket, &1, trigger)

    case without_refused(out, params, held_keys, keys, try, []) do
      {:landed, landed, named} -> hold_named(landed, params, named)
      {:all_named, failed, named} -> hold_named(failed, params, named)
      {:none, last} -> fall_back_whole(last, out, params, held_keys, keys, try)
    end
  end

  # `named` is `[{refusal, fields}]`, newest first. Each try names at least
  # one more of `keys`, so this ends within `length(keys)` tries.
  defp without_refused(out, params, held_keys, keys, try, named) do
    done = Enum.flat_map(named, &elem(&1, 1))
    new = refused_targets(out, keys) -- done
    left = keys -- (done ++ new)

    cond do
      new == [] or raced?(out) -> {:none, out}
      # Every field the first refusal names: a smaller post is tried as before.
      left == [] and done == [] -> {:none, out}
      left == [] -> {:all_named, out, [{out, new} | named]}
      true -> try_without(params, held_keys, keys, try, [{out, new} | named], done ++ new)
    end
  end

  defp try_without(params, held_keys, keys, try, named, refused) do
    post = Map.drop(params, held_keys ++ refused)
    tried = try.(post)

    cond do
      not failed?(tried) -> {:landed, release(tried, post), named}
      raced?(tried) -> {:none, tried}
      true -> without_refused(tried, params, held_keys, keys, try, named)
    end
  end

  defp hold_named(socket, params, named),
    do:
      Enum.reduce(named, socket, fn {refusal, keys}, acc -> hold(acc, params, keys, refusal) end)

  # No field left out saved the rest: the post without the held fields, then
  # the changed field alone.
  defp fall_back_whole(last, out, params, held_keys, keys, try) do
    attempts =
      [Map.drop(params, held_keys), Map.take(params, keys)]
      |> Enum.reject(&(&1 == params or &1 == %{}))
      |> Enum.uniq()
      |> then(&if(raced?(last), do: [], else: &1))

    result =
      Enum.reduce_while(attempts, {last, nil}, fn post, _last ->
        tried = try.(post)

        cond do
          not failed?(tried) -> {:halt, {release(tried, post), post}}
          raced?(tried) -> {:halt, {tried, nil}}
          true -> {:cont, {tried, nil}}
        end
      end)

    case result do
      {landed, %{} = post} -> hold(landed, params, keys -- Map.keys(post), out)
      {failed, nil} -> if failed?(failed), do: hold(failed, params, keys), else: failed
    end
  end

  # The fields of a write of several that the refusal names as its own: the
  # schema check's fields, or a changeset's (a title over its column).
  defp refused_targets(_out, keys) when length(keys) < 2, do: []

  defp refused_targets(out, keys) do
    named = out.assigns[:editor_save_refused] || []
    Enum.filter(keys, &(&1 in named))
  end

  # The top-level fields a refusal names: the schema check's, or a
  # changeset's (a title over its column).
  defp refused_fields(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(& &1)
    |> Map.keys()
    |> Enum.map(&to_string/1)
  end

  defp refused_fields(reason) do
    case by_field(reason) do
      %{} = fields -> Map.keys(fields)
      _ -> []
    end
  end

  defp target_keys(socket, params) do
    case socket.assigns[:editor_save_target] do
      [_ | _] = keys -> Enum.filter(keys, &Map.has_key?(params, &1))
      _ -> if map_size(params) == 1, do: Map.keys(params), else: []
    end
  end

  defp raced?(socket), do: socket.assigns[:editor_save_race] == true

  defp failed?(socket),
    do: socket.assigns[:save_status] in @failed and is_map(socket.assigns[:editor_doc])

  # A field in a post that landed is saved.
  defp release(socket, post) do
    # Other tabs did not post their pending edits.
    unsaved = socket.assigns[:editor_unsaved_keys] || MapSet.new()

    socket =
      assign(socket, :editor_unsaved_keys, MapSet.difference(unsaved, MapSet.new(Map.keys(post))))

    case socket.assigns[:editor_refused] do
      {key, held} when held != %{} ->
        assign(socket, :editor_refused, {key, Map.drop(held, Map.keys(post))})

      _ ->
        socket
    end
  end

  # The refused value goes into the form buffer in the shape a landed save
  # leaves there (`PostedEdits.shape/2`), with the reason beside it.
  #
  # A refusal that names its fields (an enforcing dataset's schema check)
  # holds only a changed field it names, with that field's own words. When it
  # names another field (the stored document already breaks a rule), nothing
  # is held: the save region says which field, and the typed value stays in
  # the form (`Fields.keep_unsaved_values/3`).
  #
  # `refusal` is the socket the refusal's words are read from: the refused
  # write itself, when a smaller post then landed.
  defp hold(socket, params, keys, refusal \\ nil)
  defp hold(socket, _params, [], _refusal), do: socket

  defp hold(socket, params, keys, refusal) do
    said = (refusal || socket).assigns
    named = said[:editor_save_error_fields]
    reason = fn key -> (is_map(named) && named[key]) || said[:editor_save_error] end
    stored = stored_form(socket.assigns)

    # A clear is never held, whichever field the refusal names.
    {clears, keys} =
      Enum.split_with(keys, &clear?(socket.assigns, Map.get(stored, &1), Map.get(params, &1)))

    socket = refuse_clears(socket, clears, stored, reason)
    keys = if is_map(named), do: Enum.filter(keys, &Map.has_key?(named, &1)), else: keys

    values =
      params
      |> PostedEdits.shape(socket)
      |> Map.take(keys)
      |> Forms.unset_as_nil()

    keep(socket, values, reason)
  end

  # `values` in the form buffer, each held with its reason.
  defp keep(socket, values, reason) do
    doc_key = doc_key(socket.assigns)

    held =
      case socket.assigns[:editor_refused] do
        {^doc_key, held} -> held
        _ -> %{}
      end

    held = Enum.reduce(values, held, fn {k, v}, acc -> Map.put(acc, k, {v, reason.(k)}) end)

    socket
    |> assign(editor_refused: {doc_key, held})
    |> PostedEdits.put(values)
  end

  # The open document as the form draws it from the store.
  defp stored_form(assigns),
    do: Forms.doc_to_form(assigns[:editor_doc], assigns[:editor_schema])

  # A clear: the posted value takes text away from the stored one. Only in
  # the desk, the one host that unsets.
  defp clear?(%{desk_base: base}, stored, value) when is_binary(base),
    do: takes_away?(stored, value)

  defp clear?(_assigns, _stored, _value), do: false

  # `new` leaves blank, or leaves out, something `old` holds. An array is
  # compared row by row only while it keeps its length; a row's `_key` and
  # `_type` are not text.
  defp takes_away?(old, new) do
    cond do
      blank?(old) -> false
      blank?(new) -> true
      plain_map?(old) and plain_map?(new) -> Enum.any?(old, &key_taken?(&1, new))
      is_list(old) and is_list(new) and length(old) == length(new) -> zip_taken?(old, new)
      true -> false
    end
  end

  defp key_taken?({key, _old}, _new) when key in ["_key", "_type"], do: false
  defp key_taken?({key, old}, new), do: takes_away?(old, Map.get(new, key))

  defp zip_taken?(old, new),
    do: old |> Enum.zip(new) |> Enum.any?(fn {o, n} -> takes_away?(o, n) end)

  defp blank?(value) when value in [nil, "", []], do: true
  defp blank?(%Forms.Unset{}), do: true

  defp blank?(%{} = map) when not is_struct(map),
    do: Enum.all?(map, fn {key, value} -> key in ["_key", "_type"] or blank?(value) end)

  defp blank?(_value), do: false

  defp plain_map?(value), do: is_map(value) and not is_struct(value)

  defp refuse_clears(socket, [], _stored, _reason), do: socket

  defp refuse_clears(socket, keys, stored, reason) do
    form = socket.assigns[:editor_form] || %{}

    back =
      for key <- keys, takes_away?(Map.get(stored, key), Map.get(form, key)), into: %{} do
        {key, Map.get(stored, key)}
      end

    socket = PostedEdits.put(socket, back)
    form = socket.assigns[:editor_form] || %{}
    refused = Map.new(keys, &{&1, {Map.get(form, &1), reason.(&1)}})

    assign(
      socket,
      :editor_refused_clears,
      {doc_key(socket.assigns), Map.merge(live_clears(socket.assigns), refused)}
    )
  end

  @doc """
  Draw a refused text clear as empty even after focus moves. The write
  buffer keeps the stored value so another field's save cannot clear it.
  """
  def display_form(assigns) do
    Enum.reduce(live_clears(assigns), assigns.editor_form, fn {key, _}, form ->
      if RemoteValues.free_text?(assigns[:editor_schema], key),
        do: Map.put(form, key, ""),
        else: form
    end)
  end

  @doc "The top-level fields of the open document whose clear was refused."
  def clears(%{assigns: assigns}), do: assigns |> live_clears() |> Map.keys()

  # A post of another field leaves a refused clear out; a change of the field
  # itself is a new try, so it is posted and no longer left out.
  defp drop_refused_clears(socket, params, keys) do
    case live_clears(socket.assigns) do
      refused when refused == %{} ->
        {socket, params}

      refused ->
        socket =
          assign(
            socket,
            :editor_refused_clears,
            {doc_key(socket.assigns), Map.drop(refused, keys)}
          )

        {socket, Map.drop(params, Map.keys(refused) -- keys)}
    end
  end

  @doc """
  Each `{key, reason}`: a change of a top-level field, or in one, that the page
  did not send (`RejoinWords`). The field reads "Not saved" with every reason
  until it is changed, or until `[]` closes them all. Later posts leave it as
  stored.
  """
  def tell(socket, []), do: assign(socket, :editor_told, nil)

  def tell(socket, changes) do
    told =
      Enum.reduce(changes, told(socket.assigns), fn {key, reason}, told ->
        Map.update(told, key, [reason], &Enum.uniq(&1 ++ [reason]))
      end)

    assign(socket, :editor_told, {doc_key(socket.assigns), told})
  end

  # The reasons `tell/2` was given for the open document, by field.
  defp told(assigns) do
    case assigns[:editor_told] do
      {key, %{} = told} -> if key == doc_key(assigns), do: told, else: %{}
      _ -> %{}
    end
  end

  @doc "What `tell/2` was given for the open document, a line each, for the message at the top."
  def told_lines(assigns) do
    for {key, reasons} <- Enum.sort(told(assigns)),
        reason <- reasons,
        do: "#{title(assigns, key)}: #{reason}"
  end

  # A Save names no field, and Enter in one cancels its own post: a value the
  # form does not hold is written anew, and goes with the rest.
  defp drop_told(socket, params, keys, trigger) do
    case told(socket.assigns) do
      told when told == %{} ->
        {socket, params}

      told when trigger == :save ->
        anew = PostedEdits.submit_changes(socket, Map.take(params, Map.keys(told)))
        told = Map.drop(told, Map.keys(anew))
        {assign(socket, :editor_told, {doc_key(socket.assigns), told}), params}

      told ->
        told = Map.drop(told, keys)

        {assign(socket, :editor_told, {doc_key(socket.assigns), told}),
         Map.drop(params, Map.keys(told))}
    end
  end

  @doc "The held top-level fields of the open document."
  def keys(%{assigns: assigns}), do: keys(assigns)
  def keys(assigns), do: assigns |> live() |> Map.keys()

  @doc """
  The save token for the page: "Save failed" while a field is held, so the
  desk asks before the tab closes over it. Else the socket's own token.
  """
  def token(assigns) do
    if not_saved(assigns) == %{}, do: assigns[:save_status] || "", else: "Save failed"
  end

  @doc """
  The save region's words: the held fields by title, or the failed token
  with its reason. A conflict that named the fields another editor rewrote
  (`editor_clash_fields`, set by `Lifecycle.doc_updated/2`) says so in
  TanStack's words (barkpark-studio `edits.ts` `clash`,
  task-c0374ce0961cc1bf), first: a refused field that another editor then
  rewrote is held, and the conflict is the newer news. Any other token is
  returned as it is.
  """
  def status(assigns) do
    token = assigns[:save_status] || ""
    held = not_saved(assigns)
    reason = assigns[:editor_save_error]
    clashed = clash_fields(assigns)

    cond do
      # The newer news, so said over a held field's "Not saved", as
      # TanStack's `clash` replaces the footer's state.
      token == "Updated by another user" and clashed != [] ->
        gettext(
          "Someone else rewrote %{fields} meanwhile. Your text is kept here, not saved: type on to save yours over theirs.",
          fields: Enum.map_join(clashed, ", ", &title(assigns, &1))
        )

      held != %{} ->
        titles = held |> Map.keys() |> Enum.sort() |> Enum.map_join(", ", &title(assigns, &1))
        gettext("Not saved") <> ": " <> titles

      token in @failed and is_binary(reason) ->
        SaveStatus.label(token) <> ": " <> reason

      true ->
        token
    end
  end

  # The fields the last conflict found rewritten, in the schema's order;
  # only while that conflict stands.
  defp clash_fields(assigns) do
    case {assigns[:doc_conflict], assigns[:editor_clash_fields]} do
      {true, [_ | _] = keys} ->
        order = assigns |> schema_fields() |> Enum.map(&(is_map(&1) && &1["name"]))
        Enum.sort_by(keys, &(Enum.find_index(order, fn name -> name == &1 end) || length(order)))

      _ ->
        []
    end
  end

  defp schema_fields(assigns) do
    case assigns[:editor_schema] do
      %{fields: fields} when is_list(fields) -> fields
      _ -> []
    end
  end

  @doc "`errors` (the editor's findings tree) with each held field's reason."
  def marks(errors, assigns) do
    errors = if is_map(errors), do: errors, else: %{}

    # A number not typed to its end is no error yet (`status/1` names it).
    marked =
      Map.reject(not_saved(assigns), fn {_key, {_value, reason}} -> reason == :unfinished end)

    Enum.reduce(marked, errors, fn {key, {_value, reason}}, acc ->
      mark =
        if is_binary(reason),
          do: gettext("Not saved") <> ": " <> reason,
          else: gettext("Not saved")

      Map.update(acc, key, [mark], fn
        list when is_list(list) -> [mark | list]
        %{} = tree -> Map.update(tree, :__self__, [mark], &[mark | List.wrap(&1)])
        _ -> [mark]
      end)
    end)
  end

  # Every field the page must call not saved: a change it did not send, held, or
  # a refused clear.
  defp not_saved(assigns) do
    assigns
    |> told()
    |> Map.new(fn {key, reasons} -> {key, {nil, Enum.join(reasons, " ")}} end)
    |> Map.merge(live_clears(assigns))
    |> Map.merge(live(assigns))
  end

  # Held for the open document, and the form still holds the refused value.
  defp live(assigns), do: live(assigns, :editor_refused)

  # A refused clear of the open document, while the form still holds the
  # value it was refused over.
  defp live_clears(assigns), do: live(assigns, :editor_refused_clears)

  defp live(assigns, name) do
    form = assigns[:editor_form] || %{}

    with {key, held} when is_map(held) <- assigns[name],
         true <- key == doc_key(assigns) do
      Map.filter(held, fn {k, {value, _reason}} -> Map.fetch(form, k) == {:ok, value} end)
    else
      _ -> %{}
    end
  end

  defp doc_key(assigns) do
    case assigns[:editor_doc] do
      %{doc_id: id} when is_binary(id) -> {assigns[:editor_type], Content.published_id(id)}
      _ -> nil
    end
  end

  defp title(assigns, key) do
    fields =
      case assigns[:editor_schema] do
        %{fields: fields} when is_list(fields) -> fields
        _ -> []
      end

    case Enum.find(fields, &(is_map(&1) and &1["name"] == key)) do
      %{"title" => title} when is_binary(title) and title != "" -> title
      _ -> key
    end
  end

  defp reason_text(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&Shared.translate_changeset_error/1)
    |> Enum.sort_by(fn {field, _} -> to_string(field) end)
    |> Enum.map_join(" · ", fn {field, messages} ->
      "#{field}: #{messages |> List.wrap() |> Enum.filter(&is_binary/1) |> Enum.join("; ")}"
    end)
    |> clip()
  end

  defp reason_text({:schema_validation_failed, errors, _findings}),
    do: reason_text({:schema_validation_failed, errors})

  defp reason_text({:schema_validation_failed, errors}) when is_map(errors) do
    errors
    |> BarkparkWeb.StudioLocale.localize_findings()
    |> Enum.sort_by(fn {field, _} -> to_string(field) end)
    |> Enum.map_join(" · ", fn {field, messages} -> "#{field}: #{words(messages)}" end)
    |> clip()
  end

  defp reason_text({:rev_mismatch, _}),
    do: gettext("The document changed since you loaded it — reload and retry.")

  defp reason_text({:document_too_large, _limit, _size}), do: tag(:document_too_large)

  # A live-edit type's save is a publish (gh-27014): a contributor seat is
  # told why, and who can make the change.
  defp reason_text(:publish_not_permitted),
    do:
      gettext(
        "Your role can edit drafts but cannot publish, unpublish or delete published documents. Ask a workspace admin."
      )

  # Words posted as rich text for a body the block canvas edits
  # (`Forms`, task-6fc0bad8ca9562da): a stale page, or a forged post.
  defp reason_text(:rich_text_into_block_body),
    do: gettext("This body is edited in the block editor. Reload to edit it there.")

  defp reason_text({:halted, reason}), do: reason_text(reason)
  defp reason_text(reason) when is_binary(reason), do: clip(reason)
  defp reason_text(reason) when is_atom(reason) and not is_nil(reason), do: tag(reason)
  defp reason_text({reason, _}) when is_atom(reason), do: tag(reason)
  defp reason_text(_reason), do: nil

  # The schema check's findings by top-level field (`seo.description` and
  # `links[1].title` belong to `seo` and `links`), each with its own words.
  # nil for a refusal that names no fields.
  defp by_field({:schema_validation_failed, errors, _findings}),
    do: by_field({:schema_validation_failed, errors})

  defp by_field({:schema_validation_failed, errors}) when is_map(errors) do
    errors
    |> BarkparkWeb.StudioLocale.localize_findings()
    |> Enum.group_by(fn {field, _} ->
      field |> to_string() |> String.split([".", "["]) |> hd()
    end)
    |> Map.new(fn {top, entries} ->
      text =
        Enum.map_join(entries, " · ", fn {field, messages} ->
          if to_string(field) == top, do: words(messages), else: "#{field}: #{words(messages)}"
        end)

      {top, clip(text)}
    end)
  end

  defp by_field(_reason), do: nil

  defp words(messages),
    do: messages |> List.wrap() |> Enum.filter(&is_binary/1) |> Enum.join("; ")

  defp tag(atom), do: atom |> Atom.to_string() |> String.replace("_", " ")

  defp clip(""), do: nil

  defp clip(text) do
    if String.length(text) > @reason_max,
      do: String.slice(text, 0, @reason_max) <> "…",
      else: text
  end
end
