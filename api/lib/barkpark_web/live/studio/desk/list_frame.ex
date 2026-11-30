defmodule BarkparkWeb.Studio.Desk.ListFrame do
  @moduledoc """
  Another editor's save of the open document, heard on the list topic, is
  taken into the editor as its `{:doc_updated}` would be
  (task-fee0a5e4a53d4eb2).

  The desk's editor can open on a read it kept (`HoverRead`, `KeptOpens`),
  taken before the click subscribed to the document's topic. A save that
  lands after the click, before the page runs the editor load, sends its
  `{:doc_updated}` to no one. Its `{:document_changed}` (the same message,
  on the list topic the desk always hears, `Content.Broadcast`) arrives
  after the load, and `LiveRefresh` leaves the pane being edited alone: the
  editor stayed on the read from before the save.

  So a `{:document_changed}` of the open document from another process runs
  the editor's own `{:doc_updated}` path. Each save is taken once: the
  writer sends the list frame first, and the `{:doc_updated}` of the same
  save that follows is dropped (`doc_frame/2`). Should the two ever come
  the other way round, the `{:doc_updated}` is taken and named, and the list
  frame after it is dropped.

  The open document is named by its published id AND its type: documents
  are unique on `(doc_id, type, dataset)`, and the list topic carries every
  type, so another type's document with the same id is not the open one.
  The dataset needs no check: the list topics are keyed by it
  (`Broadcast.workspace_list_topic/2`, `global_list_topic/1`), and
  `LiveRefresh.subscribe/2` swaps them when the dataset changes.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.EditorHost

  # Saves kept per open document, for the `{:doc_updated}` that follows.
  @cap 16

  @doc "Takes the list frame `msg` into the editor when it is the open document's."
  def take(socket, %{doc_id: doc_id, rev: rev, sender: sender, doc: %{}} = msg)
      when is_binary(doc_id) and is_binary(rev) and sender != self() do
    case open_key(socket) do
      nil ->
        socket

      open ->
        if key(msg) == open and not taken?(socket, msg) do
          {:noreply, socket} = EditorHost.handle_info({:doc_updated, msg}, socket)
          remember(socket, open, mark(msg))
        else
          socket
        end
    end
  end

  def take(socket, _msg), do: socket

  @doc """
  A `{:doc_updated}`: dropped when the editor took its save from the list
  frame. Else the editor takes it, and it is named too, so its list frame,
  should it come after, is not taken again.
  """
  def doc_frame({:doc_updated, msg} = message, socket) do
    if taken?(socket, msg) do
      {:noreply, socket}
    else
      open = open_key(socket)
      {:noreply, socket} = EditorHost.handle_info(message, socket)
      {:noreply, note(socket, open, msg)}
    end
  end

  defp note(socket, {_, _} = open, %{doc_id: doc_id, rev: rev, sender: sender} = msg)
       when is_binary(doc_id) and is_binary(rev) and sender != self() do
    if key(msg) == open, do: remember(socket, open, mark(msg)), else: socket
  end

  defp note(socket, _open, _msg), do: socket

  @doc "Whether the editor took this save already, from its list frame or its `{:doc_updated}`."
  def taken?(socket, %{doc_id: doc_id, rev: rev} = msg)
      when is_binary(doc_id) and is_binary(rev) do
    case socket.assigns[:desk_list_took] do
      {open, marks} -> open == key(msg) and mark(msg) in marks
      _ -> false
    end
  end

  def taken?(_socket, _msg), do: false

  # The open document: published id and type.
  defp open_key(socket) do
    case socket.assigns[:editor_doc] do
      %{doc_id: id, type: type} when is_binary(id) and is_binary(type) ->
        {Content.published_id(id), type}

      _ ->
        nil
    end
  end

  # The document a message names: published id and type.
  defp key(%{doc_id: doc_id} = msg), do: {Content.published_id(doc_id), msg[:type]}

  # A save names its message by revision; a discard or a delete carries the
  # revision of the row it removed, which an earlier save's message named
  # too, so the mutation and the event are part of the name.
  defp mark(msg), do: {msg[:mutation], msg.rev, msg[:event_id]}

  defp remember(socket, open, mark) do
    marks =
      case socket.assigns[:desk_list_took] do
        {^open, marks} -> Enum.take([mark | marks], @cap)
        _ -> [mark]
      end

    assign(socket, :desk_list_took, {open, marks})
  end
end
