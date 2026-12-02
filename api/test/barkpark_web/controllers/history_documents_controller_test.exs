defmodule BarkparkWeb.HistoryDocumentsControllerTest do
  @moduledoc "Sanity's history read: documents as they were at a revision or a time."
  use BarkparkWeb.ConnCase, async: true

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Revision

  @dataset "hist_docs_ds"
  @type_name "hdpost"
  @day1 ~U[2000-01-01 00:00:00.000000Z]
  @day2 ~U[2000-01-02 00:00:00.000000Z]
  @day3 ~U[2000-01-03 00:00:00.000000Z]
  @unstamped_after ~U[2001-01-01 00:00:00.000000Z]

  # Day 1: drafts hd-1 (v1) and hd-2. Day 2: hd-1's draft is v2. Day 3: hd-1 published.
  setup do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "hd-ws-#{n}", name: "HD"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "hd-proj-#{n}", name: "HD"})
    scope = [workspace_id: ws.id, project_id: proj.id]
    {:ok, _} = Auth.create_token("hd-admin-#{n}", "a", @dataset, ["read", "admin"], ws.id)
    {:ok, _} = Auth.create_token("hd-reader-#{n}", "r", @dataset, ["read"], ws.id)

    fields = [
      %{"name" => "name", "type" => "string"},
      %{"name" => "secret", "type" => "string", "private" => true}
    ]

    schema = %{"name" => @type_name, "title" => "H", "visibility" => "public", "fields" => fields}
    {:ok, _} = Content.upsert_schema(schema, @dataset, scope)
    {:ok, _} = Content.create_document(@type_name, doc("hd-1", "v1"), @dataset, scope)
    {:ok, _} = Content.create_document(@type_name, doc("hd-2", "other"), @dataset, scope)
    stamp!(@day1)
    {:ok, _} = Content.upsert_document(@type_name, doc("drafts.hd-1", "v2"), @dataset, scope)
    stamp!(@day2)
    {:ok, _} = Content.publish_document("hd-1", @type_name, @dataset, scope)
    stamp!(@day3)

    path = "/w/#{ws.slug}/p/#{proj.slug}/v2025-02-19/data/history/#{@dataset}/documents/"
    {:ok, path: path, admin: "hd-admin-#{n}", reader: "hd-reader-#{n}"}
  end

  test "?revision= answers the document as it was at that revision", ctx do
    rev = rev_on(@day3)
    [d] = docs(ctx, ctx.admin, "hd-1", %{revision: rev})

    assert {d["_id"], d["_type"], d["_rev"], d["name"]} == {"hd-1", @type_name, rev, "v2"}
    assert d["_updatedAt"] == "2000-01-03T00:00:00.000000Z"
    assert d["_createdAt"] == "2000-01-01T00:00:00.000000Z"
    refute Map.has_key?(d, "_draft")
  end

  test "a drafts. id reads the draft's revisions, never the other side's", ctx do
    rev = rev_on(@day1)
    got = docs(ctx, ctx.admin, "drafts.hd-1", %{revision: rev})
    assert [%{"_id" => "drafts.hd-1", "name" => "v1"}] = got
    assert docs(ctx, ctx.admin, "hd-1", %{revision: rev}) == []
    assert [%{"name" => "v2"}] = docs(ctx, ctx.admin, "drafts.hd-1", at("2000-01-02T12:00:00Z"))
  end

  test "?time= answers the newest revision at or before it, leaving out an id with none", ctx do
    assert [%{"name" => "v1"}] = docs(ctx, ctx.admin, "drafts.hd-1", at("2000-01-01T00:00:00Z"))
    assert [%{"name" => "v2"}] = docs(ctx, ctx.admin, "hd-1", at("2000-01-04T00:00:00Z"))
    assert docs(ctx, ctx.admin, "hd-1", at("2000-01-02T12:00:00Z")) == []
    # The publish removed the draft.
    assert docs(ctx, ctx.admin, "drafts.hd-1", at("2000-01-04T00:00:00Z")) == []
  end

  test "several ids answer in the order asked", ctx do
    ids = "drafts.hd-2,hd-1,missing,drafts.hd-1"
    got = docs(ctx, ctx.admin, ids, at("2000-01-02T12:00:00Z"))

    assert Enum.map(got, &{&1["_id"], &1["name"]}) == [
             {"drafts.hd-2", "other"},
             {"drafts.hd-1", "v2"}
           ]
  end

  test "a bad time is 400 malformed", ctx do
    conn = ctx.conn |> bearer(ctx.admin) |> get(ctx.path <> "hd-1", at("yesterday"))
    assert json_response(conn, 400)["error"]["code"] == "malformed"
  end

  test "a field the caller may not read stays redacted", ctx do
    [as_reader] = docs(ctx, ctx.reader, "hd-1", at("2000-01-04T00:00:00Z"))
    assert as_reader["name"] == "v2"
    refute Map.has_key?(as_reader, "secret")
    assert [%{"secret" => "s-v2"}] = docs(ctx, ctx.admin, "hd-1", at("2000-01-04T00:00:00Z"))
  end

  defp doc(id, name),
    do: %{"_id" => id, "title" => "Doc", "content" => %{"name" => name, "secret" => "s-#{name}"}}

  defp at(time), do: %{time: time}

  # Moves every revision not stamped yet (written now) to `day`.
  defp stamp!(day) do
    from(r in Revision, where: r.dataset == @dataset and r.inserted_at > ^@unstamped_after)
    |> Repo.update_all(set: [inserted_at: day])
  end

  defp rev_on(day) do
    from(r in Revision,
      where: r.dataset == @dataset and r.doc_id == "hd-1" and r.inserted_at == ^day,
      select: r.rev,
      limit: 1
    )
    |> Repo.one!()
  end

  defp docs(ctx, token, ids, params) do
    ctx.conn
    |> bearer(token)
    |> get(ctx.path <> ids, params)
    |> json_response(200)
    |> Map.fetch!("documents")
  end

  defp bearer(conn, token),
    do: Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
end
