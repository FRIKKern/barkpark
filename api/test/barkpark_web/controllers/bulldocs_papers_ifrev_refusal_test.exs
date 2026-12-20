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
  test "Barkdown chains a multiblock merge and two queued edits from one pull" do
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

    {rev, view} = pull_anchor(slug)
    assert rev == opened["rev"]

    # Each save uses only the preceding receipt. No intervening GET.
    {final, final_view} =
      Enum.reduce(batches, {rev, view}, fn ops, {rev, view} ->
        payload = %{"ifRev" => rev, "bpmlView" => view, "ops" => ops}
        receipt = batch(slug, payload) |> json_response(200)
        assert %{"ok" => true, "slug" => ^slug, "rev" => next, "bpmlView" => next_view} = receipt
        assert next == rev + 1
        assert receipt["op_count"] == length(ops)
        assert is_list(receipt["block_ids"])
        assert is_binary(next_view) and next_view != view
        {next, next_view}
      end)

    assert {final, final_view} == pull_anchor(slug)
    assert final == opened["rev"] + 3
    edited = %{first | "content" => text.("Queued two.")}
    saved = Repo.get!(Barkpark.Content.Document, paper.id)
    assert saved.content["rev"] == final
    assert saved.content["blocks"] == [heading, edited, third, list, closing]
  end

  defp batch(slug, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("content-type", "application/json")
    |> post("#{@path}/#{slug}/ops", body)
  end

  defp pull_anchor(slug) do
    pull = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [rev] = get_resp_header(pull, "x-paper-rev")
    [view] = get_resp_header(pull, "x-bpml-view")
    assert Barkpark.Content.Papers.BpmlView.hash(response(pull, 200)) == view
    {String.to_integer(rev), view}
  end

  @tag :pull_proof
  test "an empty batch keeps the same revision and view and a stale fingerprint refuses" do
    slug = "paper-batch-noop"
    revision_edit(slug)
    {rev, view} = pull_anchor(slug)
    payload = %{"ifRev" => rev, "bpmlView" => view, "ops" => []}
    before = Content.get_paper(slug)

    assert %{"rev" => ^rev, "bpmlView" => ^view, "op_count" => 0} =
             json_response(batch(slug, payload), 200)

    unanchored = batch(slug, Map.delete(payload, "ifRev"))
    assert %{"bpmlView" => nil} = json_response(unanchored, 200)

    stale = batch(slug, %{payload | "bpmlView" => "old"})
    assert json_response(stale, 412)["error"]["message"] =~ "fingerprint"
    assert Content.get_paper(slug) == before
  end

  for operation <- [:empty, :append, :reorder] do
    @tag :pull_proof
    test "#{operation} without proof cannot authorize a later replacement" do
      slug = "no-proof-#{unquote(operation)}"
      heading = %{"id" => "h", "type" => "heading", "level" => 2, "text" => "Original"}
      blocks = [heading, paragraph("Before.")]
      set_heading_visibility!(true)

      {:ok, _} =
        Content.upsert_paper(LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => blocks}))

      pull = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
      assert response(pull, 200) =~ ~s(<h2 id="h"></h2>)
      [rev] = get_resp_header(pull, "x-paper-rev")

      # The same revision now prints the heading the editor never saw.
      set_heading_visibility!(false)

      target =
        case unquote(operation) do
          :empty -> blocks
          :append -> blocks ++ [%{paragraph("Added.") | "id" => "new"}]
          :reorder -> Enum.reverse(blocks)
        end

      {:ok, ^target, ops} = Barkpark.PortableDoc.Bpml.Diff.derive_target(blocks, target)
      receipt = json_response(batch(slug, %{"ifRev" => rev, "ops" => ops}), 200)

      replace = %{
        "op" => "replace-block",
        "id" => "h",
        "block" => %{heading | "text" => "Edited"}
      }

      edit = %{"ops" => [replace], "ifRev" => receipt["rev"], "bpmlView" => receipt["bpmlView"]}
      refused = batch(slug, edit)
      assert json_response(refused, 412)["error"]["code"] == "precondition_failed"
      assert %{"bpmlView" => nil} = receipt
      assert Content.get_paper(slug).content["blocks"] == target

      {current, view} = pull_anchor(slug)
      assert current == receipt["rev"]
      saved = json_response(batch(slug, %{edit | "bpmlView" => view}), 200)
      assert {saved["rev"], saved["bpmlView"]} == pull_anchor(slug)
    end
  end

  for route <- [:plugin, :scoped, :scoped_replay, :native] do
    @tag :receipt_visibility
    test "#{route} cannot extend a hidden read to a heading revealed during an append" do
      assert_visibility_change(unquote(route))
    end
  end

  defp assert_visibility_change(route) do
    slug = "batch-visibility-#{route}"
    heading = %{"id" => "h", "type" => "heading", "level" => 2, "text" => "Original"}
    blocks = [heading, paragraph("Before.")]
    set_heading_visibility!(true)

    {:ok, _} =
      Content.upsert_paper(LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => blocks}))

    pull = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    assert response(pull, 200) =~ ~s(<h2 id="h"></h2>)
    [view] = get_resp_header(pull, "x-bpml-view")
    [rev] = get_resp_header(pull, "x-paper-rev")

    view =
      if route == :native do
        ws = Tenancy.get_default_workspace()
        project = Tenancy.get_default_project()
        token = "native-#{slug}"

        {:ok, _} =
          Barkpark.Auth.create_token(token, "editor", "production", ~w(read write), ws.id)

        native =
          scoped_conn()
          |> put_req_header("authorization", "Bearer " <> token)
          |> get(
            "/w/#{ws.slug}/p/#{project.slug}/v1/data/doc/production/paper/#{slug}?bpmlView=blocks"
          )

        refute hd(json_response(native, 200)["result"]["blocks"])["text"]
        assert [^rev] = get_resp_header(native, "x-paper-rev")
        assert [proof] = get_resp_header(native, "x-bpml-view")
        refute proof == view
        proof
      else
        view
      end

    added = %{paragraph("Added.") | "id" => "new"}
    append = %{"op" => "append-block", "block" => added}
    body = %{"ops" => [append], "ifRev" => String.to_integer(rev), "bpmlView" => view}
    submit = batch_sender(route, slug)
    flip = fn -> set_heading_visibility!(false) end

    receipt =
      if route == :scoped_replay do
        request = Ecto.UUID.generate()
        opts = [if_rev: body["ifRev"], bpml_view: view, before_idempotency_complete: flip]

        apply_once = fn ->
          Content.apply_paper_block_ops_once(
            slug,
            [append],
            "production",
            request,
            "user:flip",
            opts
          )
        end

        assert {:ok, first, :applied} = apply_once.()
        assert {:ok, ^first, :replayed} = apply_once.()
        %{"rev" => first.rev, "bpmlView" => first[:bpml_view]}
      else
        during_update(flip, fn -> json_response(submit.(body), 200) end)
      end

    assert receipt["rev"] == body["ifRev"] + 1

    replace = %{
      "op" => "replace-block",
      "id" => "h",
      "block" => %{heading | "text" => "Edited"}
    }

    edit = %{"ops" => [replace], "ifRev" => receipt["rev"], "bpmlView" => receipt["bpmlView"]}
    assert json_response(submit.(edit), 412)["error"]["code"] == "precondition_failed"
    assert %{"bpmlView" => nil} = receipt
    assert Content.get_paper(slug).content["blocks"] == blocks ++ [added]

    fresh = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    assert response(fresh, 200) =~ "Original"
    [current] = get_resp_header(fresh, "x-bpml-view")
    assert json_response(submit.(%{edit | "bpmlView" => current}), 200)["bpmlView"]
  end

  defp batch_sender(:plugin, slug), do: &batch(slug, &1)

  defp batch_sender(_, slug) do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    raw = "member-#{slug}"

    {:ok, _} =
      Barkpark.Auth.create_token(raw, "member", "production", ~w(read write publish), ws.id)

    fn body ->
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("content-type", "application/json")
      |> post("/w/#{ws.slug}/p/#{project.slug}/v1/papers/#{slug}/ops", body)
    end
  end

  # Neither HTTP surface accepts the private before_idempotency_complete hook.
  # Run at the same boundary via synchronous Repo telemetry on the request process.
  defp during_update(flip, submit), do: during_query("documents", "UPDATE ", flip, submit)

  defp during_query(source, prefix, flip, submit) do
    ref = make_ref()
    owner = self()

    hook = fn
      _, _, %{source: ^source, query: query}, _ when self() == owner ->
        if String.starts_with?(query, prefix) and not Process.get(ref, false) do
          Process.put(ref, true)
          flip.()
        end

      _, _, _, _ ->
        :ok
    end

    :ok = :telemetry.attach(ref, [:barkpark, :repo, :query], hook, nil)

    try do
      receipt = submit.()
      assert Process.get(ref)
      receipt
    after
      :telemetry.detach(ref)
      Process.delete(ref)
    end
  end

  @tag :json_anchor
  test "scoped JSON proof tracks the returned heading across a same-revision visibility change" do
    slug = "json-heading"
    heading = %{"id" => "h", "type" => "heading", "level" => 2, "text" => "Original"}
    set_heading_visibility!(true)

    attrs =
      LabelFixtures.paper_attrs(%{
        "slug" => slug,
        "title" => "Paper",
        "blocks" => [heading, paragraph("Visible.")]
      })

    {:ok, _} = Content.upsert_paper(attrs)
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    path = "/w/#{ws.slug}/p/#{project.slug}/v1/data/doc/production/paper/#{slug}"

    read = fn token ->
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> get(path, %{"bpmlView" => "true", "perspective" => "drafts"})
    end

    {:ok, _} =
      Barkpark.Auth.create_token("json-member", "member", "production", ~w(read write), ws.id)

    {:ok, _} = Barkpark.Auth.create_token("json-admin", "admin", "production", ~w(admin), ws.id)

    {rev, before} = pull_anchor(slug)

    privileged =
      scoped_conn() |> put_req_header("authorization", "Bearer json-admin") |> get(path)

    assert hd(json_response(privileged, 200)["result"]["blocks"]) == heading
    assert get_resp_header(privileged, "x-bpml-view") == []

    editor = read.("json-admin")
    refute hd(json_response(editor, 200)["result"]["blocks"])["text"]
    assert get_resp_header(editor, "x-bpml-view") == [before]

    # The schema hash query runs after the JSON projection, before headers.
    # Flip visibility in that gap using the same synchronous hook as the batch.
    hidden =
      during_query(
        "schema_definitions",
        "SELECT count(",
        fn -> set_heading_visibility!(false) end,
        fn -> read.("json-member") end
      )

    result = json_response(hidden, 200)["result"]
    refute hd(result["blocks"])["text"]
    assert result["rev"] == rev
    assert get_resp_header(hidden, "x-paper-rev") == [to_string(rev)]
    assert get_resp_header(hidden, "x-bpml-view") == [before]

    shown = read.("json-member")
    assert hd(json_response(shown, 200)["result"]["blocks"]) == heading
    assert [current] = get_resp_header(shown, "x-bpml-view")
    assert {^rev, ^current} = pull_anchor(slug)
    refute before == current
  end

  defp set_heading_visibility!(private?) do
    text = %{"name" => "text", "type" => "string", "private" => private?}

    blocks = %{
      "name" => "blocks",
      "type" => "array",
      "of" => [%{"type" => "object", "fields" => [text]}]
    }

    schema = %{
      "name" => "paper",
      "title" => "Papers",
      "visibility" => "public",
      "fields" => [blocks]
    }

    {:ok, _} = Content.upsert_schema(schema, "production", default_scope())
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

  @tag :pull_proof
  test "a visibility round trip on an untouched label does not make ifRev proof of a read" do
    slug = "pull-round-trip"
    set_schema!(false, default_scope())
    edit = revision_edit(slug)
    set_schema!(true, default_scope())
    set_schema!(false, default_scope())

    # Same effective schema and a newer row timestamp are insufficient.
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

    assert json_response(post_paper(scoped_conn(), next), 412)["error"]["code"] ==
             "precondition_failed"

    {_, fresh} = pull_anchor(slug)
    assert json_response(post_paper(scoped_conn(), Map.put(next, "bpmlView", fresh)), 200)["ok"]
    assert Content.get_paper(slug).content["blocks"] == next["blocks"]
  end

  @tag :pull_proof
  test "an owner change without a new revision leaves no usable visibility proof" do
    slug = "pull-owner"
    edit = revision_edit(slug)
    paper = Content.get_paper(slug)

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

  @tag :pull_proof
  test "an unrelated workspace change leaves the original fingerprint usable" do
    set_schema!(false, default_scope())
    edit = revision_edit("pull-isolated")
    {_, view} = pull_anchor(edit["slug"])
    set_schema!(false, default_scope())
    ws = TenancyFixtures.create_workspace!("pull-#{System.unique_integer([:positive])}")
    project = TenancyFixtures.create_project!(ws)
    set_schema!(true, workspace_id: ws.id, project_id: project.id)
    assert json_response(post_paper(scoped_conn(), Map.put(edit, "bpmlView", view)), 200)["ok"]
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
