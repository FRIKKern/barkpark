defmodule BarkparkWeb.Studio.Desk.FieldPath do
  @moduledoc """
  A document opened with `path=` in its pane (a reload, a copied link, Back)
  lands on that field, as the TanStack Studio's does (`DocumentPane.tsx`,
  the `pane.path` effect; Sanity's `path=`, task-4fbc951559dde489).

  Picking a problem in the Validation panel puts the field's path in the
  URL (`ValidationPanel`), and a reload of that URL drew the form on its
  first group with nothing focused. Now, when the editor opens the
  document (`EditorHost.edit/2`):

    * the field's own group is chosen when a group is chosen and the field
      is not in it (All fields for a field in none), as TanStack's; a field
      in several groups keeps the shown tab when that is one of them;
    * the page is told to jump to it (`desk-goto-field`, the panel's own
      jump in `bp-desk-validation.js`): every folded fieldset, object and
      array row on the way opens, an item's dialog opens, and the field
      takes the focus.

  Only when the document opens: a later change of `path=` is the panel's own
  pick, which jumps by itself.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [push_event: 3]

  alias BarkparkWeb.Studio.Desk.FieldGroups

  @event "desk-goto-field"

  @doc "The editing pane's `path=`, followed: its group chosen and the jump asked for."
  def follow(%{assigns: assigns} = socket) do
    with %{kind: :doc, path: path} when is_binary(path) and path != "" <-
           List.last(assigns[:chain] || []),
         %{} = schema <- assigns[:editor_schema],
         %{} = field <- top_field(schema, path) do
      socket
      |> group(schema, field)
      |> push_event(@event, %{path: path, item: item(path, assigns[:editor_form])})
    else
      _ -> socket
    end
  end

  # The field's first group when a group is chosen and the field is not in
  # it (nil: All fields, for a field in none). A field in several groups, as
  # Sanity allows, keeps a shown tab that is one of them.
  defp group(socket, schema, field) do
    shown = FieldGroups.current(schema, socket.assigns[:nav_group], socket.assigns[:editor_form])

    if shown && not FieldGroups.in_group?(field, shown),
      do: assign(socket, :nav_group, group_of(field)),
      else: socket
  end

  defp group_of(%{"group" => group}) when is_binary(group) and group != "", do: group
  defp group_of(%{"group" => [group | _]}) when is_binary(group), do: group
  defp group_of(_field), do: nil

  defp top_field(schema, path) do
    top = path |> String.split([".", "["], parts: 2) |> hd()
    Enum.find(fields(schema), &(is_map(&1) and &1["name"] == top))
  end

  defp fields(%{fields: fields}) when is_list(fields), do: fields
  defp fields(%{"fields" => fields}) when is_list(fields), do: fields
  defp fields(_schema), do: []

  # The row's index in its array, as the panel's jump takes it: by the
  # row's `_key` in the form (`links[_key=="l1"]`), or the index itself.
  defp item(path, form) do
    case Regex.run(~r/^([^.\[]+)\[(?:_key=="([^"]+)"|(\d+))\]/, path) do
      [_, list, key] ->
        rows = if is_map(form), do: List.wrap(form[list]), else: []
        i = Enum.find_index(rows, &match?(%{"_key" => ^key}, &1))
        i && Integer.to_string(i)

      [_, _list, "", index] ->
        index

      _ ->
        nil
    end
  end
end
