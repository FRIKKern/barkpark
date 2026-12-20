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
    [first, second] =
      for title <- @variants do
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

  test "a binding can hide a title even when the schema allows title queries", ctx do
    hidden =
      schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])

    other = @slug <> "-visible"
    [heading, body] = ctx.paper.content["blocks"]
    blocks = [%{heading | "text" => hd(@variants)}, body]
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: other, blocks: blocks}))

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

    variants(ctx, project, fn _ ->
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
