defmodule BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.SaveHeld do
  @moduledoc """
  An explicit Save on a held rich text in an object or a row.

  A post on a number of a socket gone is held over the stored value,
  whoever wrote it (`RichTextRemote.unknown/5`, `:rejoin`): most often A's
  own last autosave. A post equal to the hold's view is no typing, so
  `split/5` stores nothing for it, and a Save of it did nothing, however
  many times it was pressed.

  That Save is A's answer, as it is for a top-level rich text
  (`UnderLock.top/4`, `:resolve`): the page reported the view's number, so
  it shows A's words and the banner with the stored ones. A's words are
  written, read under the lock against the value the banner showed: a store
  that moved since is merged, or kept and A held anew over it.

  Not answered by a Save, and held as before:

    * A's words were stored before (`RejoinUntyped.stored_before?/3`), or
      are none. A page that saved its text and typed nothing since still
      posts it: a Save of the title wrote it over what another editor had
      saved while the page was away.
    * The hold is over a change this socket was told of: A types on or
      reloads.
    * It is in a row with no `_key`, where the stored words can be another
      row's.
  """

  alias BarkparkWeb.Studio.StudioLive.Handlers.HeldFields
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.KeylessShift
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.RejoinUntyped

  @doc """
  `split/5`'s `{doc, acts}` for a Save, with A's words put back into `doc`
  where the Save answers a hold, and those holds as `UnderLock.values/4`
  gives a value read under the lock.
  """
  def read({doc, acts}, socket, posted) do
    {answered, acts} = Enum.split_with(acts, &answers?(&1, socket, posted))

    doc =
      Enum.reduce(answered, doc, fn {:still, _name, path}, doc ->
        FormPath.put(doc, path, FormPath.get(posted, path))
      end)

    values =
      Map.new(answered, fn {:still, name, path} ->
        {name, {path, hold(socket, name).theirs, :resolve}}
      end)

    {doc, acts, values}
  end

  defp answers?({:still, name, path}, socket, posted) do
    at = Map.get(socket.assigns[:editor_held_paths] || %{}, {:rt, name}, path)

    case hold(socket, name) do
      %{rejoin: true, view: view} ->
        not Enum.any?(at, &is_integer/1) and KeylessShift.words?(view) and
          not RejoinUntyped.stored_before?(socket, posted, path)

      _ ->
        false
    end
  end

  defp answers?(_act, _socket, _posted), do: false

  defp hold(socket, name), do: (socket.assigns[:editor_rt_held] || %{})[name]

  @doc """
  `acts` after the write (`written`): an answered hold ends only when A's
  words went in. A refused Save leaves the hold and the refusal's reason as
  they are; one that left the field out (`RefusedSave`) keeps it held. The
  row is found in the store by its `_key` in the Save's doc (`posted`):
  another editor may have moved it during the Save.
  """
  def stored(acts, values, written, posted) do
    Enum.flat_map(acts, fn
      {:current, name} = act ->
        case values[name] do
          {[_, _ | _] = path, theirs, :resolve} ->
            ended(act, written, posted, {name, path, theirs})

          _ ->
            [act]
        end

      act ->
        [act]
    end)
  end

  defp ended(act, written, posted, {name, path, theirs}) do
    cond do
      written.assigns[:save_status] != "Saved" -> []
      left_out?(written, posted, {name, path, theirs}) -> [{:still, name, path}]
      true -> [act]
    end
  end

  defp left_out?(written, posted, {name, path, theirs}) do
    case HeldFields.stored_at(Lifecycle.base_doc(written), posted, path) do
      {:ok, now} ->
        RichTextRemote.unchanged?(now, theirs) and
          not RichTextRemote.unchanged?(hold(written, name).view, theirs)

      # Another editor removed the row.
      :error ->
        false
    end
  end
end
