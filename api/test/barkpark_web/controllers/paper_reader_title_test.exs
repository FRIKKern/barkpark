defmodule BarkparkWeb.PaperReaderTitleTest do
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  alias Barkpark.{Auth, Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.Content.{Document, Papers}

  @ds "production"
  @slug "reader-title-fixture"
  @variants ["Private Zoralpha", "Private Zorbeta"]

  setup do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    scope = [workspace_id: ws.id, project_id: project.id]
    base = "/w/#{ws.slug}/p/#{project.slug}/v1/data"

    blocks = [
      %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Open heading"},
      %{
        "id" => "p",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => "Lighthouse"}]
      }
    ]

    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: @slug, blocks: blocks}))
    [revision | _] = Content.list_revisions(@slug, "paper", @ds, scope)

    revision = %{
      revision
      | id: Ecto.UUID.generate(),
        rev: Content.Writer.generate_rev(),
        inserted_at: DateTime.add(revision.inserted_at, 1)
    }

    schema = schema(scope, [%{"name" => "title", "type" => "string", "private" => true}])

    %{
      paper: paper,
      revision: revision,
      scope: scope,
      schema: schema,
      reader: client(ws, ~w(read)),
      admin: client(ws, ~w(admin)),
      list: "#{base}/query/#{@ds}/paper?id_prefix=#{@slug}",
      notes: "#{base}/query/#{@ds}/title_note",
      search: "#{base}/search/#{@ds}",
      history: "#{base}/history/#{@ds}/paper/#{@slug}",
      since: "#{base}/history/#{@ds}/paper/#{@slug}?sinceRev=#{paper.rev}",
      detail: "#{base}/revision/#{@ds}/#{revision.id}"
    }
  end

  defp client(ws, permissions) do
    raw = "title-test-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "title reader", @ds, permissions, ws.id)
    fn -> put_req_header(scoped_conn(), "authorization", "Bearer " <> raw) end
  end

  defp schema(scope, fields) do
    {:ok, schema} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => fields},
        @ds,
        scope
      )

    schema
  end

  # Keep identity, timestamps, body and revision fixed across both observations.
  defp variants(ctx, project \\ &put_in(&1, ["preview", "title"], &2), read) do
    compare_titles(ctx, @variants, project, read)
  end

  defp compare_titles(ctx, titles, project, read) do
    [first, second] =
      for title <- titles do
        {:error, result} =
          Repo.transaction(fn ->
            content = project.(ctx.paper.content, title)

            {1, _} =
              Repo.update_all(from(d in Document, where: d.id == ^ctx.paper.id),
                set: [title: title, content: content]
              )

            %{ctx.revision | title: title, content: content}
            |> Ecto.put_meta(state: :built)
            |> Repo.insert!()

            Repo.rollback(read.(title))
          end)

        result
      end

    assert first == second
    first
  end

  for {operation, clause} <- [
        filter: "filter[title][startsWith]=Private%20Zora",
        order: "order=title:asc",
        collapse: "collapse=title"
      ] do
    test "list and search refuse hidden title #{operation} before paging", ctx do
      clause = unquote(clause)
      paths = [ctx.list <> "&" <> clause, ctx.search <> "?type=paper&q=Lighthouse&" <> clause]

      variants(ctx, fn title ->
        for path <- paths do
          response = get(ctx.reader.(), path)
          assert %{"error" => %{"code" => "forbidden_field"}} = json_response(response, 422)
          body = get(ctx.admin.(), path) |> json_response(200)
          docs = (body["result"] || body)["documents"]

          assert Enum.any?(docs, &(&1["_id"] == @slug)) ==
                   (unquote(operation) != :filter or title == hd(@variants))

          response.status
        end
      end)
    end
  end

  for {name, type} <- [typed: "&type=paper", mixed: ""] do
    test "#{name} search ignores the hidden column and preview, including suggestions", ctx do
      variants(ctx, fn title ->
        for suffix <- ["", "&suggest=true"] do
          path = ctx.search <> "?q=Zoralpha" <> unquote(type) <> suffix
          seen = get(ctx.admin.(), path) |> json_response(200)
          assert Enum.any?(seen["documents"], &(&1["_id"] == @slug)) == (title == hd(@variants))
          reader = get(ctx.reader.(), path) |> json_response(200)
          refute Enum.any?(reader["documents"], &(&1["_id"] == @slug))
          Map.take(reader, ~w(count documents facets))
        end
      end)

      body = get(ctx.reader.(), ctx.search <> "?type=paper&q=Lighthouse") |> json_response(200)
      assert Enum.any?(body["documents"], &(&1["_id"] == @slug))
    end
  end

  for {copy, preview} <- [
        title: %{"title" => "Zoralpha"},
        alt: %{"title" => "Quayside", "image" => %{"alt" => "Zoralpha"}}
      ] do
    test "a corrected Paper title does not reopen the old preview #{copy}", ctx do
      schema(ctx.scope, [])
      preview = Map.put(unquote(Macro.escape(preview)), "description", "Lanternfish")

      # Give the corrected title a source independent of the stale preview.
      content = %{
        "title" => "Quayside",
        "preview" => preview,
        "blocks" => [%{"type" => "paragraph", "text" => "Beacon"}]
      }

      row = from(d in Document, where: d.id == ^ctx.paper.id)
      {1, _} = Repo.update_all(row, set: [title: "Quayside", content: content])

      for type <- ["type=paper&", ""], suffix <- ["", "suggest=true&"] do
        path = ctx.search <> "?" <> type <> suffix <> "q="
        assert ids(ctx.admin, path <> "Zoralpha") == [@slug]
        response = get(ctx.reader.(), path <> "Zoralpha") |> json_response(200)
        assert %{"count" => 0, "documents" => []} = response
        assert ids(ctx.reader, path <> "Quayside") == [@slug]
        assert ids(ctx.reader, path <> "Lanternfish") == [@slug]
      end
    end
  end

  test "rechecking a stale preview keeps public redaction and a NULL title closed", ctx do
    schema(ctx.scope, [%{"name" => "notes", "type" => "string", "private" => true}])
    content = %{"preview" => %{"title" => "Zoralpha"}, "notes" => "Zorbeta"}
    row = from(d in Document, where: d.id == ^ctx.paper.id)
    path = ctx.search <> "?type=paper&q="

    for {title, body, expected} <- [
          {"Quayside", Map.put(content, "title", "Quayside"), [@slug]},
          {"Quayside", content, []},
          {nil, content, []}
        ] do
      {1, _} = Repo.update_all(row, set: [title: title, content: body])
      assert ids(ctx.reader, path <> "Zoralpha") == []
      assert ids(ctx.reader, path <> "Zorbeta") == []
      assert ids(ctx.reader, path <> "Quayside") == expected
    end
  end

  test "an old preview cannot lift a body match above a more recent peer", ctx do
    schema(ctx.scope, [])
    other = @slug <> "-peer"
    {:ok, peer} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: other}))
    row = from(d in Document, where: d.id == ^ctx.paper.id)
    content = %{"description" => "Zoralpha", "preview" => %{"title" => "Zoralpha"}}
    {1, _} = Repo.update_all(row, set: [title: "Quayside", content: content])

    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^peer.id),
        set: [
          title: "Quayside",
          content: Map.delete(content, "preview"),
          updated_at: DateTime.add(ctx.paper.updated_at, 10)
        ]
      )

    path = ctx.search <> "?type=paper&q=Zoralpha"
    assert ids(ctx.admin, path) == [@slug, other]
    assert ids(ctx.reader, path) == [other, @slug]
    assert ids(ctx.reader, path <> "&limit=1") == [other]

    # A suggestion skips ts_rank. Force the fallback that scores configured
    # fields to isolate its similarity bonus from the vector score.
    alias Barkpark.Search.{DocumentsRetriever, QueryParser}
    config = %{"searchable_fields" => [%{"path" => "content.preview.title", "weight" => 1}]}
    opts = [type: "paper", suggest: true, relaxed: true] ++ ctx.scope
    query = QueryParser.parse("Zoralpha")

    {hits, 2, _} = DocumentsRetriever.search(@ds, query, config, opts)
    assert Enum.map(hits, & &1.doc_id) == [other, @slug]

    admin = %Content.CallerContext{principal_type: :api_token, is_admin: true}

    {admin_hits, 2, _} =
      DocumentsRetriever.search(@ds, query, config, [caller_context: admin] ++ opts)

    assert Enum.map(admin_hits, & &1.doc_id) == [@slug, other]
  end

  for {name, route} <- [list: :history, detail: :detail, incremental: :since] do
    test "revision #{name} uses the snapshot's visible title", ctx do
      path = Map.fetch!(ctx, unquote(route))

      variants(ctx, fn title ->
        full = get(ctx.admin.(), path) |> json_response(200)
        assert (full["revision"] || hd(full["revisions"]))["title"] == title
        get(ctx.reader.(), path) |> json_response(200)
      end)
    end
  end

  test "the public reader prints the linked slug and does not resolve a guessed title", ctx do
    blocks = [
      %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Source paper"},
      %{
        "id" => "p",
        "type" => "paragraph",
        "content" => [
          %{"type" => "wikilink", "target" => hd(@variants), "alias" => "Guess"}
        ]
      },
      %{"id" => "l", "type" => "paper-links", "refs" => [%{"slug" => @slug}]}
    ]

    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{slug: "reader-links-source", blocks: blocks})
      )

    variants(ctx, fn _ ->
      html = get(scoped_conn(), "/papers/reader-links-source") |> html_response(200)
      assert html =~ "/papers/#{@slug}"
      assert html =~ "bp-wikilink--unresolved"
      refute html =~ ">Private Zoralpha<"
      refute html =~ "Private Zorbeta"
      :ok
    end)
  end

  @indexed "reader-indexed-target"
  @tagged "reader-tagged-target"

  describe "cards with a title copied from a bound heading" do
    setup ctx do
      [heading, body] = ctx.paper.content["blocks"]

      # Only the indexed target has an edge. The other target has a live
      # schema reference and shares a tag at equal strength with the source.
      for {slug, title} <- [{@indexed, "Indexed target"}, {@tagged, "Private Zorb"}] do
        blocks = [%{heading | "text" => title}, body]
        {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))
      end

      {:ok, _} = Content.add_edge(@slug, @indexed, "references", [dataset: @ds] ++ ctx.scope)
      [tag | _] = Content.get_paper(@tagged).content["tags"]

      project = fn content, title ->
        attrs = %{"target" => @slug, "field" => "description", "fallback" => title}
        mark = %{"type" => "valueref", "attrs" => attrs}
        leaf = %{"type" => "text", "value" => title, "marks" => [mark]}
        bound = heading |> Map.delete("text") |> Map.put("content", [leaf])
        assert Papers.BlockOps.heading_title([bound]) == title

        Map.merge(content, %{"blocks" => [bound, body], "about" => @tagged, "tags" => [tag]})
      end

      %{project_title: project, tag_name: tag["tag"]}
    end

    test "hidden titles leave backlinks, tag order and related rows unchanged", ctx do
      card_schema(ctx, true)

      variants(ctx, ctx.project_title, fn title ->
        assert_card_titles(card_results(ctx.admin, ctx.tag_name), title)
        card = public_card()
        refute card =~ title
        assert card =~ ">#{@slug}</strong>"

        results = card_results(ctx.reader, ctx.tag_name)
        assert_card_titles(results, @slug, nil)
        assert Enum.map(results.tags["documents"], & &1["doc_id"]) == [@tagged, @slug]
        {card, results}
      end)
    end

    test "anonymous visitors and read tokens keep the title when the binding is visible", ctx do
      card_schema(ctx, false)

      variants(ctx, ctx.project_title, fn title ->
        assert public_card() =~ ">#{title}</strong>"
        results = card_results(ctx.reader, ctx.tag_name)
        assert_card_titles(results, title)
        order = if title == hd(@variants), do: [@slug, @tagged], else: [@tagged, @slug]
        assert Enum.map(results.tags["documents"], & &1["doc_id"]) == order
        :ok
      end)
    end
  end

  defp card_schema(ctx, private) do
    schema(ctx.scope, [
      %{"name" => "description", "type" => "string", "private" => private},
      %{"name" => "about", "type" => "reference", "refType" => "paper"}
    ])
  end

  defp public_card do
    get(scoped_conn(), "/papers/#{@indexed}")
    |> html_response(200)
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s(a.bp-paper-card[href="/papers/#{@slug}"]))
    |> LazyHTML.to_html()
  end

  defp card_results(client, tag) do
    read = fn route, id ->
      response = get(client.(), "/v1/data/#{route}/#{@ds}/#{id}")
      json_response(response, 200)["result"]
    end

    %{
      indexed: read.("backlinks", @indexed),
      live: read.("backlinks", @tagged),
      tags: read.("tags", tag),
      by_tag: read.("related", @tagged),
      by_ref: read.("related", @indexed)
    }
  end

  defp assert_card_titles(results, title), do: assert_card_titles(results, title, title)

  defp assert_card_titles(results, backlink, column) do
    for result <- [results.live, results.indexed] do
      assert [%{"from_doc_id" => @slug, "title" => ^backlink}] = result["backlinks"]
    end

    tagged = Enum.find(results.tags["documents"], &(&1["doc_id"] == @slug))
    assert %{"title" => ^column} = tagged

    assert [%{"doc_id" => @slug, "title" => ^column, "sources" => ["tags"]}] =
             results.by_tag["related"]

    assert [%{"doc_id" => @slug, "title" => ^backlink, "sources" => ["references"]}] =
             results.by_ref["related"]
  end

  defp note_pair(ctx, other) do
    about = %{"name" => "about", "type" => "reference", "refType" => "paper"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "title_note",
          "title" => "Note",
          "visibility" => "public",
          "fields" => [about]
        },
        @ds,
        ctx.scope
      )

    for {id, target} <- [{"n1", @slug}, {"n2", other}] do
      attrs = %{"_id" => id, "title" => id, "about" => target}
      {:ok, _} = Content.create_document("title_note", attrs, @ds, ctx.scope)
      {:ok, _} = Content.publish_document(id, "title_note", @ds, ctx.scope)
    end
  end

  defp ids(client, path) do
    response = get(client.(), path) |> json_response(200)
    Enum.map((response["result"] || response)["documents"], & &1["_id"])
  end

  defp pricing(ctx, field) do
    [heading, body] = ctx.paper.content["blocks"]

    ref = %{
      "type" => "valueref",
      "target" => @slug,
      "field" => field,
      "fallback" => "Lighthouse"
    }

    blocks = [heading, Map.update!(body, "content", &(&1 ++ [ref]))]
    content = Map.put(ctx.paper.content, "blocks", blocks)
    ctx.paper |> Ecto.Changeset.change(title: "Pricing", content: content) |> Repo.update!()
  end

  test "a public wikilink can resolve a visible title on a paper with a value reference", ctx do
    schema(ctx.scope, [%{"name" => "description", "type" => "string"}])
    pricing(ctx, "description")
    opts = [published_only: true] ++ ctx.scope

    link = %{"type" => "wikilink", "target" => "Pricing"}
    blocks = [%{"id" => "p", "type" => "paragraph", "content" => [link]}]
    resolve = fn -> Papers.resolve_wikilinks_in_blocks(blocks, @ds, opts)["Pricing"] end

    assert %{id: @slug, title: "Pricing"} = resolve.()

    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    refute resolve.()
  end

  test "a readable binding keeps title-only hits, grouping and direct and reference order", ctx do
    schema(ctx.scope, [
      %{"name" => "description", "type" => "string"},
      %{"name" => "unrelated", "type" => "string", "private" => true}
    ])

    pricing(ctx, "description")
    other = @slug <> "-sibling"
    [heading, body] = ctx.paper.content["blocks"]
    blocks = [%{heading | "text" => "Rates"}, body]
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: other, blocks: blocks}))
    note_pair(ctx, other)

    assert ids(ctx.reader, ctx.list <> "&filter[title]=Pricing") == [@slug]
    assert ids(ctx.reader, ctx.list <> "&order=title:asc") == [@slug, other]
    assert ids(ctx.reader, ctx.notes <> "?order=about->title:asc") == ["n1", "n2"]
    assert ids(ctx.reader, ctx.notes <> "?order=about->title:desc") == ["n2", "n1"]
    assert ids(ctx.reader, ctx.search <> "?type=paper&q=Pricing") == [@slug]
    assert ids(ctx.reader, ctx.search <> "?q=Pricing&suggest=true") == [@slug]

    duplicate = @slug <> "-duplicate"
    blocks = [%{heading | "text" => "Pricing"}, body]
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: duplicate, blocks: blocks}))

    for path <- [ctx.list, ctx.search <> "?type=paper&q=Lighthouse"] do
      assert [first, ^other] = ids(ctx.reader, path <> "&order=title:asc&collapse=title")
      assert first in [@slug, duplicate]
    end
  end

  test "a local field binding keeps its title when only an unrelated field is private", ctx do
    schema(ctx.scope, [
      %{"name" => "description", "type" => "string"},
      %{"name" => "unrelated", "type" => "string", "private" => true}
    ])

    local = %{"type" => "field-string", "fieldName" => "description", "value" => "Lighthouse"}
    content = Map.update!(ctx.paper.content, "blocks", &(&1 ++ [local]))
    ctx.paper |> Ecto.Changeset.change(title: "Pricing", content: content) |> Repo.update!()

    assert ids(ctx.reader, ctx.list <> "&filter[title]=Pricing") == [@slug]
    assert ids(ctx.reader, ctx.search <> "?type=paper&q=Pricing") == [@slug]
  end

  test "a private paragraph value leaves the visible heading searchable and sortable", ctx do
    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    [heading, body] = ctx.paper.content["blocks"]
    title = "Harbour guide"

    ref = %{
      "type" => "valueref",
      "target" => @slug,
      "field" => "description",
      "fallback" => "Zorpetrel"
    }

    blocks = [%{heading | "text" => title}, Map.update!(body, "content", &(&1 ++ [ref]))]
    content = Map.put(ctx.paper.content, "blocks", blocks)
    ctx.paper |> Ecto.Changeset.change(title: title, content: content) |> Repo.update!()

    other = @slug <> "-sibling"
    blocks = [%{heading | "text" => "Rates"}, body]
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: other, blocks: blocks}))

    assert ids(ctx.reader, ctx.list <> "&filter[title][startsWith]=Harbour") == [@slug]
    assert ids(ctx.reader, ctx.list <> "&order=title:asc") == [@slug, other]
    assert ids(ctx.reader, ctx.list <> "&order=title:desc") == [other, @slug]

    path = ctx.search <> "?type=paper&view=full&q="
    result = get(ctx.reader.(), path <> "Harbour") |> json_response(200)
    assert [%{"_id" => @slug, "title" => ^title} = hit] = result["documents"]
    assert [_, paragraph] = hit["blocks"]
    assert [_, %{"type" => "valueref", "fallback" => ""}] = paragraph["content"]
    refute Jason.encode!(result) =~ "Zorpetrel"
    assert ids(ctx.reader, path <> "Zorpetrel") == []
  end

  test "a matching fallback cannot make a redacted title source readable" do
    title = "Harbour guide"
    heading = %{"type" => "heading", "text" => title}
    bound = %{"type" => "field-string", "fieldName" => "title", "value" => title}
    paper = %{title: title, content: %{"blocks" => [bound, heading]}}
    fields = %{"title" => title, "blocks" => [%{bound | "value" => ""}, heading]}

    refute Papers.ReaderTitle.readable?(paper, fields)
  end

  defp save_hidden_heading(ctx, title, preceding, following) do
    attrs = %{"target" => @slug, "field" => "description", "fallback" => title}
    mark = %{"type" => "valueref", "attrs" => attrs}
    leaf = %{"type" => "text", "value" => title, "marks" => [mark]}
    source = %{"id" => "source", "type" => "heading", "level" => 2, "content" => [leaf]}
    [_, body] = ctx.paper.content["blocks"]
    blocks = preceding ++ [source] ++ following ++ [body]
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: @slug, blocks: blocks}))
    assert paper.title == title
    assert ids(ctx.reader, ctx.list <> "&filter[title]=" <> URI.encode(title)) == []
  end

  for action <- [:insert, :move], hidden <- ["Harbour guide", "Zorpetrel"] do
    test "#{action} gives readers the visible title with #{hidden} hidden", ctx do
      schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
      [heading, body] = ctx.paper.content["blocks"]
      visible = %{heading | "text" => "Harbour guide"}
      pivot = @slug <> "-pivot"
      blocks = [%{heading | "text" => "Rates"}, body]
      {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: pivot, blocks: blocks}))
      note_pair(ctx, pivot)
      put_heading_first(unquote(action), ctx, unquote(hidden), visible)
      assert_visible_heading(ctx, pivot)
    end
  end

  defp put_heading_first(:insert, ctx, hidden, visible) do
    save_hidden_heading(ctx, hidden, Papers.Template.template_blocks(""), [])
    op = %{"op" => "insert-after", "afterId" => "tpl-title", "block" => visible}
    assert {:ok, _} = Content.apply_paper_block_op(@slug, op)
  end

  defp put_heading_first(:move, ctx, hidden, visible) do
    save_hidden_heading(ctx, hidden, [], [visible])
    op = %{"op" => "move-block", "id" => visible["id"], "after" => nil}
    assert {:ok, _} = Content.apply_paper_block_ops(@slug, [op])
  end

  defp assert_visible_heading(ctx, pivot) do
    paper = Content.get_paper(@slug)
    assert paper.title == "Harbour guide"
    result = get(ctx.reader.(), ctx.list <> "&order=title:asc") |> json_response(200)
    assert [first, second] = result["result"]["documents"]
    assert first["_id"] == @slug
    assert second["_id"] == pivot
    assert first["title"] == "Harbour guide"
    source = Enum.find(first["blocks"], &(&1["id"] == "source"))
    assert [%{"value" => ""}] = source["content"]
    assert Papers.ReaderTitle.readable?(paper, first)
    assert ids(ctx.reader, ctx.list <> "&filter[title]=Harbour%20guide") == [@slug]
    assert ids(ctx.reader, ctx.list <> "&order=title:asc&collapse=title") == [@slug, pivot]
    assert ids(ctx.reader, ctx.notes <> "?order=about->title:asc") == ["n1", "n2"]
  end

  test "removing a hidden heading gives readers the next heading or the slug", ctx do
    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    [heading, _] = ctx.paper.content["blocks"]

    for {following, expected} <- [{[heading], "Open heading"}, {[], @slug}] do
      save_hidden_heading(ctx, "Zorpetrel", [], following)
      op = %{"op" => "remove-block", "id" => "source"}
      assert {:ok, _} = Content.apply_paper_block_op(@slug, op)
      assert Content.get_paper(@slug).title == expected
      result = get(ctx.reader.(), ctx.list) |> json_response(200)
      assert [%{"title" => ^expected}] = result["result"]["documents"]
      refute Jason.encode!(result) =~ "Zorpetrel"
    end
  end

  test "a blank title block cannot stand in for a redacted heading" do
    title = "Harbour guide"
    attrs = %{"target" => "t", "field" => "description", "fallback" => title}
    mark = %{"type" => "valueref", "attrs" => attrs}
    leaf = %{"type" => "text", "value" => title, "marks" => [mark]}

    blank = %{"type" => "heading", "role" => "title", "text" => ""}
    source = %{"type" => "heading", "content" => [leaf]}
    next = %{"type" => "heading", "text" => title}

    hidden_mark = %{mark | "attrs" => %{attrs | "fallback" => ""}}
    hidden = %{source | "content" => [%{leaf | "value" => "", "marks" => [hidden_mark]}]}

    bound = %{"type" => "field-string", "fieldName" => "title", "value" => ""}

    for empty <- [blank, bound] do
      paper = %{title: title, content: %{"blocks" => [empty, source, next]}}
      fields = %{"title" => title, "blocks" => [empty, hidden, next]}

      refute Papers.ReaderTitle.readable?(paper, fields)
    end
  end

  test "matching a visible fallback after a blank title cannot affect queries", ctx do
    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    [heading, body] = ctx.paper.content["blocks"]
    fallback = "Harbour guide"
    other = @slug <> "-visible"
    pivot = @slug <> "-pivot"

    for {slug, title} <- [{other, fallback}, {pivot, "Rates"}] do
      blocks = [%{heading | "text" => title}, body]
      {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))
    end

    note_pair(ctx, pivot)

    project = fn content, title ->
      attrs = %{"target" => @slug, "field" => "description", "fallback" => title}
      mark = %{"type" => "valueref", "attrs" => attrs}
      leaf = %{"type" => "text", "value" => title, "marks" => [mark]}
      blank = %{"id" => "blank", "type" => "heading", "role" => "title", "text" => ""}
      source = %{"id" => "source", "type" => "heading", "content" => [leaf]}
      blocks = [blank, source, %{heading | "text" => fallback}, body]
      assert Papers.BlockOps.heading_title(blocks) == title
      Map.put(content, "blocks", blocks)
    end

    compare_titles(ctx, [fallback, "Zorpetrel"], project, fn title ->
      order = ctx.notes <> "?order=about->title:asc"
      expected = if title == fallback, do: ["n1", "n2"], else: ["n2", "n1"]
      assert ids(ctx.admin, order) == expected
      assert ids(ctx.reader, order) == ["n2", "n1"]
      assert ids(ctx.reader, ctx.list <> "&filter[title]=Harbour%20guide") == [other]
      collapsed = ctx.list <> "&order=title:asc&collapse=title"
      assert ids(ctx.reader, collapsed) == [other, pivot, @slug]

      result = get(ctx.reader.(), ctx.list <> "&order=title:asc") |> json_response(200)
      docs = result["result"]["documents"]
      assert Enum.map(docs, & &1["_id"]) == [other, pivot, @slug]
      assert %{"title" => ^fallback, "blocks" => [_, source, _, _]} = List.last(docs)
      assert [%{"value" => ""}] = source["content"]
      Map.take(List.last(docs), ~w(title blocks))
    end)
  end

  test "a binding can hide a title even when the schema allows title queries", ctx do
    hidden =
      schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])

    other = @slug <> "-visible"
    [heading, body] = ctx.paper.content["blocks"]
    blocks = [%{heading | "text" => hd(@variants)}, body]
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: other, blocks: blocks}))

    pivot = "title-pivot"
    pivot_body = %{body | "content" => [%{"type" => "text", "value" => "Pivot content"}]}
    pivot_blocks = [%{heading | "text" => "Private Zorb"}, pivot_body]
    attrs = LabelFixtures.paper_attrs(%{slug: pivot, blocks: pivot_blocks})
    {:ok, _} = Content.upsert_paper(attrs)
    note_pair(ctx, pivot)

    project = fn content, title ->
      attrs = %{"target" => @slug, "field" => "description", "fallback" => title}
      mark = %{"type" => "valueref", "attrs" => attrs}

      nodes = [
        %{"type" => "text", "value" => "Visible prefix "},
        %{"type" => "text", "value" => title, "marks" => [mark]}
      ]

      bound = heading |> Map.delete("text") |> Map.put("content", nodes)

      content
      |> Map.put("blocks", [bound, body])
      |> Barkpark.PortableDoc.Projection.project([bound, body], %{
        style: :article,
        preview: %{doc_type: "paper", title: title}
      })
    end

    variants(ctx, project, fn title ->
      asc = ctx.notes <> "?order=about->title:asc"
      desc = ctx.notes <> "?order=about->title:desc"
      visible = if title == hd(@variants), do: ["n1", "n2"], else: ["n2", "n1"]
      assert ids(ctx.admin, asc) == visible
      assert ids(ctx.admin, desc) == Enum.reverse(visible)
      assert ids(ctx.reader, asc) == ["n2", "n1"]
      assert ids(ctx.reader, desc) == ["n1", "n2"]
      assert {"Visible prefix", "Visible prefix", %{id: ^other}} = links(ctx, hidden)

      for path <- [ctx.history, ctx.detail] do
        result = get(ctx.reader.(), path) |> json_response(200)
        assert (result["revision"] || hd(result["revisions"]))["title"] == "Visible prefix"
      end

      for path <- [ctx.list, ctx.search <> "?type=paper&q=Lighthouse"] do
        read = fn clause ->
          result = get(ctx.reader.(), path <> "&" <> clause) |> json_response(200)
          (result["result"] || result)["documents"] |> Enum.map(& &1["_id"])
        end

        assert read.("filter[title][startsWith]=Private") == [other]
        assert read.("order=title:asc&collapse=title") == [other, @slug]
        assert read.("order=title:desc") == [@slug, other]
      end

      result = get(ctx.reader.(), ctx.search <> "?type=paper&q=Zoralpha") |> json_response(200)
      assert Enum.map(result["documents"], & &1["_id"]) == [other]
      result["count"]
    end)
  end

  defp links(ctx, schema) do
    blocks = [
      %{"id" => "l", "type" => "paper-links", "refs" => [%{"slug" => @slug}]},
      %{
        "id" => "p",
        "type" => "paragraph",
        "content" => [
          %{"type" => "wikilink", "target" => "Pinned", "doc_id" => @slug},
          %{"type" => "wikilink", "target" => hd(@variants)}
        ]
      }
    ]

    opts = [published_only: true, paper_schema: schema] ++ ctx.scope
    cards = Papers.resolve_paper_link_details(blocks, @ds, opts)
    wiki = Papers.resolve_wikilinks_in_blocks(blocks, @ds, opts)
    {cards[@slug].title, wiki[{:id, @slug}].title, wiki[hd(@variants)]}
  end

  test "public link cards and wikilinks cannot resolve a private title", ctx do
    assert {nil, nil, nil} =
             variants(ctx, fn _ ->
               refute Papers.resolve_wikilink(
                        hd(@variants),
                        @ds,
                        [published_only: true] ++ ctx.scope
                      )

               links(ctx, ctx.schema)
             end)

    public = schema(ctx.scope, [%{"name" => "title", "type" => "string"}])
    assert {"Open heading", "Open heading", nil} = links(ctx, public)
  end

  test "search cannot recover a hidden heading from the body or preview", ctx do
    text = %{"name" => "text", "type" => "string", "private" => true}

    schema(ctx.scope, [
      %{
        "name" => "blocks",
        "type" => "array",
        "of" => [%{"type" => "object", "fields" => [text]}]
      }
    ])

    project = fn content, title ->
      [heading, body] = content["blocks"]
      blocks = [%{heading | "text" => title}, body]

      content
      |> Map.put("blocks", blocks)
      |> Barkpark.PortableDoc.Projection.project(blocks, %{
        style: :article,
        preview: %{doc_type: "paper", title: title}
      })
    end

    variants(ctx, project, fn _ ->
      assert %{"error" => %{"code" => "forbidden_field"}} =
               get(ctx.reader.(), ctx.list <> "&order=title:asc") |> json_response(422)

      result = get(ctx.reader.(), ctx.search <> "?type=paper&q=Zoralpha") |> json_response(200)
      refute Enum.any?(result["documents"], &(&1["_id"] == @slug))
      result["count"]
    end)
  end

  test "anonymous Finder exposes the Paper slug but not its private heading", ctx do
    import Phoenix.LiveViewTest

    assert ctx.paper.title == "Open heading"
    schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "private" => true}])
    {:ok, view, _} = live(ctx.conn, "/finder")

    [payload] =
      view
      |> render_async(5_000)
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s([phx-hook="FinderGraph"]))
      |> LazyHTML.attribute("data-nodes")

    assert %{"title" => @slug, "phantom" => false} =
             Enum.find(Jason.decode!(payload), &(&1["doc_id"] == @slug))

    refute payload =~ ctx.paper.title
  end

  test "a workspace graph reads each project's Paper schema", ctx do
    ws = Barkpark.TenancyFixtures.create_workspace!()

    # The workspace catalog keeps the lowest dataset id for a shared name.
    # Put the public schema first so the test exercises a permissive catalog.
    [open, restricted] =
      for name <- ["first", "second"] do
        {:ok, project} = Tenancy.create_project_with_dataset(ws, %{name: name})
        Tenancy.get_dataset(project, @ds)
      end
      |> Enum.sort_by(& &1.id)

    for {dataset, slug, title, private} <- [
          {open, "open-paper", "Public heading", false},
          {restricted, "restricted-paper", "Private heading", true}
        ] do
      scope = [workspace_id: ws.id, project_id: dataset.project_id]
      [heading, body] = ctx.paper.content["blocks"]

      attrs = %{
        slug: slug,
        workspace_id: ws.id,
        project_id: dataset.project_id,
        blocks: [%{heading | "text" => title}, body]
      }

      assert {:ok, %{title: ^title}} = Content.upsert_paper(LabelFixtures.paper_attrs(attrs))
      schema(scope, [%{"name" => "blocks", "type" => "array", "private" => private}])
    end

    reader = client(ws, ~w(read))
    conn = get(reader.(), "/v1/graph?types=paper")
    assert is_nil(conn.assigns[:current_project])
    nodes = json_response(conn, 200)["nodes"]
    titles = Map.new(nodes, &{&1["doc_id"], &1["title"]})
    assert titles["open-paper"] == "Public heading"
    assert titles["restricted-paper"] == "restricted-paper"
    refute conn.resp_body =~ "Private heading"
  end

  for {path, key} <- [
        {"/v1/graph/#{@slug}", "nodes"},
        {"/v1/graph?types=paper", "nodes"},
        {"/v1/graph/orphans", "orphans"}
      ] do
    test "#{path} uses the reader's Paper title", ctx do
      schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "private" => true}])

      node = fn client ->
        body = get(client.(), unquote(path)) |> json_response(200)
        Enum.find(body[unquote(key)], &(&1["doc_id"] == @slug))
      end

      assert %{"title" => "Open heading"} = node.(ctx.admin)
      assert %{"title" => @slug} = node.(ctx.reader)

      schema(ctx.scope, [%{"name" => "blocks", "type" => "array"}])
      assert %{"title" => "Open heading"} = node.(ctx.reader)
    end
  end

  test "Studio resolves bound targets once for a list or graph of Papers", ctx do
    alias BarkparkWeb.Studio.StudioLive.ViewerClamp

    schema = schema(ctx.scope, [%{"name" => "description", "type" => "string"}])
    viewer = Content.CallerContext.anonymous()
    paper = pricing(ctx, "description")
    other = %{paper | id: Ecto.UUID.generate(), doc_id: "other-paper"}
    docs = [paper, other]

    {rows, reads} =
      Barkpark.QueryCounter.count_source(
        fn -> ViewerClamp.rows(docs, schema, viewer) end,
        "documents"
      )

    assert reads == 1
    assert Enum.map(rows, & &1.doc_id) == [@slug, "other-paper"]
    assert Enum.map(rows, & &1.title) == ["Pricing", "Pricing"]

    {titles, reads} =
      Barkpark.QueryCounter.count_source(
        fn -> ViewerClamp.graph_titles(docs, viewer, ctx.scope) end,
        "documents"
      )

    assert reads == 1
    assert titles == %{paper.id => "Pricing", other.id => "Pricing"}
  end

  test "Studio lists and hits by id use the same visible Paper title", ctx do
    schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "private" => true}])
    viewer = Content.CallerContext.anonymous()
    scope = Keyword.put(ctx.scope, :caller_context, viewer)

    result =
      BarkparkWeb.Studio.Desk.ListSearch.read(
        "paper",
        @slug,
        nil,
        @ds,
        scope,
        "Papers",
        :published,
        viewer
      )

    node = %Barkpark.Structure.Node{id: "paper", type: :document_type_list, type_name: "paper"}
    query = %{path: [node.id], limit: 100, sort: nil, perspective: :published, viewer: viewer}
    list = BarkparkWeb.Studio.Desk.Rows.read("paper", query, @ds, scope, node)

    for entries <- [result.entries, list.entries] do
      assert %{title: @slug, header: @slug} = Enum.find(entries, &(&1.next.id == @slug))
    end
  end

  test "public field-reference labels use the target's schema even for an admin writer", ctx do
    scope = Keyword.put(ctx.scope, :caller_context, %Content.CallerContext{is_admin: true})
    resolve = Content.Labels.render_opts(@ds, scope).ref_resolver
    schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "private" => true}])
    assert resolve.(@slug, "paper") == @slug
    assert resolve.(@slug, "") == @slug
    assert Content.reference_title(@slug, "paper", @ds, scope) == "Open heading"

    schema(ctx.scope, [%{"name" => "blocks", "type" => "array"}])
    assert resolve.(@slug, "paper") == "Open heading"
  end

  test "links and history use the slug when the heading is redacted", ctx do
    hidden = schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "private" => true}])

    variants(ctx, fn title ->
      assert {@slug, @slug, nil} = links(ctx, hidden)

      for path <- [ctx.history, ctx.detail] do
        body = get(ctx.reader.(), path) |> json_response(200)
        assert (body["revision"] || hd(body["revisions"]))["title"] == @slug
        refute Jason.encode!(body) =~ title
        body
      end
    end)
  end
end
