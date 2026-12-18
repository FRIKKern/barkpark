defmodule BarkparkWeb.DerivedControllerTest do
  @moduledoc """
  gh-23013 over HTTP: `GET …/v1/schemas/:dataset/:name/hook-runs` and
  `POST …/v1/schemas/:dataset/:name/recompute`, the two `bp schema` verbs.
  Same seat-admin gate as a schema write, and one workspace never sees
  another's runs.
  """
  use BarkparkWeb.ConnCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content}
  alias Barkpark.Content.Document
  alias Barkpark.Plugins.Capabilities
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  defp tenant!(role) do
    ws = create_workspace!()
    project = create_project!(ws)
    raw = "derived-#{System.unique_integer([:positive])}"
    {:ok, tok} = Auth.create_token(raw, "derived #{role}", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, tok.id, role, "api_token")
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "dvc_page",
          "title" => "Page",
          "visibility" => "public",
          "fields" => [
            %{"name" => "slug", "type" => "string"},
            %{"name" => "parent", "type" => "reference", "refType" => "dvc_page"},
            %{
              "name" => "urlPath",
              "type" => "string",
              "derived" => %{"kind" => "path", "from" => "slug", "via" => "parent"}
            }
          ]
        },
        @dataset,
        scope
      )

    %{raw: raw, scope: scope, base: "/w/#{ws.slug}/p/#{project.slug}/v1/schemas/#{@dataset}"}
  end

  defp req(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp publish!(id, attrs, scope) do
    {:ok, _} =
      Content.create_document(
        "dvc_page",
        Map.merge(%{"_id" => id, "title" => id}, attrs),
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document(id, "dvc_page", @dataset, scope)
  end

  defp drain, do: Oban.drain_queue(queue: :default, with_scheduled: true, with_recursion: true)

  test "hook-runs lists this workspace's runs, and recompute rebuilds the type" do
    a = tenant!("admin")
    b = tenant!("admin")
    publish!("home", %{"slug" => "hjem"}, a.scope)
    publish!("home", %{"slug" => "annet"}, b.scope)
    drain()

    runs = get(req(a.raw), "#{a.base}/dvc_page/hook-runs")
    assert runs.status == 200, runs.resp_body
    body = Jason.decode!(runs.resp_body)
    assert %{"type" => "dvc_page", "count" => 1, "runs" => [run]} = body
    assert %{"docId" => "home", "state" => "completed", "trigger" => "publish"} = run

    failed = get(req(a.raw), "#{a.base}/dvc_page/hook-runs?state=failed")
    assert %{"count" => 0, "runs" => []} = Jason.decode!(failed.resp_body)

    bad = get(req(a.raw), "#{a.base}/dvc_page/hook-runs?state=nope")
    assert bad.status == 422
    assert %{"error" => %{"code" => "validation_failed"}} = Jason.decode!(bad.resp_body)

    # Wipe A's stored value, then rebuild the whole type over HTTP.
    {:ok, %Document{} = doc} = Content.get_document("home", "dvc_page", @dataset, a.scope)

    doc
    |> Ecto.Changeset.change(content: Map.delete(doc.content, "urlPath"))
    |> Barkpark.Repo.update!()

    started = post(req(a.raw), "#{a.base}/dvc_page/recompute", "{}")
    assert started.status == 202, started.resp_body
    assert %{"jobId" => job_id, "documents" => 1} = Jason.decode!(started.resp_body)
    assert is_integer(job_id)
    drain()

    {:ok, %Document{content: content}} =
      Content.get_document("home", "dvc_page", @dataset, a.scope)

    assert content["urlPath"] == "/hjem"

    {:ok, %Document{content: theirs}} =
      Content.get_document("home", "dvc_page", @dataset, b.scope)

    assert theirs["urlPath"] == "/annet"

    # B sees only B's one publish run, never A's recompute.
    b_runs = Jason.decode!(get(req(b.raw), "#{b.base}/dvc_page/hook-runs").resp_body)
    assert %{"count" => 1, "runs" => [%{"trigger" => "publish"}]} = b_runs
  end

  test "recompute of a type with no derived rule is a 422 naming the fix" do
    a = tenant!("admin")

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "dvc_plain", "title" => "Plain", "visibility" => "public", "fields" => []},
        @dataset,
        a.scope
      )

    resp = post(req(a.raw), "#{a.base}/dvc_plain/recompute", "{}")
    assert resp.status == 422

    assert %{"error" => %{"code" => "validation_failed", "hint" => hint}} =
             Jason.decode!(resp.resp_body)

    assert hint =~ "bp schema apply"
  end

  test "a member without an admin seat is refused both verbs" do
    a = tenant!("member")
    assert get(req(a.raw), "#{a.base}/dvc_page/hook-runs").status == 403
    assert post(req(a.raw), "#{a.base}/dvc_page/recompute", "{}").status == 403
  end

  test "a token from another workspace cannot reach these routes" do
    a = tenant!("admin")
    b = tenant!("admin")
    assert get(req(b.raw), "#{a.base}/dvc_page/hook-runs").status in [401, 403, 404]
    assert post(req(b.raw), "#{a.base}/dvc_page/recompute", "{}").status in [401, 403, 404]
    assert all_enqueued(worker: Barkpark.Content.Derived.Worker, args: %{"mode" => "type"}) == []
  end

  test "both answers carry the keys the OpenAPI contract requires" do
    a = tenant!("admin")
    publish!("home", %{"slug" => "hjem"}, a.scope)
    drain()

    paths = Barkpark.Api.OpenApi.spec()["paths"]
    prefix = "/w/{workspace_slug}/p/{project_slug}/v1/schemas/{dataset}/{name}"

    runs_schema =
      get_in(paths, [
        prefix <> "/hook-runs",
        "get",
        "responses",
        "200",
        "content",
        "application/json",
        "schema"
      ])

    recompute_op = get_in(paths, [prefix <> "/recompute", "post"])

    recompute_schema =
      get_in(recompute_op, ["responses", "202", "content", "application/json", "schema"])

    refute Map.has_key?(recompute_op["responses"], "200")
    assert recompute_op["requestBody"]["required"] == false

    runs = Jason.decode!(get(req(a.raw), "#{a.base}/dvc_page/hook-runs").resp_body)
    assert Enum.sort(Map.keys(runs)) == Enum.sort(Map.keys(runs_schema["properties"]))
    [run] = runs["runs"]
    item = runs_schema["properties"]["runs"]["items"]
    assert Enum.sort(Map.keys(run)) == Enum.sort(Map.keys(item["properties"]))
    assert Enum.all?(item["required"], &Map.has_key?(run, &1))

    # No body at all is accepted, as the contract says.
    started = post(req(a.raw), "#{a.base}/dvc_page/recompute")
    assert started.status == 202, started.resp_body
    body = Jason.decode!(started.resp_body)
    assert Enum.sort(Map.keys(body)) == Enum.sort(recompute_schema["required"])
  end

  test "bp reaches both verbs through the capabilities manifest" do
    commands = Capabilities.manifest("admin")["commands"]
    ids = for %{"id" => id} <- commands, do: id
    assert "schema.hook-runs" in ids
    assert "schema.recompute" in ids

    recompute = Enum.find(commands, &(&1["id"] == "schema.recompute"))
    assert recompute["writes"] == true
    assert recompute["http"]["method"] == "POST"
    assert recompute["scoped_prefix"] == "/w/:workspace_slug/p/:project_slug"
  end
end
