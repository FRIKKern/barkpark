defmodule BarkparkWeb.BulldocsBpmlWriteWallTest do
  @moduledoc """
  A BPML push may not change what its pull did not show. Each case pulls a
  Paper through the public source route, pushes the bytes back (edited or
  not) and reads the stored row.
  """
  # @impacted-by lib/barkpark/portable_doc/bpml/write_wall.ex
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.Content.Papers.BpmlView
  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.PortableDoc.Bpml
  alias Barkpark.PortableDoc.Bpml.WriteWall
  alias Barkpark.StudioChat.PlanPapers
  alias BarkparkWeb.BulldocsLive.Edit
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper

  import Ecto.Query, only: [from: 2]

  import Phoenix.LiveViewTest,
    only: [live: 2, render_click: 3, render_change: 3, render_submit: 3]

  @ds "production"
  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"

  defp t(v), do: %{"type" => "text", "value" => v}

  defp slug(name), do: "bpml-write-wall-#{name}-#{System.unique_integer([:positive])}"

  defp paper!(slug, blocks) do
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))
    content = paper.content |> Map.put("blocks", blocks) |> Map.delete("body_html")
    paper |> Ecto.Changeset.change(content: content) |> Repo.update!()
  end

  defp scope,
    do: [
      workspace_id: Tenancy.get_default_workspace().id,
      project_id: Tenancy.get_default_project().id
    ]

  defp paper_schema!(fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => fields},
        @ds,
        scope()
      )
  end

  defp pull(slug) do
    {bpml, rev, _view} = pull_view(slug)
    {bpml, rev}
  end

  defp sync(slug, bpml, rev) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post("#{@ingest_path}/#{slug}/sync", %{"bpml" => bpml, "baseRev" => rev})
  end

  defp stored_blocks(slug), do: get_in(Content.get_paper(slug).content, ["blocks"])

  setup do
    LabelFixtures.register_tags!(@ds)
    :ok
  end

  test "an unedited push of a Paper whose pull redacts a nested block field keeps the stored field" do
    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "blocks",
        "type" => "array",
        "of" => [
          %{
            "type" => "object",
            "fields" => [%{"name" => "text", "type" => "string", "private" => true}]
          }
        ]
      }
    ])

    slug = slug("redacted")
    heading = %{"id" => "h", "type" => "heading", "level" => 2, "text" => "PRIVATE_HEADING"}
    paper!(slug, [heading, %{"id" => "p", "type" => "paragraph", "content" => [t("Visible.")]}])

    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)

    sync(slug, bpml, rev)

    assert [^heading, _] = stored_blocks(slug)
  end

  # ── what a push may not change ──────────────────────────────────────────────

  # A paragraph whose `role` the text cannot spell: shown text, unshown role.
  defp lede,
    do: %{"id" => "lede", "type" => "paragraph", "role" => "lede", "content" => [t("Lede.")]}

  defp plain, do: %{"id" => "p1", "type" => "paragraph", "content" => [t("Plain.")]}

  defp pushed(slug, edit) do
    {bpml, rev, view} = pull_view(slug)
    sync_view(slug, edit.(bpml), rev, view)
  end

  defp refused!(resp, block) do
    body = json_response(resp, 422)
    assert body["error"]["code"] == "bpml_unshown"
    assert body["error"]["message"] =~ block
    body
  end

  defp at_path!(body, path) do
    assert body["error"]["message"] =~ path, inspect(body["error"])
    assert path in body["error"]["paths"], inspect(body["error"]["paths"])
  end

  test "editing a block that holds unshown content is refused; the block stays" do
    slug = slug("edit")
    paper!(slug, [lede(), plain()])

    resp = pushed(slug, &String.replace(&1, "Lede.", "Lede, edited."))

    assert refused!(resp, ~s(block "lede"))["error"]["message"] =~ "blocks[0].role"
    assert [lede(), plain()] == stored_blocks(slug)
  end

  test "deleting a block that holds unshown content is refused" do
    slug = slug("delete")
    paper!(slug, [lede(), plain()])

    pushed(slug, &String.replace(&1, ~s(<p id="lede">Lede.</p>), ""))
    |> refused!(~s(block "lede"))
    |> at_path!("blocks[0].role")

    assert [lede(), plain()] == stored_blocks(slug)
  end

  test "re-adding a block that holds unshown content without its id is refused" do
    slug = slug("re-add")
    paper!(slug, [lede(), plain()])

    pushed(slug, &String.replace(&1, ~s(<p id="lede">), "<p>")) |> refused!(~s(block "lede"))
    assert [lede(), plain()] == stored_blocks(slug)
  end

  test "pushing the id of a block that holds unshown content twice is refused" do
    slug = slug("twice")
    paper!(slug, [lede(), plain()])

    resp =
      pushed(slug, &String.replace(&1, ~s(<p id="p1">Plain.</p>), ~s(<p id="lede">Lede.</p>)))

    assert resp.status == 422
    assert [lede(), plain()] == stored_blocks(slug)
  end

  # The pull prints a list item's words and child lists but not a child
  # paragraph, so an edit of the list may not write it back without it.
  test "editing a list whose item holds child blocks the pull never showed is refused; the children stay" do
    slug = slug("item-children")

    list = %{
      "id" => "l",
      "type" => "list",
      "items" => [
        %{
          "id" => "i1",
          "content" => [t("parent")],
          "children" => [
            %{"type" => "list", "items" => [[t("NESTED")]]},
            %{"type" => "paragraph", "content" => [t("CHILD PARAGRAPH")]}
          ]
        }
      ]
    }

    paper!(slug, [list, plain()])

    pushed(slug, &String.replace(&1, "parent", "parent, edited"))
    |> refused!(~s(block "l"))
    |> at_path!("blocks[0].items[0].children[1]")

    assert [list, plain()] == stored_blocks(slug)
  end

  test "an id-less stored block holding an item child is refused, not lost" do
    slug = slug("idless")

    list = %{
      "type" => "list",
      "items" => [
        %{
          "content" => [t("parent")],
          "children" => [
            %{
              "type" => "list",
              "items" => [%{"id" => "child", "content" => [t("CHILD")], "audit" => true}]
            }
          ]
        }
      ]
    }

    paper!(slug, [list, plain()])

    pushed(slug, &String.replace(&1, "Plain.", "Plain, edited."))
    |> refused!("block 1 (it has no id)")

    assert [list, plain()] == stored_blocks(slug)
  end

  test "a templated title edit by BPML is refused" do
    slug = slug("title")
    title = hd(Barkpark.Content.Papers.Template.template_blocks("Templated title"))
    paper!(slug, [title, plain()])

    pushed(slug, &String.replace(&1, ">Templated title<", ">A new title<"))
    |> refused!(~s(block "tpl-title"))

    assert [^title, _] = stored_blocks(slug)
  end

  test "a mark node holding more than its children is unshown, so editing it is refused" do
    slug = slug("mark-node")
    node = %{"type" => "strong", "children" => [t("seen")], "value" => "HIDDEN"}
    para = %{"id" => "m", "type" => "paragraph", "content" => [t("Text "), node]}
    paper!(slug, [para])

    pushed(slug, &String.replace(&1, "Text ", "Text, edited ")) |> refused!(~s(block "m"))
    assert [^para] = stored_blocks(slug)
  end

  test "setting a description the pull hid is refused" do
    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{"name" => "description", "type" => "text", "private" => true}
    ])

    slug = slug("hidden-description")
    paper!(slug, [plain()])
    before = Content.get_paper(slug).content["description"]

    resp =
      pushed(slug, fn bpml ->
        String.replace(bpml, "<meta>", "<meta>\n    <description>Replaced.</description>")
      end)

    assert json_response(resp, 422)["error"]["code"] == "bpml_unshown"
    assert Content.get_paper(slug).content["description"] == before
  end

  test "a copy printed from another row cannot change the written row's unshown content" do
    slug = slug("other-row")
    paper!(slug, [lede(), plain()])
    {_published, rev} = pull(slug)

    # A copy that shows the same block ids with other text (a draft, say).
    draft = [Map.put(Map.delete(lede(), "role"), "content", [t("Draft text.")]), plain()]

    copy =
      Barkpark.PortableDoc.Bpml.print_paper(%{"slug" => slug, "title" => slug, "blocks" => draft})

    sync(slug, copy, rev) |> refused!(~s(block "lede"))
    assert [lede(), plain()] == stored_blocks(slug)
  end

  # ── what a push may still do ────────────────────────────────────────────────

  test "an unedited push of a Paper with unshown content changes nothing" do
    slug = slug("unchanged")
    paper!(slug, [lede(), plain()])

    assert json_response(pushed(slug, & &1), 200)["unchanged"] == true
    assert [lede(), plain()] == stored_blocks(slug)
  end

  test "reordering blocks keeps a block with unshown content byte-equal" do
    slug = slug("reorder")
    paper!(slug, [lede(), plain()])

    json_response(
      pushed(slug, fn bpml ->
        bpml
        |> String.replace(~s(  <p id="lede">Lede.</p>\n), "")
        |> String.replace(
          ~s(<p id="p1">Plain.</p>),
          ~s(<p id="p1">Plain.</p>\n  <p id="lede">Lede.</p>)
        )
      end),
      200
    )

    assert [plain(), lede()] == stored_blocks(slug)
  end

  test "deleting and editing shown-only blocks beside one with unshown content lands" do
    slug = slug("beside")
    other = %{"id" => "p2", "type" => "paragraph", "content" => [t("Other.")]}
    paper!(slug, [lede(), plain(), other])

    json_response(
      pushed(slug, fn bpml ->
        bpml
        |> String.replace("Plain.", "Plain, edited.")
        |> String.replace(~s(  <p id="p2">Other.</p>\n), "")
      end),
      200
    )

    assert [kept, %{"id" => "p1", "content" => [%{"value" => "Plain, edited."}]}] =
             stored_blocks(slug)

    assert kept == lede()
  end

  # ── the view a copy was pulled from ─────────────────────────────────────────

  defp pull_view(slug) do
    resp = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [rev] = get_resp_header(resp, "x-paper-rev")
    [view] = get_resp_header(resp, "x-bpml-view")
    {response(resp, 200), rev, view}
  end

  defp sync_view(slug, bpml, rev, view) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post("#{@ingest_path}/#{slug}/sync", %{
      "bpml" => bpml,
      "baseRev" => rev,
      "bpmlView" => view
    })
  end

  defp nested_private!(private?), do: paper_schema!(heading_fields(private?))

  defp heading_fields(private?) do
    [
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "blocks",
        "type" => "array",
        "of" => [
          %{
            "type" => "object",
            "fields" => [%{"name" => "text", "type" => "string", "private" => private?}]
          }
        ]
      }
    ]
  end

  defp heading, do: %{"id" => "h", "type" => "heading", "level" => 2, "text" => "PRIVATE_HEADING"}

  defp replace_plain(text) do
    %{"op" => "replace-block", "id" => "p1", "block" => %{plain() | "content" => [t(text)]}}
  end

  defp legacy_paragraph do
    Map.merge(plain(), %{"id" => "legacy", "align" => %{"unexpected" => "private fixture value"}})
  end

  for fenced? <- [true, false] do
    test "a saved-row printer crash keeps the edit without issuing proof (ifRev=#{fenced?})" do
      slug = slug("receipt-print")
      paper = paper!(slug, [plain()])
      {_, _, view} = pull_view(slug)
      insert = %{"op" => "insert-after", "afterId" => "p1", "block" => legacy_paragraph()}
      body = %{"bpmlView" => view, "ops" => [insert]}
      body = if unquote(fenced?), do: Map.put(body, "ifRev", paper.content["rev"]), else: body

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert %{"ok" => true, "bpmlView" => nil, "rev" => rev} =
                   json_response(post_paper("/#{slug}/ops", body), 200)

          assert rev == paper.content["rev"] + 1
          assert stored_blocks(slug) == [plain(), legacy_paragraph()]

          for proof <- [nil, view] do
            retry = %{"ifRev" => rev, "bpmlView" => proof, "ops" => [replace_plain("No proof.")]}
            assert post_paper("/#{slug}/ops", retry).status == 412
          end

          assert stored_blocks(slug) == [plain(), legacy_paragraph()]
        end)

      assert log =~ "Protocol.UndefinedError"
      refute log =~ "private fixture value"
    end
  end

  test "a printer crash rechecking the original view cannot mint a replayable proof" do
    slug = slug("receipt-recheck")
    private_align = %{"name" => "align", "type" => "string", "private" => true}
    child = %{"type" => "object", "fields" => [private_align]}
    paper_schema!([%{"name" => "blocks", "type" => "array", "of" => [child]}])
    paper = paper!(slug, [plain(), legacy_paragraph()])
    {_, _, view} = pull_view(slug)

    opts = [
      if_rev: paper.content["rev"],
      bpml_view: view,
      before_idempotency_complete: fn -> nested_private!(false) end
    ]

    op = replace_plain("Saved.")
    request = Ecto.UUID.generate()

    submit = fn ->
      Content.apply_paper_block_ops_once(slug, [op], @ds, request, "user:receipt", opts)
    end

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, receipt, :applied} = submit.()
        assert is_nil(receipt[:bpml_view])
        assert {:ok, ^receipt, :replayed} = submit.()
        assert stored_blocks(slug) == [op["block"], legacy_paragraph()]
      end)

    assert log =~ "Protocol.UndefinedError"
    refute log =~ "private fixture value"
  end

  @tag :revision_view
  test "even a fully visible replacement needs the fingerprint from its pull" do
    slug = slug("visible")
    paper = paper!(slug, [plain()])
    op = replace_plain("Edited.")
    body = %{"ifRev" => paper.content["rev"], "ops" => [op]}
    {_, _, view} = pull_view(slug)

    for request <- [body, Map.put(body, "bpmlView", "stale")] do
      error = json_response(post_paper("/#{slug}/ops", request), 412)["error"]
      assert error["code"] == "precondition_failed"
      assert error["message"] =~ "fingerprint"
      assert stored_blocks(slug) == [plain()]
    end

    assert json_response(post_paper("/#{slug}/ops", Map.put(body, "bpmlView", view)), 200)["ok"]
    assert stored_blocks(slug) == [op["block"]]
  end

  @tag :revision_view
  test "current ifRev cannot replace a heading whose text the reader cannot see" do
    nested_private!(true)
    slug = slug("redacted-rev")
    paper = paper!(slug, [heading(), plain()])
    {bpml, _} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)
    op = %{"op" => "replace-block", "id" => "h", "block" => %{heading() | "text" => "Changed"}}
    body = %{"ifRev" => paper.content["rev"], "ops" => [op]}

    assert_view_refused(post_paper("/#{slug}/ops", body), Content.get_paper(slug))
    assert stored_blocks(slug) == [heading(), plain()]
  end

  @tag :revision_view
  test "replacing blocks with HTML requires a fingerprint even with full visibility" do
    for visible? <- [true, false] do
      nested_private!(not visible?)
      slug = slug("rev-html")
      paper!(slug, [heading(), plain()])
      before = Content.get_paper(slug)

      body = %{
        "slug" => slug,
        "body_html" => "<p>Replacement</p>",
        "clear_blocks" => true,
        "ifRev" => before.content["rev"]
      }

      assert_view_refused(post_paper("", body), before)
    end
  end

  @tag :revision_view
  test "stale ifRev refuses the edit even with a current fingerprint" do
    slug = slug("stale-rev")
    paper!(slug, [plain()])
    {bpml, rev, view} = pull_view(slug)
    op = replace_plain("Stale.")
    edited = String.replace(bpml, "Plain.", "Stale.")
    stale = %{"ifRev" => String.to_integer(rev) + 1}
    before = Content.get_paper(slug)

    for proof <- [stale, Map.put(stale, "bpmlView", view)],
        {route, path, body} <- [
          {:ops, "/#{slug}/ops", %{"ops" => [op]}},
          {:ops, "/#{slug}/ops", op},
          {:ingest, "", %{"slug" => slug, "blocks" => [op["block"]]}},
          {:check, "/validate", %{"slug" => slug, "blocks" => [op["block"]]}},
          {:ingest, "", %{"bpml" => edited}},
          {:check, "/validate", %{"bpml" => edited}},
          {:push, "/#{slug}/sync", %{"bpml" => edited, "baseRev" => rev}}
        ] do
      resp = post_paper(path, Map.merge(body, proof))
      assert_wall_response(route, resp, {:refused, %{code: "precondition_failed"}})
      assert Content.get_paper(slug) == before
    end
  end

  defp private_field!(name) do
    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "blocks",
        "type" => "array",
        "of" => [
          %{
            "type" => "object",
            "fields" => [%{"name" => name, "type" => "string", "private" => true}]
          }
        ]
      }
    ])
  end

  # A private text field on top-level blocks and on a section's blocks.
  defp section_private!(private?) do
    text = %{"name" => "text", "type" => "string", "private" => private?}
    inner = %{"type" => "object", "fields" => [text]}

    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "blocks",
        "type" => "array",
        "of" => [
          %{
            "type" => "object",
            "fields" => [text, %{"name" => "blocks", "type" => "array", "of" => [inner]}]
          }
        ]
      }
    ])
  end

  test "a push whose pull no longer matches the row's view answers 412 (a field made public at the same rev)" do
    nested_private!(true)
    slug = slug("view-changed")
    paper!(slug, [heading(), plain()])
    {bpml, rev, view} = pull_view(slug)

    nested_private!(false)
    resp = sync_view(slug, String.replace(bpml, "Plain.", "Plain, edited."), rev, view)

    assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
    assert [heading(), plain()] == stored_blocks(slug)
  end

  test "a forged view fingerprint answers 412, never the fallback" do
    slug = slug("forged")
    paper!(slug, [plain()])
    {bpml, rev, _view} = pull_view(slug)

    resp = sync_view(slug, String.replace(bpml, "Plain.", "Plain, edited."), rev, "forged")
    assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
  end

  test "an applied push answers the new fingerprint, and the next push with it lands" do
    slug = slug("next-push")
    paper!(slug, [plain()])
    {bpml, rev, view} = pull_view(slug)

    first =
      sync_view(slug, String.replace(bpml, "Plain.", "One."), rev, view) |> json_response(200)

    assert is_binary(first["bpmlView"]) and first["bpmlView"] != view

    second =
      sync_view(
        slug,
        String.replace(first["bpml"], "One.", "Two."),
        first["rev"],
        first["bpmlView"]
      )

    assert json_response(second, 200)["ok"] == true
    assert [%{"content" => [%{"value" => "Two."}]}] = stored_blocks(slug)
  end

  @tag :pull_proof
  test "filling a redacted heading without a fingerprint preserves the original" do
    nested_private!(true)
    slug = slug("filled-heading")
    paper!(slug, [heading(), plain()])
    {bpml, rev} = pull(slug)
    empty = ~s(<h2 id="h"></h2>)
    assert bpml =~ empty
    edited = String.replace(bpml, empty, ~s(<h2 id="h">Replacement</h2>))

    nested_private!(false)
    {visible, ^rev, view} = pull_view(slug)
    assert visible =~ ~s(<h2 id="h">PRIVATE_HEADING</h2>)
    # The old revision still matches after the hidden text is revealed (#37225).
    resp = post_paper("/#{slug}/sync", %{"bpml" => edited, "ifRev" => rev})

    error = json_response(resp, 412)["error"]
    assert error["code"] == "precondition_failed"
    assert error["message"] =~ "fingerprint"
    assert hd(stored_blocks(slug))["text"] == heading()["text"]
    resp = sync(slug, edited, rev)
    assert {resp.status, hd(stored_blocks(slug))["text"]} == {412, heading()["text"]}
    assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
    refute resp.resp_body =~ heading()["text"]
    assert {^visible, ^rev, ^view} = pull_view(slug)

    fresh = String.replace(visible, heading()["text"], "Replacement")
    assert %{"ok" => true} = json_response(sync_view(slug, fresh, rev, view), 200)
    assert hd(stored_blocks(slug))["text"] == "Replacement"
  end

  defp post_paper(path, body), do: post_json(@ingest_path <> path, body)

  defp post_json(path, body, token \\ @token) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> post(path, body)
  end

  defp assert_wall_response(:check, resp, :ok) do
    assert %{"valid" => true, "violations" => []} = json_response(resp, 200)
  end

  defp assert_wall_response(:check, resp, {:refused, %{code: code}}) do
    assert %{"valid" => false, "violations" => [%{"code" => ^code}]} = json_response(resp, 200)
  end

  defp assert_wall_response(_write, resp, :ok), do: assert(json_response(resp, 200)["ok"])

  defp assert_wall_response(_write, resp, {:refused, %{code: code} = reason}) do
    assert json_response(resp, BpmlView.status(reason))["error"]["code"] == code
  end

  for route <- [:ops, :single_op, :ingest, :json_ingest, :check] do
    @tag :wall_routes
    @tag :pull_proof
    @tag route: route
    test "#{route} preserves a heading filled in after a blank pull without a fingerprint", %{
      route: route
    } do
      nested_private!(true)
      slug = slug(to_string(route))
      paper!(slug, [heading(), plain()])
      {bpml, rev, old_view} = pull_view(slug)
      assert bpml =~ ~s(<h2 id="h"></h2>)
      fragment = ~s(<h2 id="h">Replacement</h2>)
      edited = String.replace(bpml, ~s(<h2 id="h"></h2>), fragment)
      assert {:ok, %{"blocks" => [replacement, _]} = parsed} = Bpml.parse_paper(edited)
      op = %{"op" => "replace-block", "id" => "h"}

      {path, body} =
        case route do
          :ops -> {"/#{slug}/ops", %{"ops" => [Map.put(op, "bpml", fragment)]}}
          :single_op -> {"/#{slug}/ops", Map.put(op, "block", replacement)}
          :ingest -> {"", %{"bpml" => edited}}
          :json_ingest -> {"", parsed}
          :check -> {"/validate", %{"bpml" => edited}}
        end

      nested_private!(false)
      {visible, ^rev, current_view} = pull_view(slug)
      assert visible =~ heading()["text"]
      refute current_view == old_view
      before = Content.get_paper(slug)

      if route == :check do
        assert json_response(sync(slug, edited, rev), 412)["error"]["code"] ==
                 "precondition_failed"

        check = post_paper("/validate", Map.put(parsed, "ifRev", rev))
        assert_wall_response(:check, check, {:refused, %{code: "precondition_failed"}})
      end

      for request <- [body, Map.put(body, "bpmlView", old_view), Map.put(body, "ifRev", rev)] do
        resp = post_paper(path, request)
        assert hd(stored_blocks(slug))["text"] == heading()["text"]
        assert Content.get_paper(slug) == before
        refute resp.resp_body =~ heading()["text"]
        assert_wall_response(route, resp, {:refused, %{code: "precondition_failed"}})
      end
    end
  end

  @tag :wall_routes
  test "a matching fingerprint does not grant access to a heading the pull still hides" do
    nested_private!(true)
    slug = slug("still-hidden")
    paper!(slug, [heading(), plain()])
    {bpml, rev, view} = pull_view(slug)
    fragment = ~s(<h2 id="h">Replacement</h2>)
    edited = String.replace(bpml, ~s(<h2 id="h"></h2>), fragment)
    assert edited != bpml
    copy = %{"bpml" => edited, "bpmlView" => view}
    op = %{"op" => "replace-block", "id" => "h", "bpml" => fragment}
    before = Content.get_paper(slug)

    for {route, path, body} <- [
          {:push, "/#{slug}/sync", Map.put(copy, "baseRev", rev)},
          {:ops, "/#{slug}/ops", %{"ops" => [op], "bpmlView" => view, "ifRev" => rev}},
          {:ingest, "", copy},
          {:check, "/validate", copy}
        ] do
      resp = post_paper(path, body)
      assert_wall_response(route, resp, {:refused, %{code: "bpml_unshown"}})
      refute resp.resp_body =~ heading()["text"]
      assert Content.get_paper(slug) == before
    end
  end

  @tag :wall_routes
  test "one paragraph replacement without a fingerprint fails check and push" do
    slug = slug("minimal")
    paper!(slug, [plain()])
    {bpml, rev} = pull(slug)
    edited = String.replace(bpml, "Plain.", "Edited.")
    assert edited != bpml
    before = Content.get_paper(slug)

    assert json_response(sync(slug, edited, rev), 412)["error"]["code"] == "precondition_failed"
    check = post_paper("/validate", %{"bpml" => edited})
    assert_wall_response(:check, check, {:refused, %{code: "precondition_failed"}})
    assert Content.get_paper(slug) == before
  end

  defp repeated_items do
    item = %{"id" => "i", "content" => [t("One.")]}
    %{"id" => "l", "type" => "list", "items" => [item, %{item | "content" => [t("Two.")]}]}
  end

  defp assert_json_pair(slug, body, verdict) do
    before = Content.get_paper(slug)
    check = post_paper("/validate", body)
    assert Content.get_paper(slug) == before
    write = post_paper("", body)
    assert_wall_response(:ingest, write, verdict)
    assert_wall_response(:check, check, verdict)

    if verdict == :ok,
      do: assert(stored_blocks(slug) == body["blocks"]),
      else: assert(Content.get_paper(slug) == before)
  end

  @tag :revision_view
  test "a current revision cannot replace redacted metadata, even alongside a visible edit" do
    paper_schema!([%{"name" => "source_doc", "type" => "string", "private" => true}])
    slug = slug("hidden-source")

    {:ok, paper} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "blocks" => [plain()],
          "source_doc" => "private-source"
        })
      )

    body = %{
      "slug" => slug,
      "blocks" => [replace_plain("Visible.")["block"]],
      "ifRev" => paper.content["rev"]
    }

    changed = Map.put(body, "source_doc", "other-source")
    assert_json_pair(slug, changed, {:refused, %{code: "bpml_unshown"}})
    assert_json_pair(slug, body, {:refused, %{code: "precondition_failed"}})
    assert Content.get_paper(slug).content["source_doc"] == "private-source"
  end

  @tag :wall_entry
  test "an addition that omits hidden labels preserves them" do
    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{"name" => "tags", "type" => "array", "private" => true},
      %{"name" => "description", "type" => "text", "private" => true}
    ])

    slug = slug("kept-labels")
    paper!(slug, [plain()])
    labels = Map.take(Content.get_paper(slug).content, ~w(description tags))
    assert map_size(labels) == 2
    {bpml, _} = pull(slug)
    check = post_paper("/validate", %{"slug" => slug, "bpml" => add_paragraph(bpml)})
    assert_wall_response(:check, check, :ok)
    refute check.resp_body =~ labels["description"]
    refute check.resp_body =~ hd(labels["tags"])["tag"]
    assert_json_pair(slug, %{"slug" => slug, "blocks" => [plain(), added()]}, :ok)
    assert Map.take(Content.get_paper(slug).content, ~w(description tags)) == labels
  end

  @tag :wall_entry
  test "validation never echoes an unregistered tag carried from the stored paper" do
    paper_schema!([%{"name" => "tags", "type" => "array", "private" => true}])
    slug = slug("removed-tag")
    paper = paper!(slug, [plain()])
    tag = "private-retired-tag"
    content = put_in(paper.content, ["tags", Access.at(0), "tag"], tag)
    before = paper |> Ecto.Changeset.change(content: content) |> Repo.update!()
    check = post_paper("/validate", %{"slug" => slug, "blocks" => [plain(), added()]})
    assert_wall_response(:check, check, {:refused, %{code: "unknown_tag"}})
    refute check.resp_body =~ tag
    assert Content.get_paper(slug).content == before.content
  end

  @tag :wall_entry
  test "sync create cannot replace a paper inserted just after the missing-row lookup" do
    slug = slug("create-race")
    body = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [plain()]})
    resp = insert_after_miss(slug, fn -> sync(slug, Bpml.print_paper(body), "0") end)
    assert json_response(resp, 409)["error"]["code"] == "paper_exists"
  end

  @tag :wall_inventory
  @tag :editor_wall
  test "chat cannot replace a paper inserted after its missing-row lookup" do
    session = slug("chat-race")
    slug = PlanPapers.slug_for(session, "req")

    assert {:error, :paper_exists} =
             insert_after_miss(slug, fn ->
               PlanPapers.publish(session, "req", "# Plan\n\nDo the work.")
             end)
  end

  defp insert_after_miss(slug, write) do
    winner = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [added()]})
    owner = self()
    ref = make_ref()

    # Repo query telemetry runs synchronously after the SELECT. Insert the
    # winner once, before the writer can act on its already empty result.
    handler = fn
      _,
      _,
      %{source: "documents", query: "SELECT " <> _, params: params, result: {:ok, %{num_rows: 0}}},
      _ ->
        if self() == owner and slug in params and not Process.get(ref, false) do
          Process.put(ref, true)
          {:ok, _} = Content.upsert_paper(winner)
          send(owner, {ref, Content.get_paper(slug)})
        end

      _, _, _, _ ->
        :ok
    end

    :ok = :telemetry.attach(ref, [:barkpark, :repo, :query], handler, nil)

    result =
      try do
        write.()
      after
        :telemetry.detach(ref)
        Process.delete(ref)
      end

    assert_received {^ref, %{} = inserted}
    assert Content.get_paper(slug) == inserted
    result
  end

  @tag :wall_inventory
  test "JSON validation and ingest hydrate the same unchanged sheet reference" do
    slug = slug("sheet")
    sheet_id = slug("cells")
    cells = %{"A1" => %{"v" => "Name"}, "A2" => %{"v" => "ready"}}
    tab = %{"name" => "Tab1", "frozen_rows" => 1, "cells" => cells}

    {:ok, doc} =
      Content.create_document(
        "sheet",
        %{"doc_id" => sheet_id, "content" => %{"locale" => "nb-NO", "tabs" => [tab]}},
        @ds
      )

    sheet = %{"type" => "sheet", "id" => "s", "ref" => sheet_id, "tab" => 0}
    body = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [plain(), sheet]})
    {:ok, _} = Content.upsert_paper(body)
    before = Content.get_paper(slug)
    assert [_, %{"snapshot" => %{"rows" => [["ready"]]}}] = before.content["blocks"]

    scoped =
      Map.merge(body, %{"workspace_id" => before.workspace_id, "project_id" => before.project_id})

    checks = for params <- [body, scoped], do: post_paper("/validate", params)
    assert Content.get_paper(slug) == before
    assert_wall_response(:ingest, post_paper("", body), :ok)
    assert stored_blocks(slug) == before.content["blocks"]
    for check <- checks, do: assert_wall_response(:check, check, :ok)

    # A stale caller-supplied snapshot must not mask a change in the sheet.
    content = put_in(doc.content, ["tabs", Access.at(0), "cells", "A2", "v"], "changed")
    doc |> Ecto.Changeset.change(content: content) |> Repo.update!()
    stale = Map.put(scoped, "blocks", before.content["blocks"])
    assert_json_pair(slug, stale, {:refused, %{code: "precondition_failed"}})
  end

  @tag :wall_inventory
  test "validating a sheet never creates a missing dataset" do
    dataset = slug("dry")
    project = Tenancy.get_default_project()
    sheet = %{"type" => "sheet", "id" => "s", "ref" => "unresolved"}
    params = %{"dataset" => dataset, "slug" => slug("sheet"), "blocks" => [plain(), sheet]}
    refute Tenancy.get_dataset(project.id, dataset)
    assert post_paper("/validate", params).status == 200
    refute Tenancy.get_dataset(project.id, dataset)
  end

  # The final draft lookup inside the publish transaction is the last SELECT
  # before INSERT. A collision here has to come from PostgreSQL's unique index.
  @tag :wall_inventory
  test "a unique-index collision on sync create is a paper_exists conflict" do
    slug = slug("late-insert")
    body = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [plain()]})
    winner = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [added()]})
    owner = self()
    ref = make_ref()
    draft = "drafts." <> slug

    handler = fn _, _, meta, _ ->
      if self() == owner do
        case meta do
          %{
            source: "documents",
            query: "SELECT " <> _,
            params: params,
            result: {:ok, %{num_rows: 0}}
          } ->
            if draft in params and Repo.in_transaction?() and not Process.get(ref, false) do
              Process.put(ref, true)
              {:ok, _} = Content.upsert_paper(winner)
            end

          %{
            result:
              {:error,
               %Postgrex.Error{postgres: %{code: :unique_violation, constraint: constraint}}}
          } ->
            send(owner, {ref, constraint})

          _ ->
            :ok
        end
      end
    end

    :ok = :telemetry.attach(ref, [:barkpark, :repo, :query], handler, nil)

    resp =
      try do
        sync(slug, Bpml.print_paper(body), "0")
      after
        :telemetry.detach(ref)
        Process.delete(ref)
      end

    assert_received {^ref, "documents_doc_id_type_dataset_id_index"}
    assert json_response(resp, 409)["error"]["code"] == "paper_exists"
  end

  # These writers run outside the HTTP handler. Exercise the same operations
  # the mounted editors and the approval task send to the paper store.
  defp editor(surface, slug) do
    raw = slug("writer")

    {:ok, _} =
      Barkpark.Auth.create_token(
        raw,
        "writer",
        @ds,
        ~w(read write publish),
        scope()[:workspace_id]
      )

    mount_editor(surface, slug, %{"api_token" => raw})
  end

  defp mount_editor(surface, slug, session) do
    conn = Plug.Test.init_test_session(scoped_conn(), session)

    path =
      case surface do
        :reader -> "/papers/#{slug}"
        :studio -> scoped_studio("/d/#{@ds}/studio/paper/#{slug}")
      end

    {:ok, view, _} = live(conn, path)
    if surface == :reader, do: render_click(view, "paper-toggle-edit", %{})
    socket = :sys.get_state(view.pid).socket
    assert socket.assigns.paper_doc.doc_id == slug
    socket
  end

  defp sidebar_fields(private) do
    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "description", "type" => "string", "private" => private == "description"},
      %{
        "name" => "tags",
        "type" => "array",
        "of" => [%{"type" => "object"}],
        "private" => private == "tags"
      }
    ]
  end

  defp create_sidebar_draft!(private) do
    paper_schema!(sidebar_fields(private))
    slug = slug("sidebar")
    content = LabelFixtures.with_labels(%{"blocks" => [plain()]}, 1)
    attrs = %{"doc_id" => slug, "title" => "Draft", "content" => content}
    {:ok, draft} = Content.create_document("paper", attrs, @ds, scope())
    Content.get_paper(draft.doc_id)
  end

  defp sidebar_draft!(private) do
    draft = create_sidebar_draft!(private)
    slug = Content.published_id(draft.doc_id)
    {_, _, member} = paper_member!()
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => member})
    {:ok, view, _} = live(conn, scoped_studio("/d/#{@ds}/studio/paper/#{slug}"))
    assert :sys.get_state(view.pid).socket.assigns.paper_doc.id == draft.id
    {view, draft}
  end

  defp change_sidebar_visibility!(private) do
    admin = slug("schema-admin")

    {:ok, _} =
      Barkpark.Auth.create_token(
        admin,
        "admin",
        @ds,
        ~w(read write admin),
        scope()[:workspace_id]
      )

    schema = %{
      "name" => "paper",
      "title" => "Papers",
      "visibility" => "public",
      "fields" => sidebar_fields(private)
    }

    assert post_json(scoped_studio("/v1/schemas/#{@ds}"), schema, admin).status == 201
  end

  defp add_sidebar_label(view) do
    render_submit(view, "sidebar-label-add", %{
      "tag" => "fixture-tag-2",
      "strength" => "80",
      "rationale" => "This label describes the second topic."
    })
  end

  @tag :wall_inventory
  @tag :sidebar_wall
  test "a pending sidebar description cannot replace a field made private after mount" do
    {view, before} = sidebar_draft!(nil)
    change_sidebar_visibility!("description")
    assert Content.get_paper(before.doc_id) == before

    for value <- ["Pending replacement", ""] do
      checked_write("sidebar-description-change", fn ->
        render_change(view, "sidebar-description-change", %{"value" => value})
        assert Content.get_paper(before.doc_id) == before
      end)

      assert :sys.get_state(view.pid).socket.assigns.flash["error"]
    end

    checked_write("sidebar-label-add", fn -> add_sidebar_label(view) end)
    saved = Content.get_paper(before.doc_id)
    assert saved.content["description"] == before.content["description"]
    assert [_, %{"tag" => "fixture-tag-2"}] = saved.content["tags"]
  end

  @tag :wall_inventory
  @tag :sidebar_wall
  test "the sidebar cannot append to tags hidden at mount even after they become visible" do
    {view, before} = sidebar_draft!("tags")
    change_sidebar_visibility!(nil)

    checked_write("sidebar-label-add", fn ->
      add_sidebar_label(view)
      assert Content.get_paper(before.doc_id) == before
    end)

    assert :sys.get_state(view.pid).socket.assigns.flash["error"]

    checked_write("sidebar-description-change", fn ->
      render_change(view, "sidebar-description-change", %{"value" => "Visible edit"})
    end)

    saved = Content.get_paper(before.doc_id)
    assert saved.content["description"] == "Visible edit"
    assert saved.content["tags"] == before.content["tags"]
  end

  defp save(:reader, socket, op), do: Edit.apply_op(socket, op).assigns.last_save_ok?
  defp save(:studio, socket, op), do: Paper.paper_pane_op(socket, op).assigns.last_paper_save_ok?

  defp edit(op, socket, mode) do
    op = Map.put(op, "if_rev", socket.assigns.paper_rev)
    if mode == :identified, do: Map.put(op, "request_id", Ecto.UUID.generate()), else: op
  end

  defp member_admin_editor(surface, slug) do
    user = Barkpark.AccountsFixtures.register_user("#{slug}@example.com")
    ws = scope()[:workspace_id]
    {:ok, _} = Tenancy.Auth.create_membership(ws, user.id, "member", "user")
    {:ok, session} = Barkpark.Accounts.create_user_session_token(user)
    raw = slug("admin")
    {:ok, token} = Barkpark.Auth.create_token(raw, "admin", @ds, ~w(read write publish admin), ws)
    socket = mount_editor(surface, slug, %{"api_token" => raw, "user_session" => session})
    assert socket.assigns.current_user.id == user.id
    assert socket.assigns.api_token.id == token.id
    {socket, token}
  end

  defp expired_admin_editor(surface, slug) do
    {socket, token} = member_admin_editor(surface, slug)
    past = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)
    token |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()
    refute Barkpark.Auth.token_live?(token)
    socket
  end

  @tag :wall_inventory
  @tag :sidebar_wall
  @tag :credential_wall
  test "an expired admin credential cannot authorize a member's private sidebar edit" do
    before = create_sidebar_draft!("description")
    socket = expired_admin_editor(:studio, before.doc_id)
    assert {_, %{"description" => description}} = socket.assigns.paper_editor_view
    assert description == before.content["description"]

    refused = Paper.sidebar_description_change(socket, "Pending admin edit")
    assert is_nil(refused.assigns.api_token)
    assert refused.assigns.flash["error"]
    assert Content.get_paper(before.doc_id) == before
  end

  @tag :wall_inventory
  @tag :sidebar_wall
  test "the sidebar requires the loaded view and both revisions" do
    {view, before} = sidebar_draft!(nil)
    socket = :sys.get_state(view.pid).socket

    for stale <- [
          Phoenix.Component.assign(socket, :paper_editor_view, nil),
          Phoenix.Component.assign(socket, :paper_rev, socket.assigns.paper_rev + 1)
        ] do
      assert Paper.sidebar_description_change(stale, "No proof").assigns.flash["error"]
      assert Content.get_paper(before.doc_id) == before
    end

    render_change(view, "sidebar-description-change", %{"value" => "Concurrent edit"})
    winner = Content.get_paper(before.doc_id)
    assert winner.content["description"] == "Concurrent edit"
    assert Paper.sidebar_description_change(socket, "Stale edit").assigns.flash["error"]
    assert Content.get_paper(before.doc_id) == winner
  end

  defp save_as_member(:reader, :batch, socket, op),
    do: Edit.apply_ops(socket, [op]).assigns.last_save_ok?

  defp save_as_member(surface, mode, socket, op),
    do: save(surface, socket, edit(op, socket, mode))

  test "an identified editor save preserves a legacy string ref without printing a receipt" do
    slug = slug("editor-receipt")
    links = %{"id" => "links", "type" => "paper-links", "refs" => ["legacy-ref"]}
    paper!(slug, [plain(), links])
    socket = editor(:reader, slug)
    op = replace_plain("Saved.")

    assert save_as_member(:reader, :identified, socket, op)
    assert stored_blocks(slug) == [op["block"], links]
  end

  for {surface, mode} <- [
        reader: :single,
        reader: :identified,
        reader: :batch,
        studio: :single,
        studio: :identified
      ] do
    @tag :credential_wall
    test "#{surface} #{mode} refuses a token narrowed to tasks after mount even with a member session" do
      slug = slug("tasks-refresh")
      paper!(slug, [plain()])
      {socket, token} = member_admin_editor(unquote(surface), slug)
      before = Content.get_paper(slug)
      op = replace_plain("Visible edit.")
      save = fn -> save_as_member(unquote(surface), unquote(mode), socket, op) end

      token = token |> Ecto.Changeset.change(permissions: ~w(read tasks)) |> Repo.update!()
      refute save.()
      assert Content.get_paper(slug) == before

      token |> Ecto.Changeset.change(permissions: ~w(read tasks write publish)) |> Repo.update!()
      assert save.()
      assert stored_blocks(slug) == [op["block"]]
    end

    @tag :wall_inventory
    @tag :credential_wall
    test "#{surface} #{mode} drops expired admin visibility while a member can still edit" do
      slug = slug("expired")
      nested_private!(true)
      paper!(slug, [heading(), plain()])
      socket = expired_admin_editor(unquote(surface), slug)
      assert {_, %{"blocks" => [shown | _]}} = socket.assigns.paper_editor_view
      assert shown == heading()
      before = Content.get_paper(slug)

      write = &save_as_member(unquote(surface), unquote(mode), socket, &1)

      # LiveView acknowledges the save. Also verify the wall's 412 refusal
      # so an unrelated authorization failure cannot satisfy this test.
      assert {:refused, %{code: "precondition_failed"}} = WriteWall.missing_view()

      for op <- [
            %{"op" => "remove-block", "id" => "h"},
            %{"op" => "replace-block", "id" => "h", "block" => %{heading() | "text" => "Changed"}}
          ] do
        checked_call({WriteWall, :missing_view, 0}, unquote(surface), fn -> refute write.(op) end)
        assert Content.get_paper(slug) == before
      end

      assert write.(replace_plain("Member edit."))
      assert stored_blocks(slug) == [heading(), replace_plain("Member edit.")["block"]]
    end
  end

  for surface <- [:reader, :studio], mode <- [:single, :identified] do
    @tag :wall_inventory
    @tag :editor_wall
    test "#{surface} #{mode} preserves a field hidden at save and accepts a visible edit" do
      slug = slug("editor")
      nested_private!(false)
      paper!(slug, [heading(), plain()])
      paper = Content.get_paper(slug)
      socket = editor(unquote(surface), slug)
      op = edit(%{"op" => "remove-block", "id" => "h"}, socket, unquote(mode))

      nested_private!(true)
      saved = save(unquote(surface), socket, op)
      refute saved
      assert Content.get_paper(slug) == paper

      visible = edit(replace_plain("Edited."), socket, unquote(mode))
      assert checked_write(unquote(surface), fn -> save(unquote(surface), socket, visible) end)
      assert stored_blocks(slug) == [heading(), visible["block"]]
    end
  end

  for surface <- [:reader, :studio] do
    @tag :wall_inventory
    @tag :editor_wall
    test "#{surface} cannot erase a field revealed after opening at the same revision" do
      slug = slug("revealed")
      nested_private!(true)
      paper!(slug, [heading(), plain()])
      socket = editor(unquote(surface), slug)
      before = Content.get_paper(slug)
      nested_private!(false)
      op = edit(%{"op" => "remove-block", "id" => "h"}, socket, :identified)
      saved = save(unquote(surface), socket, op)
      refute saved
      assert Content.get_paper(slug) == before
    end

    @tag :wall_inventory
    @tag :editor_wall
    test "#{surface} cannot use a newer revision than the editor opened" do
      slug = slug("stale-editor")
      paper = paper!(slug, [heading(), plain()])
      socket = editor(unquote(surface), slug)

      {:ok, _} =
        Content.apply_paper_block_op(slug, replace_plain("Concurrent edit"), @ds,
          if_rev: paper.content["rev"]
        )

      winner = Content.get_paper(slug)
      assert winner.content["rev"] > socket.assigns.paper_rev

      op = edit(replace_plain("Stale edit"), socket, :identified)

      for rev <- [socket.assigns.paper_rev, winner.content["rev"]] do
        saved = save(unquote(surface), socket, Map.put(op, "if_rev", rev))
        refute saved
        assert Content.get_paper(slug) == winner
      end
    end
  end

  @tag :wall_inventory
  @tag :editor_wall
  test "the reader's legacy batch uses its own buffer revision" do
    slug = slug("legacy-editor")
    paper!(slug, [heading(), plain()])
    socket = editor(:reader, slug)
    {:ok, _} = Content.apply_paper_block_op(slug, replace_plain("Concurrent edit"))
    winner = Content.get_paper(slug)
    result = Edit.apply_ops(socket, [replace_plain("Stale edit")])
    refute result.assigns.last_save_ok?
    assert Content.get_paper(slug) == winner
  end

  @tag :wall_inventory
  @tag :editor_wall
  test "a chat approval cannot replace a paper edited after projection" do
    session = slug("session")
    plan = "# Plan\n\nDo the work."

    assert {:ok, %{paper_id: slug}} = PlanPapers.publish(session, "req", plan)

    {:ok, _} = Content.apply_paper_block_op(slug, %{"op" => "append-block", "block" => added()})
    winner = Content.get_paper(slug)
    result = PlanPapers.publish(session, "req", plan)
    assert Content.get_paper(slug) == winner
    assert {:error, :paper_exists} = result

    assert {:ok, _} = checked_write(:chat, fn -> PlanPapers.publish(session, "new", plan) end)
  end

  # Start with every compiled write and check plugin declarations against
  # their mounts. Include controllers that call the paper API even if their
  # paths don't say "papers" (e.g. the playground seed). Separate records
  # such as a saved master, a proposal or a release candidate aren't papers.
  @writes for r <- BarkparkWeb.Router.__routes__(),
              r.verb in [:post, :patch, :put, :delete],
              do: {r.verb, r.path, r.plug, r.plug_opts}

  @plugin_writes for {verb, path, controller, action, _} <-
                       Barkpark.Plugins.Registry.collect_routes(),
                     verb in [:post, :patch, :put, :delete],
                     do: {verb, path, controller, action}

  @writers for controller <- (@writes ++ @plugin_writes) |> Enum.map(&elem(&1, 2)) |> Enum.uniq(),
               {:ok, {^controller, [imports: imports]}} =
                 :beam_lib.chunks(:code.which(controller), [:imports]),
               Enum.any?(imports, fn {mod, fun, _} ->
                 mod in [BpmlView, Barkpark.Plugins.Bulldocs.Masters] or
                   fun in [
                     :upsert_paper,
                     :upsert_blocks_doc,
                     :apply_paper_block_op,
                     :apply_paper_block_ops,
                     :apply_paper_block_ops_once
                   ]
               end),
               do: controller

  @other_records [
                   {BarkparkWeb.PaperMastersController, :create},
                   {BarkparkWeb.TasksController, :papers},
                   {BarkparkWeb.CycleFleetController, :stage_release_paper},
                   {BarkparkWeb.BulldocsFormController, :submit}
                 ] ++
                   for(
                     action <- [
                       :propose,
                       :render_doc,
                       :ingest_session,
                       :apply_session_op,
                       :append_session_event,
                       :touch_session_conversation
                     ],
                     do: {BarkparkWeb.BulldocsIngestController, action}
                   )

  @routes for {_, path, controller, action} = route <- @writes,
              controller in @writers or "papers" in String.split(path, "/"),
              {controller, action} not in @other_records,
              do: route

  @tag :wall_inventory
  test "the compiled inventory includes all declared paper writes" do
    for {verb, path, controller, action} <- @plugin_writes,
        controller in @writers or "papers" in String.split(path, "/"),
        {controller, action} not in @other_records do
      assert Enum.any?(@routes, fn {method, mount, plug, handler} ->
               {method, plug, handler} == {verb, controller, action} and
                 String.ends_with?(mount, path)
             end),
             "missing paper route #{verb} #{path}"
    end

    IO.puts("Paper writes and validation: " <> Enum.map_join(@routes, ", ", &elem(&1, 1)))
    assert length(@routes) == 12
  end

  # A successful append or seed alone cannot prove the wall ran. Count the
  # actual shared check around each request, without tracing its arguments.
  defp checked_request(path, body, token \\ @token) do
    checked_write(path, fn -> post_json(path, body, token) end)
  end

  defp checked_write(writer, write),
    do: checked_call({BpmlView, :checked_target, 4}, writer, write)

  defp checked_call({module, _, _} = mfa, writer, write) do
    Code.ensure_loaded!(module)
    session = :trace.session_create(:paper_routes, self(), [])

    try do
      assert :trace.function(session, mfa, true, [:call_count]) == 1

      result = write.()

      {:call_count, count} = :trace.info(session, mfa, :call_count)
      assert count > 0, "#{writer} bypassed the paper wall"
      result
    after
      :trace.session_destroy(session)
    end
  end

  for {verb, path, controller, action} <- @routes do
    @tag :wall_inventory
    @tag :wall_entry
    test "#{verb} #{path} reaches the shared paper wall" do
      assert unquote(verb) == :post
      exercise_route(unquote(controller), unquote(action), unquote(path))
    end
  end

  defp exercise_route(BarkparkWeb.PlaygroundController, :provision, path) do
    token = slug("admin")
    {:ok, _} = Barkpark.Auth.create_token(token, "seed", "test", ~w(read write admin))
    assert checked_request(path, %{}, token).status == 201
  end

  defp exercise_route(BarkparkWeb.BulldocsIngestController, action, path) do
    slug = slug("routes-#{action}")
    if action != :create, do: paper!(slug, [plain()])
    before = Content.get_paper(slug)
    body = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [plain(), repeated_items()]})
    bpml = Bpml.print_paper(body)
    op = %{"op" => "append-block", "block" => repeated_items()}

    payloads =
      case action do
        :apply_op -> [op, %{"ops" => [op]}]
        :sync -> [%{"baseRev" => elem(pull(slug), 1), "bpml" => bpml}]
        :create -> [body]
        kind when kind in [:ingest, :validate] -> [body, %{"bpml" => bpml}]
      end

    for payload <- payloads do
      resp = checked_request(String.replace(path, ":slug", slug), payload)
      route = if action == :validate, do: :check, else: action
      assert_wall_response(route, resp, {:refused, %{code: "bpml"}})
      assert resp.resp_body =~ "list item id"
      assert Content.get_paper(slug) == before
    end
  end

  defp exercise_route(controller, action, path)
       when controller in [BarkparkWeb.PaperOpsController, BarkparkWeb.PaperMastersController] do
    {ws, project, token} = paper_member!()
    slug = slug("core-#{action}")
    paper!(slug, [plain(), %{"id" => "sec", "type" => "section", "blocks" => [heading()]}])

    path =
      path
      |> String.replace(":workspace_slug", ws.slug)
      |> String.replace(":project_slug", project.slug)
      |> String.replace(":slug", slug)

    base = "/w/#{ws.slug}/p/#{project.slug}/v1/papers/#{slug}/masters"

    req = &post_json(&1, &2, token)

    if action == :apply_op do
      op = %{
        "op" => "replace-block",
        "id" => "p1",
        "block" => %{plain() | "content" => [t("Edited.")]}
      }

      before = Content.get_paper(slug)
      body = %{"ops" => [op], "ifRev" => before.content["rev"]}

      assert_view_refused(req.(path, Map.put(body, "bpmlView", "stale")), before)
      assert_view_refused(checked_request(path, body, token), before)
      {_, _, view} = pull_view(slug)
      assert checked_request(path, Map.put(body, "bpmlView", view), token).status == 200
      assert hd(stored_blocks(slug)) == op["block"]
    else
      master = json_response(req.(base, %{"blockId" => "sec"}), 201)["docId"]

      if action == :insert do
        path = String.replace(path, ":master_id", master)

        for mode <- ["detached", "linked"] do
          before = Content.get_paper(slug)
          assert_view_refused(req.(path, %{"mode" => mode, "bpmlView" => "stale"}), before)
          assert checked_request(path, %{"mode" => mode}, token).status == 200
        end
      else
        [id] =
          json_response(req.("#{base}/#{master}/insert", %{"mode" => "linked"}), 200)["blockIds"]

        path = String.replace(path, ":block_id", id)
        body = if action == :pin, do: %{"pin" => true}, else: %{}
        before = Content.get_paper(slug)
        assert_view_refused(checked_request(path, body, token), before)
        {_, _, view} = pull_view(slug)
        assert checked_request(path, Map.put(body, "bpmlView", view), token).status == 200
        last = List.last(stored_blocks(slug))

        if action == :pin,
          do: assert(is_binary(last["version"])),
          else: assert(last["type"] == "section")
      end
    end
  end

  defp paper_member! do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    token = slug("member")
    {:ok, member} = Barkpark.Auth.create_token(token, "member", @ds, ~w(read write publish))
    {:ok, _} = Tenancy.Auth.create_membership(ws.id, member.id, "member", "api_token")
    {ws, project, token}
  end

  for append <- [:member, :detached, :linked] do
    @tag :wall_preservation
    test "#{append} append without a view preserves the untouched legacy list" do
      {ws, project, token} = paper_member!()
      slug = slug("append-#{unquote(append)}")
      list = legacy_list()
      section = %{"id" => "sec", "type" => "section", "blocks" => [heading()]}
      paper = paper!(slug, [list, section])
      base = "/w/#{ws.slug}/p/#{project.slug}/v1/papers/#{slug}"

      resp =
        case unquote(append) do
          :member ->
            op = %{"op" => "append-block", "block" => added()}
            post_json(base <> "/ops", %{"ifRev" => paper.content["rev"], "ops" => [op]}, token)

          mode ->
            master = post_json(base <> "/masters", %{"blockId" => "sec"}, token)
            id = json_response(master, 201)["docId"]
            post_json("#{base}/masters/#{id}/insert", %{"mode" => to_string(mode)}, token)
        end

      assert %{"blockIds" => [id]} = json_response(resp, 200)
      assert [^list, ^section, %{"id" => ^id}] = stored_blocks(slug)
    end
  end

  for key <- ~w(description tags), proof? <- [false, true] do
    @tag :wall_preservation
    test "BPML validation checks the hidden #{key} override with fingerprint=#{proof?}" do
      key = unquote(key)

      paper_schema!([
        %{"name" => "title", "type" => "string"},
        %{
          "name" => key,
          "type" => if(key == "tags", do: "array", else: "text"),
          "private" => true
        }
      ])

      slug = slug("override-#{key}")
      paper!(slug, [plain()])
      before = Content.get_paper(slug)
      {bpml, _, view} = pull_view(slug)

      params =
        if unquote(proof?), do: %{"bpml" => bpml, "bpmlView" => view}, else: %{"bpml" => bpml}

      assert_wall_response(:check, post_paper("/validate", params), :ok)

      replacement = LabelFixtures.paper_attrs()[key]
      refute replacement == before.content[key]
      body = Map.put(params, key, replacement)
      check = post_paper("/validate", body)
      assert Content.get_paper(slug) == before
      verdict = {:refused, %{code: "bpml_unshown"}}
      assert_wall_response(:ingest, post_paper("", body), verdict)
      assert Content.get_paper(slug) == before
      assert_wall_response(:check, check, verdict)
    end
  end

  defp assert_view_refused(resp, before) do
    assert json_response(resp, 412)["error"]["code"] == "precondition_failed"
    assert Content.get_paper(before.doc_id) == before
  end

  @route_variants for edit <- [
                        :clear_html,
                        :duplicate_id,
                        :slugless,
                        :json_replace,
                        :repeated_item,
                        :description,
                        :tags
                      ],
                      fingerprint? <- [false, true],
                      do: {edit, fingerprint?}

  # The table covers printable blocks with stable ids and a current revision.
  # It excludes stale views and visibility changes (covered separately), creates,
  # concurrent writes, malformed BPML and blocks that cannot be printed.
  @tag :wall_routes
  @tag :wall_matrix
  test "push, ops, ingest and check agree with the write wall for all 40 edits" do
    seed = {37, 249, 283}
    IO.puts("BPML route matrix seed: exsss #{inspect(seed)}")
    :rand.seed(:exsss, seed)
    section = %{"id" => "s", "type" => "section", "blocks" => [heading()]}
    paragraph = plain()
    stored = [paragraph, section]

    edits = [
      add: stored ++ [%{paragraph | "id" => "new"}],
      reorder: [section, paragraph],
      replace: [%{paragraph | "content" => [t("Replacement")]}, section],
      remove: [section],
      nested: [paragraph, put_in(section, ["blocks", Access.at(0), "text"], "Changed")]
    ]

    cases =
      for fingerprint? <- [false, true],
          {edit, target} <- edits,
          route <- [:push, :ops, :ingest, :check],
          do: {fingerprint?, edit, target, route}

    exercised =
      for {fingerprint?, edit, target, route} <- Enum.shuffle(cases) do
        slug = slug("matrix-#{route}-#{edit}")
        paper!(slug, stored)
        {bpml, rev, view} = pull_view(slug)
        {:ok, parsed} = Bpml.parse_paper(bpml)
        edited = Bpml.print_paper(Map.put(parsed, "blocks", target))
        proof = if fingerprint?, do: %{"bpmlView" => view}, else: %{}
        verdict = Bpml.WriteWall.check_target_view(stored, target, proof["bpmlView"])
        # Anchor the oracle independently so a constant wall cannot agree with itself.
        allowed? = fingerprint? or edit in [:add, :reorder]

        assert_view_verdict(verdict, allowed?)

        before = Content.get_paper(slug)

        resp =
          case route do
            :push ->
              post_paper("/#{slug}/sync", Map.merge(proof, %{"bpml" => edited, "baseRev" => rev}))

            :ops ->
              {:ok, ^target, ops} = Bpml.Diff.derive_target(stored, target)
              post_paper("/#{slug}/ops", Map.put(proof, "ops", ops))

            :ingest ->
              post_paper("", Map.put(proof, "bpml", edited))

            :check ->
              post_paper("/validate", Map.put(proof, "bpml", edited))
          end

        assert_wall_response(route, resp, verdict)

        if route == :check or not allowed? do
          assert Content.get_paper(slug) == before
        else
          assert stored_blocks(slug) == target
        end

        {fingerprint?, edit, route}
      end

    assert MapSet.size(MapSet.new(exercised)) == 40
    assert MapSet.size(MapSet.new(@route_variants)) == 14
  end

  # The 40 ifRev-only cases include a visible nested edit and a heading
  # whose text may be hidden. Neither visibility setting replaces a fingerprint.
  @tag :wall_matrix
  @tag :revision_view
  test "ifRev alone permits only intact additions and reorders under both visibility settings" do
    seed = {37, 249, 283}
    IO.puts("BPML revision matrix seed: exsss #{inspect(seed)}")
    :rand.seed(:exsss, seed)
    stored = [heading(), plain()]

    edits = [
      add: stored ++ [%{plain() | "id" => "more"}],
      reorder: Enum.reverse(stored),
      replace: [%{heading() | "text" => "Changed"}, plain()],
      remove: [plain()],
      nested: [heading(), replace_plain("Nested.")["block"]]
    ]

    cases =
      for visible? <- [true, false],
          {edit, target} <- edits,
          route <- [:ops, :ingest, :push, :check],
          do: {visible?, edit, target, route}

    exercised =
      for {visible?, edit, target, route} <- Enum.shuffle(cases) do
        nested_private!(not visible?)
        slug = slug("revision-#{route}-#{edit}")
        paper!(slug, stored)
        {bpml, rev, _} = pull_view(slug)
        assert bpml =~ heading()["text"] == visible?
        {:ok, parsed} = Bpml.parse_paper(bpml)
        edited = Bpml.print_paper(Map.put(parsed, "blocks", target))
        {:ok, ^target, ops} = Bpml.Diff.derive_target(stored, target)
        proof = %{"ifRev" => rev}
        before = Content.get_paper(slug)

        {path, body} =
          case route do
            :ops -> {"/#{slug}/ops", %{"ops" => ops}}
            :ingest -> {"", %{"slug" => slug, "blocks" => target}}
            :push -> {"/#{slug}/sync", %{"bpml" => edited}}
            :check -> {"/validate", %{"slug" => slug, "blocks" => target}}
          end

        allowed? = edit in [:add, :reorder]
        verdict = Bpml.WriteWall.check_target_view(stored, target, nil)
        assert_view_verdict(verdict, allowed?)
        assert_wall_response(route, post_paper(path, Map.merge(body, proof)), verdict)

        if route == :check or not allowed? do
          assert Content.get_paper(slug) == before
        else
          assert stored_blocks(slug) == target
        end

        {visible?, edit, route}
      end

    assert MapSet.size(MapSet.new(exercised)) == 40
  end

  defp assert_view_verdict(verdict, true), do: assert(verdict == :ok)

  defp assert_view_verdict(verdict, false),
    do: assert({:refused, %{code: "precondition_failed"}} = verdict)

  # These additional cases pair JSON validation and ingest and exercise route-specific inputs.
  # HTML can only remove all blocks. A second block with the same id is
  # ambiguous even with a current view. A working copy can omit its slug.
  for {edit, fingerprint?} <- @route_variants do
    @tag :wall_routes
    @tag :wall_matrix
    @tag :wall_variants
    @tag edit: edit, fingerprint?: fingerprint?
    test "route matrix #{edit} with fingerprint=#{fingerprint?}", %{
      edit: edit,
      fingerprint?: fingerprint?
    } do
      slug = slug("matrix-#{edit}")

      if edit in [:description, :tags] do
        paper_schema!([
          %{"name" => "title", "type" => "string"},
          %{
            "name" => to_string(edit),
            "type" => if(edit == :tags, do: "array", else: "text"),
            "private" => true
          }
        ])
      end

      stored = [plain()]
      paper!(slug, stored)
      {bpml, rev, view} = pull_view(slug)
      before = Content.get_paper(slug)
      proof = if fingerprint?, do: %{"bpmlView" => view}, else: %{}
      replacement = %{plain() | "content" => [t("Edited.")]}

      case edit do
        :clear_html ->
          html = "<p>HTML only</p>"

          body =
            LabelFixtures.paper_attrs(%{
              "slug" => slug,
              "body_html" => html,
              "clear_blocks" => true
            })

          verdict = Bpml.WriteWall.check_target_view(stored, [], proof["bpmlView"])
          assert_view_verdict(verdict, fingerprint?)
          assert_wall_response(:ingest, post_paper("", Map.merge(body, proof)), verdict)

          if fingerprint? do
            paper = Content.get_paper(slug)
            assert is_nil(Barkpark.PortableDoc.Projection.read_blocks(paper.content))
            assert paper.content["body_html"] == html
          else
            assert Content.get_paper(slug) == before
          end

        :duplicate_id ->
          target = stored ++ [replacement]

          verdict = Bpml.WriteWall.target(stored, stored, target)
          assert {:refused, %{code: "bpml"}} = verdict

          {:ok, parsed} = Bpml.parse_paper(bpml)
          body = parsed |> Map.put("blocks", target) |> Map.merge(proof)
          push = %{"bpml" => Bpml.print_paper(body), "baseRev" => rev}

          assert_wall_response(
            :push,
            post_paper("/#{slug}/sync", Map.merge(push, proof)),
            verdict
          )

          assert_json_pair(slug, body, verdict)

        :json_replace ->
          {:ok, parsed} = Bpml.parse_paper(bpml)
          body = parsed |> Map.put("blocks", [replacement]) |> Map.merge(proof)
          verdict = Bpml.WriteWall.check_target_view(stored, [replacement], proof["bpmlView"])
          assert_view_verdict(verdict, fingerprint?)
          assert_json_pair(slug, body, verdict)

        kind when kind in [:repeated_item, :description, :tags] ->
          {:ok, parsed} = Bpml.parse_paper(bpml)

          {body, code} =
            if kind == :repeated_item do
              {Map.put(parsed, "blocks", stored ++ [repeated_items()]), "bpml"}
            else
              key = to_string(kind)
              assert parsed[key] in [nil, []]
              replacement = LabelFixtures.paper_attrs()[key]
              refute replacement == before.content[key]
              {Map.put(parsed, key, replacement), "bpml_unshown"}
            end

          verdict = {:refused, %{code: code}}
          push = %{"baseRev" => rev, "bpml" => Bpml.print_paper(body)}

          assert_wall_response(
            :push,
            post_paper("/#{slug}/sync", Map.merge(push, proof)),
            verdict
          )

          assert Content.get_paper(slug) == before
          assert_json_pair(slug, Map.merge(body, proof), verdict)
          direct = Map.put(proof, "bpml", push["bpml"])
          assert_wall_response(:ingest, post_paper("", direct), verdict)
          assert Content.get_paper(slug) == before

          if kind in [:description, :tags] do
            html = body |> Map.delete("blocks") |> Map.merge(proof)
            html = Map.merge(html, %{"body_html" => "<p>Text</p>", "clear_blocks" => true})
            assert_wall_response(:ingest, post_paper("", html), verdict)
            assert Content.get_paper(slug) == before
          end

        :slugless ->
          # Give the copy distinct metadata so a mistaken create passes dedup.
          {:ok, parsed} = Bpml.parse_paper(bpml)

          edited =
            parsed
            |> Map.delete("slug")
            |> Map.put("title", "A revised title for this paragraph")
            |> Map.put("blocks", [replacement])
            |> Bpml.print_paper()

          assert {:ok, copy} = Bpml.parse_copy(edited)
          refute copy["slug"]
          assert copy["blocks"] == [replacement]
          verdict = Bpml.WriteWall.check_target_view(stored, [replacement], proof["bpmlView"])
          assert_view_verdict(verdict, fingerprint?)
          body = Map.put(proof, "bpml", edited)
          check = post_paper("/validate", Map.put(body, "slug", slug))
          assert Content.get_paper(slug) == before
          push = post_paper("/#{slug}/sync", Map.put(body, "baseRev", rev))
          assert_wall_response(:push, push, verdict)
          assert_wall_response(:check, check, verdict)

          if fingerprint?,
            do: assert(stored_blocks(slug) == [replacement]),
            else: assert(Content.get_paper(slug) == before)
      end
    end
  end

  test "new papers reject duplicate top-level ids through ingest, push and targeted check" do
    slug = slug("duplicate-create")
    body = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => [plain(), plain()]})
    bpml = Bpml.print_paper(body)
    verdict = {:refused, %{code: "bpml"}}
    assert_wall_response(:ingest, post_paper("", body), verdict)
    assert_wall_response(:push, sync(slug, bpml, "0"), verdict)
    assert_wall_response(:check, post_paper("/validate", %{"bpml" => bpml}), verdict)

    assert_wall_response(
      :check,
      post_paper("/validate", %{"slug" => slug, "bpml" => bpml}),
      verdict
    )

    refute Content.get_paper(slug)
  end

  test "a targeted check of a new paper reports a conflicting document slug like push" do
    slug = slug("create-target")
    bpml = Bpml.print_paper(%{"slug" => slug("other"), "blocks" => [plain()]})
    verdict = {:refused, %{code: "slug_mismatch"}}
    assert_wall_response(:push, sync(slug, bpml, "0"), verdict)

    assert_wall_response(
      :check,
      post_paper("/validate", %{"slug" => slug, "bpml" => bpml}),
      verdict
    )

    refute Content.get_paper(slug)
  end

  # A copy without the fingerprint (a bp from before it) is read against the
  # view it may have been pulled under: a block that lacks what the view shows
  # now is untouched when it spells as the view without it, and kept.
  test "without a fingerprint, editing a block the view began to show between pull and push is refused by name" do
    nested_private!(true)
    slug = slug("no-fingerprint-edit")
    paper!(slug, [heading(), plain()])
    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)
    before = Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content

    nested_private!(false)
    edited = String.replace(bpml, ~s(<h2 id="h"></h2>), ~s(<h3 id="h"></h3>))
    body = json_response(sync(slug, edited, rev), 412)

    assert body["error"]["code"] == "precondition_failed"
    assert body["error"]["message"] =~ ~s(block "h")
    assert body["error"]["message"] =~ "blocks[0].text"
    assert body["error"]["hint"] =~ "bp paper pull"
    assert Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content == before
  end

  defp added, do: %{"id" => "new", "type" => "paragraph", "content" => [t("Added.")]}

  defp add_paragraph(bpml),
    do: String.replace(bpml, "</paper>", ~s(<p id="new">Added.</p></paper>))

  defp assert_safe_addition(slug, bpml, rev) do
    answer = json_response(sync(slug, add_paragraph(bpml), rev), 200)
    assert [heading(), plain(), added()] == stored_blocks(slug)
    assert Enum.any?(answer["notes"] || [], &(&1 =~ ~s(block "h")))
    answer
  end

  test "without a fingerprint, a block the view began to show keeps its stored bytes when another block is added" do
    nested_private!(true)
    slug = slug("no-fingerprint")
    paper!(slug, [heading(), plain()])
    {bpml, rev} = pull(slug)

    nested_private!(false)

    assert_safe_addition(slug, bpml, rev)
  end

  # The schema keeps no history, so no name in the current one says what a
  # fingerprint-less copy's view hid: a declaration removed since the pull
  # still hid its field, and a stored key the print spells under another name
  # is hidden by its stored name.
  test "without a fingerprint, a private block field whose declaration is removed between pull and push keeps its stored text" do
    nested_private!(true)
    slug = slug("no-fingerprint-removed")
    paper!(slug, [heading(), plain()])
    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)

    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{"name" => "blocks", "type" => "array"}
    ])

    answer = assert_safe_addition(slug, bpml, rev)

    edited = String.replace(answer["bpml"], "Plain.", "Plain, again.")
    stale = String.replace(edited, ~s(<h2 id="h">PRIVATE_HEADING</h2>), ~s(<h3 id="h"></h3>))

    assert json_response(sync(slug, stale, answer["rev"]), 412)["error"]["message"] =~
             ~s(block "h")

    assert [heading(), plain(), added()] == stored_blocks(slug)
  end

  test "without a fingerprint, a private stored key the print spells under another name keeps its stored bytes" do
    private_field!("content")
    slug = slug("no-fingerprint-respelled")
    held = %{"id" => "h", "type" => "heading", "level" => 2, "content" => [t("PRIVATE_HEADING")]}
    paper!(slug, [held, %{"id" => "q", "type" => "quote", "text" => "Quoted."}])
    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)

    private_field!("unrelated")
    json_response(sync(slug, add_paragraph(bpml), rev), 200)

    assert [held, %{"id" => "q", "type" => "quote", "text" => "Quoted."}, added()] ==
             stored_blocks(slug)
  end

  test "without a fingerprint, a sibling added beside a nested block the view hid part of is refused, and the block keeps its text" do
    section_private!(true)
    slug = slug("no-fingerprint-sibling")

    section = %{
      "id" => "s",
      "type" => "section",
      "blocks" => [heading(), %{"id" => "sp", "type" => "paragraph", "content" => [t("Inside.")]}]
    }

    paper!(slug, [section, plain()])
    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)
    before = Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content

    section_private!(false)

    added =
      String.replace(
        bpml,
        ~s(<p id="sp">Inside.</p>),
        ~s(<p id="sp">Inside.</p>\n<p id="sn">Added.</p>)
      )

    assert added != bpml
    body = json_response(sync(slug, added, rev), 412)

    assert body["error"]["code"] == "precondition_failed"
    assert body["error"]["message"] =~ ~s(block "s")
    assert body["error"]["message"] =~ "blocks[0].blocks[0].text"
    assert Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content == before
  end

  # A copy without the fingerprint that empties a field the view shows cannot
  # be told from one pulled where the view hid it, so the field stays; the
  # same deletion with the fingerprint is written.
  test "without a fingerprint, emptying a field the view shows keeps it and says so; with one it is written" do
    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "meta",
        "type" => "object",
        "fields" => [%{"name" => "text", "type" => "string", "private" => true}]
      },
      %{"name" => "blocks", "type" => "array"}
    ])

    slug = slug("no-fingerprint-delete")
    paper!(slug, [heading(), plain()])
    {bpml, rev, view} = pull_view(slug)
    assert bpml =~ ~s(<h2 id="h">PRIVATE_HEADING</h2>)

    deleted = String.replace(bpml, ~s(<h2 id="h">PRIVATE_HEADING</h2>), ~s(<h2 id="h"></h2>))
    answer = sync(slug, deleted, rev) |> json_response(200)

    assert [heading(), plain()] == stored_blocks(slug)
    assert Enum.any?(answer["notes"] || [], &(&1 =~ ~s(block "h") and &1 =~ "bpmlView"))

    {_bpml, rev, view} = if answer["rev"] == rev, do: {bpml, rev, view}, else: pull_view(slug)
    written = sync_view(slug, deleted, rev, view) |> json_response(200)

    assert [%{"id" => "h"} = h, _] = stored_blocks(slug)
    assert h["text"] in [nil, ""]
    refute Enum.any?(written["notes"] || [], &(&1 =~ ~s(block "h")))
  end

  # What the view hid at the pull is not in any schema row's timestamp: a
  # workspace's own row is deleted outright (the older shared row it gave way
  # to shows the field), and a named type changes on its own row.
  defp shared_paper_schema!(private?) do
    shared =
      from(s in SchemaDefinition,
        where: s.name == "paper" and is_nil(s.workspace_id) and s.dataset == @ds
      )

    Repo.delete_all(shared)

    Repo.insert!(%SchemaDefinition{
      name: "paper",
      title: "Papers",
      visibility: "public",
      dataset: @ds,
      fields: heading_fields(private?)
    })
  end

  @tag :pull_proof
  test "without a fingerprint, a workspace schema deleted between pull and push, uncovering an older shared one, cannot overwrite the field it hid" do
    shared_paper_schema!(false)
    nested_private!(true)
    slug = slug("no-fingerprint-override-deleted")
    paper!(slug, [heading(), plain()])
    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)
    before = Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content

    assert {:ok, _} = Content.delete_schema("paper", @ds, scope() ++ [force: true])
    {now, _rev} = pull(slug)
    assert now =~ ~s(<h2 id="h">PRIVATE_HEADING</h2>)
    filled = String.replace(bpml, ~s(<h2 id="h"></h2>), ~s(<h2 id="h">Filled</h2>))
    assert post_paper("/#{slug}/sync", %{"ifRev" => rev, "bpml" => filled}).status == 412

    edited = String.replace(bpml, ~s(<h2 id="h"></h2>), ~s(<h3 id="h"></h3>))
    body = json_response(sync(slug, edited, rev), 412)
    assert body["error"]["code"] == "precondition_failed"
    assert body["error"]["message"] =~ ~s(block "h")
    assert body["error"]["message"] =~ "blocks[0].text"
    assert Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content == before

    assert_safe_addition(slug, bpml, rev)
  end

  defp named_text!(private?) do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "wallText",
          "title" => "Wall text",
          "kind" => "object",
          "fields" => [%{"name" => "text", "type" => "string", "private" => private?}]
        },
        @ds,
        scope()
      )
  end

  @tag :pull_proof
  test "without a fingerprint, a named type made public between pull and push, its paper schema untouched, cannot overwrite the field it hid" do
    named_text!(true)

    paper_schema!([
      %{"name" => "title", "type" => "string"},
      %{"name" => "blocks", "type" => "array", "of" => [%{"type" => "wallText"}]}
    ])

    slug = slug("no-fingerprint-named-type")
    paper!(slug, [heading(), plain()])
    {bpml, rev} = pull(slug)
    assert bpml =~ ~s(<h2 id="h"></h2>)
    before = Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content

    named_text!(false)
    {now, _rev} = pull(slug)
    assert now =~ ~s(<h2 id="h">PRIVATE_HEADING</h2>)
    filled = String.replace(bpml, ~s(<h2 id="h"></h2>), ~s(<h2 id="h">Filled</h2>))
    assert post_paper("/#{slug}/sync", %{"ifRev" => rev, "bpml" => filled}).status == 412

    edited = String.replace(bpml, ~s(<h2 id="h"></h2>), ~s(<h3 id="h"></h3>))
    body = json_response(sync(slug, edited, rev), 412)
    assert body["error"]["code"] == "precondition_failed"
    assert body["error"]["message"] =~ ~s(block "h")
    assert body["error"]["message"] =~ "blocks[0].text"
    assert Repo.get!(Barkpark.Content.Document, Content.get_paper(slug).id).content == before

    assert_safe_addition(slug, bpml, rev)
  end

  # ── what an answer may carry, and what the write keeps ─────────────────────

  test "the answer to an applied push is the pull's view: no hidden text, and its fingerprint is of those bytes" do
    nested_private!(true)
    slug = slug("answer-view")
    paper!(slug, [heading(), plain()])
    {bpml, rev, view} = pull_view(slug)

    answer =
      sync_view(slug, String.replace(bpml, "Plain.", "One."), rev, view) |> json_response(200)

    # The title attribute still carries the heading text, in the pull too
    # (task-f08c1d1a0144b4a2, its own PR); the block itself is redacted.
    refute answer["bpml"] =~ ~s(<h2 id="h">PRIVATE_HEADING)
    assert answer["bpmlView"] == BpmlView.hash(answer["bpml"])
    assert {answer["bpml"], answer["rev"], answer["bpmlView"]} == pull_view(slug)

    again =
      sync_view(
        slug,
        String.replace(answer["bpml"], "One.", "Two."),
        answer["rev"],
        answer["bpmlView"]
      )

    assert json_response(again, 200)["ok"] == true

    assert [%{"text" => "PRIVATE_HEADING"}, %{"content" => [%{"value" => "Two."}]}] =
             stored_blocks(slug)
  end

  test "the answer to a push that creates a Paper is the pull's view" do
    # A full document (meta included) printed from another Paper, gone before
    # the push so it is no near-duplicate, and before the field turns private.
    source = slug("create-source")
    paper!(source, [heading(), plain()])
    {bpml, _rev} = pull(source)
    Repo.delete!(Content.get_paper(source))
    nested_private!(true)

    slug = slug("create-view")
    answer = sync(slug, String.replace(bpml, source, slug), "0") |> json_response(200)
    assert answer["created"] == true
    refute answer["bpml"] =~ ~s(<h2 id="h">PRIVATE_HEADING)
    assert answer["bpmlView"] == BpmlView.hash(answer["bpml"])
  end

  test "a heading run holding a key besides type, value and marks is unshown, so editing it is refused" do
    run = %{"type" => "text", "value" => "Head", "_key" => "k1"}
    head = %{"id" => "h", "type" => "heading", "level" => 2, "content" => [run]}
    slug = slug("plain-key")
    paper!(slug, [head, plain()])

    {bpml, rev} = pull(slug)
    refused!(sync(slug, String.replace(bpml, ">Head<", ">Head edited<"), rev), ~s(block "h"))
    assert hd(stored_blocks(slug)) == head
  end

  test "a code run holding an unknown key is unshown, so editing it is refused" do
    code = %{
      "id" => "c",
      "type" => "code",
      "code" => [%{"type" => "text", "value" => "x = 1", "note" => "KEEP"}]
    }

    slug = slug("plain-note")
    paper!(slug, [code])

    {bpml, rev} = pull(slug)
    refused!(sync(slug, String.replace(bpml, "x = 1", "x = 2"), rev), ~s(block "c"))
    assert stored_blocks(slug) == [code]
  end

  defp legacy_list do
    %{
      "id" => "l",
      "type" => "list",
      "role" => "keep",
      "items" => ["bare a", %{"text" => "text b"}]
    }
  end

  test "a protected block stored in an older shape keeps its bytes when a neighbour is edited" do
    list = legacy_list()
    slug = slug("reshape")
    paper!(slug, [list, plain()])

    {bpml, rev, view} = pull_view(slug)

    json_response(
      sync_view(slug, String.replace(bpml, "Plain.", "Plain, edited."), rev, view),
      200
    )

    assert [^list, %{"id" => "p1", "content" => [%{"value" => "Plain, edited."}]}] =
             stored_blocks(slug)
  end

  test "a stored repeated id is named as stored, not as pushed" do
    a = %{"id" => "d", "type" => "paragraph", "content" => [t("A.")]}
    b = %{"id" => "d", "type" => "paragraph", "content" => [t("B.")]}
    slug = slug("stored-dup")
    paper!(slug, [a, b])

    {bpml, rev} = pull(slug)
    error = json_response(sync(slug, String.replace(bpml, "B.", "B edited."), rev), 422)["error"]
    assert error["message"] =~ "stored paper"
    assert stored_blocks(slug) == [a, b]
  end

  # ── a laid-out section (Bpml.SectionLayout) ────────────────────────────────

  # The place goldens' text-only scenes; the five with an image do not print.
  defp place_golden(name) do
    Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack.dir()
    |> Path.join("place/#{name}.json")
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("blocks")
  end

  test "a text edit inside a laid-out section lands, and the section keeps its layout" do
    [%{"layout" => layout} = section] = blocks = place_golden("08-relations")
    slug = slug("layout-text")
    paper!(slug, blocks)

    {bpml, rev, view} = pull_view(slug)
    assert bpml =~ ~s(<relation rel="align" blocks="pebble-light,pebble-dark" edge="top"/>)

    edited =
      String.replace(bpml, "Pale stones have dotted bands.", "Pale stones have ringed bands.")

    json_response(sync_view(slug, edited, rev, view), 200)

    assert [stored] = stored_blocks(slug)
    assert stored["layout"] == layout
    assert Map.delete(stored, "blocks") == Map.delete(section, "blocks")

    assert Enum.map(stored["blocks"], &get_in(&1, ["content", Access.at(0), "value"])) ==
             [nil, "Pale stones have ringed bands.", "Dark stones have smooth edges."]
  end

  test "a layout edit lands as written" do
    blocks = place_golden("07-derived")
    slug = slug("layout-edit")
    paper!(slug, blocks)

    {bpml, rev, view} = pull_view(slug)
    from = ~s(<frame name="compact" cols="4"/>)
    assert bpml =~ from

    pinned = """
    <frame name="compact" cols="4">
          <pin by="editor" reason="Heading above the copy."/>
          <places>
            <place id="kiln-heading" area="1,1,2,5" z="0"/>
            <place id="kiln-copy" area="2,1,4,5" z="0"/>
          </places>
        </frame>
    """

    json_response(
      sync_view(slug, String.replace(bpml, from, String.trim_trailing(pinned)), rev, view),
      200
    )

    assert [%{"layout" => %{"frames" => %{"compact" => compact}}}] = stored_blocks(slug)

    assert compact == %{
             "cols" => 4,
             "pin" => %{"by" => "editor", "reason" => "Heading above the copy."},
             "places" => %{
               "kiln-heading" => %{"area" => [1, 1, 2, 5], "z" => 0},
               "kiln-copy" => %{"area" => [2, 1, 4, 5], "z" => 0}
             }
           }
  end

  test "a text and placement edit round-trips only after the author chooses one area" do
    blocks = place_golden("07-derived")
    slug = slug("layout-two-areas")
    paper!(slug, blocks)

    {bpml, rev, view} = pull_view(slug)

    edited =
      bpml
      |> String.replace("Two clay tiles", "Three clay tiles")
      |> String.replace(~s(area="2,1,4,13"), ~s(area="2,1,4,13" area="2,1,4,14"))

    assert edited =~ "Three clay tiles"
    assert edited =~ ~s(area="2,1,4,14")
    error = json_response(sync_view(slug, edited, rev, view), 422)["error"]
    assert error["code"] == "bpml"
    assert [%{"code" => "layout", "hint" => hint}] = error["errors"]
    assert hint =~ "area"
    assert stored_blocks(slug) == blocks

    corrected = String.replace(edited, ~s(area="2,1,4,13" area="2,1,4,14"), ~s(area="2,1,5,13"))
    json_response(sync_view(slug, corrected, rev, view), 200)
    assert {^corrected, _new_rev} = pull(slug)
  end

  test "a layout edit that breaks seam 1 is refused with the place verb's words" do
    blocks = place_golden("07-derived")
    slug = slug("layout-seam1")
    paper!(slug, blocks)

    {bpml, rev} = pull(slug)
    edited = String.replace(bpml, ~s(area="2,1,4,13"), ~s(area="2,1,4,14"))
    refute edited == bpml

    error = json_response(sync(slug, edited, rev), 422)["error"]
    assert error["code"] == "bpml"
    assert error["message"] =~ ~s(section "derived")
    assert error["message"] =~ "colEnd 14 is past the last line 13"
    assert stored_blocks(slug) == blocks
  end

  # The boundary moved: before `<layout>`, every edit inside a laid-out section
  # was refused here at `blocks[0].layout`. Now only a layout BPML cannot spell is.
  test "an edit inside a section whose layout BPML cannot spell is refused at the layout" do
    [section] = place_golden("07-derived")
    blocks = [put_in(section, ["layout", "bleed"], true)]
    slug = slug("layout-unshown")
    paper!(slug, blocks)

    {bpml, rev} = pull(slug)
    refute bpml =~ "<layout"

    sync(slug, String.replace(bpml, "Two clay tiles", "Three clay tiles"), rev)
    |> refused!(~s(block "derived"))
    |> at_path!("blocks[0].layout")

    assert stored_blocks(slug) == blocks
  end

  # The dry run answers what the push would (`BpmlView.check_copy/4`).
  test "the dry run refuses a layout edit that breaks seam 1, as the push does" do
    blocks = place_golden("07-derived")
    slug = slug("layout-check")
    paper!(slug, blocks)

    {bpml, _rev} = pull(slug)
    edited = String.replace(bpml, ~s(area="2,1,4,13"), ~s(area="2,1,4,14"))
    refute edited == bpml

    body =
      scoped_conn()
      |> put_req_header("authorization", "Bearer #{@token}")
      |> put_req_header("content-type", "application/json")
      |> post("#{@ingest_path}/validate", %{"bpml" => edited})
      |> json_response(200)

    assert body["valid"] == false
    assert [%{"code" => "bpml", "message" => message}] = body["violations"]
    assert message =~ "colEnd 14 is past the last line 13"
    assert stored_blocks(slug) == blocks
  end

  test "a laid-out section holding an image still does not pull" do
    slug = slug("layout-image")
    paper!(slug, place_golden("06-pinned"))

    resp = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    assert json_response(resp, 422)["error"]["message"] =~ ~s("image")
  end
end
