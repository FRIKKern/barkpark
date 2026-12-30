defmodule BarkparkWeb.PaperStaleTitleTest do
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  alias Barkpark.{Auth, Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.Content.{Document, Papers}

  @ds "production"
  @slug "stale-title-fixture"
  @hidden "Zorpetrel"

  # Papers saved before #37319 kept the title of a deleted first heading.
  # Rebuild that stored state: a heading with a hidden bound value is saved,
  # removed, and the old column is put back as the old rule left it.
  setup do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    scope = [workspace_id: ws.id, project_id: project.id]
    base = "/w/#{ws.slug}/p/#{project.slug}/v1/data"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [%{"name" => "description", "type" => "string", "private" => true}]
        },
        @ds,
        scope
      )

    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Open heading"}

    body = %{
      "id" => "p",
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Lighthouse"}]
    }

    attrs = %{"target" => @slug, "field" => "description", "fallback" => @hidden}

    leaf = %{
      "type" => "text",
      "value" => @hidden,
      "marks" => [%{"type" => "valueref", "attrs" => attrs}]
    }

    source = %{"id" => "source", "type" => "heading", "level" => 2, "content" => [leaf]}

    {:ok, paper} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{slug: @slug, blocks: [source, heading, body]})
      )

    assert paper.title == @hidden

    op = %{"op" => "remove-block", "id" => "source"}
    assert {:ok, _} = Content.apply_paper_block_op(@slug, op)
    stale!(paper.id, @hidden)

    # A Writer save stamps the preview title and image alt from the column.
    doc = Repo.get!(Document, paper.id)
    copy = %{"title" => @hidden, "image" => %{"alt" => @hidden}}
    content = Map.update(doc.content, "preview", copy, &Map.merge(&1, copy))
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^doc.id), set: [content: content])

    %{
      paper: Repo.get!(Document, paper.id),
      ws: ws,
      scope: scope,
      reader: client(ws, ~w(read)),
      admin: client(ws, ~w(admin)),
      list: "#{base}/query/#{@ds}/paper?id_prefix=#{@slug}",
      search: "#{base}/search/#{@ds}",
      history: "#{base}/history/#{@ds}/paper/#{@slug}",
      base: base
    }
  end

  defp stale!(id, title) do
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^id), set: [title: title])
  end

  defp client(ws, permissions) do
    raw = "stale-title-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "stale title reader", @ds, permissions, ws.id)
    fn -> put_req_header(scoped_conn(), "authorization", "Bearer " <> raw) end
  end

  defp ids(client, path) do
    response = get(client.(), path) |> json_response(200)
    Enum.map((response["result"] || response)["documents"], & &1["_id"])
  end

  test "the stale row has no bindings and keeps the old column", ctx do
    assert ctx.paper.title == @hidden
    refute Jason.encode!(ctx.paper.content["blocks"]) =~ @hidden

    refute Repo.exists?(
             where(Document, [d], d.id == ^ctx.paper.id)
             |> where(^Papers.ReaderTitle.bindings())
           )

    refute Papers.ReaderTitle.saved_title?(ctx.paper)
    assert Papers.ReaderTitle.save_title(ctx.paper.content, ctx.paper.doc_id) == "Open heading"
  end

  test "readers get the save-rule title in lists, filters, sorting and search", ctx do
    result = get(ctx.reader.(), ctx.list) |> json_response(200)
    assert [%{"_id" => @slug, "title" => "Open heading"}] = result["result"]["documents"]
    refute Jason.encode!(result) =~ @hidden

    for path <- [
          ctx.list <> "&filter[title]=" <> @hidden,
          ctx.list <> "&filter[title][startsWith]=Zorp",
          ctx.search <> "?q=" <> @hidden,
          ctx.search <> "?type=paper&q=" <> @hidden,
          ctx.search <> "?q=" <> @hidden <> "&suggest=true"
        ] do
      assert ids(ctx.reader, path) == [], path
    end

    for path <- [
          ctx.list <> "&order=title:asc",
          ctx.list <> "&order=title:desc",
          ctx.search <> "?type=paper&q=Lighthouse",
          ctx.search <> "?type=paper&q=Lighthouse&order=title:asc"
        ] do
      response = get(ctx.reader.(), path) |> json_response(200)
      docs = (response["result"] || response)["documents"]
      assert Enum.any?(docs, &(&1["_id"] == @slug)), path
      refute Jason.encode!(docs) =~ @hidden, path
    end
  end

  test "history and revision detail print the save-rule title", ctx do
    [revision | _] = Content.list_revisions(@slug, "paper", @ds, ctx.scope)

    stale =
      %{
        revision
        | id: Ecto.UUID.generate(),
          rev: Content.Writer.generate_rev(),
          title: @hidden,
          content: ctx.paper.content,
          inserted_at: DateTime.add(revision.inserted_at, 5)
      }
      |> Ecto.put_meta(state: :built)
      |> Repo.insert!()

    history = get(ctx.reader.(), ctx.history) |> json_response(200)
    titles = Enum.map(history["revisions"], & &1["title"])
    assert "Open heading" in titles
    refute @hidden in titles

    detail = get(ctx.reader.(), "#{ctx.base}/revision/#{@ds}/#{stale.id}") |> json_response(200)
    assert detail["revision"]["title"] == "Open heading"
    refute Jason.encode!(detail) =~ @hidden
  end

  test "public link cards and wikilinks do not use the stale title", ctx do
    blocks = [
      %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Source paper"},
      %{
        "id" => "p",
        "type" => "paragraph",
        "content" => [%{"type" => "wikilink", "target" => @hidden, "alias" => "Guess"}]
      },
      %{"id" => "l", "type" => "paper-links", "refs" => [%{"slug" => @slug}]}
    ]

    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{slug: "stale-links-source", blocks: blocks})
      )

    html = get(scoped_conn(), "/papers/stale-links-source") |> html_response(200)
    assert html =~ "/papers/#{@slug}"
    assert html =~ "bp-wikilink--unresolved"
    refute html =~ ">" <> @hidden <> "<"

    link = [
      %{
        "id" => "q",
        "type" => "paragraph",
        "content" => [%{"type" => "wikilink", "target" => @hidden}]
      }
    ]

    opts = [published_only: true] ++ ctx.scope
    refute Papers.resolve_wikilinks_in_blocks(link, @ds, opts)[@hidden]
  end

  test "envelope renders the save-rule title for readers and the column for admins", ctx do
    assert Content.Envelope.render(ctx.paper)["title"] == "Open heading"
    assert Content.Envelope.render(ctx.paper, nil, :internal)["title"] == @hidden

    admin = get(ctx.admin.(), ctx.list <> "&filter[title]=" <> @hidden) |> json_response(200)
    assert [%{"_id" => @slug, "title" => @hidden}] = admin["result"]["documents"]
  end

  # The documented cost: a rename that only changed the column, with no
  # content title, cannot be told apart from a stale copy. Readers see the
  # save-rule title. A rename through the save path stores a content title
  # and stays visible.
  test "a column-only rename falls back, a saved rename stays", ctx do
    stale!(ctx.paper.id, "Harbour almanac")
    result = get(ctx.reader.(), ctx.list) |> json_response(200)
    assert [%{"title" => "Open heading"}] = result["result"]["documents"]
    assert ids(ctx.reader, ctx.list <> "&filter[title]=Harbour%20almanac") == []

    blocks = ctx.paper.content["blocks"]

    {:ok, renamed} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{slug: @slug, blocks: blocks, title: "Harbour almanac"})
      )

    assert renamed.title == "Harbour almanac"
    result = get(ctx.reader.(), ctx.list) |> json_response(200)
    assert [%{"title" => "Harbour almanac"}] = result["result"]["documents"]
    assert ids(ctx.reader, ctx.list <> "&filter[title]=Harbour%20almanac") == [@slug]
    assert ids(ctx.reader, ctx.search <> "?type=paper&q=Harbour") == [@slug]
  end

  describe "explicit confirmation of a historical column-only title" do
    setup ctx do
      writer = client(ctx.ws, ~w(read write))
      path = "#{ctx.base}/mutate/#{@ds}"

      # Fork at the published revision. Even a fenced echo of the column
      # must not convert it into an authored content title.
      patch = %{
        "id" => @slug,
        "type" => "paper",
        "ifRevisionID" => ctx.paper.rev,
        "set" => %{"title" => @hidden}
      }

      mutate(writer, path, %{"patch" => patch}) |> json_response(200)
      draft = Content.get_paper(Content.draft_id(@slug), @ds, ctx.scope)
      assert draft.title == @hidden
      refute Map.has_key?(draft.content, "title")
      assert is_nil(draft.paper_title_attestation)
      %{writer: writer, path: path, draft: draft}
    end

    test "readers can follow the ID but not the historical name before confirmation", ctx do
      opts = [published_only: true] ++ ctx.scope
      assert is_nil(ctx.paper.paper_title_attestation)
      assert [%{"title" => "Open heading"}] = reader_rows(ctx)
      assert is_nil(Papers.resolve_wikilink(@hidden, @ds, opts))
      link = %{"type" => "wikilink", "docId" => @slug, "target" => @hidden}
      blocks = [%{"type" => "paragraph", "content" => [link]}]

      assert %{id: @slug, title: "Open heading"} =
               Papers.resolve_wikilinks_in_blocks(blocks, @ds, opts)[{:id, @slug}]
    end

    test "a writer confirms the current draft and publication makes the name resolvable", ctx do
      opts = [published_only: true] ++ ctx.scope
      assert is_nil(Papers.resolve_wikilink(@hidden, @ds, opts))
      mutate(ctx.writer, ctx.path, confirmation(ctx.draft)) |> json_response(200)
      draft = Repo.reload!(ctx.draft)
      refute draft.rev == ctx.draft.rev
      assert draft.content["title"] == @hidden
      assert is_binary(draft.paper_title_attestation)
      assert is_nil(Papers.resolve_wikilink(@hidden, @ds, opts))

      publish = %{"id" => @slug, "type" => "paper", "ifRevisionID" => draft.rev}
      raw = Ecto.UUID.generate()

      {:ok, token} =
        Auth.create_token(raw, "Paper owner", @ds, ~w(read write publish admin), ctx.ws.id)

      Barkpark.TenancyFixtures.owner_seat!(token)
      owner = fn -> put_req_header(scoped_conn(), "authorization", "Bearer " <> raw) end
      reviewed = BarkparkWeb.PublishReviewTestHelpers.approve(owner.(), ctx.path, publish)
      mutate(owner, ctx.path, %{"publish" => reviewed}) |> json_response(200)

      doc = Content.get_paper(@slug, @ds, ctx.scope)
      assert doc.title == @hidden
      assert doc.content["title"] == @hidden
      assert doc.content["blocks"] == ctx.paper.content["blocks"]
      assert is_binary(doc.paper_title_attestation)

      assert doc.paper_title_attestation ==
               Papers.ReaderTitle.attestation("paper", @slug, doc.rev, @hidden, doc.content)

      assert [%{"title" => @hidden}] = reader_rows(ctx)
      assert %{id: @slug, title: @hidden} = Papers.resolve_wikilink(@hidden, @ds, opts)
    end

    test "confirming an ambiguous name requires a revision", ctx do
      attrs = Map.delete(confirmation(ctx.draft)["replace"], "ifRevisionID")

      for verb <- ["replace", "createOrReplace"] do
        mutate(ctx.writer, ctx.path, %{verb => attrs}) |> json_response(412)
        assert Repo.reload!(ctx.draft) == ctx.draft
      end
    end

    test "a stale confirmation cannot replace a newer title or body", ctx do
      patch = %{
        "id" => @slug,
        "type" => "paper",
        "ifRevisionID" => ctx.draft.rev,
        "set" => %{"title" => "New name", "description" => "New description"}
      }

      mutate(ctx.writer, ctx.path, %{"patch" => patch}) |> json_response(200)
      newer = Repo.reload!(ctx.draft)
      assert newer.title == "New name"
      assert newer.content["description"] == "New description"
      response = mutate(ctx.writer, ctx.path, confirmation(ctx.draft)) |> json_response(412)
      assert response["error"]["code"] == "precondition_failed"
      assert response["error"]["details"]["actual"] == newer.rev
      assert Repo.reload!(newer) == newer
      assert as_written(Repo.reload!(ctx.paper)) == as_written(ctx.paper)
    end

    test "a reader cannot confirm even with the current revision", ctx do
      mutate(ctx.reader, ctx.path, confirmation(ctx.draft)) |> json_response(403)
      assert Repo.reload!(ctx.draft) == ctx.draft
      assert as_written(Repo.reload!(ctx.paper)) == as_written(ctx.paper)
    end
  end

  # Making the draft kept the published text in the history, and the row points at
  # that entry. Nothing else in the row changed.
  defp as_written(doc), do: %{doc | current_revision_id: nil}

  defp confirmation(draft) do
    %{
      "replace" => %{
        "_id" => @slug,
        "_type" => "paper",
        "ifRevisionID" => draft.rev,
        "title" => @hidden,
        "content" => Map.put(draft.content, "title", @hidden)
      }
    }
  end

  defp mutate(client, path, op) do
    client.()
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(%{"mutations" => [op]}))
  end

  defp reader_rows(ctx),
    do: (get(ctx.reader.(), ctx.list) |> json_response(200))["result"]["documents"]

  test "a title written through the document API stays the reader's title", ctx do
    {:ok, _} =
      Content.create_document(
        "paper",
        %{
          "doc_id" => "stale-writer",
          "title" => "Field notes",
          "content" => LabelFixtures.with_named_labels(%{}, @ds, ["coast", "travel"])
        },
        @ds,
        ctx.scope
      )

    {:ok, _} = Content.publish_document("stale-writer", "paper", @ds, ctx.scope)
    doc = Repo.one!(from(d in Document, where: d.doc_id == "stale-writer"))
    assert doc.content["title"] == "Field notes"
    path = String.replace(ctx.list, "id_prefix=#{@slug}", "id_prefix=stale-writer")
    result = get(ctx.reader.(), path) |> json_response(200)
    assert [%{"title" => "Field notes"}] = result["result"]["documents"]
  end

  # A patch on a published Paper writes its draft.
  test "a rename through a mutate patch is recorded, an untouched stale column is not", _ctx do
    untouched = %{"id" => @slug, "type" => "paper", "set" => %{"description" => "Changed"}}
    assert {:ok, _} = Content.apply_mutations([%{"patch" => untouched}], @ds)
    draft = Content.get_paper(Content.draft_id(@slug))
    assert draft.title == @hidden
    refute Map.has_key?(draft.content, "title")

    renamed = %{"id" => @slug, "type" => "paper", "set" => %{"title" => "Harbour almanac"}}
    assert {:ok, _} = Content.apply_mutations([%{"patch" => renamed}], @ds)
    draft = Content.get_paper(Content.draft_id(@slug))
    assert draft.title == "Harbour almanac"
    assert draft.content["title"] == "Harbour almanac"
    assert Content.Envelope.render(draft)["title"] == "Harbour almanac"
  end

  test "a paper that follows the save rule keeps its title in SQL and the envelope", ctx do
    stale!(ctx.paper.id, "Open heading")
    assert ids(ctx.reader, ctx.list <> "&filter[title]=Open%20heading") == [@slug]
    result = get(ctx.reader.(), ctx.list) |> json_response(200)
    assert [%{"title" => "Open heading"}] = result["result"]["documents"]
  end

  defp labels(content), do: LabelFixtures.with_named_labels(content, @ds, ["coast", "travel"])

  defp heading_block(text), do: %{"id" => "h", "type" => "heading", "level" => 1, "text" => text}

  test "a corrected column does not reopen the stale preview copies", ctx do
    stale!(ctx.paper.id, "Open heading")
    result = get(ctx.reader.(), ctx.list) |> json_response(200)
    assert [%{"title" => "Open heading"}] = result["result"]["documents"]
    refute Jason.encode!(result) =~ @hidden
  end

  defp public_schema(ctx) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => []},
        @ds,
        ctx.scope
      )
  end

  test "a non-admin publish review refuses a stale title instead of printing it", ctx do
    public_schema(ctx)
    stale!(ctx.paper.id, "Open heading")
    content = Map.delete(ctx.paper.content, "preview")

    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^ctx.paper.id), set: [content: content])

    draft =
      ctx.paper
      |> Map.take([:type, :dataset, :dataset_id, :workspace_id, :project_id, :owner_id])
      |> then(&struct(Document, &1))
      |> Map.merge(%{
        doc_id: "drafts." <> @slug,
        title: "Open heading",
        content: content,
        rev: Content.Writer.generate_rev(),
        status: "draft"
      })
      |> Repo.insert!()

    publisher = client(ctx.ws, ~w(read write publish))

    review = fn ->
      publisher.()
      |> put_req_header("content-type", "application/json")
      |> post(
        "#{ctx.base}/publish-review/#{@ds}",
        Jason.encode!(%{"id" => @slug, "type" => "paper"})
      )
    end

    assert review.().status == 200

    for id <- [ctx.paper.id, draft.id] do
      stale!(id, @hidden)
      response = review.()
      refute response.resp_body =~ @hidden
      assert response.status == 403
      stale!(id, "Open heading")
    end
  end

  test "a restore does not record an imported column", ctx do
    attrs = %{
      "doc_id" => "stale-restore",
      "title" => @hidden,
      "content" => labels(%{"blocks" => [heading_block("Open heading")]})
    }

    {:ok, _} = Content.create_document("paper", attrs, @ds, ctx.scope ++ [restore: true])

    [doc] =
      Repo.all(from(d in Document, where: d.doc_id in ["stale-restore", "drafts.stale-restore"]))

    refute Map.has_key?(doc.content, "title")
    assert Content.Envelope.render(doc)["title"] == "Open heading"
  end

  test "a copy starts from the title readers see", ctx do
    {:ok, copy} = Content.Writer.clone_document(ctx.paper, "paper", @ds, ctx.scope)
    assert copy.title == "Open heading (copy)"
    refute copy.title =~ @hidden
    refute (copy.content["title"] || "") =~ @hidden
  end

  test "a fork cannot seed a new heading from an echoed stale column", ctx do
    attrs = %{"doc_id" => @slug, "title" => @hidden, "content" => %{"blocks" => []}}
    {:ok, draft} = Content.create_document("paper", attrs, @ds, ctx.scope)
    assert [%{"role" => "title", "text" => ""} | _] = draft.content["blocks"]
    refute Jason.encode!(Content.Envelope.render(draft)) =~ @hidden
  end

  test "a create with a locked title block keeps the block as its title", ctx do
    block = %{
      "id" => "tpl-title",
      "type" => "heading",
      "level" => 1,
      "role" => "title",
      "locked" => true,
      "text" => "Block title"
    }

    attrs = %{
      "doc_id" => "stale-template",
      "title" => "Request title",
      "content" => labels(%{"blocks" => [block]})
    }

    {:ok, doc} = Content.create_document("paper", attrs, @ds, ctx.scope)
    assert doc.title == "Block title"
    assert doc.content["preview"]["title"] == "Block title"
    refute Map.has_key?(doc.content, "title")
    assert Content.Envelope.render(doc)["title"] == "Block title"
  end

  test "clearing a recorded title clears the recorded copy", ctx do
    attrs = %{"doc_id" => "stale-clear", "title" => "Field notes", "content" => labels(%{})}
    {:ok, first} = Content.create_document("paper", attrs, @ds, ctx.scope)
    assert first.content["title"] == "Field notes"
    {:ok, _} = Content.publish_document("stale-clear", "paper", @ds, ctx.scope)

    clear = %{"id" => "stale-clear", "type" => "paper", "unset" => ["title"]}
    assert {:ok, _} = Content.apply_mutations([%{"patch" => clear}], @ds)
    draft = Content.get_paper(Content.draft_id("stale-clear"))
    refute draft.content["title"] == "Field notes"
    refute Content.Envelope.render(draft)["title"] == "Field notes"
  end

  test "a second link cannot show whether a guessed title matched", ctx do
    opts = [published_only: true] ++ ctx.scope

    for column <- [@hidden, "Zorother"] do
      stale!(ctx.paper.id, column)

      links =
        for target <- ["Open heading", @hidden], do: %{"type" => "wikilink", "target" => target}

      blocks = [%{"id" => "q", "type" => "paragraph", "content" => links}]
      result = Papers.resolve_wikilinks_in_blocks(blocks, @ds, opts)
      refute result["Open heading"], column
      refute result[@hidden], column
    end
  end
end
