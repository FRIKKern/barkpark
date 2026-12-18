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

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content.Forms
  alias BarkparkWeb.Components.Fields.TagsField
  alias BarkparkWeb.Studio.StudioLive
  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields
  alias BarkparkWeb.Studio.StudioLive.Handlers.HeldFields
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.RefusedSave
  alias BarkparkWeb.Studio.StudioLive.Shared

  @doc "Runs an `add_tag` or `remove_tag` press against the open document."
  def array_op(%{"action" => action} = params, socket) do
    with {field, key_path} when not is_nil(field) and key_path != [] <- target(params, socket),
         true <- TagsField.tags_field?(field) do
      form = socket.assigns[:editor_form] || %{}
      {current, theirs} = rebase(socket, form, key_path)

      case TagsField.apply_op(action, current, params) do
        ^current ->
          {:noreply, show(socket, form, key_path, current, theirs)}

        next ->
          save(socket, form, key_path, next, params)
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
  # so do A's. With it, the stored list read (nil where none was read).
  defp rebase(socket, form, key_path) do
    mine = StudioLive.list_value_at(form, key_path)

    with {:ok, base} <- HeldFields.stored_at(socket.assigns[:editor_doc], form, key_path),
         {:ok, theirs} <- HeldFields.stored_at(HeldFields.store_row(socket), form, key_path),
         {:ok, base} <- list(base),
         {:ok, theirs} <- list(theirs) do
      {merge(base, mine, theirs), theirs}
    else
      _ -> {mine, nil}
    end
  end

  # A press that changes nothing still shows the merged list: another
  # editor's Remove of the tag this tab pressed takes the chip away here
  # too, and the tab's other unsaved values stay. The row the form is built
  # on takes the stored list at this path too, and nothing else: left on
  # the old list, a later press read the chip gone as this tab's Remove,
  # and took away the tag B put back in between (#26958 r2 review).
  defp show(socket, form, key_path, current, theirs) do
    socket =
      if is_list(theirs),
        do:
          assign(
            socket,
            :editor_doc,
            HeldFields.put_stored_at(socket.assigns[:editor_doc], form, key_path, theirs)
          ),
        else: socket

    if current == StudioLive.list_value_at(form, key_path),
      do: socket,
      else: assign(socket, :editor_form, StudioLive.put_value_at(form, key_path, current))
  end

  # The press again on the row the save reads under its lock
  # (`Forms.upsert_draft/6`, `:params_under_lock`): a write by another
  # editor after `rebase/3` read the store, or on a retry, is merged as
  # theirs, not written over with the list computed before the lock.
  # `kept` is the form before the last tag's unset (`unset_empty/3`).
  defp under_lock(socket, form, key_path, next, kept, %{"action" => action} = params) do
    base_doc = socket.assigns[:editor_doc]
    mine = StudioLive.list_value_at(form, key_path)

    fn posted, row ->
      with {:ok, base} <- HeldFields.stored_at(base_doc, form, key_path),
           {:ok, theirs} <- HeldFields.stored_at(row, form, key_path),
           {:ok, base} <- list(base),
           {:ok, theirs} <- list(theirs) do
        case TagsField.apply_op(action, merge(base, mine, theirs), params) do
          [] -> put_none(posted, key_path, {base_doc, row}, form)
          ^next -> posted
          now -> put_now(posted, key_path, now, kept)
        end
      else
        _ -> posted
      end
    end
  end

  # No tags left under the lock: the key is unset, and each object holding
  # it left blank is unset in turn, read against the row under the lock and
  # not the form. An object A's form had blank, unset before the lock, is
  # posted again with only the key's unset: B's value stored beside it
  # since (seo.metaTitle) is not posted over and stays. An object A's form
  # still had, B's Remove of its other tag since, is unset with it, not
  # stored as `{}` (#26958 r3 review).
  defp put_none(posted, key_path, rows, form) do
    posted =
      if posted?(posted, key_path) do
        StudioLive.put_value_at(posted, key_path, none(key_path))
      else
        case unset_parent(posted, key_path, []) do
          {:ok, at} ->
            StudioLive.put_value_at(posted, at, only_unset(Enum.drop(key_path, length(at))))

          :error ->
            posted
        end
      end

    {posted, top} = collapse(posted, Enum.drop(key_path, -1), key_path, rows, form)
    {posted, off(top)}
  end

  # The key, or the outermost object unset with it, taken off by the save
  # after its rebase (`Forms`, `:params_under_lock`): posted unset in an
  # object that stays, it was kept as B's when B changed it since (B's
  # Remove of the other tag). Only the key taken off left outer.seo stored
  # with A's cleared title back (#26958 r5 review). A key at the top is
  # posted "" and written as such.
  defp off([_, _ | _] = path),
    do: if(Enum.any?(path, &is_integer/1), do: [], else: [path])

  defp off(_key_path), do: []

  # `%{"keywords" => unset}`, nested down to the key.
  defp only_unset([key]), do: %{key => Forms.unset()}
  defp only_unset([seg | rest]), do: %{seg => only_unset(rest)}

  # The object at `parent`, blank in the params and in the row under the
  # lock with A's clears over it, is unset, and so on outward: as
  # `Fields.unset_at/2`, which reads the form only. Not inside an array row.
  # With it, the outermost path unset (`top`, the key when none is).
  defp collapse(posted, parent, top, {base_doc, row} = rows, form) do
    with [_ | _] <- parent,
         false <- Enum.any?(parent, &is_integer/1),
         %{} = object <- FormPath.get(posted, parent),
         true <- blank?(object),
         true <- blank?(cleared(stored_object(row, form, parent), object, base_doc, form, parent)) do
      collapse(
        StudioLive.put_value_at(posted, parent, none(parent)),
        Enum.drop(parent, -1),
        parent,
        rows,
        form
      )
    else
      _ -> {posted, top}
    end
  end

  # The row's object under the lock with each subfield A cleared over it:
  # one A's form holds blank, the row the form was drawn from did not. A
  # blank A left as drawn is not A's: read over the row, it took B's
  # seo.metaTitle stored since, and seo, blank, was stored "" (#26958 r4
  # review). As `ObjectRebase.onto/5` writes the object.
  defp cleared(stored, object, base_doc, form, parent) do
    drawn = stored_object(base_doc, form, parent)

    Enum.reduce(object, stored, fn {key, value}, acc ->
      if blank?(%{key => Map.get(drawn, key)}), do: acc, else: Map.put(acc, key, value)
    end)
  end

  # The row's object at `parent`; none stored is an empty one.
  defp stored_object(row, form, parent) do
    case HeldFields.stored_at(row, form, parent) do
      {:ok, %{} = map} when not is_struct(map) -> map
      _ -> %{}
    end
  end

  defp blank?(map) when is_struct(map), do: false

  defp blank?(map),
    do: Enum.all?(map, fn {key, value} -> key == "_type" or value in [nil, "", Forms.unset()] end)

  # The list recomputed under the lock, in the params posted. A's last tag
  # removed unset the object holding it, left blank, before the lock
  # (`unset_empty/3`); with B's tag added since, the object is not blank:
  # it is posted again as A's form had it, with the list, and not unset
  # over B's tag (#26958 r2 review).
  defp put_now(posted, key_path, now, kept) do
    if posted?(posted, key_path) do
      StudioLive.put_value_at(posted, key_path, now)
    else
      case unset_parent(posted, key_path, []) do
        {:ok, at} ->
          object = StudioLive.put_value_at(kept, key_path, now)
          StudioLive.put_value_at(posted, at, FormPath.get(object, at))

        :error ->
          posted
      end
    end
  end

  # The object on the path the params post unset ("", nil, the unset
  # marker), its path; `:error` where none is.
  defp unset_parent(posted, [seg | [_ | _] = rest], at) when is_map(posted) and is_binary(seg) do
    case Map.fetch(posted, seg) do
      {:ok, value} -> unset_or_on(value, rest, at ++ [seg])
      :error -> :error
    end
  end

  defp unset_parent(posted, [idx | [_ | _] = rest], at)
       when is_list(posted) and is_integer(idx) do
    case Enum.fetch(posted, idx) do
      {:ok, value} -> unset_or_on(value, rest, at ++ [idx])
      :error -> :error
    end
  end

  defp unset_parent(_posted, _path, _at), do: :error

  defp unset_or_on(value, rest, at) do
    if value in [nil, "", Forms.unset()],
      do: {:ok, at},
      else: unset_parent(value, rest, at)
  end

  defp posted?(posted, [key]), do: is_map(posted) and Map.has_key?(posted, key)

  defp posted?(posted, [seg | rest]) when is_map(posted) and is_binary(seg),
    do: posted?(Map.get(posted, seg), rest)

  defp posted?(posted, [idx | rest]) when is_list(posted) and is_integer(idx),
    do: posted?(Enum.at(posted, idx), rest)

  defp posted?(_posted, _path), do: false

  # Unset, posted as `unset_empty/3` posts it: "" at the top, the unset
  # marker in an object.
  defp none([_key]), do: ""
  defp none(_path), do: Forms.unset()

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
  defp save(socket, form, key_path, next, params) do
    keys = Enum.take(key_path, 1)
    new_form = StudioLive.put_value_at(form, key_path, next)
    {kept, held} = HeldFields.stored(socket, new_form, keys)
    under_lock = under_lock(socket, form, key_path, next, kept, params)
    new_form = unset_empty(kept, key_path, next)

    saved =
      socket
      |> assign(:editor_params_under_lock, under_lock)
      |> RefusedSave.target(keys)
      |> Shared.do_autosave(new_form, :array_op)
      |> assign(:editor_params_under_lock, nil)
      |> landed(form, key_path)

    {:noreply, saved |> Fields.settle_dirty(keys) |> HeldFields.restore(held)}
  end

  # The form shows the list the save stored, which a write under the lock
  # may have merged with another editor's.
  defp landed(%{assigns: %{editor_write_landed: true}} = socket, form, key_path) do
    stored =
      with {:ok, value} <- HeldFields.stored_at(socket.assigns.editor_doc, form, key_path),
           {:ok, list} <- list(value),
           do: list,
           else: (_ -> nil)

    now = socket.assigns[:editor_form]

    if is_list(stored) and stored != StudioLive.list_value_at(now, key_path),
      do: assign(socket, :editor_form, StudioLive.put_value_at(now, key_path, stored)),
      else: socket
  end

  defp landed(socket, _form, _key_path), do: socket

  # No tags left: the field is unset by the desk's rule for a Remove
  # (`Fields.unset_at/2`): a top-level field is posted "", which the save
  # reads as "clear it" (`Content.Forms.build_content/2`); a key in an
  # object is posted as the unset marker, and an object left blank outside
  # a row is unset in turn, as TanStack's `write()` does.
  defp unset_empty(form, key_path, []), do: Fields.unset_at(form, key_path)
  defp unset_empty(form, _key_path, _next), do: form
end
