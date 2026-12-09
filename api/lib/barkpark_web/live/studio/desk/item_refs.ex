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

  `of` is one object (`%{"fields" => ...}`) or, Sanity's way, a list of
  members: a one-member list applies to every item, a longer one gives each
  item the member its `_type` names (the member's `name`, else its `type`).
  """
  @spec ids(map() | nil, map()) :: [String.t()]
  def ids(form, schema) when is_map(form) do
    for %{"name" => name, "type" => type, "of" => of} <- Map.get(schema, :fields) || [],
        type in ["arrayOf", "array"],
        is_map(of) or is_list(of),
        item <- List.wrap(form[name]),
        id <- item_ids(of, item),
        uniq: true,
        do: id
  end

  def ids(_form, _schema), do: []

  @doc """
  The document types the reference subfields inside object arrays of `schema`
  can point at, or `:any` when one names no target type.
  """
  @spec target_types(map()) :: MapSet.t(String.t()) | :any
  def target_types(schema) do
    fields =
      for %{"type" => type, "of" => of} <- Map.get(schema, :fields) || [],
          type in ["arrayOf", "array"],
          %{"fields" => subfields} <- List.wrap(of),
          is_list(subfields),
          %{"type" => "reference"} = field <- subfields,
          do: field

    Refs.target_types(%{fields: fields})
  end

  # A row of an array of references is the reference itself (`{_ref}` or a
  # bare id); an object item holds its references in its subfields.
  defp item_ids(%{"type" => "reference"}, item), do: List.wrap(ref_id(item))

  defp item_ids(of, %{} = item) do
    case member(of, item) do
      %{"type" => "reference"} ->
        List.wrap(ref_id(item))

      member ->
        for ref <- ref_names(member), id = ref_id(item[ref]), id != nil, do: id
    end
  end

  defp item_ids(_of, _item), do: []

  defp member([one], _item), do: one

  defp member(members, item) when is_list(members),
    do: Enum.find(members, &(is_map(&1) and (&1["name"] || &1["type"]) == item["_type"]))

  defp member(of, _item), do: of

  defp ref_names(%{"fields" => fields}) when is_list(fields),
    do: for(%{"name" => n, "type" => "reference"} <- fields, do: n)

  defp ref_names(_of), do: []

  defp ref_id(%{"_ref" => id}) when is_binary(id) and id != "", do: Content.published_id(id)
  defp ref_id(id) when is_binary(id) and id != "", do: Content.published_id(id)
  defp ref_id(_value), do: nil
end
