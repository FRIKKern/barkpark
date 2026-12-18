defmodule Barkpark.Plugins.Media.DeliveryPurge do
  @moduledoc """
  Purge an asset's CDN URLs when what they deliver changes (#23095).

  A public transform answer carries a 30-day `Cache-Control`
  (`Barkpark.Media.Delivery.Urls`). Its bytes depend on the asset's stored
  focal point, and whether anyone may fetch it depends on `bp_visibility`, and
  both change without the URL changing. So when a `mediaAsset` write changes
  either field, this purges the asset's original, presets and every public
  transform URL the origin recorded (`Barkpark.Media.Delivery.Cdn`), on the
  supervised task pool.

  The media routes serve the most recently updated of an asset's published
  and draft documents, so every write counts:

    * a save or publish purges when `focalPoint` or `bp_visibility` differs
      from the document it replaced; a new document (a first draft over a
      published asset) purges too, because the values it replaced live in its
      twin. The upload's own create (`source: :worker`, no earlier document)
      does not: nothing has been served yet, and processing purges at publish;
    * an unpublish or delete always purges: the other twin, with its own
      values, is served next.
  """

  alias Barkpark.Media.Delivery.Cdn
  alias Barkpark.Media.Storage.MediaFile

  @asset_type "mediaAsset"
  @delivery_fields ["focalPoint", "bp_visibility"]

  @doc """
  The lifecycle hook (`after_save`, `after_publish`, `after_unpublish`,
  `after_delete`).

  It reads no database row: the writer may still hold its transaction (an
  asset delete runs inside `Media.delete_file/2`'s), and a query from this
  hook's process would wait on it. The blob id, path and type come from the
  document's own `mediaFileId` and `fileInfo`; the id must be a UUID before it
  names a cache directory.
  """
  @spec on_change(map()) :: :ok
  def on_change(%{event: event, doc: doc} = payload) do
    prev = Map.get(payload, :prev_doc)

    with @asset_type <- field(doc, :type),
         true <- changed?(event, prev, doc, payload),
         %MediaFile{} = file <- blob(doc) || blob(prev) do
      # The paths are gathered in the task: they ask every connected node for
      # its transform URLs (`TransformUrls.cluster_urls/1`), which the write
      # must not wait for.
      Task.Supervisor.start_child(Barkpark.TaskSupervisor, fn ->
        paths = Cdn.invalidation_paths(file)
        Cdn.invalidate_paths(if file.path, do: paths, else: tl(paths))
      end)
    end

    :ok
  end

  def on_change(_payload), do: :ok

  @doc false
  # The decision alone, for the tests.
  def changed?(event, _prev, _doc, _payload) when event in [:after_unpublish, :after_delete],
    do: true

  def changed?(_event, nil, _doc, payload),
    do: get_in(payload, [:ctx, :source]) != :worker

  def changed?(_event, prev, doc, _payload),
    do: delivery_values(prev) != delivery_values(doc)

  defp delivery_values(doc), do: Map.take(field(doc, :content) || %{}, @delivery_fields)

  # The blob as the document records it. A missing type is taken as an image:
  # only images have transform URLs, and purging one that was never cached
  # costs nothing.
  defp blob(nil), do: nil

  defp blob(doc) do
    content = field(doc, :content) || %{}
    info = if is_map(content["fileInfo"]), do: content["fileInfo"], else: %{}

    with id when is_binary(id) <- content["mediaFileId"],
         {:ok, uuid} <- Ecto.UUID.cast(id) do
      %MediaFile{
        id: uuid,
        path: non_empty(info["path"]),
        mime_type: non_empty(info["mimeType"]) || "image/*"
      }
    else
      _ -> nil
    end
  end

  defp non_empty(value) when is_binary(value) and value != "", do: value
  defp non_empty(_value), do: nil

  defp field(doc, key) when is_map(doc), do: Map.get(doc, key) || Map.get(doc, to_string(key))
  defp field(_doc, _key), do: nil
end
