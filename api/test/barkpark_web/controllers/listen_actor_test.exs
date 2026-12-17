defmodule BarkparkWeb.ListenActorTest do
  @moduledoc """
  #36047 (task-70c74132354d2743): every listen `event: mutation` frame names
  the actor that made the write, from the server-derived `CallerContext`, as
  doc history does.

    * API TOKEN — a write over the HTTP mutate door with a member's app token:
      the frame's `actor` is `kind: "api_token"`, the token's id, and the label
      `GET …/history` shows for the same write. Live AND replay.
    * SIGNED-IN USER — kind and id, no `label`, and the user's email nowhere
      in the frame.
    * NO CALLER (a job/system write) — no `actor` key at all.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures, only: [register_user: 1]

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "listen_actor_ds"
  @base "/w/listen-actor/p/site/v2025-02-19/data"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "listen-actor", name: "Listen actor"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    owner = register_user("listen-actor-owner-#{System.unique_integer([:positive])}@example.com")
    # A member's app token acts as its owner, so the owner holds a seat.
    {:ok, _} = TenancyAuth.create_membership(ws.id, owner.id, "admin", "user")
    raw = "listen-actor-#{System.unique_integer([:positive])}"

    {:ok, token} =
      Auth.create_token(raw, "listen actor", @dataset, ["read", "write", "admin"], ws.id,
        owner_user_id: owner.id
      )

    %{raw: raw, token: token, owner: owner, scope: scope}
  end

  defp authed(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  defp stream(raw, headers \\ [], during) do
    task =
      Task.async(fn ->
        Enum.reduce(headers, authed(raw), fn {k, v}, c -> put_req_header(c, k, v) end)
        |> put_req_header("accept", "text/event-stream")
        |> get("#{@base}/listen/#{@dataset}")
      end)

    Process.sleep(300)
    during.()
    Process.sleep(300)
    send(task.pid, :retire)
    conn = Task.await(task, 5_000)

    conn.resp_body
    |> String.split("\n\n", trim: true)
    |> Enum.filter(&String.contains?(&1, "event: mutation"))
    |> Enum.map(fn block ->
      [_, data] = Regex.run(~r/^data: (.*)$/m, block)
      {block, Jason.decode!(data)}
    end)
  end

  defp mutate!(raw, id, title) do
    resp =
      post(
        authed(raw),
        "#{@base}/mutate/#{@dataset}",
        Jason.encode!(%{
          "mutations" => [
            %{"createOrReplace" => %{"_id" => id, "_type" => "post", "title" => title}}
          ]
        })
      )

    assert resp.status == 200, "mutate: #{resp.status} #{resp.resp_body}"
  end

  defp history(raw, id) do
    resp =
      get(
        authed(raw),
        "/w/listen-actor/p/site/v1/data/history/#{@dataset}/post/#{String.replace_prefix(id, "drafts.", "")}"
      )

    assert resp.status == 200, "history: #{resp.status} #{resp.resp_body}"
    Jason.decode!(resp.resp_body)["revisions"]
  end

  test "an API token write: the frame names the token as doc history does, live and replay",
       %{raw: raw, token: token, owner: owner} do
    id = "drafts.tok-#{System.unique_integer([:positive])}"

    [{_block, live}] = stream(raw, fn -> mutate!(raw, id, "By token") end)

    [rev] = history(raw, id)
    assert rev["actor_kind"] == "api_token"
    # Precondition: history names this token by its owner, so the label is real.
    assert rev["actor_label"] == owner.email

    assert live["documentId"] == id
    assert live["actor"] == %{"kind" => "api_token", "id" => token.id, "label" => owner.email}
    assert live["actor"]["id"] == rev["actor_id"]
    assert live["actor"]["label"] == rev["actor_label"]

    # The Last-Event-ID replay reads the same frame back.
    replayed =
      stream(raw, [{"last-event-id", to_string(live["eventId"] - 1)}], fn -> :ok end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.find(&(&1["eventId"] == live["eventId"]))

    assert replayed["actor"] == live["actor"]
  end

  test "a signed-in user's write: kind and id, never a label", %{raw: raw, scope: scope} do
    user = register_user("listen-actor-user-#{System.unique_integer([:positive])}@example.com")
    ctx = CallerContext.from_user(user.id, is_admin: true, load_grants: false)
    id = "drafts.usr-#{System.unique_integer([:positive])}"

    [{block, frame}] =
      stream(raw, fn ->
        {:ok, _} =
          Content.upsert_document(
            "post",
            %{"_id" => id, "title" => "By user"},
            @dataset,
            scope ++ CallerContext.to_opts(ctx)
          )
      end)

    assert frame["documentId"] == id
    assert frame["actor"] == %{"kind" => "user", "id" => user.id}
    refute block =~ user.email
  end

  test "a write with no caller (job/system): no actor key", %{raw: raw, scope: scope} do
    id = "drafts.sys-#{System.unique_integer([:positive])}"

    [{_block, frame}] =
      stream(raw, fn ->
        {:ok, _} =
          Content.upsert_document("post", %{"_id" => id, "title" => "By job"}, @dataset, scope)
      end)

    assert frame["documentId"] == id
    refute Map.has_key?(frame, "actor")
  end

  test "a preview-JWT listener never receives actor or owner email, live or replay",
       %{raw: raw, owner: owner} do
    prior = Application.get_env(:barkpark, :preview)

    Application.put_env(:barkpark, :preview,
      secret: "test-preview-secret-listen-actor-1234567890",
      ttl_seconds: 600,
      issuer: "barkpark"
    )

    on_exit(fn -> Application.put_env(:barkpark, :preview, prior || []) end)

    id = "drafts.prev-#{System.unique_integer([:positive])}"

    mint_jwt = fn ->
      mint_resp =
        post(
          authed(raw),
          "/w/listen-actor/p/site/v1/preview-tokens",
          Jason.encode!(%{"dataset" => @dataset})
        )

      assert mint_resp.status == 201, "mint: #{mint_resp.status} #{mint_resp.resp_body}"
      Jason.decode!(mint_resp.resp_body)["token"]
    end

    preview_stream = fn headers, during ->
      jwt = mint_jwt.()

      task =
        Task.async(fn ->
          Enum.reduce(headers, scoped_conn(), fn {k, v}, c -> put_req_header(c, k, v) end)
          |> put_req_header("authorization", "Preview " <> jwt)
          |> put_req_header("accept", "text/event-stream")
          |> get("/w/listen-actor/p/site/v1/preview/listen/#{@dataset}")
        end)

      Process.sleep(300)
      during.()
      Process.sleep(300)
      send(task.pid, :retire)
      conn = Task.await(task, 5_000)
      assert conn.status == 200, "preview listen: #{conn.status} #{conn.resp_body}"

      conn.resp_body
      |> String.split("\n\n", trim: true)
      |> Enum.filter(&String.contains?(&1, "event: mutation"))
      |> Enum.map(fn block ->
        [_, data] = Regex.run(~r/^data: (.*)$/m, block)
        {block, Jason.decode!(data)}
      end)
    end

    [{live_block, live}] = preview_stream.([], fn -> mutate!(raw, id, "By token") end)
    assert live["documentId"] == id
    refute Map.has_key?(live, "actor")
    refute live_block =~ owner.email

    [{replay_block, replayed}] =
      preview_stream.([{"last-event-id", to_string(live["eventId"] - 1)}], fn -> :ok end)
      |> Enum.filter(fn {_b, d} -> d["eventId"] == live["eventId"] end)

    refute Map.has_key?(replayed, "actor")
    refute replay_block =~ owner.email
  end
end
