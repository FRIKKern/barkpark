defmodule BarkparkWeb.Studio.StudioLive.PostedReferences do
  @moduledoc """
  The references a post names, whole (task-4a756d15b1672d5a).

  The page posts a reference as the id its picker holds, for every reference
  in the form and at every change. The save made a new `{_ref, _type}` of
  each, and the form buffer took them: a list lost its rows' `_key`, a
  reference its `_weak` and any key of its own, also where nobody had touched
  it, and the next Add, Remove or move stored that.

  `whole/3` runs before a post is read. Each posted id is replaced by the
  reference the form buffer holds there: as it is when the page did not
  change it, else pointed at the picked document
  (`Barkpark.Content.Forms.PickedReference`). After it a reference is an
  object everywhere, in the save and in the buffer.

  ## Which row a posted id is for

  A list's row posts only an id, so the page says beside it which row it drew
  (`mark/2`): the input's name, the row's `_key` and the id it was drawn with.
  The row is found by its `_key`, wherever it now is. A post moves, adds and
  removes no rows (each is a press of its own), so the list is the buffer's,
  with the page's picks in it: a row another editor removed is not written
  back, and one they added is not lost.

  Rows with no `_key` are read by their place only when each of them still
  shows what the page drew there. Otherwise, and for a page drawn before the
  marks, the ids are left as posted.

  A picker's Remove in a row leaves the row, empty: its `_key` and `_type`.
  So does an image's. (An image posts itself whole, `bp-media-picker.js`.)
  """

  alias Barkpark.Content.Forms.PickedReference
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.{Path, PostedRows}

  @mark "_bp_ref_row"

  @doc "The name of the hidden input that carries a row's mark."
  def mark_name, do: @mark <> "[]"

  @doc """
  The mark of the row drawn at `input_name`: its `_key` (nil for none) and
  the id drawn, nil for an image row.
  """
  @spec mark(String.t(), term(), String.t() | nil) :: String.t()
  def mark(input_name, row, drawn), do: Jason.encode!([input_name, key(row), drawn])

  @doc """
  `params` (the page's post) with its references whole, read in `form` (the
  form buffer) by the schema's `fields`.
  """
  @spec whole(map(), map(), [map()] | nil) :: map()
  def whole(params, form, fields) when is_map(params) and is_map(form) and is_list(fields) do
    {marks, params} = Map.pop(params, @mark)
    marks = read(marks)
    params = Path.unmangle_params(params, for(%{"name" => name} <- fields, do: name))

    ctx = %{
      form: form,
      fields: fields,
      marks: marks,
      target: target(params["_target"]),
      keys: Map.merge(PostedRows.keys(params), row_keys(marks))
    }

    params
    |> Enum.flat_map(fn
      {"doc[" <> _ = name, value} when is_binary(value) -> leaf(name, value, ctx)
      {"doc", %{} = doc} -> [{"doc", top(doc, ctx)}]
      other -> [other]
    end)
    |> Map.new()
  end

  def whole(params, _form, _fields) when is_map(params), do: Map.delete(params, @mark)

  # ── the marks ─────────────────────────────────────────────────────────────

  # A forged or broken mark names a row of the buffer or none: it can point a
  # pick at another row of the form the person may edit, never add a value.
  defp read(marks) do
    for mark <- List.wrap(marks),
        is_binary(mark),
        {:ok, [name, key, drawn]} <- [Jason.decode(mark)],
        is_binary(name) and (is_nil(key) or is_binary(key)) and
          (is_nil(drawn) or is_binary(drawn)),
        into: %{},
        do: {name, %{key: key, drawn: drawn}}
  end

  defp row_keys(marks) do
    for {name, %{key: key}} when is_binary(key) <- marks,
        into: %{},
        do: {Path.parse_path(name), key}
  end

  # The input this post is a change of, by its name.
  defp target([name]) when is_binary(name), do: name
  defp target([root | rest]) when is_binary(root), do: root <> Enum.map_join(rest, &"[#{&1}]")
  defp target(_target), do: nil

  # ── an input with a dotted name: inside an object ─────────────────────────

  defp leaf(name, posted, ctx) do
    path = Path.parse_path(name)

    case ctx.marks do
      %{^name => mark} -> row_leaf(name, path, posted, mark, ctx)
      _ -> [{name, single(path, posted, ctx)}]
    end
  end

  # A reference of its own. A row's (its path ends in an index) is only ever
  # read by its mark.
  defp single(path, posted, ctx) do
    with false <- is_integer(List.last(path)),
         [_ | _] = at <- PostedRows.form_path(ctx.form, ctx.keys, path),
         %{"type" => "reference"} = field <- Path.field_at(ctx.fields, at, ctx.form) do
      picked(field, FormPath.get(ctx.form, at), posted)
    else
      _ -> posted
    end
  end

  # A row of a list inside an object, written to the place it now has. A row
  # the buffer no longer holds is not written: another editor removed it.
  defp row_leaf(name, path, posted, %{key: nil} = mark, ctx) do
    at = path |> Enum.drop(-1) |> then(&PostedRows.form_path(ctx.form, ctx.keys, &1))
    at = at && at ++ [List.last(path)]
    stored = at && FormPath.get(ctx.form, at)

    if is_nil(at) or key(stored) != nil or not drawn?(stored, mark),
      do: [{name, posted}],
      else: [{name, row(field(at, ctx), stored, posted, mark, name == ctx.target)}]
  end

  defp row_leaf(name, path, posted, mark, ctx) do
    with [_ | _] = at <- PostedRows.form_path(ctx.form, ctx.keys, path),
         %{} = stored <- FormPath.get(ctx.form, at),
         value when value != "" <-
           row(field(at, ctx), stored, posted, mark, name == ctx.target) do
      [{String.replace(name, ~r/\[\d+\]\z/, "[#{List.last(at)}]"), value}]
    else
      _ -> []
    end
  end

  defp field(at, ctx), do: Path.field_at(ctx.fields, at, ctx.form)

  # ── the names Plug nests under `doc`: a top-level field, a list of them ───

  defp top(doc, ctx) do
    Enum.reduce(ctx.fields, doc, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) ->
        Map.put(acc, name, top_value(field, acc[name], ctx.form[name], ctx))

      _field, acc ->
        acc
    end)
  end

  defp top_value(%{"type" => "reference"} = field, posted, stored, _ctx) when is_binary(posted),
    do: picked(field, stored, posted)

  defp top_value(
         %{"type" => "arrayOf", "name" => name, "of" => %{"type" => type} = of},
         posted,
         stored,
         ctx
       )
       when type in ~w(reference image) and is_list(stored) do
    rows = posted_rows(posted, name, ctx)

    cond do
      rows == nil -> posted
      type == "image" -> images(posted, of, rows, stored)
      true -> list(of, rows, stored) || posted
    end
  end

  defp top_value(_field, posted, _stored, _ctx), do: posted

  # `{index, id, mark, target?}` of each posted row, or nil when one has no mark.
  defp posted_rows(%{} = posted, name, ctx) do
    rows =
      for {i, id} <- posted, not String.starts_with?(i, "_unused_") do
        input = "doc[#{name}][#{i}]"
        with %{} = mark <- ctx.marks[input], do: {i, id, mark, input == ctx.target}
      end

    if rows != [] and Enum.all?(rows, &is_tuple/1), do: rows
  end

  defp posted_rows(_posted, _name, _ctx), do: nil

  # The buffer's list with the page's picks in it.
  defp list(of, rows, stored) do
    keys = Enum.map(stored, &key/1)

    cond do
      Enum.all?(keys) and Enum.uniq(keys) == keys and Enum.all?(rows, &is_binary(elem(&1, 2).key)) ->
        by_key = Map.new(rows, fn {_i, id, mark, target?} -> {mark.key, {id, mark, target?}} end)

        Enum.map(stored, fn row ->
          case by_key[key(row)] do
            {id, mark, target?} -> row(of, row, id, mark, target?)
            nil -> row
          end
        end)

      length(rows) == length(stored) and
          Enum.all?(rows, fn {i, _id, mark, _target?} ->
            row = Enum.at(stored, String.to_integer(i))
            mark.key == key(row) and drawn?(row, mark)
          end) ->
        by_place = Map.new(rows, fn {i, id, mark, target?} -> {i, {id, mark, target?}} end)

        Enum.with_index(stored, fn row, i ->
          {id, mark, target?} = by_place[to_string(i)]
          row(of, row, id, mark, target?)
        end)

      true ->
        nil
    end
  end

  defp images(posted, of, rows, stored) do
    for {i, "", %{key: key} = mark, target?} when is_binary(key) <- rows,
        %{} = row <- [Enum.find(stored, &(key(&1) == key))],
        into: posted,
        do: {i, row(of, row, "", mark, target?)}
  end

  # ── one row, one reference ────────────────────────────────────────────────

  # Posted as it was drawn, by a post that is a change of something else: not
  # touched. The buffer's row stands, also when it has moved on since.
  defp row(%{"type" => "reference"}, stored, id, %{drawn: id}, false), do: stored

  defp row(%{"type" => type}, %{"_key" => _} = stored, "", _mark, _target?)
       when type in ~w(reference image),
       do: Map.take(stored, ["_key", "_type"])

  defp row(%{"type" => "reference"} = of, stored, id, _mark, _target?), do: picked(of, stored, id)
  defp row(_of, _stored, posted, _mark, _target?), do: posted

  defp picked(_field, _stored, ""), do: ""
  defp picked(field, %{} = stored, id), do: PickedReference.put(field, stored, id)
  defp picked(_field, _stored, id), do: id

  defp drawn?(stored, %{drawn: drawn}), do: FieldInputs.reference_id(stored) == drawn

  defp key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp key(_row), do: nil
end
