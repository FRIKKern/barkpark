defmodule BarkparkWeb.PaperRevisionTitleTest do
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest, only: [render_component: 2]
  alias BarkparkWeb.Studio.Desk.{HistoryPanel, RevisionView}
  alias BarkparkWeb.Studio.StudioLive.Handlers.History
  alias BarkparkWeb.StudioComponents.Modals
  alias Barkpark.{Auth, Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.Content.{Document, Envelope, Revision}
  alias Barkpark.Tenancy.WorkspaceBundle.{Archive, CopyText}

  @dataset "production"
  @slug "revision-title-control"
  @column "Unverified Marigold"
  @heading "Visible lighthouse"

  setup tags do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    scope = [workspace_id: ws.id, project_id: project.id]
    root = "/w/#{ws.slug}/p/#{project.slug}"
    base = "#{root}/v1/data"

    blocks = [
      %{"id" => "h", "type" => "heading", "level" => 1, "text" => @heading},
      %{"id" => "p", "type" => "paragraph", "text" => "Coastal weather"}
    ]

    {paper, first} =
      if tags[:sole_copy] do
        paper =
          Repo.insert!(%Document{
            doc_id: @slug,
            type: "paper",
            title: @column,
            status: "published",
            workspace_id: ws.id,
            project_id: project.id,
            dataset: @dataset,
            dataset_id: Tenancy.get_dataset(project, @dataset).id,
            rev: Content.Writer.generate_rev(),
            content:
              LabelFixtures.with_registered_labels(%{"blocks" => blocks, "rev" => 1}, @dataset, 3)
          })

        assert [] == Content.list_revisions(@slug, "paper", @dataset, scope)
        {paper, nil}
      else
        {:ok, paper} =
          Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: @slug, blocks: blocks}))

        [first] = Content.list_revisions(@slug, "paper", @dataset, scope)
        {paper, first}
      end

    schema(scope, [])

    %{
      paper: paper,
      first: first,
      scope: scope,
      reader: client(ws, ~w(read)),
      writer: client(ws, ~w(read write)),
      admin: client(ws, ~w(admin read write)),
      query: "#{base}/query/#{@dataset}/paper?id_prefix=#{@slug}",
      history: "#{base}/history/#{@dataset}/paper/#{@slug}",
      detail: "#{base}/revision/#{@dataset}/",
      documents: "#{root}/v2025-02-19/data/history/#{@dataset}/documents/#{@slug}",
      transactions: "#{root}/v2025-02-19/data/history/#{@dataset}/transactions/#{@slug}",
      export: "/api/workspaces/#{ws.slug}/export"
    }
  end

  defp schema(scope, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => fields},
        @dataset,
        scope
      )
  end

  defp client(ws, permissions) do
    raw = "revision-title-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "revision test", @dataset, permissions, ws.id)
    fn -> put_req_header(scoped_conn(), "authorization", "Bearer " <> raw) end
  end

  # Keep the revision identical to its source row, including both preview copies.
  defp rename(ctx, content) do
    content = Map.put(content, "preview", %{"title" => @column, "image" => %{"alt" => @column}})
    rev = Content.Writer.generate_rev()

    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^ctx.paper.id),
        set: [title: @column, content: content, rev: rev]
      )

    Repo.reload!(ctx.paper)
  end

  defp divergent(ctx, content) do
    %{rev: rev, content: content} = rename(ctx, content)

    %{
      ctx.first
      | id: Ecto.UUID.generate(),
        rev: rev,
        title: @column,
        content: content,
        inserted_at: DateTime.add(ctx.first.inserted_at, 1)
    }
    |> Ecto.put_meta(state: :built)
    |> Repo.insert!()
  end

  defp history(ctx, revision, client) do
    for path <- [
          ctx.history,
          ctx.detail <> revision.id,
          ctx.history <> "?sinceRev=" <> ctx.first.rev,
          ctx.documents <> "?revision=" <> revision.rev,
          ctx.transactions
        ] do
      response = get(client.(), path)

      body =
        if path == ctx.transactions,
          do: transactions(response),
          else: json_response(response, 200)

      item =
        body["revision"] ||
          Enum.find(body["revisions"] || body["documents"], fn item ->
            (item["_rev"] || item["rev"]) == revision.rev
          end)

      if client == ctx.reader, do: refute(response.resp_body =~ @column)
      assert (item["_rev"] || item["rev"]) == revision.rev
      item
    end
  end

  defp transactions(conn) do
    lines = conn |> response(200) |> String.split("\n", trim: true)

    %{
      "documents" =>
        Enum.map(lines, fn line ->
          %{"mutations" => [%{"createOrReplace" => doc}]} = Jason.decode!(line)
          doc
        end)
    }
  end

  for private <- [false, true] do
    test "Classic and Desk project Paper history for each seat (private=#{private})", ctx do
      if unquote(private),
        do: schema(ctx.scope, [%{"name" => "title", "type" => "string", "private" => true}])

      revision = divergent(ctx, ctx.paper.content)
      ws = Tenancy.get_default_workspace()
      {:ok, schema} = Content.Schema.get_schema_for_redaction("paper", @dataset, ctx.scope)
      expected = if unquote(private), do: nil, else: @heading

      socket =
        Phoenix.Component.assign(%Phoenix.LiveView.Socket{},
          current_workspace: ws,
          current_project: Tenancy.get_default_project(),
          dataset: @dataset,
          editor_doc: ctx.paper,
          editor_schema: schema,
          editor_type: "paper",
          editor_view: :form,
          editing: {@dataset, "paper", @slug},
          chain: [%{kind: :doc, inspect: "history", rev: revision.id}]
        )

      # Reuse the admin's cached timeline and form across a seat change.
      Enum.reduce([~w(read write admin), ~w(read write), ~w(read)], socket, fn perms, socket ->
        {:ok, token} =
          Auth.create_token(Ecto.UUID.generate(), "history seat", @dataset, perms, ws.id)

        socket = Phoenix.Component.assign(socket, :api_token, token)
        admin? = "admin" in perms
        title = if admin?, do: @column, else: expected
        {:noreply, socket} = History.show_history(socket)
        rows = socket.assigns.revisions
        assert Enum.find(rows, &(&1.id == revision.id)).display_title == title
        html = render_component(&Modals.history_modal/1, %{show_history: true, revisions: rows})
        assert html =~ (title || "Untitled")
        assert String.contains?(html, @column) == admin?

        socket = socket |> HistoryPanel.load() |> RevisionView.load()
        history = socket.assigns.desk_history
        assert Enum.find(history.revisions, &(&1.id == revision.id)).title == title
        assert socket.assigns.desk_revision.doc.title == title
        assert socket.assigns.desk_revision.form["title"] == (title || "")

        unless admin? do
          for rev <-
                history.revisions ++
                  Enum.map(history.entries, & &1.revision) ++ [socket.assigns.desk_revision.doc] do
            refute rev.title == @column
            refute Jason.encode!(rev.content) =~ @column
          end
        end

        socket
      end)
    end
  end

  for {source, expected} <- [heading: @heading, field: "Authored field", slug: @slug] do
    test "readable title follows the saved #{source} without stale preview copies", ctx do
      content =
        case unquote(source) do
          :heading -> ctx.paper.content
          :field -> Map.put(ctx.paper.content, "title", "Authored field")
          :slug -> %{"blocks" => []}
        end

      revision = divergent(ctx, content)

      {1, _} =
        Repo.update_all(from(d in Document, where: d.id == ^ctx.paper.id),
          set: [
            title: "Later title",
            content: %{"title" => "Later title"},
            rev: Content.Writer.generate_rev()
          ]
        )

      for item <- history(ctx, revision, ctx.reader) do
        assert item["title"] == unquote(expected)
        refute Jason.encode!(item) =~ @column
      end

      for item <- history(ctx, revision, ctx.admin), do: assert(item["title"] == @column)
    end
  end

  for private <- [false, true] do
    test "restore derives only the draft title and retains the source (private=#{private})",
         ctx do
      if unquote(private),
        do: schema(ctx.scope, [%{"name" => "title", "type" => "string", "private" => true}])

      revision = divergent(ctx, ctx.paper.content)
      published = Repo.reload!(ctx.paper)

      if unquote(private) do
        for item <- history(ctx, revision, ctx.reader) do
          assert is_nil(item["title"])
          refute Jason.encode!(item) =~ @column
        end
      end

      restored =
        ctx.writer.()
        |> post(ctx.detail <> revision.id <> "/restore", %{"type" => "paper"})
        |> json_response(200)

      assert restored["restored"]
      refute Jason.encode!(restored) =~ @column
      assert restored["document"]["title"] == if(unquote(private), do: nil, else: @heading)
      {:ok, draft} = Content.get_document("drafts." <> @slug, "paper", @dataset, ctx.scope)
      assert draft.status == "draft"
      assert draft.title == @heading
      refute Jason.encode!(draft.content) =~ @column
      assert draft.content["blocks"] == revision.content["blocks"]
      assert Repo.reload!(ctx.paper) == published
      assert Repo.get!(Revision, revision.id).title == @column
    end
  end

  test "an admin can inspect a column-only rename but restoring keeps the authored field", ctx do
    revision = divergent(ctx, Map.put(ctx.paper.content, "title", "Authored field"))

    assert get(ctx.admin.(), ctx.detail <> revision.id)
           |> json_response(200)
           |> get_in(["revision", "title"]) == @column

    result =
      post(ctx.admin.(), ctx.detail <> revision.id <> "/restore", %{"type" => "paper"})
      |> json_response(200)

    assert result["document"]["title"] == "Authored field"
    refute Jason.encode!(result) =~ @column
    assert Repo.reload!(revision).title == @column
  end

  test "restore keeps preview text independent of a stale column", ctx do
    preview = %{"title" => "Harbor", "image" => %{"alt" => "A red boat"}}
    content = Map.put(ctx.paper.content, "preview", preview)
    rev = %{ctx.first | title: @column, content: content}
    assert %{title: @heading, content: ^content} = Envelope.revision_source(rev, :restore)
    assert Envelope.revision_source(rev, :internal) == rev
    assert Envelope.revision_source(ctx.first, :restore) == ctx.first
  end

  test "a private title is included only in an authorized workspace backup", ctx do
    schema(ctx.scope, [%{"name" => "title", "type" => "string", "private" => true}])
    revision = divergent(ctx, ctx.paper.content)

    assert_export(ctx, [{"documents", ctx.paper.id}, {"revisions", revision.id}])
    assert Repo.reload!(ctx.paper).title == @column
    assert Repo.reload!(revision).title == @column
  end

  defp assert_export(ctx, expected) do
    for client <- [ctx.reader, ctx.writer] do
      denied = get(client.(), ctx.export)
      assert denied.status == 403
      refute denied.resp_body =~ @column
    end

    response = get(ctx.admin.(), ctx.export)
    assert response.status == 200
    {manifest, dumps} = Archive.unpack(response.resp_body)

    for {table, id} <- expected do
      %{"columns" => columns} = Enum.find(manifest["tables"], &(&1["name"] == table))
      rows = CopyText.rows([Map.fetch!(dumps, table)])

      assert Enum.any?(rows, fn fields ->
               row = Map.new(Enum.zip(columns, fields))
               row["id"] == id and row["title"] == @column
             end)
    end
  end

  defp revisions(ctx), do: Content.list_revisions(@slug, "paper", @dataset, ctx.scope)

  defp edit, do: %{slug: @slug, source_doc: "updated metadata"}

  defp assert_saved(ctx, before, saved) do
    assert saved.id == before.id
    assert saved.rev != before.rev
    assert saved.title == @heading
    assert saved.content["source_doc"] == "updated metadata"
    assert saved.content["tags"] == before.content["tags"]
    refute Jason.encode!(saved.content) =~ @column
    [after_save, prior | _] = revisions(ctx)

    assert {after_save.rev, after_save.title, after_save.content} ==
             {saved.rev, saved.title, saved.content}

    assert prior.document_id == before.id
    assert prior.rev == before.rev
    assert prior.title == @column
    assert prior.content == before.content
    assert prior.status == before.status
    assert prior.dataset_id == before.dataset_id
    live = get(ctx.reader.(), ctx.query) |> json_response(200)
    refute Jason.encode!(live) =~ @column
    assert [%{"_id" => @slug}] = (live["result"] || live)["documents"]

    assert Repo.reload!(saved).current_revision_id == after_save.id
    assert Repo.reload!(saved).released_revision_id == before.released_revision_id
    prior
  end

  defp filter_title(ctx),
    do: get(ctx.reader.(), ctx.query <> "&filter[title][startsWith]=Unverified")

  for blank <- ["", "  \t"] do
    @tag :sole_copy
    test "a blank explicit title #{inspect(blank)} preserves the prior row and removes preview copies",
         ctx do
      before = rename(ctx, ctx.paper.content)
      {:ok, saved} = Content.upsert_paper(Map.put(edit(), "title", unquote(blank)))
      prior = assert_saved(ctx, before, saved)
      assert [_, ^prior] = revisions(ctx)
    end
  end

  test "an exact prior snapshot is reused on a metadata save", ctx do
    before = rename(ctx, ctx.paper.content)
    {:ok, prior} = Content.Broadcast.save_revision(before, "paper", @dataset, "update")
    {:ok, saved} = Content.upsert_paper(edit())
    assert assert_saved(ctx, before, saved).id == prior.id
    assert [_, ^prior, _] = revisions(ctx)
    filtered = filter_title(ctx) |> json_response(200)
    assert [] == (filtered["result"] || filtered)["documents"]
  end

  @tag :sole_copy
  test "a block edit preserves the sole copy of a column-only rename", ctx do
    before = ctx.paper
    refute Jason.encode!(before.content) =~ @column
    [heading, paragraph] = before.content["blocks"]
    blocks = [heading, Map.put(paragraph, "text", "Edited forecast")]
    {:ok, saved} = Content.upsert_paper(Map.put(edit(), :blocks, blocks))
    assert saved.content["blocks"] == blocks
    assert_saved(ctx, before, saved)
    assert [_, _] = revisions(ctx)
  end

  @tag :sole_copy
  test "a template-derived title still preserves the prior row when title is omitted", ctx do
    blocks = Content.Papers.Template.template_blocks(@heading) ++ tl(ctx.paper.content["blocks"])
    {:ok, saved} = Content.upsert_paper(Map.put(edit(), :blocks, blocks))
    assert saved.content["title"] == @heading
    assert_saved(ctx, ctx.paper, saved)
  end

  test "an older revision cannot substitute for an unsaved private rename", ctx do
    schema(ctx.scope, [%{"name" => "title", "type" => "string", "private" => true}])
    before = rename(ctx, ctx.paper.content)
    {:ok, saved} = Content.upsert_paper(edit())
    prior = assert_saved(ctx, before, saved)
    assert [_, ^prior, first] = revisions(ctx)
    assert first.id == ctx.first.id
    assert %{"error" => %{"code" => "forbidden_field"}} = filter_title(ctx) |> json_response(422)
    for item <- history(ctx, prior, ctx.reader), do: assert(is_nil(item["title"]))
    for item <- history(ctx, prior, ctx.admin), do: assert(item["title"] == @column)
    assert_export(ctx, [{"revisions", prior.id}])

    published = Repo.reload!(saved)

    result =
      post(ctx.admin.(), ctx.detail <> prior.id <> "/restore", %{"type" => "paper"})
      |> json_response(200)

    assert result["restored"]
    refute Jason.encode!(result) =~ @column
    {:ok, draft} = Content.get_document("drafts." <> @slug, "paper", @dataset, ctx.scope)
    assert draft.status == "draft"
    assert draft.title == @heading
    refute Jason.encode!(draft.content) =~ @column
    assert Repo.reload!(saved) == published
    assert Repo.reload!(prior) == prior
  end

  test "a column-only rename can share the previous hash without sharing its snapshot", ctx do
    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^ctx.paper.id), set: [title: @column])

    before = Repo.reload!(ctx.paper)
    assert before.rev == ctx.first.rev
    {:ok, saved} = Content.upsert_paper(edit())
    prior = assert_saved(ctx, before, saved)
    assert prior.id != ctx.first.id
    assert Repo.reload!(ctx.first) == ctx.first
  end

  test "ordinary heading changes and explicit renames add only the save revision", ctx do
    [heading, paragraph] = ctx.paper.content["blocks"]

    {:ok, saved} =
      Content.upsert_paper(%{
        slug: @slug,
        blocks: [Map.put(heading, "text", "New heading"), paragraph]
      })

    assert saved.title == "New heading"
    assert [_, _] = revisions(ctx)
    rename(ctx, saved.content)
    {:ok, saved} = Content.upsert_paper(%{slug: @slug, title: "Explicit title"})
    assert saved.title == "Explicit title"
    assert [_, _, _] = revisions(ctx)
  end

  # Break a real FK in the sandbox, once before and once after the document update.
  for stage <- [:prior, :saved], title <- [nil, ""] do
    @tag :sole_copy
    test "a rejected #{stage} revision rolls back the entire save (title=#{inspect(title)})",
         ctx do
      before = raw_row(ctx.paper)
      operator = if unquote(stage) == :prior, do: "=", else: "<>"

      Repo.query!("""
      CREATE FUNCTION reject_paper_revision() RETURNS trigger AS $$
      BEGIN
        IF NEW.document_id = '#{ctx.paper.id}' AND NEW.rev #{operator} '#{ctx.paper.rev}' THEN
          NEW.dataset_id := '#{Ecto.UUID.generate()}';
        END IF;
        RETURN NEW;
      END $$ LANGUAGE plpgsql
      """)

      Repo.query!("""
      CREATE TRIGGER reject_paper_revision BEFORE INSERT ON revisions
      FOR EACH ROW EXECUTE FUNCTION reject_paper_revision()
      """)

      attrs =
        if is_nil(unquote(title)), do: edit(), else: Map.put(edit(), "title", unquote(title))

      assert {:error, %Ecto.Changeset{errors: errors}} = Content.upsert_paper(attrs)
      assert errors[:dataset_id]
      assert raw_row(ctx.paper) == before
      assert revisions(ctx) == []
    end
  end

  # Compare every stored column, including trigger-maintained revision pointers.
  defp raw_row(paper) do
    %{rows: [[row]]} =
      Repo.query!("SELECT to_jsonb(d) FROM documents d WHERE id = $1", [Ecto.UUID.dump!(paper.id)])

    row
  end
end
