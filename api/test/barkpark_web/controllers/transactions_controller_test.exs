defmodule BarkparkWeb.TransactionsControllerTest do
  @moduledoc """
  Sanity's transactions read, `GET …/v{apiVersion}/data/history/:dataset/transactions/:ids`:
  one NDJSON line per revision of the named documents, narrowed and shaped by
  `fromTime`, `toTime`, `limit`, `reverse` and `excludeContent`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.CallerContext

  @dataset "history_tx_ds"
  @path "/w/history-tx/p/site/v2025-02-19/data/history/#{@dataset}/transactions/"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "history-tx", name: "History transactions"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    fields = [
      %{"name" => "title", "type" => "string"},
      %{"name" => "secret", "type" => "string", "private" => true}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "post", "visibility" => "public", "fields" => fields},
        @dataset,
        scope
      )

    # Every write below is made by one user, so each revision names its author.
    ada = %CallerContext{principal_type: :user, user_id: "u-ada", is_admin: true}
    as_ada = scope ++ [caller_context: ada]

    for {id, title, secret} <- [{"p1", "One", "s1"}, {"p2", "Two", "s2"}] do
      doc = %{"_id" => id, "title" => title, "secret" => secret}
      {:ok, _} = Content.upsert_document("post", doc, @dataset, as_ada)
      {:ok, _} = Content.publish_document(id, "post", @dataset, as_ada)
    end

    admin = "history-tx-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "admin", @dataset, ["admin"], ws.id)
    reader = "history-tx-read-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read"], ws.id)

    %{admin: admin, reader: reader, scope: scope}
  end

  defp read(token, ids, query \\ %{}) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get(@path <> ids, query)
  end

  defp lines(conn) do
    assert conn.status == 200
    assert [type | _] = get_resp_header(conn, "content-type")
    assert type =~ "application/x-ndjson"
    conn.resp_body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
  end

  defp doc_ids(lines), do: Enum.map(lines, & &1["documentIDs"])

  test "two ids stream one line per revision, oldest first, with time, author and the document",
       %{admin: admin, scope: scope} do
    [one, two] = lines(read(admin, "p1,p2"))

    assert doc_ids([one, two]) == [["p1"], ["p2"]]
    {:ok, p1} = Content.get_document("p1", "post", @dataset, scope)
    assert one["id"] == p1.rev
    assert one["author"] == "u-ada"
    assert {:ok, _, 0} = DateTime.from_iso8601(one["timestamp"])

    assert [%{"createOrReplace" => doc}] = one["mutations"]
    assert doc["_id"] == "p1"
    assert doc["_type"] == "post"
    assert doc["_rev"] == p1.rev
    assert doc["title"] == "One"
    assert doc["secret"] == "s1"
    refute Map.has_key?(doc, "_createdAt")
  end

  test "a drafts. id reads the draft's revisions", %{admin: admin} do
    [draft, published] = lines(read(admin, "drafts.p1,p2"))

    assert doc_ids([draft, published]) == [["drafts.p1"], ["p2"]]
    assert [%{"createOrReplace" => doc}] = draft["mutations"]
    assert {doc["_id"], doc["title"]} == {"drafts.p1", "One"}
  end

  test "reverse, limit, fromTime, toTime and excludeContent narrow and shape the stream",
       %{admin: admin} do
    [one, two] = lines(read(admin, "p1,p2"))

    assert doc_ids(lines(read(admin, "p1,p2", %{"reverse" => "true"}))) == [["p2"], ["p1"]]

    assert doc_ids(lines(read(admin, "p1,p2", %{"reverse" => "true", "limit" => "1"}))) ==
             [["p2"]]

    assert doc_ids(lines(read(admin, "p1,p2", %{"fromTime" => two["timestamp"]}))) == [["p2"]]
    assert doc_ids(lines(read(admin, "p1,p2", %{"toTime" => one["timestamp"]}))) == [["p1"]]

    bare = lines(read(admin, "p1,p2", %{"excludeContent" => "true"}))
    assert doc_ids(bare) == [["p1"], ["p2"]]
    assert Enum.all?(bare, &(not Map.has_key?(&1, "mutations") and is_binary(&1["id"])))
  end

  test "a field the caller may not read stays redacted", %{reader: reader} do
    [one, _two] = lines(read(reader, "p1,p2"))

    assert [%{"createOrReplace" => doc}] = one["mutations"]
    assert doc["title"] == "One"
    refute Map.has_key?(doc, "secret")
  end

  test "a bad time, a limit past 1,000, too many ids or a transaction bound answer 400",
       %{admin: admin} do
    too_many = Enum.map_join(1..101, ",", &"d#{&1}")

    for {ids, query} <- [
          {"p1", %{"fromTime" => "yesterday"}},
          {"p1", %{"toTime" => "2026-13-01T00:00:00Z"}},
          {"p1", %{"limit" => "1001"}},
          {"p1", %{"limit" => "ten"}},
          {too_many, %{}},
          {"p1", %{"fromTransaction" => "abc"}}
        ] do
      conn = read(admin, ids, query)
      assert conn.status == 400, "expected 400 for #{inspect(query)}"
      assert Jason.decode!(conn.resp_body)["error"]["code"] == "malformed"
    end
  end

  test "a page's cursor reads on from its last row", %{scope: scope} do
    opts = [limit: 1, workspace_id: scope[:workspace_id], project_id: scope[:project_id]]

    {[first], cursor} = Content.transactions_page(["p1", "p2"], @dataset, opts)
    {[second], _} = Content.transactions_page(["p1", "p2"], @dataset, [after: cursor] ++ opts)

    assert {first.doc_id, second.doc_id} == {"p1", "p2"}
  end
end
