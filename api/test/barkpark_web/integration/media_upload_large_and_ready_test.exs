defmodule BarkparkWeb.MediaUploadLargeAndReadyTest do
  @moduledoc """
  task-19d58b8926a7e8eb (#23291), found by gyldendal-no-barkpark PR #75.

    1. The upload route refused bodies over 100 MB, so a 268 MB TIFF from
       Sanity could not be copied. The media upload routes now take up to
       `Barkpark.Media.upload_ceiling_bytes/0` (500 MB), streamed to disk by
       the multipart parser and never read whole into memory after it. Every
       other route keeps its own cap.
    2. Every ready image has width, height and sha1, and an SVG is stored as
       `image/svg+xml` (it was collapsed to `application/octet-stream` at
       write, so its asset had no extension and no type). The serve edges
       still make it safe: a CSP with `script-src 'none'` on the original's
       own route, an octet-stream download everywhere else.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Repo}
  alias Barkpark.Media.Blobstore
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.Plugins.Media.Assets

  @moduletag timeout: 600_000

  setup :reset_rate_limiter!

  setup do
    raw = "mulr-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "mulr", "mulr", ["read", "write"], default_workspace_id!())
    %{raw: raw}
  end

  defp as(raw), do: scoped_conn() |> put_req_header("authorization", "Bearer #{raw}")

  defp uploaded!(conn, status) do
    body = json_response(conn, status)
    file = Repo.get!(MediaFile, body["result"]["mediaFileId"])
    on_exit(fn -> _ = Blobstore.delete(file.path) end)
    {body["result"], file}
  end

  defp asset_content(file) do
    Assets.find_by_media_file_id(file.id, file.dataset, MediaFile.scope_opts(file)).content
  end

  defp sha1(iodata), do: :crypto.hash(:sha, iodata) |> Base.encode16(case: :lower)

  # ── 1. 300 MB, streamed ───────────────────────────────────────────────────

  @boundary "bp-mulr-boundary"

  defp multipart(filename, content_type, payload) do
    [
      "--#{@boundary}\r\n",
      ~s(content-disposition: form-data; name="file"; filename="#{filename}"\r\n),
      "content-type: #{content_type}\r\n\r\n",
      payload,
      "\r\n--#{@boundary}--\r\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp post_multipart(conn, body) do
    conn
    |> put_req_header("content-type", "multipart/form-data; boundary=#{@boundary}")
    |> post("/v1/media/production/upload", body)
  end

  # A little-endian TIFF of `size` bytes whose IFD is at the very end, the way
  # TIFF writers place it after the pixel data.
  defp big_tiff(size, w, h) do
    ifd = [
      <<2::16-little>>,
      <<256::16-little, 4::16-little, 1::32-little, w::32-little>>,
      <<257::16-little, 4::16-little, 1::32-little, h::32-little>>,
      <<0::32-little>>
    ]

    ifd_size = IO.iodata_length(ifd)
    ifd_offset = size - ifd_size

    [
      <<"II", 42::16-little, ifd_offset::32-little>>,
      :binary.copy(<<0>>, ifd_offset - 8),
      ifd
    ]
  end

  defp big_upload_body(size) do
    payload = big_tiff(size, 9_000, 6_000)
    {multipart("scan.tif", "image/tiff", payload), sha1(payload)}
  end

  defp peak_binary_growth(fun) do
    parent = self()
    base = :erlang.memory(:binary)
    sampler = spawn_link(fn -> sample(parent, base, 0) end)
    result = fun.()
    send(sampler, :stop)

    receive do
      {:peak, peak} -> {result, peak}
    end
  end

  defp sample(parent, base, peak) do
    peak = max(peak, :erlang.memory(:binary) - base)

    receive do
      :stop -> send(parent, {:peak, peak})
    after
      1 -> sample(parent, base, peak)
    end
  end

  describe "a 300 MB upload" do
    test "succeeds, streamed: the server holds a bounded window, not the body", ctx do
      size = 300_000_000
      {body, expected_sha1} = big_upload_body(size)
      :erlang.garbage_collect()

      # The test adapter already holds `body`; anything the server copies on
      # top of it shows up as growth.
      {conn, peak} = peak_binary_growth(fn -> post_multipart(as(ctx.raw), body) end)

      {result, file} = uploaded!(conn, 201)
      assert result["size"] == size
      assert file.size == size
      assert result["sha1"] == expected_sha1
      assert result["mimeType"] == "image/tiff"
      assert File.stat!(Barkpark.Media.file_path(file.path)).size == size

      file_info = asset_content(file)["fileInfo"]
      assert {file_info["width"], file_info["height"]} == {"9000", "6000"}

      assert peak < 64_000_000,
             "a #{size}-byte upload grew binary memory by #{peak} bytes past the request body"
    end

    test "a body over the media ceiling is refused with an enveloped 413", ctx do
      previous = Application.get_env(:barkpark, :media_upload_ceiling_bytes)
      Application.put_env(:barkpark, :media_upload_ceiling_bytes, 1_000_000)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:barkpark, :media_upload_ceiling_bytes, previous),
          else: Application.delete_env(:barkpark, :media_upload_ceiling_bytes)
      end)

      body = multipart("big.bin", "application/octet-stream", :binary.copy("x", 2_000_000))
      conn = post_multipart(as(ctx.raw), body)

      assert %{"error" => %{"code" => "payload_too_large", "message" => message}} =
               json_response(conn, 413)

      assert message =~ "1 MB"
    end
  end

  # R1 P1: the 500 MB allowance is for streamed FILE parts only. What the
  # parser holds in memory, before any token is checked, keeps a 1 MB cap.
  describe "only a file part gets the media ceiling" do
    defp assert_refused_413(conn) do
      assert %{"error" => %{"code" => "payload_too_large"}} = json_response(conn, 413)
    end

    test "a 2 MB JSON body is refused, signed out or in", ctx do
      json = Jason.encode!(%{"altText" => String.duplicate("a", 2_000_000)})

      for conn <- [scoped_conn(), as(ctx.raw)] do
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/v1/media/production/upload", json)
        |> assert_refused_413()
      end
    end

    test "a 2 MB urlencoded body is refused" do
      scoped_conn()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/media/upload", "altText=" <> String.duplicate("a", 2_000_000))
      |> assert_refused_413()
    end

    test "a 2 MB multipart text field is refused, next to a small file", ctx do
      body =
        [
          "--#{@boundary}\r\n",
          ~s(content-disposition: form-data; name="caption"\r\n\r\n),
          String.duplicate("c", 2_000_000),
          "\r\n",
          multipart("a.txt", "text/plain", "hi")
        ]
        |> IO.iodata_to_binary()

      for conn <- [scoped_conn(), as(ctx.raw)],
          do: conn |> post_multipart(body) |> assert_refused_413()
    end

    test "a 2 MB file part with small fields is accepted", ctx do
      payload = big_tiff(2_000_000, 20, 10) |> IO.iodata_to_binary()

      body =
        [
          "--#{@boundary}\r\n",
          ~s(content-disposition: form-data; name="altText"\r\n\r\nscan\r\n),
          multipart("scan.tif", "image/tiff", payload)
        ]
        |> IO.iodata_to_binary()

      {result, file} = as(ctx.raw) |> post_multipart(body) |> uploaded!(201)
      assert result["size"] == 2_000_000
      assert file.sha1 == sha1(payload)
    end
  end

  # ── 2. Ready images carry width, height and sha1 ──────────────────────────

  defp upload_file!(ctx, filename, bytes) do
    tmp = Path.join(System.tmp_dir!(), "mulr-#{System.unique_integer([:positive])}-#{filename}")
    File.write!(tmp, bytes)
    on_exit(fn -> File.rm(tmp) end)
    upload = %Plug.Upload{path: tmp, filename: filename, content_type: "application/octet-stream"}
    as(ctx.raw) |> post("/v1/media/production/upload", %{"file" => upload}) |> uploaded!(201)
  end

  defp raster!(ext, w, h) do
    path = Path.join(System.tmp_dir!(), "mulr-src-#{System.unique_integer([:positive])}.#{ext}")
    {:ok, image} = Image.new(w, h, color: [40, 120, 200])
    {:ok, _} = Image.write(image, path)
    bytes = File.read!(path)
    File.rm(path)
    bytes
  end

  defp assert_ready_with_size!(ctx, filename, bytes, {w, h}, mime) do
    {result, file} = upload_file!(ctx, filename, bytes)
    content = asset_content(file)

    assert content["bp_processing_status"] == "ready", "#{filename}: #{inspect(content)}"

    assert {content["fileInfo"]["width"], content["fileInfo"]["height"]} ==
             {Integer.to_string(w), Integer.to_string(h)},
           "#{filename} fileInfo: #{inspect(content["fileInfo"])}"

    assert file.sha1 == sha1(bytes)
    assert result["sha1"] == sha1(bytes)
    assert file.mime_type == mime
    assert result["mimeType"] == mime
    file
  end

  describe "every ready image has width, height and sha1" do
    test "JPEG", ctx do
      assert_ready_with_size!(ctx, "photo.jpg", raster!("jpg", 64, 48), {64, 48}, "image/jpeg")
    end

    test "TIFF", ctx do
      assert_ready_with_size!(ctx, "scan.tif", raster!("tif", 50, 30), {50, 30}, "image/tiff")
    end

    test "PNG, WebP and GIF", ctx do
      for {ext, mime} <- [{"png", "image/png"}, {"webp", "image/webp"}, {"gif", "image/gif"}] do
        assert_ready_with_size!(ctx, "pic.#{ext}", raster!(ext, 33, 22), {33, 22}, mime)
      end
    end

    test "SVG is stored as image/svg+xml with its size", ctx do
      svg =
        ~s(<svg xmlns="http://www.w3.org/2000/svg" width="240" height="120"><rect width="1" height="1"/></svg>)

      assert_ready_with_size!(ctx, "logo.svg", svg, {240, 120}, "image/svg+xml")
    end

    test "an SVG behind an extensionless name is typed by its bytes", ctx do
      svg = ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 200"/>)
      assert_ready_with_size!(ctx, "remote.axd", svg, {300, 200}, "image/svg+xml")
    end

    # R1 P2: an image without a usable size is never `ready`.
    test "an SVG with no width, height or viewBox is failed, not ready", ctx do
      svg = ~s(<svg xmlns="http://www.w3.org/2000/svg"><circle r="4"/></svg>)
      {_result, file} = upload_file!(ctx, "bare.svg", svg)
      content = asset_content(file)

      assert file.mime_type == "image/svg+xml"
      assert content["bp_processing_status"] == "failed"
      assert {content["fileInfo"]["width"], content["fileInfo"]["height"]} == {"", ""}
    end

    test "a stored SVG still never serves as an executable document", ctx do
      svg = ~s{<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4" onload="alert(1)"/>}
      {_result, file} = upload_file!(ctx, "pixel.png", svg)
      assert file.mime_type == "image/svg+xml"

      conn = scoped_conn() |> get("/media/files/#{file.path}")
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> List.first() =~ "application/octet-stream"
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end
  end
end
