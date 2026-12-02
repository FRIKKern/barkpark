defmodule BarkparkWeb.SanityHistoryControllerTest do
  @moduledoc """
  Sanity's history API: `GET /v<apiVersion>/data/history/<dataset>/documents/<ids>`
  answers each document as it was at `?revision=<_rev>` or `?time=<ISO 8601>`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"
  @v "2025-02-19"

  # The draft is written (v1), published, then edited again as a draft (v2).
  # Revision history is append-only, so `?time=` reads the real write times.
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

    write = fn body ->
      content = %{"body" => body, "secret" => "S-" <> body}
      attrs = %{"doc_id" => "n1", "title" => "One", "content" => content}
      {:ok, _} = Content.upsert_document("note", attrs, @dataset, scope)
    end

    write.("v1")
    {:ok, _} = Content.publish_document("n1", "note", @dataset, scope)
    write.("v2")

    revs = "n1" |> Content.list_revisions("note", @dataset, scope) |> Enum.reverse()
    draft_v1 = Enum.find(revs, &(&1.status != "published"))
    published = Enum.find(revs, &(&1.status == "published"))
    draft_v2 = List.last(revs)

    assert draft_v1.content["body"] == "v1"
    assert published.content["body"] == "v1"
    assert draft_v2.status != "published" and draft_v2.content["body"] == "v2"
    assert DateTime.compare(draft_v1.inserted_at, published.inserted_at) == :lt
    assert DateTime.compare(published.inserted_at, draft_v2.inserted_at) == :lt

    member = "hist-#{suffix}"
    {:ok, _} = Auth.create_token(member, "hist", @dataset, ["read", "write"], ws.id)
    admin = "hist-admin-#{suffix}"
    {:ok, _} = Auth.create_token(admin, "hist admin", @dataset, ["admin"], ws.id)

    {:ok,
     slug: ws.slug,
     member: member,
     admin: admin,
     draft_v1: draft_v1,
     published: published,
     draft_v2: draft_v2}
  end

  defp iso(%DateTime{} = dt),
    do: dt |> DateTime.to_iso8601() |> String.replace_suffix("+00:00", "Z")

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
    pub = ctx.published
    assert [doc] = docs(history(ctx, "n1", %{"revision" => pub.rev}))

    assert doc["_id"] == "n1"
    assert doc["_type"] == "note"
    assert doc["_rev"] == pub.rev
    assert doc["title"] == "One"
    assert doc["body"] == "v1"
    assert doc["_createdAt"] == iso(pub.inserted_at)
    assert doc["_updatedAt"] == iso(pub.inserted_at)
    refute Map.has_key?(doc, "_draft")
  end

  test "a drafts. id reads the draft's revision; the same _rev on the other id is left out",
       ctx do
    v2 = ctx.draft_v2
    assert [doc] = docs(history(ctx, "drafts.n1", %{"revision" => v2.rev}))
    assert doc["_id"] == "drafts.n1"
    assert doc["body"] == "v2"
    assert doc["_createdAt"] == iso(ctx.draft_v1.inserted_at)
    assert doc["_updatedAt"] == iso(v2.inserted_at)

    assert docs(history(ctx, "n1", %{"revision" => v2.rev})) == []
  end

  test "?time= answers the newest revision at or before it, for several ids", ctx do
    # At the first write: only the draft exists.
    at_v1 = %{"time" => iso(ctx.draft_v1.inserted_at)}

    assert [%{"_id" => "drafts.n1", "body" => "v1"}] =
             docs(history(ctx, "n1,drafts.n1", at_v1))

    # At the publish: publishing removed the draft; the published row holds v1.
    at_pub = %{"time" => iso(ctx.published.inserted_at)}
    assert [%{"_id" => "n1", "body" => "v1"}] = docs(history(ctx, "n1,drafts.n1", at_pub))

    # After the second draft: both rows, in the order asked.
    later = ctx.draft_v2.inserted_at |> DateTime.add(1, :second) |> iso()
    at_v2 = %{"time" => String.replace_suffix(later, "Z", "+00:00")}

    assert [%{"_id" => "drafts.n1", "body" => "v2"}, %{"_id" => "n1", "body" => "v1"}] =
             docs(history(ctx, "drafts.n1,n1", at_v2))

    # Before the first write, and an id with no history at all: left out.
    before = ctx.draft_v1.inserted_at |> DateTime.add(-1, :second) |> iso()
    assert docs(history(ctx, "n1,drafts.n1,nope", %{"time" => before})) == []
  end

  test "a bad time, both params or neither is a 400", ctx do
    body = json_response(history(ctx, "n1", %{"time" => "yesterday"}), 400)
    assert body["error"]["code"] == "malformed"
    assert body["error"]["details"]["fields"] == ["time"]

    both = %{"time" => iso(ctx.draft_v2.inserted_at), "revision" => ctx.draft_v2.rev}
    assert history(ctx, "n1", both).status == 400
    assert history(ctx, "n1", %{}).status == 400
  end

  test "a private field stays redacted for a caller who may not read it", ctx do
    query = %{"revision" => ctx.draft_v2.rev}

    assert [member_doc] = docs(history(ctx, "drafts.n1", query))
    assert member_doc["body"] == "v2"
    refute Map.has_key?(member_doc, "secret")

    assert [admin_doc] = docs(history(ctx, "drafts.n1", query, ctx.admin))
    assert admin_doc["secret"] == "S-v2"
  end
end
