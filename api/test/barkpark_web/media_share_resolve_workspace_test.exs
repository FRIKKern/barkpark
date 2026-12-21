defmodule BarkparkWeb.MediaShareResolveWorkspaceTest do
  @moduledoc """
  Which folder a share token resolves to when two workspaces use the same
  dataset name (#36425, item 2).

  `Share.resolve/2` filtered by dataset and token only. Two paths crossed
  workspaces:

    * the scoped mirror `/w/:ws/p/:project/v1/media/:dataset/share/:token`
      served workspace A's folder under workspace B's URL; and
    * a dataset exported from A and imported into B kept every folder's
      `content.shareLink` verbatim, so one token named a folder in each
      workspace and resolve served whichever row Postgres returned first.
      An import no longer writes the link (#36444,
      `media_share_import_drop_test.exs`); copies made before that still
      hold it, and resolve refuses them.

  Every refusal must look exactly like an unknown token.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Media.Storage.Share
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle

  @type_name "mediaCollection"

  setup do
    ws_a = create_workspace!()
    proj_a = create_project!(ws_a)
    ws_b = create_workspace!()
    proj_b = create_project!(ws_b)
    dataset = "shared-#{System.unique_integer([:positive])}"

    # The scoped mirror admits members only. One read token seated in both
    # workspaces stands for a person who belongs to each.
    raw = "member-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "member-#{raw}", dataset, ["read"])

    for ws <- [ws_a, ws_b] do
      {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "member", "api_token")
    end

    %{
      dataset: dataset,
      member: raw,
      a: %{ws: ws_a, proj: proj_a, scope: [workspace_id: ws_a.id, project_id: proj_a.id]},
      b: %{ws: ws_b, proj: proj_b, scope: [workspace_id: ws_b.id, project_id: proj_b.id]}
    }
  end

  test "a token resolves under its own workspace's URL; another workspace's URL answers like an unknown token",
       %{dataset: ds, a: a, b: b, member: member} do
    token = shared_folder!(a, ds, "folder-a")
    unknown = unknown_token()

    assert %{"result" => %{"collection" => %{"id" => "folder-a"}}} =
             json_response(share_get(flat(ds, token)), 200)

    assert %{"result" => %{"collection" => %{"id" => "folder-a"}}} =
             json_response(member_get(member, scoped(a, ds, token)), 200)

    foreign = member_get(member, scoped(b, ds, token))
    assert foreign.status == 404
    assert same_answer?(foreign, member_get(member, scoped(b, ds, unknown)))

    assert {:ok, %{doc_id: "folder-a"}} = Share.resolve(token, ds, workspace_id: a.ws.id)
    assert {:error, :not_found} = Share.resolve(token, ds, workspace_id: b.ws.id)

    # A revoked link still answers 410 at home, and 404 elsewhere: the foreign
    # URL cannot tell a revoked token from one that never existed.
    assert {:ok, _} = Share.revoke("folder-a", ds, a.scope)
    assert member_get(member, scoped(a, ds, token)).status == 410

    revoked_foreign = member_get(member, scoped(b, ds, token))
    assert revoked_foreign.status == 404
    assert same_answer?(revoked_foreign, member_get(member, scoped(b, ds, unknown)))
  end

  test "a token a copy carries from before #36444 resolves in no workspace",
       %{dataset: ds, a: a, b: b, member: member} do
    token = shared_folder!(a, ds, "folder-a")

    {:ok, bundle} = WorkspaceBundle.export(a.ws.id, dataset: ds)

    {:ok, _stats} =
      WorkspaceBundle.import_bundle(bundle,
        into_dataset: [workspace_id: b.ws.id, project_id: b.proj.id, slug: ds]
      )

    # The import drops the link now; put it back as an older copy kept it.
    assert token_holders(ds, token) == [a.ws.id]
    plant_link!(b.ws.id, ds, a.ws.id)
    assert token_holders(ds, token) == Enum.sort([a.ws.id, b.ws.id])

    unknown = unknown_token()
    assert {:error, :not_found} = Share.resolve(token, ds)

    flat_conn = share_get(flat(ds, token))
    assert flat_conn.status == 404
    assert same_answer?(flat_conn, share_get(flat(ds, unknown)))

    for side <- [a, b] do
      conn = member_get(member, scoped(side, ds, token))
      assert conn.status == 404, "#{side.ws.slug} answered #{conn.status}"
      assert same_answer?(conn, member_get(member, scoped(side, ds, unknown)))
    end

    # Rotating the link in A mints a token only A's folder carries again.
    assert {:ok, %{token: fresh}} = Share.create("folder-a", ds, a.scope)
    assert {:ok, %{doc_id: "folder-a", workspace_id: ws_a_id}} = Share.resolve(fresh, ds)
    assert ws_a_id == a.ws.id
  end

  defp shared_folder!(%{scope: scope}, ds, id) do
    attrs = %{"doc_id" => id, "title" => "Folder", "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.create_document(@type_name, attrs, ds, scope)
    assert {:ok, _} = Content.publish_document(id, @type_name, ds, scope)
    assert {:ok, %{token: token}} = Share.create(id, ds, scope)
    token
  end

  defp plant_link!(ws_id, ds, from_ws_id) do
    Repo.query!(
      "UPDATE documents d SET content = d.content || jsonb_build_object('shareLink', s.link) " <>
        "FROM (SELECT content->'shareLink' AS link FROM documents " <>
        "WHERE workspace_id = $3::text::uuid AND dataset = $2 AND type = $4 AND doc_id = 'folder-a') s " <>
        "WHERE d.workspace_id = $1::text::uuid AND d.dataset = $2 AND d.type = $4",
      [ws_id, ds, from_ws_id, @type_name]
    )
  end

  defp token_holders(ds, token) do
    Repo.query!(
      "SELECT DISTINCT workspace_id::text FROM documents " <>
        "WHERE dataset = $1 AND type = $2 AND content->'shareLink'->>'token' = $3",
      [ds, @type_name, token]
    ).rows
    |> List.flatten()
    |> Enum.sort()
  end

  defp unknown_token, do: :crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false)

  defp flat(ds, token), do: "/v1/media/#{ds}/share/#{token}"

  defp scoped(%{ws: ws, proj: proj}, ds, token),
    do: "/w/#{ws.slug}/p/#{proj.slug}/v1/media/#{ds}/share/#{token}"

  defp share_get(url), do: scoped_conn() |> get(url)

  defp member_get(raw, url),
    do: scoped_conn() |> put_req_header("authorization", "Bearer #{raw}") |> get(url)

  # Status and body alike, minus the per-request id.
  defp same_answer?(conn, other) do
    conn.status == other.status and strip(conn) == strip(other)
  end

  defp strip(conn) do
    conn.resp_body
    |> Jason.decode!()
    |> drop_request_ids()
  end

  defp drop_request_ids(%{} = map) do
    map
    |> Map.drop(["requestId", "request_id", "traceId"])
    |> Map.new(fn {k, v} -> {k, drop_request_ids(v)} end)
  end

  defp drop_request_ids(list) when is_list(list), do: Enum.map(list, &drop_request_ids/1)
  defp drop_request_ids(other), do: other
end
