defmodule BarkparkWeb.SanityHistoryControllerTest do
  @moduledoc """
  Sanity's history API: `GET /v<apiVersion>/data/history/<dataset>/documents/<ids>`
  answers each document as it was at `?revision=<_rev>` or `?time=<ISO 8601>`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @v "2025-02-19"

  # The draft is written at 10:00, published at 11:00 and edited again as a
  # draft at 12:00 (revision times are set below, so `?time=` is exact).
  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hist-ws-#{suffix}", name: "History"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "note",
          "title" => "Note",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "string"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    content = fn body -> %{"body" => body, "secret" => "S-" <> body} end

    {:ok, _} =
      Content.create_document(
        "note",
        %{"_id" => "n1", "title" => "One", "content" => content.("v1")},
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document("n1", "note", @dataset, scope)

    {:ok, _} =
      Content.upsert_document(
        "note",
        %{"_id" => "n1", "title" => "One", "content" => content.("v2")},
        @dataset,
        scope
      )

    revs =
      "n1"
      |> Content.list_revisions("note", @dataset, scope)
      |> Enum.reverse()

    revs
    |> Enum.with_index()
    |> Enum.each(fn {rev, i} ->
      at = DateTime.add(~U[2026-01-01 10:00:00.000000Z], i * 3600, :second)
      Repo.update_all(from(r in Revision, where: r.id == ^rev.id), set: [inserted_at: at])
    end)

    published = Enum.find(revs, &(&1.status == "published"))
    draft_v2 = List.last(revs)
    assert draft_v2.status != "published" and draft_v2.content["body"] == "v2"

    member = "hist-#{suffix}"
    {:ok, token} = Auth.create_token(member, "hist", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    admin = "hist-admin-#{suffix}"
    {:ok, admin_token} = Auth.create_token(admin, "hist admin", @dataset, ["admin"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, admin_token.id)

    {:ok,
     slug: ws.slug,
     member: member,
     admin: admin,
     published_rev: published.rev,
     draft_rev: draft_v2.rev}
  end

  defp history(ctx, ids, query, token \\ nil) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> (token || ctx.member))
    |> get("/w/#{ctx.slug}/p/default/v#{@v}/data/history/#{@dataset}/documents/#{ids}", query)
  end

  defp docs(conn), do: json_response(conn, 200)["documents"]

  test "the route rides the /v1/data/history pipeline" do
    info = fn path -> Phoenix.Router.route_info(BarkparkWeb.Router, "GET", path, "x") end

    sanity = info.("/w/a/p/b/v#{@v}/data/history/ds/documents/n1")
    assert sanity.plug == BarkparkWeb.SanityHistoryController
    assert sanity.pipe_through == info.("/w/a/p/b/v1/data/history/ds/note/n1").pipe_through
  end

  test "?revision= answers the published document as it was at that _rev", ctx do
    assert [doc] = docs(history(ctx, "n1", %{"revision" => ctx.published_rev}))

    assert doc["_id"] == "n1"
    assert doc["_type"] == "note"
    assert doc["_rev"] == ctx.published_rev
    assert doc["title"] == "One"
    assert doc["body"] == "v1"
    assert doc["_updatedAt"] == "2026-01-01T11:00:00.000000Z"
    assert doc["_createdAt"] == "2026-01-01T11:00:00.000000Z"
    refute Map.has_key?(doc, "_draft")
  end

  test "a drafts. id reads the draft's revision; the same _rev on the other id is left out",
       ctx do
    assert [doc] = docs(history(ctx, "drafts.n1", %{"revision" => ctx.draft_rev}))
    assert doc["_id"] == "drafts.n1"
    assert doc["body"] == "v2"
    assert doc["_createdAt"] == "2026-01-01T10:00:00.000000Z"
    assert doc["_updatedAt"] == "2026-01-01T12:00:00.000000Z"

    assert docs(history(ctx, "n1", %{"revision" => ctx.draft_rev})) == []
  end

  test "?time= answers the newest revision at or before it, for several ids", ctx do
    # 10:30: only the draft exists.
    assert [%{"_id" => "drafts.n1", "body" => "v1"}] =
             docs(history(ctx, "n1,drafts.n1", %{"time" => "2026-01-01T10:30:00Z"}))

    # 11:30: publishing removed the draft; the published row holds v1.
    assert [%{"_id" => "n1", "body" => "v1"}] =
             docs(history(ctx, "n1,drafts.n1", %{"time" => "2026-01-01T11:30:00Z"}))

    # 12:30: both rows, in the order asked.
    assert [%{"_id" => "drafts.n1", "body" => "v2"}, %{"_id" => "n1", "body" => "v1"}] =
             docs(history(ctx, "drafts.n1,n1", %{"time" => "2026-01-01T12:30:00+00:00"}))

    # Before the first write, and an id with no history at all: left out.
    assert docs(history(ctx, "n1,drafts.n1,nope", %{"time" => "2025-12-31T23:00:00Z"})) == []
  end

  test "a bad time, both params or neither is a 400", ctx do
    body = json_response(history(ctx, "n1", %{"time" => "yesterday"}), 400)
    assert body["error"]["code"] == "malformed"
    assert body["error"]["details"]["fields"] == ["time"]

    both = %{"time" => "2026-01-01T12:30:00Z", "revision" => ctx.draft_rev}
    assert history(ctx, "n1", both).status == 400
    assert history(ctx, "n1", %{}).status == 400
  end

  test "a private field stays redacted for a caller who may not read it", ctx do
    query = %{"time" => "2026-01-01T12:30:00Z"}

    assert [member_doc] = docs(history(ctx, "drafts.n1", query))
    assert member_doc["body"] == "v2"
    refute Map.has_key?(member_doc, "secret")

    assert [admin_doc] = docs(history(ctx, "drafts.n1", query, ctx.admin))
    assert admin_doc["secret"] == "S-v2"
  end
end
