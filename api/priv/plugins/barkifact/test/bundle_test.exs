defmodule Barkpark.Plugins.Barkifact.BundleTest do
  @moduledoc """
  #36382 / #36389 item 2: a workspace bundle carries Barkifact files.

  Barkifact bytes live in the blobstore with no `media_files` row, and the
  bundle's blob sidecar (`bp cloud workspace export|import --with-blobs`)
  read only `media_files`, so a page moved between instances lost every
  asset-backed file. These tests drive what the CLI does: export, fetch every
  key the manifest's `blobs` names from the workspace blob route, lose the
  source, import, push the bytes back, then read the page files.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: publishes and reads through Barkifact's routes.
  @moduletag :requires_plugins

  use Oban.Testing, repo: Barkpark.Repo

  alias Barkpark.{Auth, Tenancy}
  alias Barkpark.Plugins.Barkifact.PurgeJob
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.Archive

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, create_project!: 1]
  import Barkpark.Plugins.Barkifact.WebHelpers, only: [read_file_response: 1]

  @png <<137, 80, 78, 71, 13, 10, 26, 10, 0, 255, 1, 2>>
  @big_text String.duplicate("Barkifact ø ", 8_000)

  setup do
    dir = Path.join(System.tmp_dir!(), "barkifact-bundle-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)

    on_exit(fn ->
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
    end)

    workspace(dir)
  end

  test "export, import and the blob sidecar give a page the same files and bytes", ctx do
    v1 =
      publish(ctx, [
        binary("img/dot.png", @png, "image/png"),
        text("notes/long.txt", @big_text, "text/plain"),
        text("small.css", "body{color:red}", "text/css")
      ])

    v2 = update(ctx, v1, [binary("img/dot.png", @png <> @png, "image/png")])

    before = %{
      current: read(ctx, v2, "img/dot.png"),
      old_png: read_revision(ctx, v1, "img/dot.png"),
      old_text: read_revision(ctx, v1, "notes/long.txt"),
      old_css: read_revision(ctx, v1, "small.css")
    }

    assert before.current["base64"] == Base.encode64(@png <> @png)
    assert before.old_text["text"] == @big_text

    {:ok, bundle} = WorkspaceBundle.export(ctx.workspace.id)
    {manifest, _dumps} = Archive.unpack(bundle)

    # Every asset of every kept revision is listed, under this dataset.
    keys = Enum.map(manifest["blobs"] || [], & &1["key"])
    assert length(keys) == 3
    assert Enum.sort(keys) == Enum.sort(blobs(ctx))
    assert Enum.all?(manifest["blobs"], &is_integer(&1["size"]))

    sidecar = Map.new(keys, &{&1, fetch_blob(ctx, &1)})

    for %{"key" => key, "size" => size} <- manifest["blobs"],
        do: assert(byte_size(sidecar[key]) == size)

    # The source goes away, its blobs with it.
    assert {:ok, _} = Tenancy.delete_workspace(ctx.workspace)

    for job <- all_enqueued(worker: PurgeJob),
        do: assert(:ok = perform_job(PurgeJob, job.args))

    assert blobs(ctx) == []

    # `:merge`: the teardown keeps the workspace's audit trail, which a
    # clean-mode import would collide with. A fresh instance has none.
    assert {:ok, _stats} = WorkspaceBundle.import_bundle(bundle, mode: :merge)
    for {key, bytes} <- sidecar, do: assert(push_blob(ctx, key, bytes).status == 200)

    assert read(ctx, v2, "img/dot.png") == before.current
    assert read_revision(ctx, v1, "img/dot.png") == before.old_png
    assert read_revision(ctx, v1, "notes/long.txt") == before.old_text
    assert read_revision(ctx, v1, "small.css") == before.old_css
    assert before.old_png["contentType"] == "image/png"
  end

  test "the blob route serves a workspace only its own Barkifact keys, as an inert download",
       ctx do
    receipt = publish(ctx, [binary("img/dot.png", @png, "image/png")])
    [key] = blobs(ctx)

    conn = request(:get, blob_path(ctx, key), ctx.token)
    assert conn.status == 200
    assert conn.resp_body == @png
    assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
    assert get_resp_header(conn, "content-disposition") == ["attachment"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert ["default-src 'none'; sandbox"] = get_resp_header(conn, "content-security-policy")

    other = workspace(ctx.dir)

    # Another workspace's admin, naming its own slug, cannot read the key…
    assert request(:get, blob_path(other, key), other.token).status == 404
    # …nor overwrite it, and the bytes stay the owner's.
    assert push_blob(other, key, "squat").status == 404
    # …nor under another spelling of it, nor at the dataset's folder.
    assert push_blob(other, "B" <> binary_part(key, 1, byte_size(key) - 1), "squat").status ==
             404

    assert push_blob(other, String.upcase(key), "squat").status == 404
    assert push_blob(other, "barkifact/" <> ctx.dataset.id, "squat").status == 404
    assert push_blob(other, "barkifact", "squat").status == 404
    assert read(ctx, receipt, "img/dot.png")["base64"] == Base.encode64(@png)

    # A key under a dataset no workspace owns is refused too.
    stray = "barkifact/#{Ecto.UUID.generate()}/" <> String.duplicate("a", 32)
    assert push_blob(ctx, stray, "bytes").status == 404
    assert request(:get, blob_path(ctx, stray), ctx.token).status == 404

    # Media keys keep their delivery route; this one serves none.
    assert request(:get, blob_path(ctx, "2026/01/x.png"), ctx.token).status == 404
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp workspace(dir) do
    workspace = create_workspace!()
    project = create_project!(workspace)
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "production", name: "Production"})

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(workspace.id, %{"barkifact" => %{"enabled" => true}})

    raw = "barkifact-bundle-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "bundle", "production", ~w(read write admin), nil)
    {:ok, _} = TenancyAuth.create_membership(workspace.id, token.id, "owner", "api_token")

    %{
      workspace: workspace,
      dataset: dataset,
      dir: dir,
      token: raw,
      root: "/w/#{workspace.slug}/p/#{project.slug}/v1/barkifacts"
    }
  end

  defp publish(ctx, files) do
    request(:post, ctx.root, ctx.token, %{"entry" => "<title>Moved</title>", "files" => files})
    |> json_response(201)
  end

  defp update(ctx, receipt, files) do
    request(:put, ctx.root <> "/" <> receipt["id"], ctx.token, %{
      "files" => files,
      "ifRev" => receipt["rev"]
    })
    |> json_response(200)
  end

  defp read(ctx, receipt, path) do
    query = URI.encode_query(%{"path" => path})

    request(:get, ctx.root <> "/" <> receipt["id"] <> "?" <> query, ctx.token)
    |> read_file_response()
  end

  defp read_revision(ctx, receipt, path) do
    url = ctx.root <> "/" <> receipt["id"] <> "/revisions/#{receipt["rev"]}/files/" <> path
    request(:get, url, ctx.token) |> read_file_response()
  end

  defp blob_path(ctx, key), do: "/api/workspaces/#{ctx.workspace.slug}/media/blob/" <> key

  defp fetch_blob(ctx, key) do
    conn = request(:get, blob_path(ctx, key), ctx.token)
    assert conn.status == 200
    conn.resp_body
  end

  defp push_blob(ctx, key, bytes) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/octet-stream")
    |> dispatch(BarkparkWeb.Endpoint, :put, blob_path(ctx, key), bytes)
  end

  defp blobs(ctx) do
    Path.wildcard(Path.join([ctx.dir, "barkifact", ctx.dataset.id, "**"]))
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, ctx.dir))
  end

  defp text(path, body, type),
    do: %{"path" => path, "contentType" => type, "size" => byte_size(body), "text" => body}

  defp binary(path, bytes, type),
    do: %{
      "path" => path,
      "contentType" => type,
      "size" => byte_size(bytes),
      "base64" => Base.encode64(bytes)
    }

  defp request(method, path, token, attrs \\ %{}) do
    conn =
      scoped_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer " <> token)

    if method in [:post, :put] do
      conn
      |> put_req_header("content-type", "application/json")
      |> dispatch(BarkparkWeb.Endpoint, method, path, Jason.encode!(attrs))
    else
      dispatch(conn, BarkparkWeb.Endpoint, method, path)
    end
  end
end
