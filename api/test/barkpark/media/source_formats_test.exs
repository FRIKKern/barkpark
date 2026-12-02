defmodule Barkpark.Media.SourceFormatsTest do
  @moduledoc """
  TIFF, AVIF and HEIC originals take transforms and presets, held to the
  source caps (12000 px a side, 60 megapixels, 100 MB). Fixtures are small
  images generated with the `:image` dep's bundled libvips.
  """
  # async: false: the rendition cache and `:image_backend` are node-global.
  use Barkpark.DataCase, async: false

  alias Barkpark.Media
  alias Barkpark.Media.{Renditions, Transform}
  alias Barkpark.Media.ImageBackend.Vix
  alias Barkpark.Media.Storage.MediaFile

  setup do
    original = Application.get_env(:barkpark, :image_backend)
    Application.put_env(:barkpark, :image_backend, Vix)

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:barkpark, :image_backend)
        val -> Application.put_env(:barkpark, :image_backend, val)
      end
    end)

    :ok
  end

  # Writes a 400 x 300 image as `ext` and persists a MediaFile row for it.
  defp media_file(mime, ext) do
    rel = Path.join("test-blobs", "#{Ecto.UUID.generate()}.#{ext}")
    abs = Media.file_path(rel)
    File.mkdir_p!(Path.dirname(abs))
    {:ok, image} = Image.new(400, 300, color: [40, 120, 200])
    {:ok, _} = Image.write(image, abs)

    {:ok, file} =
      %MediaFile{}
      |> MediaFile.changeset(%{
        mime_type: mime,
        path: rel,
        original_name: "x.#{ext}",
        filename: "x.#{ext}"
      })
      |> Repo.insert()

    on_exit(fn ->
      File.rm(abs)
      Renditions.delete_for_file(file.id)
    end)

    file
  end

  defp transform(file, params) do
    {:ok, plan} = Transform.parse(params)
    plan = Transform.resolve(plan, source_mime: file.mime_type)

    with {:ok, rel} <- Renditions.transform(file, plan) do
      {:ok, plan.fm, Image.open!(Media.file_path(rel))}
    end
  end

  test "a TIFF original renders w=200 as a 200 px wide JPEG, and takes a preset" do
    file = media_file("image/tiff", "tif")
    assert Renditions.renderable?(file)

    assert {:ok, "jpg", image} = transform(file, %{"w" => "200"})
    assert {Image.width(image), Image.height(image)} == {200, 150}
    assert {:ok, _rel} = Renditions.ensure(file, "thumb")
  end

  test "an AVIF original renders its rendition" do
    if Vix.avif?() do
      file = media_file("image/avif", "avif")
      assert {:ok, "jpg", image} = transform(file, %{"w" => "100"})
      assert Image.width(image) == 100
      assert {:ok, "webp", _} = transform(file, %{"w" => "100", "fm" => "webp"})
    end
  end

  test "HEIC renders where libvips decodes HEVC, else it is not_transformable" do
    if Vix.heic?() do
      file = media_file("image/heic", "heic")
      assert {:ok, "jpg", image} = transform(file, %{"w" => "100"})
      assert Image.width(image) == 100
    else
      rel = Path.join("test-blobs", "#{Ecto.UUID.generate()}.heic")

      {:ok, file} =
        %MediaFile{}
        |> MediaFile.changeset(%{
          mime_type: "image/heic",
          path: rel,
          original_name: "x.heic",
          filename: "x.heic"
        })
        |> Repo.insert()

      refute Renditions.renderable?(file)
      {:ok, plan} = Transform.parse(%{"w" => "100"})
      assert Renditions.transform(file, plan) == {:error, :not_transformable}
    end
  end

  test "the source caps name the limit a source breaks" do
    assert Vix.check_source_limits(12_000, 5_000, 1_000) == :ok

    assert Vix.check_source_limits(12_001, 10, 1_000) ==
             {:error, {:not_transformable, "source over 12000 px on a side"}}

    assert Vix.check_source_limits(8_000, 8_000, 1_000) ==
             {:error, {:not_transformable, "source over 60 megapixels"}}

    assert Vix.check_source_limits(10, 10, 100_000_001) ==
             {:error, {:not_transformable, "source over 100 MB"}}
  end

  test "no fm: TIFF, AVIF, HEIC give JPEG, or PNG with alpha; auto=format still picks WebP" do
    {:ok, plan} = Transform.parse(%{"w" => "100"})

    for mime <- ~w(image/tiff image/avif image/heic) do
      assert Transform.resolve(plan, source_mime: mime).fm == "jpg"
      assert Transform.resolve(plan, source_mime: mime, source_alpha: true).fm == "png"
    end

    assert Transform.resolve(plan, source_mime: "image/jpeg", source_alpha: true).fm == "jpg"

    {:ok, auto} = Transform.parse(%{"w" => "100", "auto" => "format"})
    resolved = Transform.resolve(auto, source_mime: "image/tiff", accept: "image/webp,*/*")
    assert resolved.fm == "webp"
  end
end
