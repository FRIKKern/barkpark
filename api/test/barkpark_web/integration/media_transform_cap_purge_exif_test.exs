defmodule BarkparkWeb.Integration.MediaTransformCapPurgeExifTest do
  @moduledoc """
  Follow-ups to the on-demand image transforms of #23080 (#23095):

    * first-request renders are capped per node; past the cap a request
      answers 503 with `Retry-After`, and a cached transform still serves;
    * a visibility or focal-point change purges every public transform URL
      the origin answered for the asset from the CDN;
    * an EXIF-rotated JPEG stores the size a viewer sees, and `rect`
      coordinates are read in that same space.

  Uses the `:image` dep's bundled libvips NIF, as
  `MediaOnDemandTransformTest` does.
  """
  use BarkparkWeb.ConnCase, async: false

  # The media plugin owns mediaAsset, its hooks and the media routes.
  @moduletag :requires_plugins

  alias Barkpark.Auth
  alias Barkpark.Media
  alias Barkpark.Media.{RenderSlots, Renditions, TransformUrls}
  alias Barkpark.Media.Delivery.Cdn
  alias Barkpark.Media.Storage.SignedUrl
  alias Barkpark.Plugins.Media.Assets

  setup do
    Auth.create_token("barkpark-dev-token", "dev", "transform-cap-purge-exif", [
      "read",
      "write",
      "admin"
    ])

    :ok
  end

  defp authed(conn), do: put_req_header(conn, "authorization", "Bearer barkpark-dev-token")

  defp restore_env_on_exit(key) do
    original = Application.get_env(:barkpark, key)

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:barkpark, key)
        val -> Application.put_env(:barkpark, key, val)
      end
    end)
  end

  # A JPEG of two squares side by side, `left` and `right`, optionally with an
  # EXIF orientation tag.
  defp jpeg(opts \\ []) do
    side = Keyword.get(opts, :side, 200)
    {:ok, left} = Image.new(side, side, color: Keyword.get(opts, :left, [255, 0, 0]))
    {:ok, right} = Image.new(side, side, color: Keyword.get(opts, :right, [0, 0, 255]))
    {:ok, image} = Vix.Vips.Operation.join(left, right, :VIPS_DIRECTION_HORIZONTAL)

    image =
      case opts[:orientation] do
        nil ->
          image

        o ->
          {:ok, image} =
            Vix.Vips.Image.mutate(image, &Vix.Vips.MutableImage.set(&1, "orientation", :gint, o))

          image
      end

    path =
      Path.join(System.tmp_dir!(), "cap-purge-exif-#{System.unique_integer([:positive])}.jpg")

    {:ok, _} = Image.write(image, path, quality: 95)
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp upload(conn, path \\ nil) do
    file = %Plug.Upload{path: path || jpeg(), filename: "photo.jpg", content_type: "image/jpeg"}

    created =
      conn
      |> authed()
      |> post(~p"/v1/media/production/upload", %{"file" => file})
      |> json_response(201)

    %{"id" => id, "path" => stored} = created["result"]

    on_exit(fn ->
      File.rm(Path.join(Media.upload_dir(), stored))
      Renditions.delete_for_file(id)
      TransformUrls.forget(id)
      Assets.delete_for_blob(id, "production")
    end)

    created["result"]
  end

  defp patch_asset(id, fields) do
    scoped_conn()
    |> authed()
    |> patch(~p"/v1/media/production/#{id}", fields)
    |> json_response(200)
  end

  defp get_image(url), do: get(scoped_conn(), url)

  defp decode(resp) do
    {:ok, image} = Image.from_binary(resp.resp_body)
    image
  end

  defp size(image), do: {Image.width(image), Image.height(image)}

  defp centre_rgb(image) do
    {:ok, [r, g, b | _]} =
      Vix.Vips.Image.get_pixel(image, div(Image.width(image), 2), div(Image.height(image), 2))

    {round(r), round(g), round(b)}
  end

  defp red?({r, g, b}), do: r > 200 and g < 60 and b < 60
  defp blue?({r, g, b}), do: b > 200 and r < 60 and g < 60

  # ── 1. render cap ─────────────────────────────────────────────────────────

  describe "first-request render cap" do
    setup do
      restore_env_on_exit(RenderSlots)
      Application.put_env(:barkpark, RenderSlots, max_concurrent: 1, wait_ms: 0)
      :ok
    end

    # Holds the only render slot until the test sends :release.
    defp hold_only_slot do
      test = self()

      pid =
        spawn(fn ->
          RenderSlots.run(fn ->
            send(test, {:holding, self()})

            receive do
              :release -> :ok
            end
          end)

          send(test, {:released, self()})
        end)

      assert_receive {:holding, ^pid}, 5_000
      pid
    end

    test "a cold transform answers 503 with Retry-After while a cached one still serves",
         %{conn: conn} do
      result = upload(conn)
      cached_url = result["originalUrl"] <> "?w=120"
      cold_url = result["originalUrl"] <> "?w=160"

      warm = get_image(cached_url)
      assert warm.status == 200

      holder = hold_only_slot()

      busy = get_image(cold_url)
      assert busy.status == 503
      assert get_resp_header(busy, "retry-after") == ["5"]
      assert get_resp_header(busy, "cache-control") == ["no-store"]
      body = Jason.decode!(busy.resp_body)
      assert body["error"]["code"] == "render_busy"
      assert body["error"]["details"]["retry_after"] == 5

      # A cold preset is a first-request render too.
      preset = get_image("/media/renditions/#{result["id"]}/thumb")
      assert preset.status == 503
      assert get_resp_header(preset, "retry-after") == ["5"]

      # The cached transform never asks for a slot.
      hit = get_image(cached_url)
      assert hit.status == 200
      assert hit.resp_body == warm.resp_body

      send(holder, :release)
      assert_receive {:released, ^holder}, 5_000

      after_release = get_image(cold_url)
      assert after_release.status == 200
      assert size(decode(after_release)) == {160, 80}
      assert RenderSlots.stats() == %{held: 0, waiting: 0}
    end

    test "a waiting request renders once the slot frees", %{conn: conn} do
      Application.put_env(:barkpark, RenderSlots, max_concurrent: 1, wait_ms: 60_000)
      result = upload(conn)
      holder = hold_only_slot()

      request = Task.async(fn -> get_image(result["originalUrl"] <> "?w=140") end)
      wait_for_waiters(1)
      send(holder, :release)

      resp = Task.await(request, 30_000)
      assert resp.status == 200
      assert size(decode(resp)) == {140, 70}
    end

    defp wait_for_waiters(n, tries \\ 1_000) do
      cond do
        RenderSlots.stats().waiting == n ->
          :ok

        tries == 0 ->
          flunk("no request queued for a render slot")

        true ->
          receive do
          after
            5 -> wait_for_waiters(n, tries - 1)
          end
      end
    end
  end

  # ── 2. purge on a visibility or focal-point change ────────────────────────

  describe "CDN purge of transform URLs" do
    setup do
      restore_env_on_exit(:media_cdn)
      bypass = Bypass.open()
      test = self()

      Bypass.stub(bypass, "POST", "/purge", fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:purge, Jason.decode!(body)["paths"]})
        Plug.Conn.resp(conn, 204, "")
      end)

      Application.put_env(:barkpark, :media_cdn,
        base_url: nil,
        invalidation: [adapter: :http, url: "http://127.0.0.1:#{bypass.port}/purge", secret: "s"]
      )

      :ok
    end

    # The next purge whose paths include every one of `urls`; purges before it
    # (the upload's own publish purge) are skipped.
    defp assert_purged(urls) do
      receive do
        {:purge, paths} ->
          if Enum.all?(urls, &(&1 in paths)), do: paths, else: assert_purged(urls)
      after
        5_000 -> flunk("no CDN purge named #{inspect(urls)}")
      end
    end

    defp drain_purges do
      receive do
        {:purge, _} -> drain_purges()
      after
        0 -> :ok
      end
    end

    defp served_transform_urls(result) do
      original = result["originalUrl"]
      # Two spellings of one rendition are two cache keys: both are recorded.
      urls = [original <> "?w=100&h=100&fit=crop", original <> "?fit=crop&h=100&w=100"]

      for url <- urls do
        resp = get_image(url)
        assert resp.status == 200
        assert get_resp_header(resp, "cache-control") == ["public, max-age=2592000"]
      end

      urls
    end

    test "a focal-point change purges every transform URL served for the asset",
         %{conn: conn} do
      result = upload(conn)
      urls = served_transform_urls(result)
      assert Enum.sort(TransformUrls.urls(result["id"])) == Enum.sort(urls)

      patch_asset(result["id"], %{"focalPoint" => %{"x" => 0.95, "y" => 0.5}})
      paths = assert_purged(urls)
      assert result["originalUrl"] in paths

      # The same URL now renders the new crop at the origin.
      assert blue?(centre_rgb(decode(get_image(hd(urls)))))

      drain_purges()
      patch_asset(result["id"], %{"focalPoint" => %{"x" => 0.05, "y" => 0.5}})
      assert_purged(urls)
      assert red?(centre_rgb(decode(get_image(hd(urls)))))
    end

    test "a visibility change purges every transform URL; the URL then stops serving publicly",
         %{conn: conn} do
      result = upload(conn)
      urls = served_transform_urls(result)

      patch_asset(result["id"], %{"bp_visibility" => "private"})
      assert_purged(urls)

      resp = get_image(hd(urls))
      assert resp.status in [401, 403, 404]
      refute get_resp_header(resp, "cache-control") == ["public, max-age=2592000"]
    end

    test "a change to neither field purges nothing", %{conn: conn} do
      result = upload(conn)
      # The upload's own purge (`Processing.finish/3`) runs on a task: wait for
      # it, or it can land after the drain below and read as the patch's.
      assert_purged([result["originalUrl"]])
      served_transform_urls(result)
      drain_purges()

      patch_asset(result["id"], %{"altText" => "a red and a blue square"})
      refute_receive {:purge, _}, 300
    end

    test "a URL the asset's list has no room for is served for revalidation only",
         %{conn: conn} do
      result = upload(conn)
      [first | _] = served_transform_urls(result)

      index = Path.join([Media.upload_dir(), "_transform_urls", result["id"]])
      filler = Enum.map(1..TransformUrls.max_urls(), &"/filler?#{&1}\n")
      File.write!(index, filler)

      resp = get_image(result["originalUrl"] <> "?w=90")
      assert resp.status == 200
      assert get_resp_header(resp, "cache-control") == ["public, no-cache"]
      refute (result["originalUrl"] <> "?w=90") in TransformUrls.urls(result["id"])

      # A URL already on the list keeps its 30 days.
      File.write!(index, [first, "\n" | filler])
      assert get_resp_header(get_image(first), "cache-control") == ["public, max-age=2592000"]
    end
  end

  # ── 2b. a change while a render waits; signed URLs ───────────────────────

  describe "a transform answer the CDN must not keep" do
    setup do
      restore_env_on_exit(RenderSlots)
      Application.put_env(:barkpark, RenderSlots, max_concurrent: 1, wait_ms: 60_000)
      :ok
    end

    # Holds the only render slot, queues a cold public transform behind it,
    # runs `change` while that request waits (after its access check), then
    # frees the slot and returns the request's answer.
    defp render_across(url, change) do
      test = self()

      holder =
        spawn(fn ->
          RenderSlots.run(fn ->
            send(test, {:holding, self()})

            receive do
              :release -> :ok
            end
          end)
        end)

      assert_receive {:holding, ^holder}, 5_000
      request = Task.async(fn -> get_image(url) end)
      wait_for_waiters(1)

      change.()

      send(holder, :release)
      Task.await(request, 30_000)
    end

    defp media_file(result) do
      %Barkpark.Media.Storage.MediaFile{
        id: result["id"],
        path: result["path"],
        mime_type: "image/jpeg"
      }
    end

    test "public to private while the render waits: refused, no-store, URL not recorded",
         %{conn: conn} do
      result = upload(conn)
      url = result["originalUrl"] <> "?w=130"

      resp =
        render_across(url, fn -> patch_asset(result["id"], %{"bp_visibility" => "private"}) end)

      assert resp.status == 403
      assert get_resp_header(resp, "cache-control") == ["no-store"]
      assert get_resp_header(resp, "etag") == []
      refute url in TransformUrls.urls(result["id"])
      refute url in Cdn.invalidation_paths(media_file(result))
    end

    test "a focal-point change while the render waits: served private, URL not recorded",
         %{conn: conn} do
      result = upload(conn)
      url = result["originalUrl"] <> "?w=100&h=100&fit=crop"

      resp =
        render_across(url, fn ->
          patch_asset(result["id"], %{"focalPoint" => %{"x" => 0.95, "y" => 0.5}})
        end)

      assert resp.status == 200
      assert get_resp_header(resp, "cache-control") == ["private, no-store"]
      assert get_resp_header(resp, "etag") == []
      refute url in TransformUrls.urls(result["id"])

      # The next request renders for the new focal point and is shared again.
      fresh = get_image(url)
      assert get_resp_header(fresh, "cache-control") == ["public, max-age=2592000"]
      assert blue?(centre_rgb(decode(fresh)))
      assert url in TransformUrls.urls(result["id"])
    end

    test "a signed transform URL is served private and never recorded or purged",
         %{conn: conn} do
      result = upload(conn)
      signed = SignedUrl.sign(result["originalUrl"] <> "?w=110", result["id"])
      assert signed =~ "&_=" and signed =~ "&exp="

      resp = get_image(signed)
      assert resp.status == 200
      assert get_resp_header(resp, "cache-control") == ["private, no-store"]
      assert get_resp_header(resp, "etag") == []

      assert TransformUrls.urls(result["id"]) == []
      paths = Cdn.invalidation_paths(media_file(result))
      refute Enum.any?(paths, &String.contains?(&1, ["_=", "exp="]))
    end

    test "a signed URL to an asset made private while the render waits: refused, no-store",
         %{conn: conn} do
      result = upload(conn)
      signed = SignedUrl.sign(result["originalUrl"] <> "?w=115", result["id"])

      resp =
        render_across(signed, fn ->
          patch_asset(result["id"], %{"bp_visibility" => "private"})
        end)

      assert resp.status == 403
      assert get_resp_header(resp, "cache-control") == ["no-store"]
      assert get_resp_header(resp, "etag") == []
      assert TransformUrls.urls(result["id"]) == []
    end

    # Suspends the URL list, lets a cold public transform render and block in
    # `TransformUrls.record/2`, runs `change` (whose purge cannot see the URL
    # yet), then resumes the list and returns the request's answer.
    defp record_across(url, change) do
      list = Process.whereis(TransformUrls)
      :ok = :sys.suspend(list)

      try do
        request = Task.async(fn -> get_image(url) end)
        wait_for_call(list)
        change.()
        :ok = :sys.resume(list)
        Task.await(request, 30_000)
      after
        _ = :sys.resume(list)
      end
    end

    defp wait_for_call(pid, tries \\ 1_000) do
      {:message_queue_len, queued} = Process.info(pid, :message_queue_len)

      cond do
        queued > 0 ->
          :ok

        tries == 0 ->
          flunk("no request reached the transform URL list")

        true ->
          receive do
          after
            5 -> wait_for_call(pid, tries - 1)
          end
      end
    end

    test "public to private while the URL is being recorded: refused, no-store",
         %{conn: conn} do
      result = upload(conn)
      url = result["originalUrl"] <> "?w=125"

      resp =
        record_across(url, fn -> patch_asset(result["id"], %{"bp_visibility" => "private"}) end)

      assert resp.status == 403
      assert get_resp_header(resp, "cache-control") == ["no-store"]
      assert get_resp_header(resp, "etag") == []
    end

    test "a focal-point change while the URL is being recorded: served private, never shared",
         %{conn: conn} do
      result = upload(conn)
      url = result["originalUrl"] <> "?w=105&h=105&fit=crop"

      resp =
        record_across(url, fn ->
          patch_asset(result["id"], %{"focalPoint" => %{"x" => 0.95, "y" => 0.5}})
        end)

      assert resp.status == 200
      assert get_resp_header(resp, "cache-control") == ["private, no-store"]
      assert get_resp_header(resp, "etag") == []
    end
  end

  # ── 3. EXIF-rotated JPEGs ─────────────────────────────────────────────────

  describe "EXIF-rotated JPEG" do
    # The source is 400x200 pixels: red on the left, blue on the right.
    # Orientation 6 turns it a quarter clockwise for display: the viewer sees
    # 200x400 with red on top. Orientation 8 turns it a quarter
    # counter-clockwise: red at the bottom.
    for {orientation, top, bottom} <- [{6, :red, :blue}, {8, :blue, :red}] do
      test "orientation #{orientation}: stored size and rect agree with what a viewer sees",
           %{conn: conn} do
        result = upload(conn, jpeg(orientation: unquote(orientation)))
        doc = Assets.find_by_media_file_id(result["id"], "production")
        assert doc.content["fileInfo"]["width"] == "200"
        assert doc.content["fileInfo"]["height"] == "400"

        colour = %{red: &red?/1, blue: &blue?/1}
        base = result["originalUrl"]

        # The top and bottom halves in the stored (viewer) coordinates. The
        # bottom rect lies outside the raw 400x200 pixel grid, so it only
        # answers if rect is read in the rotated space.
        for {rect, expected} <- [
              {"0,0,200,200", unquote(top)},
              {"0,200,200,200", unquote(bottom)}
            ] do
          resp = get_image(base <> "?rect=" <> rect)
          assert resp.status == 200, "rect=#{rect}: #{resp.status} #{resp.resp_body}"
          image = decode(resp)
          assert size(image) == {200, 200}, "rect=#{rect}"
          assert colour[expected].(centre_rgb(image)), "rect=#{rect} should be #{expected}"
        end

        # A rect past the stored height is clamped to it, as on Sanity's CDN:
        # 100 px of the bottom half. Clamped to the raw 200 px grid it would
        # be a 1 px sliver.
        past = decode(get_image(base <> "?rect=0,300,200,200"))
        assert size(past) == {200, 100}
        assert colour[unquote(bottom)].(centre_rgb(past))

        # A resize keeps the stored aspect, and a focal point is read in it.
        assert size(decode(get_image(base <> "?w=100"))) == {100, 200}

        low = get_image(base <> "?w=100&h=100&fit=crop&fp-x=0.5&fp-y=0.95")
        assert colour[unquote(bottom)].(centre_rgb(decode(low)))
      end
    end
  end
end
