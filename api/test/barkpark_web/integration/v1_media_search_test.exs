defmodule BarkparkWeb.Integration.V1MediaSearchTest do
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Auth
  alias Barkpark.Media
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.Plugins.Media.Assets
  alias Barkpark.Repo

  # Each upload appends a unique trailer after IEND (still a valid PNG):

  # the v1 upload door answers repeated bytes with the existing asset

  # (task-b6e57c37f6928344), and these tests need distinct assets.

  @png_b64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgAAIAAAUAAeImBZsAAAAASUVORK5CYII="

  setup do
    Auth.create_token(
      "barkpark-dev-token",
      "dev",
      "v1-media-search-test",
      ["read", "write", "admin"]
    )

    drain_task_supervisor(30_000)
    :ok
  end

  defp drain_task_supervisor(deadline_ms) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    do_drain(deadline)
  end

  defp do_drain(deadline) do
    case Task.Supervisor.children(Barkpark.TaskSupervisor) do
      [] ->
        :ok

      _ ->
        if System.monotonic_time(:millisecond) >= deadline do
          :timeout
        else
          Process.sleep(50)
          do_drain(deadline)
        end
    end
  end

  defp authed(conn), do: put_req_header(conn, "authorization", "Bearer barkpark-dev-token")

  defp png_upload(name \\ "pixel.png") do
    png_bin = Base.decode64!(@png_b64) <> "#{System.unique_integer([:positive])}"
    tmp_path = Path.join(System.tmp_dir!(), "search-#{:rand.uniform(1_000_000)}.png")
    File.write!(tmp_path, png_bin)

    %Plug.Upload{
      path: tmp_path,
      filename: name,
      content_type: "image/png"
    }
  end

  # THE BYTES MUST MATCH THE TYPE UNDER TEST (task-57ee9fff4aae9217 #4).
  # This helper used to write PNG bytes under EVERY filename, so the
  # `top-level-doc.pdf` fixture was a PNG wearing a `.pdf` name and the two
  # facet values it seeds existed only because ingest derived the mime from
  # the EXTENSION. Ingest now content-sniffs, so PNG bytes are `image/png`
  # whatever the name — and both fixtures collapsed onto one facet value,
  # which is the failure these two tests reported. The tests' INTENT (two
  # distinct mimes ⇒ two facet values) is unchanged and correct; the fixture
  # was the dishonest part, so each upload now carries bytes of its own type.
  defp bytes_for("application/pdf"), do: "%PDF-1.4\n1 0 obj\n<<>>\nendobj\ntrailer\n%%EOF\n"
  defp bytes_for(_), do: Base.decode64!(@png_b64) <> "#{System.unique_integer([:positive])}"

  defp upload_as(conn, filename, content_type) do
    tmp_path = Path.join(System.tmp_dir!(), "search-#{:rand.uniform(1_000_000)}")
    File.write!(tmp_path, bytes_for(content_type))

    upload = %Plug.Upload{path: tmp_path, filename: filename, content_type: content_type}

    conn
    |> authed()
    |> post(~p"/v1/media/production/upload", %{"file" => upload})
    |> json_response(201)
    |> Map.fetch!("result")
  end

  defp facet_values(facets, field) do
    facets
    |> Map.get(field, [])
    |> Enum.map(& &1["value"])
  end

  defp upload_tagged(conn, filename, tags) do
    created =
      conn
      |> authed()
      |> post(~p"/v1/media/production/upload", %{"file" => png_upload(filename)})
      |> json_response(201)

    id = created["result"]["id"]

    if tags != [] do
      conn
      |> authed()
      |> patch(~p"/v1/media/production/#{id}", %{"tags" => tags})
    end

    created["result"]
  end

  defp cleanup(%{"id" => id, "path" => path}) do
    File.rm(Path.join(Media.upload_dir(), path))
    Media.Renditions.delete_for_file(id)
    Assets.delete_for_blob(id, "production")
  end

  defp search_page(conn, query) do
    conn
    |> get("/v1/media/production/search?" <> query)
    |> json_response(200)
    |> Map.fetch!("result")
  end

  # Every page a client gets by following `nextCursor` until there is none.
  defp walk(conn, query, cursor \\ nil, pages \\ []) do
    assert length(pages) < 10, "the walk did not end"

    page = search_page(conn, if(cursor, do: "#{query}&cursor=#{cursor}", else: query))
    pages = pages ++ [page]

    case page["nextCursor"] do
      nil -> pages
      next -> walk(conn, query, next, pages)
    end
  end

  defp page_shape(page), do: {length(page["hits"]), page["hasMore"]}
  defp hit_ids(page), do: Enum.map(page["hits"], & &1["id"])

  describe "GET /v1/media/:dataset/search" do
    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "returns hits with delivery URLs and facets", %{conn: conn} do
      hero = upload_tagged(conn, "hero-banner.png", ["hero", "homepage"])
      _other = upload_tagged(conn, "other-shot.png", ["archive"])

      resp =
        conn
        |> get(~p"/v1/media/production/search?facets=kind,tags&facet.tags=hero")
        |> json_response(200)

      assert resp["result"]["total"] >= 1
      hits = resp["result"]["hits"]
      assert is_list(hits)
      assert Enum.all?(hits, &(&1["thumbnailUrl"] =~ "/media/renditions/"))

      hero_hit = Enum.find(hits, &(&1["id"] == hero["id"]))
      assert hero_hit
      assert hero_hit["asset"]["tags"] == ["hero", "homepage"]

      assert is_map(resp["result"]["facets"])
      assert is_list(resp["result"]["facets"]["kind"])

      cleanup(hero)
      cleanup(_other)
    end

    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "q matches asset title with relevance sort", %{conn: conn} do
      created =
        conn
        |> authed()
        |> post(~p"/v1/media/production/upload", %{"file" => png_upload("mountain.png")})
        |> json_response(201)

      id = created["result"]["id"]

      conn
      |> authed()
      |> patch(~p"/v1/media/production/#{id}", %{"title" => "Alpine summit panorama"})

      resp =
        conn
        |> get(~p"/v1/media/production/search?q=Alpine&sort=relevance&facets=kind")
        |> json_response(200)

      assert Enum.any?(resp["result"]["hits"], &(&1["id"] == id))
      cleanup(created["result"])
    end

    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "q matches asset tags", %{conn: conn} do
      tagged = upload_tagged(conn, "tagged-search.png", ["campaign", "spring"])

      resp =
        conn
        |> get(~p"/v1/media/production/search?q=campaign&facets=kind")
        |> json_response(200)

      assert Enum.any?(resp["result"]["hits"], &(&1["id"] == tagged["id"]))
      cleanup(tagged)
    end

    test "kind filter via facet.kind selection", %{conn: conn} do
      png = upload_tagged(conn, "facet-kind.png", [])

      resp =
        conn
        |> get(~p"/v1/media/production/search?facet.kind=image&facets=kind")
        |> json_response(200)

      assert Enum.all?(resp["result"]["hits"], fn hit ->
               hit["asset"]["bp_asset_kind"] == "image"
             end)

      cleanup(png)
    end

    # Regression: a facet must be computed with ITS OWN filter removed so the
    # drill-down shows every option. When the filter arrives as a TOP-LEVEL opt
    # (`?kind=image`) instead of `facet.kind=`, the kind facet must NOT collapse
    # to just "image" — it should still report every kind, while the hits stay
    # filtered to image.
    # Plugins-off: the media plugin owns mediaAsset, its processing and the media routes
    @tag :requires_plugins
    test "top-level ?kind= does not collapse the kind facet", %{conn: conn} do
      image = upload_as(conn, "top-level-kind.png", "image/png")
      doc = upload_as(conn, "top-level-doc.pdf", "application/pdf")

      resp =
        conn
        |> get(~p"/v1/media/production/search?kind=image&facets=kind")
        |> json_response(200)

      # Hits stay filtered to image only.
      assert Enum.all?(resp["result"]["hits"], fn hit ->
               hit["asset"]["bp_asset_kind"] == "image"
             end)

      assert Enum.any?(resp["result"]["hits"], &(&1["id"] == image["id"]))
      refute Enum.any?(resp["result"]["hits"], &(&1["id"] == doc["id"]))

      # Facet reports ALL kinds (not collapsed to the selected "image").
      kinds = facet_values(resp["result"]["facets"], "kind")
      assert "image" in kinds
      assert "document" in kinds

      cleanup(image)
      cleanup(doc)
    end

    # Second field via a different top-level opt (`?type=` → :mime_type). The
    # mimeType facet must still enumerate every mime, not collapse to the
    # selected prefix.
    test "top-level ?type= does not collapse the mimeType facet", %{conn: conn} do
      image = upload_as(conn, "top-level-mime.png", "image/png")
      doc = upload_as(conn, "top-level-mime.pdf", "application/pdf")

      resp =
        conn
        |> get(~p"/v1/media/production/search?type=image&facets=mimeType")
        |> json_response(200)

      # Hits stay filtered to image/* only.
      assert Enum.any?(resp["result"]["hits"], &(&1["id"] == image["id"]))
      refute Enum.any?(resp["result"]["hits"], &(&1["id"] == doc["id"]))

      # Facet reports ALL mime types (not collapsed to "image/png").
      mimes = facet_values(resp["result"]["facets"], "mimeType")
      assert "image/png" in mimes
      assert "application/pdf" in mimes

      cleanup(image)
      cleanup(doc)
    end

    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "exact-limit last page reports hasMore:false with no dangling cursor",
         %{conn: conn} do
      # Upload exactly `limit` matching assets so the first page IS the last
      # page (total == limit). The old `length(files) >= limit` check
      # false-positived here — hasMore:true with a cursor onto an empty page.
      uploaded = for i <- 1..3, do: upload_tagged(conn, "boundary-#{i}.png", ["boundary"])

      resp =
        conn
        |> get(~p"/v1/media/production/search?facet.tags=boundary&limit=3")
        |> json_response(200)

      result = resp["result"]
      assert result["total"] == 3
      assert length(result["hits"]) == 3
      # Exact page boundary: no next page, so no dangling cursor.
      assert result["hasMore"] == false
      assert result["nextCursor"] == nil

      # Confirm the cursor genuinely points nowhere: were a client to follow it,
      # nothing more would come back. (Guard against a stale cursor being kept.)

      for u <- uploaded, do: cleanup(u)
    end

    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "a partial final page still paginates then stops", %{conn: conn} do
      # 3 matching assets, page size 2 → page one is full (hasMore:true, cursor),
      # page two is the remaining 1 (hasMore:false, no cursor). Default
      # created-desc sort matches the cursor WHERE clause direction.
      uploaded = for i <- 1..3, do: upload_tagged(conn, "page-#{i}.png", ["paged"])

      page1 =
        conn
        |> get(~p"/v1/media/production/search?facet.tags=paged&limit=2")
        |> json_response(200)
        |> Map.fetch!("result")

      assert page1["total"] == 3
      assert length(page1["hits"]) == 2
      assert page1["hasMore"] == true
      assert is_binary(page1["nextCursor"])

      page2 =
        conn
        |> get(
          ~p"/v1/media/production/search?facet.tags=paged&limit=2&cursor=#{page1["nextCursor"]}"
        )
        |> json_response(200)
        |> Map.fetch!("result")

      assert length(page2["hits"]) == 1
      assert page2["hasMore"] == false
      assert page2["nextCursor"] == nil

      # Both pages together cover exactly the 3 uploaded assets — no gaps, no
      # dupes across the cursor boundary.
      seen = MapSet.new(Enum.map(page1["hits"] ++ page2["hits"], & &1["id"]))
      assert seen == MapSet.new(Enum.map(uploaded, & &1["id"]))

      for u <- uploaded, do: cleanup(u)
    end

    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "a full last page reached by cursor ends the walk", %{conn: conn} do
      # 4 matching assets, page size 2: page two is full and is also the last.
      uploaded = for i <- 1..4, do: upload_tagged(conn, "even-#{i}.png", ["even"])

      pages = walk(conn, "facet.tags=even&limit=2")

      assert Enum.map(pages, &page_shape/1) == [{2, true}, {2, false}]
      assert Enum.map(pages, & &1["total"]) == [4, 4]
      assert List.last(pages)["nextCursor"] == nil

      seen = Enum.flat_map(pages, &hit_ids/1)
      assert Enum.sort(seen) == uploaded |> Enum.map(& &1["id"]) |> Enum.sort()

      # Without a cursor the same rows answer as they always did.
      assert page_shape(search_page(conn, "facet.tags=even&limit=2&offset=1")) == {2, true}
      assert page_shape(search_page(conn, "facet.tags=even&limit=2&offset=2")) == {2, false}

      for u <- uploaded, do: cleanup(u)
    end

    # Plugins-off: the media plugin (its mediaAsset document and schema back the /v1/media doors)
    @tag :requires_plugins
    test "rows with one shared timestamp, and a row the reader may not see, end the walk right",
         %{conn: conn} do
      uploaded = for i <- 1..5, do: upload_tagged(conn, "tied-#{i}.png", ["tied"])
      ids = uploaded |> Enum.map(& &1["id"]) |> Enum.sort()

      # One timestamp for all five, so only the id orders them.
      rows = from(m in MediaFile, where: m.id in ^ids)
      {5, _} = Repo.update_all(rows, set: [inserted_at: ~U[2026-01-01 00:00:00.000000Z]])

      # The lowest id is the last row of created-desc. Hiding it puts it right
      # after the last row an anonymous reader gets.
      [hidden | visible] = ids

      conn
      |> authed()
      |> patch(~p"/v1/media/production/#{hidden}", %{
        "tags" => ["tied"],
        "bp_visibility" => "private"
      })
      |> json_response(200)

      for {sort, expected} <- [
            {"created-desc", Enum.reverse(visible)},
            {"created-asc", visible}
          ] do
        pages = walk(conn, "facet.tags=tied&limit=2&sort=#{sort}")

        assert Enum.flat_map(pages, &hit_ids/1) == expected
        # The hidden row is in neither the total nor the promise of a next page.
        assert Enum.map(pages, &page_shape/1) == [{2, true}, {2, false}]
        assert Enum.map(pages, & &1["total"]) == [4, 4]
      end

      # A reader who may see it is told about the page it is on.
      pages = conn |> authed() |> walk("facet.tags=tied&limit=2")
      assert Enum.flat_map(pages, &hit_ids/1) == Enum.reverse(ids)
      assert Enum.map(pages, &page_shape/1) == [{2, true}, {2, true}, {1, false}]

      for u <- uploaded, do: cleanup(u)
    end
  end
end
