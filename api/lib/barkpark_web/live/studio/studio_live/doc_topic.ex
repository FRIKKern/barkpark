defmodule BarkparkWeb.Studio.StudioLive.DocTopic do
  @moduledoc """
  The open document's PubSub topic (`Content.doc_topic/4`), where another
  editor's save reaches the editor as `{:doc_updated, msg}`.

  The Studio subscribes after it read the document (`Shared.subscribe_to_doc/1`).
  A save between the read and the subscribe went to no one, and the editor
  stayed on the read from before it (task-1cbb3d6d6ddd4abf). The desk knows
  the document before it reads it, so it subscribes first (`early/2`), and
  the subscribe after the read keeps a topic already held: an unsubscribe
  and a subscribe again would open the gap again.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content

  @doc "The topic of the document `assigns` hold open, or nil."
  def of(%{editor_type: type, editor_doc: %{doc_id: doc_id}} = assigns) when is_binary(type),
    do: topic(Content.published_id(doc_id), type, assigns)

  def of(_assigns), do: nil

  @doc """
  Subscribes `socket` to `topic` alone: the topic held before is left,
  unless it is this one, which is kept as it is.
  """
  def hold(socket, topic) do
    old = socket.assigns[:subscribed_doc]

    if old && old != topic, do: Phoenix.PubSub.unsubscribe(Barkpark.PubSub, old)
    if topic && topic != old, do: Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)

    assign(socket, :subscribed_doc, topic)
  end

  @doc """
  Before the desk's editor reads `{dataset, type, id}` (`EditorHost.edit/2`):
  its topic is held now, so a save while the read is out is heard.
  """
  def early(socket, {dataset, type, id}) when is_binary(type) and is_binary(id),
    do:
      hold(
        socket,
        topic(Content.published_id(id), type, Map.put(socket.assigns, :dataset, dataset))
      )

  def early(socket, _target), do: socket

  defp topic(pubid, type, assigns) do
    ws = assigns[:current_workspace]
    Content.doc_topic(pubid, type, ws && ws.id, assigns[:dataset])
  end
end
