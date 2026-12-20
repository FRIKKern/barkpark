defmodule BarkparkWeb.BulldocsPapersIfRevRefusalTest do
  @moduledoc """
  A supplied ifRev fences a whole-paper update. A missing row, stale paper
  revision or unsupported spelling must never become an unfenced write.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.TenancyFixtures

  @token "barkpark-test-ingest-token"
  @path "/v1/plugins/bulldocs/papers"

  defp post_paper(conn, payload) do
    conn
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("content-type", "application/json")
    |> post(@path, payload)
  end

  defp body(slug, extra) do
    LabelFixtures.paper_attrs(%{
      "slug" => slug,
      "body_html" => ~s(<article><h1>#{slug}</h1></article>)
    })
    |> Map.merge(extra)
  end

  @tag :revision_view
  test "Barkdown merges visible paragraphs and saves queued edits using only the last receipt" do
    # Same six blocks and raw read as editor-multiblock.live.mjs. Use the real
    # ingest normalizer so generated IDs and list-item shapes also participate.
    slug = "barkdown-editor-multiblock"
    text = fn value -> [%{"type" => "text", "value" => value}] end
    paragraph = fn value -> %{"type" => "paragraph", "content" => text.(value)} end

    blocks = [
      %{"type" => "heading", "level" => 1, "text" => "Multi-block probe"},
      paragraph.("First paragraph here."),
      paragraph.("Second paragraph here."),
      paragraph.("Third paragraph here."),
      %{
        "type" => "list",
        "ordered" => false,
        "items" => [text.("alpha item"), text.("beta item")]
      },
      paragraph.("Closing line.")
    ]

    attrs = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => blocks})
    assert json_response(post_paper(scoped_conn(), attrs), 200)["ok"]
    paper = Content.get_paper(slug)

    opened =
      scoped_conn()
      |> get("/v1/data/doc/production/paper/#{slug}?perspective=raw")
      |> json_response(200)
      |> Map.fetch!("result")

    assert opened["blocks"] == paper.content["blocks"]
    assert opened["rev"] == paper.content["rev"]
    [heading, first, second, third, list, closing] = opened["blocks"]

    patch = fn value ->
      %{"op" => "patch-block", "id" => first["id"], "patch" => %{"content" => text.(value)}}
    end

    batches = [
      [
        %{"op" => "remove-block", "id" => second["id"]},
        # The parity selection ends five characters into "Second".
        patch.("First paragraph " <> "joined" <> "d paragraph here.")
      ],
      [patch.("Queued one.")],
      [patch.("Queued two.")]
    ]

    # No GET, cache, or fingerprint between saves.
    final =
      Enum.reduce(batches, opened["rev"], fn ops, rev ->
        response =
          scoped_conn()
          |> put_req_header("authorization", "Bearer " <> @token)
          |> put_req_header("content-type", "application/json")
          |> post("#{@path}/#{slug}/ops", %{"ifRev" => rev, "ops" => ops})

        assert %{"rev" => next} = json_response(response, 200)
        assert next == rev + 1
        next
      end)

    assert final == opened["rev"] + 3
    edited = %{first | "content" => text.("Queued two.")}
    assert Content.get_paper(slug).content["blocks"] == [heading, edited, third, list, closing]
  end

  defp set_schema!(private?, scope) do
    field = %{"name" => "description", "type" => "text", "private" => private?}

    schema = %{
      "name" => "paper",
      "title" => "Papers",
      "visibility" => "public",
      "fields" => [field]
    }

    {:ok, _} = Content.upsert_schema(schema, "production", scope)
  end

  defp default_scope do
    [
      workspace_id: Tenancy.get_default_workspace().id,
      project_id: Tenancy.get_default_project().id
    ]
  end

  defp paragraph(value) do
    %{"type" => "paragraph", "id" => "p", "content" => [%{"type" => "text", "value" => value}]}
  end

  defp revision_edit(slug) do
    attrs = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [paragraph("Before.")]})
    {:ok, paper} = Content.upsert_paper(attrs)
    %{"slug" => slug, "blocks" => [paragraph("After.")], "ifRev" => paper.content["rev"]}
  end

  @tag :visibility_epoch
  test "a visibility round trip on an untouched label invalidates revision proof until a fresh save" do
    slug = "epoch-round-trip"
    set_schema!(false, default_scope())
    edit = revision_edit(slug)
    set_schema!(true, default_scope())
    set_schema!(false, default_scope())

    # Same effective schema and a newer row timestamp are insufficient.
    # Only changing the integer revision can renew its stored generations.
    paper = Content.get_paper(slug)
    Repo.update!(Ecto.Changeset.change(paper, updated_at: DateTime.utc_now()))
    before = Content.get_paper(slug)
    assert before.content["rev"] == edit["ifRev"]

    assert json_response(post_paper(scoped_conn(), edit), 412)["error"]["code"] ==
             "precondition_failed"

    assert Content.get_paper(slug) == before

    pull = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [view] = get_resp_header(pull, "x-bpml-view")
    assert json_response(post_paper(scoped_conn(), Map.put(edit, "bpmlView", view)), 200)["ok"]
    next = %{edit | "ifRev" => edit["ifRev"] + 1, "blocks" => [paragraph("Queued.")]}
    assert json_response(post_paper(scoped_conn(), next), 200)["ok"]
    assert Content.get_paper(slug).content["blocks"] == next["blocks"]
  end

  @tag :visibility_epoch
  test "an owner change without a new revision leaves no usable visibility proof" do
    slug = "epoch-owner"
    edit = revision_edit(slug)
    paper = Content.get_paper(slug)

    # Going back to the original owner cannot restore a lost stamp. Like a
    # pre-migration row, this revision has no recorded visibility history.
    paper
    |> Ecto.Changeset.change(owner_id: Ecto.UUID.generate())
    |> Repo.update!()
    |> Ecto.Changeset.change(owner_id: paper.owner_id)
    |> Repo.update!()

    before = Content.get_paper(slug)
    assert before.content["rev"] == edit["ifRev"]

    assert json_response(post_paper(scoped_conn(), edit), 412)["error"]["code"] ==
             "precondition_failed"

    assert Content.get_paper(slug) == before
  end

  @tag :visibility_epoch
  test "identical registration and another workspace's schema do not invalidate ifRev" do
    set_schema!(false, default_scope())
    edit = revision_edit("epoch-isolated")
    set_schema!(false, default_scope())
    ws = TenancyFixtures.create_workspace!("epoch-#{System.unique_integer([:positive])}")
    project = TenancyFixtures.create_project!(ws)
    set_schema!(true, workspace_id: ws.id, project_id: project.id)
    assert json_response(post_paper(scoped_conn(), edit), 200)["ok"]
  end

  describe "a revision-fenced publish" do
    test "a revision cannot create a missing paper", %{conn: conn} do
      slug = "ifrev-refusal-camel"
      resp = post_paper(conn, body(slug, %{"ifRev" => 999_999}))
      assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
      refute Content.get_paper(slug)
    end

    test "snake_case if_rev is refused as malformed", %{conn: conn} do
      slug = "ifrev-refusal-snake"

      conn = post_paper(conn, body(slug, %{"if_rev" => 3}))

      resp = json_response(conn, 400)
      assert resp["error"]["code"] == "malformed"
      assert resp["error"]["parameter"] == "if_rev"
      refute Content.get_paper(slug)
    end

    test "only the current paper revision can replace HTML", %{conn: conn} do
      slug = "ifrev-refusal-plausible"
      assert json_response(post_paper(conn, body(slug, %{})), 200)["ok"]
      paper = Content.get_paper(slug)
      changed = %{"body_html" => "<h1>Updated paper</h1>"}

      for stale <- [paper.rev, paper.content["rev"] + 1] do
        resp = post_paper(scoped_conn(), body(slug, Map.put(changed, "ifRev", stale)))
        assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
        assert Content.get_paper(slug) == paper
      end

      resp =
        post_paper(scoped_conn(), body(slug, Map.put(changed, "ifRev", paper.content["rev"])))

      assert json_response(resp, 200)["ok"]
      assert Content.get_paper(slug).content["body_html"] == changed["body_html"]
    end
  end

  describe "control — the refusal is narrow" do
    test "a body with no ifRev key publishes unchanged (200 ok)", %{conn: conn} do
      slug = "ifrev-control-clean"

      conn = post_paper(conn, body(slug, %{}))

      resp = json_response(conn, 200)
      assert resp["ok"] == true
      assert resp["slug"] == slug
      assert Content.get_paper(slug)
    end
  end
end
