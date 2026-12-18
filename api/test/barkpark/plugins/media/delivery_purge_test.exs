defmodule Barkpark.Plugins.Media.DeliveryPurgeTest do
  @moduledoc """
  When a `mediaAsset` write purges the asset's CDN URLs (#23095). The purge
  itself, end to end, is in `MediaTransformCapPurgeExifTest`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Media.DeliveryPurge

  defp doc(content), do: %{type: "mediaAsset", content: Map.put(content, "mediaFileId", "f1")}

  @api %{ctx: %{source: :api}}
  @worker %{ctx: %{source: :worker}}

  test "a focal-point or visibility change purges; other fields do not" do
    prev = doc(%{"focalPoint" => %{"x" => "0.5", "y" => "0.5"}, "altText" => "a"})

    assert DeliveryPurge.changed?(
             :after_save,
             prev,
             doc(%{"focalPoint" => %{"x" => "0.9", "y" => "0.5"}, "altText" => "a"}),
             @api
           )

    assert DeliveryPurge.changed?(
             :after_save,
             prev,
             Map.update!(prev, :content, &Map.put(&1, "bp_visibility", "private")),
             @api
           )

    refute DeliveryPurge.changed?(
             :after_save,
             prev,
             Map.update!(prev, :content, &Map.put(&1, "altText", "b")),
             @api
           )

    refute DeliveryPurge.changed?(:after_publish, prev, prev, @api)
  end

  test "a new document purges unless it is the upload's own create" do
    assert DeliveryPurge.changed?(:after_save, nil, doc(%{}), @api)
    refute DeliveryPurge.changed?(:after_save, nil, doc(%{}), @worker)
  end

  test "an unpublish or delete always purges: the twin's values are served next" do
    assert DeliveryPurge.changed?(:after_unpublish, doc(%{}), doc(%{}), @api)
    assert DeliveryPurge.changed?(:after_delete, doc(%{}), doc(%{}), @worker)
  end

  test "a mediaFileId that is not a UUID never names a cache path" do
    for id <- ["../../etc", "", 42] do
      payload = %{
        event: :after_delete,
        doc: %{type: "mediaAsset", content: %{"mediaFileId" => id}},
        prev_doc: nil,
        ctx: %{source: :api}
      }

      assert DeliveryPurge.on_change(payload) == :ok
    end
  end

  test "documents of other types are ignored" do
    assert DeliveryPurge.on_change(%{event: :after_save, doc: %{type: "post", content: %{}}}) ==
             :ok
  end
end
