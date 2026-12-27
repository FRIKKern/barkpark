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

  Not answered by a Save, and held as before: a hold over a change this
  socket was told of (A types on or reloads), and one in a row with no
  `_key`, where the stored words can be another row's.
  """

  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath

  @doc """
  `split/5`'s `{doc, acts}` for a Save, with A's words put back into `doc`
  where the Save answers a hold, and those holds as `UnderLock.values/4`
  gives a value read under the lock.
  """
  def read({doc, acts}, socket, posted) do
    {answered, acts} = Enum.split_with(acts, &answers?(&1, socket))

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

  defp answers?({:still, name, path}, socket) do
    at = Map.get(socket.assigns[:editor_held_paths] || %{}, {:rt, name}, path)
    match?(%{rejoin: true}, hold(socket, name)) and not Enum.any?(at, &is_integer/1)
  end

  defp answers?(_act, _socket), do: false

  defp hold(socket, name), do: (socket.assigns[:editor_rt_held] || %{})[name]

  @doc """
  `acts` after the write (`written`): an answered hold ends only when A's
  words went in. A refused Save leaves the hold and the refusal's reason as
  they are; one that left the field out (`RefusedSave`) keeps it held.
  """
  def stored(acts, values, written) do
    Enum.flat_map(acts, fn
      {:current, name} = act ->
        case values[name] do
          {[_, _ | _] = path, theirs, :resolve} -> ended(act, written, {name, path, theirs})
          _ -> [act]
        end

      act ->
        [act]
    end)
  end

  defp ended(act, written, {name, path, theirs}) do
    cond do
      written.assigns[:save_status] != "Saved" -> []
      left_out?(written, {name, path, theirs}) -> [{:still, name, path}]
      true -> [act]
    end
  end

  defp left_out?(written, {name, path, theirs}) do
    now =
      case Lifecycle.base_doc(written) do
        %{content: %{} = content} -> FormPath.get(content, path)
        _ -> nil
      end

    RichTextRemote.unchanged?(now, theirs) and
      not RichTextRemote.unchanged?(hold(written, name).view, theirs)
  end
end
