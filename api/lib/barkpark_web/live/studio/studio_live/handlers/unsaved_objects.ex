defmodule BarkparkWeb.Studio.StudioLive.Handlers.UnsavedObjects do
  @moduledoc """
  An object field this tab holds unsaved, under another editor's save
  (`Handlers.Lifecycle.doc_updated/2`, task-71ff11d4e7374985).

  The object was one value: when both sides changed it, it was a conflict,
  even when A typed in `meta.label` and B changed `meta.code`, or each typed
  a different word of the label. TanStack keeps each pending edit by its
  path (`meta.label`) and merges each one as text (barkpark-studio
  edit-bases.ts `rebase`). Here the object is settled subfield by subfield,
  with the same rule a top-level field gets (`Lifecycle`'s `clash`), and a
  text subfield's base is the one its words were typed on, kept by path
  (`Handlers.UnsavedBases`).
  """

  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.Handlers.UnsavedBases

  @doc """
  The subfields of `key` when it is a `composite` field held as an object in
  `base`, `mine` and `theirs`; else nil.
  """
  def subfields(schema, key, base, mine, theirs) do
    with %{"type" => "composite", "fields" => subs} when is_list(subs) <- field(schema, key),
         true <- Enum.all?([base, mine, theirs], &object?/1) do
      subs
    else
      _ -> nil
    end
  end

  @doc """
  Settles the object at `path` subfield by subfield. `clash` is the
  top-level rule, `(typed, stored, mine, theirs, schema, key) ->
  {:ours, v} | {:took, v} | :clash`. Returns `{value, clashed?, kept}`:
  a clashed subfield keeps this tab's value, as a clashed field does, and
  `kept` gets the base of each text subfield that took theirs.

  A row the other editor moved between two lists of the object, where one
  list clashed and the other took theirs, would be in both: the object then
  keeps this tab's lists whole, with the clash (task-e0acb28ac4dcad3e).
  """
  def merge(socket, subs, path, base, mine, theirs, kept, clash) do
    {value, clashed?, kept} = merge_subs(socket, subs, path, base, mine, theirs, kept, clash)

    if new_twice?(value, mine),
      do: {own_lists(value, mine), true, kept},
      else: {value, clashed?, kept}
  end

  defp merge_subs(socket, subs, path, base, mine, theirs, kept, clash) do
    sub_schema = %{fields: subs}

    mine
    |> Map.keys()
    |> Enum.concat(Map.keys(theirs))
    |> Enum.uniq()
    |> Enum.reduce({theirs, false, kept}, fn sub, {value, clashed?, kept} ->
      at = path ++ [sub]
      {b, t} = {Map.get(base, sub), Map.get(theirs, sub)}
      m = as_stored(field(sub_schema, sub), b, Map.get(mine, sub))

      case subfields(sub_schema, sub, b, m, t) do
        nil ->
          typed = typed_on(socket, at, b, m)

          case clash.(typed, b, m, t, sub_schema, sub) do
            {:ours, v} ->
              {put(value, sub, v, mine, theirs), clashed?, kept}

            {:took, v} ->
              kept = if text?(socket, at), do: UnsavedBases.put(kept, at, t, v), else: kept
              {put(value, sub, v, mine, theirs), clashed?, kept}

            :clash ->
              {put(value, sub, m, mine, theirs), true, kept}
          end

        inner ->
          {v, inner_clashed?, kept} = merge(socket, inner, at, b, m, t, kept, clash)
          {Map.put(value, sub, v), clashed? or inner_clashed?, kept}
      end
    end)
  end

  # Row keys newly appearing in more than one of the object's lists.
  defp new_twice?(value, mine),
    do: not MapSet.subset?(dup_keys(value), dup_keys(mine))

  defp dup_keys(object) do
    object
    |> Enum.flat_map(fn {_sub, v} -> row_keys(v) end)
    |> Enum.frequencies()
    |> Enum.reduce(MapSet.new(), fn
      {k, n}, acc when n > 1 -> MapSet.put(acc, k)
      _, acc -> acc
    end)
  end

  defp row_keys(rows) when is_list(rows),
    do: Enum.uniq(for %{"_key" => k} <- rows, is_binary(k), do: k)

  defp row_keys(_value), do: []

  # This tab's value for each list of the object.
  defp own_lists(value, mine) do
    Enum.reduce(value, value, fn {sub, v}, acc ->
      if is_list(v), do: put(acc, sub, Map.get(mine, sub), mine, %{}), else: acc
    end)
  end

  # The base a subfield's value is read from. A text subfield typed in has
  # the base its words were typed on (`UnsavedBases`), or none known
  # (`:error`: theirs that differs is a clash, never merged unseen). One this
  # tab did not change from the stored row is read against that row, so
  # another editor's change to it is taken in: the object is held for
  # another subfield's typing, not this one's.
  defp typed_on(socket, at, base, mine) do
    case text?(socket, at) and UnsavedBases.fetch(socket, at) do
      {:ok, typed} -> {:ok, typed}
      _ when mine == base -> {:ok, base}
      _ -> :error
    end
  end

  # Rich text in the form is rebuilt from the page's HTML with new block
  # keys (`Forms.coerce_params/2` reads it against no stored blocks), where
  # the save keeps the stored ones: rich text that draws as the stored
  # blocks do is the stored blocks, not a change of this tab's, so another
  # editor's change to it is taken in (task-d74a36f11381b523). Only a field
  # the schema calls rich text: a list of keyed rows (objects, references,
  # images) reads as Portable Text too, and draws a row by its type, key and
  # first text, so an edit of a price or a `_ref` would draw the same and be
  # dropped (#28344 review).
  defp as_stored(%{"type" => "richText"}, base, mine) do
    if mine != base and PortableText.value?(base) and PortableText.value?(mine) and
         PortableText.to_html(base) == PortableText.to_html(mine),
       do: base,
       else: mine
  end

  defp as_stored(_field, _base, mine), do: mine

  @doc """
  For `RemoteValues.push/4`: each text subfield inside the held objects of
  `keys`, with the stored value its words were typed on and theirs. A base
  never holds this tab's own unsaved words.
  """
  def push_bases(socket, keys, base, theirs) do
    schema = socket.assigns[:editor_schema]

    for key <- keys,
        is_binary(key),
        path <- text_paths(schema, [key], Map.get(theirs, key)),
        into: %{} do
      was =
        case UnsavedBases.fetch(socket, path) do
          {:ok, typed_on} -> typed_on
          :error -> RemoteValues.value_at(base, path)
        end

      {path, {was, RemoteValues.value_at(theirs, path)}}
    end
  end

  defp text_paths(schema, [key | _] = path, value) do
    case field(schema, key) do
      %{"type" => "composite", "fields" => subs} when is_list(subs) ->
        if object?(value) do
          Enum.flat_map(value, fn {sub, inner} ->
            at = path ++ [sub]

            cond do
              RemoteValues.free_text_at?(%{fields: [field(schema, key)]}, [key, sub]) -> [at]
              object?(inner) -> nested(subs, at, sub, inner)
              true -> []
            end
          end)
        else
          []
        end

      _ ->
        []
    end
  end

  defp nested(subs, at, sub, inner) do
    Enum.map(text_paths(%{fields: subs}, [sub], inner), fn [_ | rest] -> at ++ rest end)
  end

  # A subfield neither side holds stays out of the object.
  defp put(value, sub, v, mine, theirs) do
    if is_nil(v) and not Map.has_key?(mine, sub) and not Map.has_key?(theirs, sub),
      do: Map.delete(value, sub),
      else: Map.put(value, sub, v)
  end

  defp text?(socket, path), do: RemoteValues.free_text_at?(socket.assigns[:editor_schema], path)

  defp object?(value), do: is_map(value) and not is_struct(value)

  defp field(%{fields: fields}, key) when is_list(fields),
    do: Enum.find(fields, &(is_map(&1) and &1["name"] == key))

  defp field(_schema, _key), do: nil
end
