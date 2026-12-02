defmodule BarkparkWeb.SanityHistoryControllerTest do
  @moduledoc """
  Sanity's history API, `GET …/v{apiVersion}/data/history/:dataset/documents/:ids`:
  a document as it was at `?revision=` or `?time=`.

  The story every test reads: `drafts.h1` is created (body "v1"), published
  (`h1`, which deletes the draft), then edited again as `drafts.h1` (body
  "v2"). `t0` is before any of it, `t1` after the create, `t2` after the
  publish.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "sanity_history_ds"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "sanity-history", name: "Sanity history"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "page",
          "title" => "Page",
          "visibility" => "public",
          "fields" => [
            %{"name" => "body", "type" => "string"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    reader = "sanity-history-read-#{System.unique_integer([:positive])}"
    admin = "sanity-history-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(reader, "history read", @dataset, ["read", "write"], ws.id)
    {:ok, _} = Auth.create_token(admin, "history admin", @dataset, ["admin"], ws.id)

    t0 = tick()

    {:ok, created} =
      Content.create_document(
        "page",
        %{"_id" => "h1", "title" => "One", "content" => %{"body" => "v1", "secret" => "s1"}},
        @dataset,
        scope
      )

    t1 = tick()
    {:ok, published} = Content.publish_document("h1", "page", @dataset, scope)
    t2 = tick()

    {:ok, edited} =
      Content.upsert_document(
        "page",
        %{"_id" => "h1", "title" => "Two", "content" => %{"body" => "v2", "secret" => "s2"}},
        @dataset,
        scope
      )

    {:ok,
     reader: reader,
     admin: admin,
     t0: t0,
     t1: t1,
     t2: t2,
     created: created,
     published: published,
     edited: edited}
  end

  # A moment strictly between two writes: revisions stamp `inserted_at` from
  # the clock, so a pause on each side keeps the order unambiguous.
  defp tick do
    Process.sleep(5)
    now = DateTime.utc_now()
    Process.sleep(5)
    now
  end

  defp history(token, ids, query) do
    path = "/w/sanity-history/p/site/v2025-02-19/data/history/#{@dataset}/documents/#{ids}"

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get(path <> "?" <> URI.encode_query(query))
  end

  defp documents(conn), do: json_response(conn, 200)["documents"]

  describe "?revision=" do
    test "answers the draft as it was at that revision", ctx do
      assert ctx.created.doc_id == "drafts.h1"

      assert [doc] = documents(history(ctx.reader, "drafts.h1", revision: ctx.created.rev))

      assert doc["_id"] == "drafts.h1"
      assert doc["_type"] == "page"
      assert doc["_rev"] == ctx.created.rev
      assert doc["body"] == "v1"
      assert doc["title"] == "One"
      assert is_binary(doc["_createdAt"]) and is_binary(doc["_updatedAt"])
      refute Map.has_key?(doc, "_draft")
      refute Map.has_key?(doc, "_publishedId")
    end

    test "several ids: only the id whose row the revision captured answers", ctx do
      assert [doc] = documents(history(ctx.reader, "h1,drafts.h1", revision: ctx.published.rev))

      assert doc["_id"] == "h1"
      assert doc["body"] == "v1"
    end

    test "an unknown revision leaves every id out", ctx do
      assert documents(history(ctx.reader, "h1,drafts.h1", revision: "no-such-rev")) == []
    end
  end

  describe "?time=" do
    test "answers the newest revision at or before the time", ctx do
      t1 = DateTime.to_iso8601(ctx.t1)
      assert [draft] = documents(history(ctx.reader, "drafts.h1", time: t1))
      assert draft["body"] == "v1"
      assert draft["_rev"] == ctx.created.rev

      now = DateTime.to_iso8601(DateTime.utc_now())
      assert [latest] = documents(history(ctx.reader, "drafts.h1", time: now))
      assert latest["body"] == "v2"
      assert latest["_rev"] == ctx.edited.rev
    end

    test "an id with no revision by then is left out", ctx do
      t0 = DateTime.to_iso8601(ctx.t0)
      assert documents(history(ctx.reader, "h1,drafts.h1", time: t0)) == []

      # Published at t2; the publish deleted the draft, so only `h1` stood then.
      t2 = DateTime.to_iso8601(ctx.t2)
      assert [doc] = documents(history(ctx.reader, "h1,drafts.h1", time: t2))
      assert doc["_id"] == "h1"
      assert doc["_rev"] == ctx.published.rev
    end

    test "a time that is not ISO 8601 answers 400", ctx do
      body = json_response(history(ctx.reader, "h1", time: "yesterday"), 400)
      assert body["error"]["code"] == "malformed"
      assert body["error"]["details"]["fields"] == ["time"]
    end

    test "neither revision nor time answers 400", ctx do
      body = json_response(history(ctx.reader, "h1", []), 400)
      assert body["error"]["code"] == "malformed"
    end
  end

  describe "field redaction" do
    test "a private field stays redacted for a caller who may not read it", ctx do
      assert [doc] = documents(history(ctx.reader, "drafts.h1", revision: ctx.created.rev))
      assert doc["body"] == "v1"
      refute Map.has_key?(doc, "secret")

      t2 = DateTime.to_iso8601(ctx.t2)
      assert [pub] = documents(history(ctx.reader, "h1", time: t2))
      refute Map.has_key?(pub, "secret")
    end

    test "an admin reads the private field", ctx do
      assert [doc] = documents(history(ctx.admin, "drafts.h1", revision: ctx.created.rev))
      assert doc["secret"] == "s1"
    end
  end
end
