defmodule BarkparkWeb.BulldocsSourceContractTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content, Tenancy}

  test "dataset-scoped canonical source returns identity, revision, and one source arm", %{
    conn: conn
  } do
    dataset = "source-contract-#{System.unique_integer([:positive])}"
    workspace = create_workspace!("source-contract-ws")
    project = create_project!(workspace, "source-contract-project")
    slug = "source-contract-paper"

    blocks = [
      %{
        "id" => "body",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => "Canonical body"}]
      }
    ]

    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: slug,
          dataset: dataset,
          blocks: blocks,
          workspace_id: workspace.id,
          project_id: project.id
        })
      )

    # arpss-w8: a STORED row, not a bare put_env — Sharing.refresh/0 rebuilds it.
    Barkpark.SharingFixtures.plant_shares!(
      "#{workspace.slug}/#{project.slug}/#{dataset}:papers:read"
    )

    response =
      conn
      |> get("/w/#{workspace.slug}/p/#{project.slug}/d/#{dataset}/papers/#{slug}/source")
      |> json_response(200)

    assert response["id"] == slug
    assert response["_rev"] == paper.rev
    assert response["title"] == paper.title
    assert response["source"] == %{"kind" => "blocks", "blocks" => blocks}
    refute Map.has_key?(response["source"], "html")
  end

  describe "scoped draft BPML for member editors" do
    setup ctx do
      # Use the default tenant so the flat reader can find the published
      # sibling. Its draft 404 must come from the perspective restriction.
      ws = Tenancy.get_default_workspace()
      project = Tenancy.get_default_project()
      scope = [workspace_id: ws.id, project_id: project.id]
      slug = "bpml-source-#{System.unique_integer([:positive])}"
      draft = "drafts." <> slug
      raw = "source-member-#{System.unique_integer([:positive])}"
      # Studio uses the member route. The plugin route requires an admin bearer.
      permissions = if ctx[:ops_route] == :plugin, do: ~w(admin), else: ~w(read write publish)
      {:ok, _} = Auth.create_token(raw, "source member", "production", permissions, ws.id)

      body = %{"id" => "body", "type" => "paragraph", "text" => "Published text"}

      attrs =
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: slug,
          blocks: [body],
          workspace_id: ws.id,
          project_id: project.id
        })

      {:ok, _} = Content.upsert_paper(attrs)

      blocks = [
        %{body | "text" => "Draft text"},
        %{body | "id" => "extra", "text" => "Remove me"}
      ]

      {:ok, row} =
        Content.upsert_document(
          "paper",
          %{
            "doc_id" => draft,
            "title" => "Draft title",
            "status" => "draft",
            "content" => %{"blocks" => blocks}
          },
          "production",
          scope
        )

      %{
        member: fn -> put_req_header(scoped_conn(), "authorization", "Bearer #{raw}") end,
        base: "/w/#{ws.slug}/p/#{project.slug}",
        scope: scope,
        published: Content.get_paper(slug, "production", scope),
        draft: draft,
        draft_rev: row.content["rev"]
      }
    end

    @tag ops_route: :plugin
    test "the CLI's scoped raw pull supplies the proof for a draft sync replacement", ctx do
      path = "#{ctx.base}/papers/#{ctx.draft}/source?format=bpml&perspective=raw"
      pull = get(ctx.member.(), path)
      original = response(pull, 200)
      assert original =~ "Draft text"
      [view] = get_resp_header(pull, "x-bpml-view")
      [rev] = get_resp_header(pull, "x-paper-rev")

      saved =
        ctx.member.()
        |> put_req_header("content-type", "application/json")
        |> post("/v1/plugins/bulldocs/papers/#{ctx.draft}/sync", %{
          "bpml" => String.replace(original, "Draft text", "Replaced draft"),
          "baseRev" => rev,
          "bpmlView" => view
        })
        |> json_response(200)

      assert saved["rev"] == to_string(ctx.draft_rev + 1)
      fresh = get(ctx.member.(), path)
      assert response(fresh, 200) =~ "Replaced draft"
      assert get_resp_header(fresh, "x-bpml-view") == [saved["bpmlView"]]
      assert Content.get_paper(ctx.published.doc_id, "production", ctx.scope) == ctx.published
    end

    @tag :json_anchor
    test "a scoped JSON draft read carries proof for the returned blocks only", ctx do
      path = "#{ctx.base}/v1/data/doc/production/paper/#{ctx.draft}"
      full = get(ctx.member.(), path, %{"perspective" => "raw"})
      result = json_response(full, 200)["result"]
      assert [%{"text" => "Draft text"}, %{"text" => "Remove me"}] = result["blocks"]
      assert [view] = get_resp_header(full, "x-bpml-view")
      assert get_resp_header(full, "x-paper-rev") == [to_string(ctx.draft_rev)]

      source =
        get(ctx.member.(), "#{ctx.base}/papers/#{ctx.draft}/source?format=bpml&perspective=raw")

      assert view == Content.Papers.BpmlView.hash(response(source, 200))

      partial = get(ctx.member.(), path, %{"perspective" => "raw", "fields" => "title"})
      refute Map.has_key?(json_response(partial, 200)["result"], "blocks")
      assert get_resp_header(partial, "x-bpml-view") == []
      assert get_resp_header(partial, "x-paper-rev") == []

      edit = %{
        "ifRev" => ctx.draft_rev,
        "bpmlView" => view,
        "ops" => [%{"op" => "remove-block", "id" => "extra"}]
      }

      saved =
        ctx.member.()
        |> put_req_header("content-type", "application/json")
        |> post("#{ctx.base}/v1/papers/#{ctx.draft}/ops", edit)

      assert json_response(saved, 200)["rev"] == ctx.draft_rev + 1
    end

    for perspective <- ~w(drafts raw), route <- [:scoped, :plugin] do
      @tag ops_route: route
      test "a scoped #{perspective} pull authorizes draft edits via #{route} ops", ctx do
        path = "#{ctx.base}/papers/#{ctx.draft}/source"
        query = %{"format" => "bpml", "perspective" => unquote(perspective)}
        pull = get(ctx.member.(), path, query)
        bpml = response(pull, 200)
        assert bpml =~ "Draft text"
        refute bpml =~ "Published text"
        assert [view] = get_resp_header(pull, "x-bpml-view")
        assert view == Content.Papers.BpmlView.hash(bpml)
        assert [rev] = get_resp_header(pull, "x-paper-rev")
        if_rev = String.to_integer(rev)
        assert if_rev == ctx.draft_rev

        replacement = %{"id" => "body", "type" => "paragraph", "text" => "Edited draft"}

        ops = [
          %{"op" => "replace-block", "id" => "body", "block" => replacement},
          %{"op" => "remove-block", "id" => "extra"}
        ]

        {ops_path, count_key} =
          case ctx.ops_route do
            :scoped -> {"#{ctx.base}/v1/papers/#{ctx.draft}/ops", "opCount"}
            :plugin -> {"/v1/plugins/bulldocs/papers/#{ctx.draft}/ops", "op_count"}
          end

        saved =
          ctx.member.()
          |> put_req_header("content-type", "application/json")
          |> post(ops_path, %{
            "ifRev" => if_rev,
            "bpmlView" => view,
            "ops" => ops
          })
          |> json_response(200)

        assert %{"rev" => saved_rev, ^count_key => 2, "bpmlView" => next} = saved
        assert saved_rev == ctx.draft_rev + 1

        stored = Content.get_paper(ctx.draft, "production", ctx.scope)
        assert stored.content["blocks"] == [replacement]

        assert Content.get_paper(ctx.published.doc_id, "production", ctx.scope) == ctx.published
        fresh = get(ctx.member.(), path, query)
        assert response(fresh, 200) =~ "Edited draft"
        assert [^next] = get_resp_header(fresh, "x-bpml-view")
        assert get_resp_header(fresh, "x-paper-rev") == [to_string(saved_rev)]
      end
    end

    for perspective <- ~w(drafts raw) do
      test "anonymous scoped and flat Bearer reads hide the draft with perspective=#{perspective}",
           ctx do
        path = "/papers/#{ctx.draft}/source"
        query = %{"format" => "bpml", "perspective" => unquote(perspective)}
        published = "/papers/#{ctx.published.doc_id}/source"
        assert response(get(ctx.member.(), published, query), 200) =~ "Published text"
        assert response(get(scoped_conn(), ctx.base <> published, query), 200) =~ "Published text"

        for denied <- [
              get(scoped_conn(), ctx.base <> path, query),
              get(scoped_conn(), path, query),
              get(ctx.member.(), path, query)
            ] do
          body = response(denied, 404)
          refute body =~ "Draft text"
          refute body =~ ctx.draft
          assert get_resp_header(denied, "x-bpml-view") == []
          assert get_resp_header(denied, "x-paper-rev") == []
        end
      end
    end
  end

  test "perspective selects published, draft-overlay, and exact raw sources while read shares stay pinned",
       %{conn: conn} do
    dataset = "source-perspective-#{System.unique_integer([:positive])}"
    workspace = create_workspace!("source-perspective-ws")
    project = create_project!(workspace, "source-perspective-project")
    slug = "source-perspective-paper"
    scope = [workspace_id: workspace.id, project_id: project.id]

    published_blocks = [
      %{"id" => "published", "type" => "paragraph", "text" => "Published source"}
    ]

    draft_blocks = [
      %{"id" => "draft", "type" => "paragraph", "text" => "Draft source"}
    ]

    {:ok, _published} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: slug,
          dataset: dataset,
          blocks: published_blocks,
          workspace_id: workspace.id,
          project_id: project.id
        })
      )

    {:ok, _draft} =
      Content.upsert_document(
        "paper",
        %{
          "doc_id" => "drafts." <> slug,
          "title" => "Draft title",
          "status" => "draft",
          "content" => %{"blocks" => draft_blocks}
        },
        dataset,
        scope
      )

    Barkpark.SharingFixtures.snapshot_shares!()

    base = "/w/#{workspace.slug}/p/#{project.slug}/d/#{dataset}/papers"

    Barkpark.SharingFixtures.plant_shares!(
      "#{workspace.slug}/#{project.slug}/#{dataset}:papers:edit"
    )

    published = conn |> get("#{base}/#{slug}/source?perspective=published") |> json_response(200)

    drafts =
      scoped_conn() |> get("#{base}/#{slug}/source?perspective=drafts") |> json_response(200)

    raw =
      scoped_conn()
      |> get("#{base}/drafts.#{slug}/source?perspective=raw")
      |> json_response(200)

    assert published["id"] == slug
    assert get_in(published, ["source", "blocks"]) == published_blocks
    assert drafts["id"] == "drafts." <> slug
    assert get_in(drafts, ["source", "blocks"]) == draft_blocks
    assert raw["id"] == "drafts." <> slug
    assert get_in(raw, ["source", "blocks"]) == draft_blocks

    Barkpark.SharingFixtures.plant_shares!(
      "#{workspace.slug}/#{project.slug}/#{dataset}:papers:read"
    )

    pinned =
      scoped_conn()
      |> get("#{base}/#{slug}/source?perspective=drafts")
      |> json_response(200)

    assert pinned["id"] == slug
    assert get_in(pinned, ["source", "blocks"]) == published_blocks
  end
end
