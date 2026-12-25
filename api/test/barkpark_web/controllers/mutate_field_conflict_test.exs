defmodule BarkparkWeb.MutateFieldConflictTest do
  @moduledoc """
  task-826d977bfd0a6ad8 — two editors read the same rev and patch the same
  field. The second patch, sent with `ifRevisionID` and `"fence": "fields"`,
  is refused with 422 `field_conflict`, and `details.fields` names the field
  (decision record 0022). The first editor's value stays. A patch of another
  field applies on top. The whole-document fence keeps its 412, and so does a
  fields-fenced patch whose `ifRevisionID` has no snapshot left to compare
  against. The real-connection race is
  test/barkpark/content/field_conflict_race_test.exs.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, Repo}

  @dataset "test"
  @type_name "conflictpost"

  setup %{conn: conn} do
    # This test's own token: a shared one queues the async files (gh-36553).
    token = "field-conflict-#{System.unique_integer([:positive])}"

    Barkpark.Auth.create_token(
      token,
      "dev",
      @dataset,
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    conn = put_req_header(conn, "authorization", "Bearer " <> token)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Conflict post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "excerpt", "type" => "string"}
          ]
        },
        @dataset
      )

    id = "fc-#{System.unique_integer([:positive])}"

    resp =
      mutate(conn, [
        %{
          "createOrReplace" => %{
            "_id" => "drafts." <> id,
            "_type" => @type_name,
            "title" => "Base title",
            "excerpt" => "Base excerpt"
          }
        }
      ])

    assert resp.status == 200, resp.resp_body
    {:ok, conn: conn, id: id, r0: get!(conn, id)["_rev"]}
  end

  defp mutate(conn, mutations, headers \\ []) do
    headers
    |> Enum.reduce(conn, fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp fpatch(id, set, extra \\ %{}),
    do: %{"patch" => Map.merge(%{"id" => id, "type" => @type_name, "set" => set}, extra)}

  defp get!(conn, id) do
    resp = get(conn, "/v1/data/doc/#{@dataset}/#{@type_name}/drafts.#{id}")

    assert resp.status == 200, resp.resp_body
    body = Jason.decode!(resp.resp_body)
    body["result"]
  end

  defp error(resp), do: Jason.decode!(resp.resp_body)["error"]

  test "the second editor of the same field gets 422 field_conflict naming it; the first value stays",
       %{conn: conn, id: id, r0: r0} do
    a = mutate(conn, [fpatch(id, %{"title" => "A's title"}, %{"ifRevisionID" => r0})])
    assert a.status == 200, a.resp_body
    r1 = get!(conn, id)["_rev"]
    refute r1 == r0

    b =
      mutate(conn, [
        fpatch(id, %{"title" => "B's title"}, %{"ifRevisionID" => r0, "fence" => "fields"})
      ])

    assert b.status == 422, b.resp_body
    err = error(b)
    assert err["code"] == "field_conflict"
    assert err["details"]["fields"] == ["title"]
    assert err["details"]["expected"] == r0
    assert err["details"]["actual"] == r1
    assert err["details"]["id"] == "drafts." <> id
    assert err["details"]["index"] == 0
    assert err["message"] =~ "title"
    assert is_binary(err["hint"])

    doc = get!(conn, id)
    assert doc["title"] == "A's title"
    assert doc["_rev"] == r1
  end

  test "the second editor of a different field applies on top and both values stay",
       %{conn: conn, id: id, r0: r0} do
    a = mutate(conn, [fpatch(id, %{"title" => "A's title"}, %{"ifRevisionID" => r0})])
    assert a.status == 200, a.resp_body

    b =
      mutate(conn, [
        fpatch(id, %{"excerpt" => "B's excerpt"}, %{"ifRevisionID" => r0, "fence" => "fields"})
      ])

    assert b.status == 200, b.resp_body

    doc = get!(conn, id)
    assert doc["title"] == "A's title"
    assert doc["excerpt"] == "B's excerpt"
  end

  test "without the fence the stale patch keeps its 412 precondition_failed",
       %{conn: conn, id: id, r0: r0} do
    a = mutate(conn, [fpatch(id, %{"title" => "A's title"}, %{"ifRevisionID" => r0})])
    assert a.status == 200, a.resp_body

    b = mutate(conn, [fpatch(id, %{"title" => "B's title"}, %{"ifRevisionID" => r0})])
    assert b.status == 412, b.resp_body
    assert error(b)["code"] == "precondition_failed"
    refute Map.has_key?(error(b)["details"], "fields")
    assert get!(conn, id)["title"] == "A's title"
  end

  test "an ifRevisionID whose snapshot is gone stays 412 under the fence, for any field",
       %{conn: conn, id: id, r0: r0} do
    a = mutate(conn, [fpatch(id, %{"title" => "A's title"}, %{"ifRevisionID" => r0})])
    assert a.status == 200, a.resp_body

    # History pruned: the snapshot the field fence compares against is gone.
    # `revisions` is append-only by trigger; the trigger is off for this one
    # statement only.
    Repo.query!("SET LOCAL session_replication_role = replica")
    Repo.query!("DELETE FROM revisions WHERE rev = $1", [r0])
    Repo.query!("SET LOCAL session_replication_role = origin")

    for set <- [%{"title" => "B's title"}, %{"excerpt" => "B's excerpt"}] do
      b = mutate(conn, [fpatch(id, set, %{"ifRevisionID" => r0, "fence" => "fields"})])
      assert b.status == 412, b.resp_body
      assert error(b)["code"] == "precondition_failed"
    end

    doc = get!(conn, id)
    assert doc["title"] == "A's title"
    assert doc["excerpt"] == "Base excerpt"
  end

  test "an If-Match header on a multi-op batch stays 400, fence or not",
       %{conn: conn, id: id, r0: r0} do
    b =
      mutate(
        conn,
        [
          fpatch(id, %{"title" => "B's title"}, %{"fence" => "fields"}),
          fpatch(id, %{"excerpt" => "B's excerpt"}, %{"fence" => "fields"})
        ],
        [{"if-match", ~s("#{r0}")}]
      )

    assert b.status == 400, b.resp_body
    assert error(b)["code"] == "unsupported_if_match_for_batch"
    assert get!(conn, id)["title"] == "Base title"
  end
end
