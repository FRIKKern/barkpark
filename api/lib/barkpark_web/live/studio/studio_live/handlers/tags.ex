defmodule BarkparkWeb.Studio.StudioLive.Handlers.Tags do
  @moduledoc """
  A tags field's presses (`BarkparkWeb.Components.Fields.TagsField`): Enter
  adds a tag (`add_tag`), × removes one (`remove_tag`).

  They come in as `array_op`, with the document's mark checked
  (`PostIdentity.pressed/3`), and are saved as the old list buttons are:
  the list is read from the editor's buffer, changed (`TagsField.apply_op/3`)
  and saved through the Studio's autosave with its guards
  (`Shared.do_autosave/3`). A press that changes nothing saves nothing,
  and neither does one naming a field that is not a tags field
  (`TagsField.tags_field?/1`): a hand-made `add_tag` on an array of objects
  would store a bare string in it.

  The last tag removed unsets the field, as Sanity's and the TanStack
  Studio's do, so the document has no `tags`, not `[]`. Inside an object
  too: the key is posted as the unset marker (`Forms.unset/0`), since the
  save merges an object over the stored one and a key left out would keep
  the stored tags.
  """

  alias BarkparkWeb.Components.Fields.TagsField
  alias BarkparkWeb.Studio.StudioLive
  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields
  alias BarkparkWeb.Studio.StudioLive.Handlers.HeldFields
  alias BarkparkWeb.Studio.StudioLive.RefusedSave
  alias BarkparkWeb.Studio.StudioLive.Shared

  @doc "Runs an `add_tag` or `remove_tag` press against the open document."
  def array_op(%{"action" => action} = params, socket) do
    with {field, key_path} when not is_nil(field) and key_path != [] <- target(params, socket),
         true <- TagsField.tags_field?(field) do
      form = socket.assigns[:editor_form] || %{}
      current = rebase(socket, form, key_path)

      case TagsField.apply_op(action, current, params) do
        ^current -> {:noreply, socket}
        next -> save(socket, form, key_path, next)
      end
    else
      _ -> {:noreply, socket}
    end
  end

  # The array the press names, as `Fields.array_op/2` finds it: by its input
  # path, else by its field name at the top of the document.
  defp target(params, socket) do
    case StudioLive.parse_path(params["path"] || "") do
      [] ->
        case params["field"] do
          name when is_binary(name) -> {Shared.find_field(socket, name), [name]}
          _ -> nil
        end

      path ->
        {Shared.find_field_by_path(socket, path), path}
    end
  end

  # The list the press changes: the form's, with what another editor has
  # stored since the row the form was built on (`editor_doc`). A tab that
  # holds unsaved words keeps its whole buffer under B's save
  # (`Lifecycle.doc_updated/2`), its tags as it last saw them, and the press
  # wrote that list back over B's newer tags (#26958). As the TanStack
  # Studio rebases a pending edit on theirs: B's adds and removes stand, and
  # so do A's.
  defp rebase(socket, form, key_path) do
    mine = StudioLive.list_value_at(form, key_path)

    with {:ok, base} <- HeldFields.stored_at(socket.assigns[:editor_doc], form, key_path),
         {:ok, theirs} <- HeldFields.stored_at(HeldFields.store_row(socket), form, key_path),
         {:ok, base} <- list(base),
         {:ok, theirs} <- list(theirs) do
      merge(base, mine, theirs)
    else
      _ -> mine
    end
  end

  # A stored list; no key is no tags. Anything else is not merged.
  defp list(value) when value in [nil, ""], do: {:ok, []}
  defp list(value) when is_list(value), do: {:ok, value}
  defp list(_value), do: :error

  @doc false
  # Theirs, less what A removed from the base, then what A added.
  def merge(base, mine, theirs) do
    cond do
      theirs == base -> mine
      mine == base -> theirs
      true -> (theirs -- (base -- mine)) ++ ((mine -- base) -- theirs)
    end
  end

  # The held values go in before the last tag's unset: an object left blank
  # by A's held subfield is not blank with B's stored one, and an object
  # unset to "" first had no key left to put B's value back into.
  defp save(socket, form, key_path, next) do
    keys = Enum.take(key_path, 1)
    new_form = StudioLive.put_value_at(form, key_path, next)
    {new_form, held} = HeldFields.stored(socket, new_form, keys)
    new_form = unset_empty(new_form, key_path, next)
    saved = socket |> RefusedSave.target(keys) |> Shared.do_autosave(new_form, :array_op)
    {:noreply, saved |> Fields.settle_dirty(keys) |> HeldFields.restore(held)}
  end

  # No tags left: the field is unset by the desk's rule for a Remove
  # (`Fields.unset_at/2`): a top-level field is posted "", which the save
  # reads as "clear it" (`Content.Forms.build_content/2`); a key in an
  # object is posted as the unset marker, and an object left blank outside
  # a row is unset in turn, as TanStack's `write()` does.
  defp unset_empty(form, key_path, []), do: Fields.unset_at(form, key_path)
  defp unset_empty(form, _key_path, _next), do: form
end
