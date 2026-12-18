defmodule BarkparkWeb.Studio.Desk.ItemRefs do
  @moduledoc """
  The titles of the documents an object array's items point at, for the
  items' previews on the desk (`ArrayItemDialog`), as the TanStack Studio's
  (`ObjectArrayInput.tsx` `useItemPreview`): a doc link whose preview
  subtitle is its `target` shows the target's title, "Fixture post 04", not
  its id.

  The rows of an array of references are named the same way
  (`ArrayRefRow`): each row is a link named by its target's title, opening
  the target in the next pane, as the TanStack Studio's (`RefArrayInput.tsx`).

  The ids are read from the editor's buffer: every reference subfield of
  every item of the document's object arrays, and every row of its arrays of
  references. The targets are read again (one query, `Refs.targets/3`) only
  when those ids change, so typing in any other field reads nothing.
  `EditorHost` calls `follow/1` after each event and message the editor
  handles; the adapter hands `desk_item_refs` (the titles) and
  `desk_item_ref_targets` (the whole targets) to the array (`ref_titles`,
  `ref_targets`). A target that cannot be read, or whose title the viewer
  may not read, is shown by its id.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.Desk.Refs
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  # How deep `ids/2` reads into objects and arrays, and how many ids it
  # keeps: a document nested deeper, or holding more, reads no more.
  @max_depth 8
  @max_ids 500
  @object_types ["composite", "object"]

  @doc "The socket with `desk_item_refs` following the editor's buffer."
  def follow(%{assigns: %{editor_schema: %{} = schema, dataset: dataset} = assigns} = socket)
      when is_binary(dataset) do
    case ids(assigns[:editor_form], schema) do
      [] ->
        if assigns[:desk_item_ref_ids] == [] and assigns[:desk_item_refs] == %{} and
             assigns[:desk_item_ref_targets] == %{} do
          socket
        else
          socket
          |> assign(:desk_item_ref_ids, [])
          |> assign(:desk_item_ref_viewer, nil)
          |> assign(:desk_item_refs, %{})
          |> assign(:desk_item_ref_targets, %{})
        end

      ids ->
        viewer = ViewerClamp.viewer(socket)

        if ids == assigns[:desk_item_ref_ids] and
             Map.get(assigns, :desk_item_ref_viewer, :unset) == viewer do
          socket
        else
          scope = PaneComponent.with_viewer(assigns[:scope] || [], viewer)
          targets = Refs.targets(ids, dataset, scope)

          socket
          |> assign(:desk_item_ref_ids, ids)
          |> assign(:desk_item_ref_viewer, viewer)
          |> assign(:desk_item_refs, Map.new(targets, fn {id, t} -> {id, t.title} end))
          |> assign(:desk_item_ref_targets, targets)
        end
    end
  end

  def follow(socket), do: socket

  @doc """
  The published ids every reference subfield of every object array item of
  `form` holds, and every row of an array of references (`of` is a
  reference, `ArrayRefRow`), in order, without repeats. Read from the buffer
  alone.

  Arrays and objects inside an item, or inside an object field, are read the
  same way, so a doc link in a nested array is named by its title too. The
  walk follows the schema, not the value: it goes at most `@max_depth`
  levels deep and keeps the first `@max_ids` ids, so a deep or very large
  document reads a bounded list.

  `of` is one object (`%{"fields" => ...}`) or, Sanity's way, a list of
  members: a one-member list applies to every item, a longer one gives each
  item the member its `_type` names (the member's `name`, else its `type`).
  """
  @spec ids(map() | nil, map()) :: [String.t()]
  def ids(form, schema) when is_map(form) do
    (Map.get(schema, :fields) || [])
    |> fields_ids(form, 0)
    |> Stream.uniq()
    |> Enum.take(@max_ids)
  end

  def ids(_form, _schema), do: []

  @doc """
  The document types the references `ids/2` reads in `schema` can point at,
  or `:any` when one names no target type. It walks the schema as `ids/2`
  walks the form, top-level arrays and objects alike, to the same depth, so
  a save of any target `ids/2` names is heard.
  """
  @spec target_types(map()) :: MapSet.t(String.t()) | :any
  def target_types(schema) do
    fields = fields_refs(Map.get(schema, :fields) || [], 0)
    Refs.target_types(%{fields: fields})
  end

  # The reference fields `fields_ids/3` reads under `fields`: the rows of its
  # arrays of references, and what its object items and objects hold, to
  # `@max_depth`.
  defp fields_refs(fields, depth) when is_list(fields) and depth <= @max_depth do
    Enum.flat_map(fields, fn
      %{"type" => type, "of" => of} when type in ["arrayOf", "array"] ->
        Enum.flat_map(List.wrap(of), fn
          %{"type" => "reference"} = ref -> [ref]
          %{"fields" => subs} -> item_refs(subs, depth + 1)
          _ -> []
        end)

      %{"type" => type, "fields" => subs} when type in @object_types ->
        fields_refs(subs, depth + 1)

      _ ->
        []
    end)
  end

  defp fields_refs(_fields, _depth), do: []

  # An object item's reference subfields, and those under its own arrays and
  # objects, as `item_ids/3`.
  defp item_refs(fields, depth) when is_list(fields) and depth <= @max_depth,
    do: Enum.filter(fields, &match?(%{"type" => "reference"}, &1)) ++ fields_refs(fields, depth)

  defp item_refs(_fields, _depth), do: []

  # The ids `fields` hold in `value` (the form, an item or an object): the
  # rows of its arrays, and what its objects hold, to `@max_depth`. Lazy, so
  # `ids/2` stops reading at `@max_ids`.
  defp fields_ids(fields, %{} = value, depth) when is_list(fields) and depth <= @max_depth do
    Stream.flat_map(fields, fn
      %{"name" => name, "type" => type, "of" => of}
      when type in ["arrayOf", "array"] and (is_map(of) or is_list(of)) ->
        value |> Map.get(name) |> rows() |> Stream.flat_map(&item_ids(of, &1, depth + 1))

      %{"name" => name, "type" => type, "fields" => subs} when type in @object_types ->
        fields_ids(subs, Map.get(value, name), depth + 1)

      _ ->
        []
    end)
  end

  defp fields_ids(_fields, _value, _depth), do: []

  defp rows(list) when is_list(list), do: list
  defp rows(_value), do: []

  # A row of an array of references is the reference itself (`{_ref}` or a
  # bare id); an object item holds its references in its subfields, and
  # more in its own arrays and objects. An object item past `@max_depth`
  # reads nothing, as `item_refs/2`.
  defp item_ids(%{"type" => "reference"}, item, _depth), do: List.wrap(ref_id(item))

  defp item_ids(of, %{} = item, depth) do
    case member(of, item) do
      %{"type" => "reference"} ->
        List.wrap(ref_id(item))

      %{"fields" => fields} when is_list(fields) and depth <= @max_depth ->
        fields
        |> Stream.flat_map(fn
          %{"name" => n, "type" => "reference"} -> List.wrap(ref_id(item[n]))
          _ -> []
        end)
        |> Stream.concat(fields_ids(fields, item, depth))

      _ ->
        []
    end
  end

  defp item_ids(_of, _item, _depth), do: []

  defp member([one], _item), do: one

  defp member(members, item) when is_list(members),
    do: Enum.find(members, &(is_map(&1) and (&1["name"] || &1["type"]) == item["_type"]))

  defp member(of, _item), do: of

  defp ref_id(%{"_ref" => id}) when is_binary(id) and id != "", do: Content.published_id(id)
  defp ref_id(id) when is_binary(id) and id != "", do: Content.published_id(id)
  defp ref_id(_value), do: nil
end
