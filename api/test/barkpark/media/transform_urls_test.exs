defmodule Barkpark.Media.TransformUrlsTest do
  @moduledoc """
  The per-asset list of public transform URLs the CDN purge reads (#23095):
  its cap holds under concurrent first requests, a signed URL never goes on it
  or into a purge, and it outlives a rendition-cache wipe.

  `async: false`: the recorder is one named process.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Media
  alias Barkpark.Media.{Renditions, TransformUrls}
  alias Barkpark.Media.Delivery.Cdn
  alias Barkpark.Media.Storage.MediaFile

  setup do
    file = %MediaFile{id: Ecto.UUID.generate(), path: "photo.jpg", mime_type: "image/jpeg"}
    on_exit(fn -> TransformUrls.forget(file.id) end)
    %{media: file}
  end

  defp index(file), do: Path.join([Media.upload_dir(), "_transform_urls", file.id])

  defp fill(file, n) do
    File.mkdir_p!(Path.dirname(index(file)))
    File.write!(index(file), Enum.map(1..n//1, &"/filler?#{&1}\n"))
  end

  test "records a URL once and answers :ok for it again", %{media: file} do
    assert TransformUrls.record(file, "/media/files/photo.jpg?w=100") == :ok
    assert TransformUrls.record(file, "/media/files/photo.jpg?w=100") == :ok
    assert TransformUrls.urls(file.id) == ["/media/files/photo.jpg?w=100"]
  end

  test "concurrent first requests at max - 1 entries add exactly one URL", %{media: file} do
    max = TransformUrls.max_urls()
    fill(file, max - 1)

    results =
      1..40
      |> Enum.map(fn i -> Task.async(fn -> TransformUrls.record(file, "/race?#{i}") end) end)
      |> Task.await_many(10_000)

    assert Enum.count(results, &(&1 == :ok)) == 1
    assert Enum.count(results, &(&1 == :full)) == 39
    assert length(TransformUrls.urls(file.id)) == max

    # A URL that made it stays recordable; a new one still does not fit.
    [winner] = Enum.filter(TransformUrls.urls(file.id), &String.starts_with?(&1, "/race?"))
    assert TransformUrls.record(file, winner) == :ok
    assert TransformUrls.record(file, "/late") == :full
  end

  test "a signed URL is never recorded, listed or purged", %{media: file} do
    signed = "/media/files/photo.jpg?w=100&_=c2lnbmF0dXJl&exp=4102444800"

    assert TransformUrls.record(file, signed) == :full
    assert TransformUrls.record(file, "/media/files/photo.jpg?exp=4102444800&w=100") == :full
    assert TransformUrls.record(file, "/media/files/photo.jpg?w=100&_=x") == :full
    assert TransformUrls.urls(file.id) == []

    # Even a line some older build wrote never reaches the purge adapter.
    File.mkdir_p!(Path.dirname(index(file)))
    File.write!(index(file), [signed, "\n", "/media/files/photo.jpg?w=200\n"])

    assert TransformUrls.urls(file.id) == ["/media/files/photo.jpg?w=200"]
    paths = Cdn.invalidation_paths(file)
    assert "/media/files/photo.jpg?w=200" in paths
    refute Enum.any?(paths, &String.contains?(&1, ["_=", "exp="]))
  end

  test "a URL spanning lines is not recorded", %{media: file} do
    assert TransformUrls.record(file, "/a?w=1\n/b") == :full
    assert TransformUrls.urls(file.id) == []
  end

  test "the list outlives a rendition-cache wipe, so the purge still names its URLs",
       %{media: file} do
    url = "/media/files/photo.jpg?w=300&fm=webp"
    assert TransformUrls.record(file, url) == :ok

    Renditions.delete_for_file(file.id)
    File.rm_rf(Path.join([Media.upload_dir(), "_renditions", file.id]))

    assert TransformUrls.urls(file.id) == [url]
    assert url in Cdn.invalidation_paths(file)
  end

  test "cluster_urls/1 is this node's list when no other node is connected", %{media: file} do
    assert TransformUrls.record(file, "/media/files/photo.jpg?w=10") == :ok
    assert TransformUrls.cluster_urls(file.id) == ["/media/files/photo.jpg?w=10"]
  end
end
