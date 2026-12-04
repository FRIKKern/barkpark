defmodule BarkparkWeb.TransactionsControllerTest do
  @moduledoc """
  Sanity's transactions call,
  `GET …/v{apiVersion}/data/history/:dataset/transactions/:ids`: NDJSON, one
  line per revision, narrowed and shaped by Sanity's parameters, redacted for
  the caller.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.CallerContext

  @dataset "hist_tx_ds"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hist-tx", name: "History tx"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    schema = %{
      "name" => "note",
      "title" => "Note",
      "fields" => [
        %{"name" => "body", "type" => "string"},
        %{"name" => "secret", "type" => "string", "private" => true}
      ]
    }

    {:ok, _} = Content.upsert_schema(schema, @dataset, scope)

    for id <- ["n1", "n2"] do
      content = %{"body" => id, "secret" => "S-" <> id}
      attrs = %{"_id" => id, "title" => id, "content" => content}
      {:ok, _} = Content.create_document("note", attrs, @dataset, scope)
      {:ok, _} = Content.publish_document(id, "note", @dataset, scope)
    end

    again = %{"doc_id" => "n1", "title" => "n1 again", "content" => %{"body" => "again"}}
    {:ok, _} = Content.upsert_document("note", again, @dataset, scope)
    # A second publish: three published revisions across n1 and n2.
    {:ok, _} = Content.publish_document("n1", "note", @dataset, scope)

    reader = "hist-tx-read-#{System.unique_integer([:positive])}"
    admin = "hist-tx-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read"], ws.id)
    {:ok, _} = Auth.create_token(admin, "admin", @dataset, ["admin"], ws.id)
    {:ok, reader: reader, admin: admin, scope: scope}
  end

  defp call(token, ids, query \\ "") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/w/hist-tx/p/site/v2025-02-19/data/history/#{@dataset}/transactions/#{ids}#{query}")
  end

  defp lines(conn) do
    assert conn.status == 200
    assert [type | _] = get_resp_header(conn, "content-type")
    assert String.starts_with?(type, "application/x-ndjson")
    conn.resp_body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
  end

  defp doc(line), do: line["mutations"] |> hd() |> Map.fetch!("createOrReplace")

  test "two ids: one line per revision, oldest first, with time and author", %{reader: t} do
    lines = call(t, "n1,n2") |> lines()

    assert Enum.map(lines, & &1["documentIDs"]) |> Enum.uniq() |> Enum.sort() == [["n1"], ["n2"]]
    assert Enum.map(lines, & &1["timestamp"]) == Enum.sort(Enum.map(lines, & &1["timestamp"]))

    for line <- lines do
      assert is_binary(line["id"]) and is_binary(line["timestamp"])
      assert Map.has_key?(line, "author")
      assert doc(line)["_id"] == hd(line["documentIDs"])
      assert doc(line)["_type"] == "note"
    end
  end

  test "a drafts. id reads only the draft's revisions", %{reader: t} do
    lines = call(t, "drafts.n1") |> lines()

    assert length(lines) >= 2
    assert Enum.all?(lines, &(&1["documentIDs"] == ["drafts.n1"]))
    assert List.last(lines) |> doc() |> Map.fetch!("body") == "again"
  end

  test "a private field stays redacted for a reader and reaches an admin", ctx do
    for line <- call(ctx.reader, "n1,n2") |> lines() do
      assert is_binary(doc(line)["body"])
      refute Map.has_key?(doc(line), "secret")
    end

    assert call(ctx.admin, "n2") |> lines() |> Enum.all?(&(doc(&1)["secret"] == "S-n2"))
  end

  test "reverse, limit, excludeContent and the time window narrow and shape it", %{reader: t} do
    all = call(t, "n1,n2") |> lines()
    stamps = Enum.map(all, & &1["timestamp"])
    assert length(stamps) >= 3

    reversed = call(t, "n1,n2", "?reverse=true") |> lines()
    assert Enum.map(reversed, & &1["timestamp"]) == Enum.reverse(stamps)

    assert [one] = call(t, "n1,n2", "?limit=1") |> lines()
    assert one["timestamp"] == hd(stamps)

    bare = call(t, "n1,n2", "?excludeContent=true") |> lines()
    assert length(bare) == length(all)
    refute Enum.any?(bare, &Map.has_key?(&1, "mutations"))

    from = Enum.at(stamps, 1)
    windowed = call(t, "n1,n2", "?fromTime=#{URI.encode_www_form(from)}") |> lines()
    assert Enum.map(windowed, & &1["timestamp"]) == Enum.drop(stamps, 1)

    to = hd(stamps)
    assert [first] = call(t, "n1,n2", "?toTime=#{URI.encode_www_form(to)}") |> lines()
    assert first["timestamp"] == to

    assert [] == call(t, "n1,n2", "?fromTime=2999-01-01T00:00:00Z") |> lines()

    tx = Enum.at(all, 1)["id"]
    assert [_ | _] = from_tx = call(t, "n1,n2", "?fromTransaction=#{tx}") |> lines()
    assert Enum.all?(from_tx, &(&1["timestamp"] >= from))
  end

  test "an id with no readable document lists nothing", %{reader: t} do
    assert [] == call(t, "nope") |> lines()
    assert call(t, "n2,nope") |> lines() |> Enum.all?(&(&1["documentIDs"] == ["n2"]))
  end

  # Writes attributed to an API token id, as `/v1/data/mutate` stamps them.
  defp as(token_id, scope),
    do: [caller_context: %CallerContext{principal_type: :api_token, token_id: token_id}] ++ scope

  test "authors lists only those authors' revisions, before limit", %{reader: t, scope: scope} do
    attrs = %{"_id" => "w1", "title" => "w1", "content" => %{"body" => "a1"}}
    {:ok, _} = Content.create_document("note", attrs, @dataset, as("tok-a", scope))

    for {who, body} <- [{"tok-b", "b1"}, {"tok-a", "a2"}, {"tok-b", "b2"}] do
      edit = %{"doc_id" => "w1", "title" => "w1", "content" => %{"body" => body}}
      {:ok, _} = Content.upsert_document("note", edit, @dataset, as(who, scope))
    end

    all = call(t, "drafts.w1") |> lines()
    assert Enum.map(all, & &1["author"]) == ["tok-a", "tok-b", "tok-a", "tok-b"]

    only_a = call(t, "drafts.w1", "?authors=tok-a") |> lines()
    assert Enum.map(only_a, &doc(&1)["body"]) == ["a1", "a2"]
    assert Enum.all?(only_a, &(&1["author"] == "tok-a"))

    newest = call(t, "drafts.w1", "?authors=tok-a&reverse=true") |> lines()
    assert Enum.map(newest, &doc(&1)["body"]) == ["a2", "a1"]

    # limit counts matching rows: newest-first unfiltered would be b2.
    assert [one] = call(t, "drafts.w1", "?authors=tok-a&limit=1&reverse=true") |> lines()
    assert doc(one)["body"] == "a2"
    assert [first] = call(t, "drafts.w1", "?authors=tok-a&limit=1") |> lines()
    assert doc(first)["body"] == "a1"

    assert length(call(t, "drafts.w1", "?authors=tok-a,%20tok-b") |> lines()) == 4
    assert [] == call(t, "drafts.w1", "?authors=nobody") |> lines()
  end

  test "an empty or over-long authors list answers 400 naming authors", %{reader: t} do
    long = Enum.map_join(1..101, ",", &"u#{&1}")

    for query <- ["?authors=", "?authors=,%20", "?authors=" <> long] do
      conn = call(t, "n1", query)
      assert conn.status == 400
      error = Jason.decode!(conn.resp_body)["error"]
      assert error["code"] == "malformed"
      assert error["details"]["field"] == "authors"
    end
  end

  test "a bad time, a limit past 1,000 or too many ids answer 400", %{reader: t} do
    assert call(t, "n1", "?fromTime=yesterday").status == 400
    assert call(t, "n1", "?toTime=2026-13-01").status == 400
    assert call(t, "n1", "?limit=1001").status == 400
    assert call(t, "n1", "?limit=0").status == 400
    assert call(t, "n1", "?fromTransaction=nope").status == 400
    assert call(t, Enum.map_join(1..101, ",", &"d#{&1}")).status == 400
  end
end
