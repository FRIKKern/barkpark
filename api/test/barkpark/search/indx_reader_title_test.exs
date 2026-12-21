defmodule Barkpark.Search.IndxReaderTitleTest do
  use Barkpark.DataCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  alias Barkpark.{Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.Content.{CallerContext, Document, Envelope}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Plugins.Indx.{Indexer, IndexerWorker, Retriever}
  alias Barkpark.Search.{PaperTitles, SurfaceConfigs}

  @ds "production"
  @pointer {Indexer, :live_dataset}
  @admin %CallerContext{principal_type: :api_token, is_admin: true}
  @private %{"name" => "title", "type" => "string", "private" => true}
  @body "Lighthousequay"

  defmodule Capture do
    def upsert_record(_key, doc) do
      send(self(), {:indexed, [doc]})
      :ok
    end

    def rebuild(_key, docs) do
      send(self(), {:indexed, docs})
      {:ok, %{new_dataset: "fixture", count: length(docs), key_map: %{}}}
    end

    def swap(_, _), do: nil
    def delete_dataset(_, _), do: :ok
  end

  # Use the real dispatch and retriever with an in-process Indx client.
  defmodule Engine do
    defdelegate ready?(scope, opts), to: Retriever

    def search(scope, parsed, config, opts),
      do: Retriever.search(scope, parsed, config, Keyword.put(opts, :client, __MODULE__))

    def create_or_open(_, _), do: :ok
    def analyze_string(_, _, _), do: :ok
    def set_field_configuration(_, _, _), do: :ok
    def index_dataset(_, _), do: :ok
    def get_status(_, _), do: {:ok, Process.get(:index_status, %{"isIndexed" => true})}

    def update_json_record(dataset, key, new_record, opts) do
      load_string(
        dataset,
        Enum.map(records(dataset), fn row ->
          if row["id"] == key, do: new_record, else: row
        end),
        opts
      )
    end

    def delete_json_record(dataset, key, opts) do
      load_string(dataset, Enum.reject(records(dataset), &(&1["id"] == key)), opts)
    end

    def load_string(dataset, records, _) do
      Process.put({__MODULE__, dataset}, records)
      :ok
    end

    def get_number_of_json_records(dataset, _), do: {:ok, length(records(dataset))}

    def search_full(dataset, text, _opts) do
      send(self(), {:searched, text})

      matches =
        for row <- records(dataset),
            String.contains?(String.downcase(row["title"]), String.split(String.downcase(text))),
            do: %{"documentKey" => row["id"]}

      {:ok, %{records: matches}}
    end

    def get_json(dataset, keys, _opts) do
      {:ok, Enum.filter(records(dataset), &(&1["id"] in keys))}
    end

    defp records(dataset), do: Process.get({__MODULE__, dataset})
  end

  defp rebuild(scope, papers) do
    key = Indexer.index_key(@ds, scope)
    {:ok, result} = Indexer.rebuild(key, papers, client: Engine)
    Indexer.swap(key, result)
  end

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    scope = [workspace_id: ws.id, project_id: project.id]
    SurfaceConfigs.seed_defaults!()

    pointers = :persistent_term.get(@pointer, %{})
    persistence = Barkpark.Plugins.Indx.Persistence
    previous_dir = Application.fetch_env(:barkpark, persistence)
    Application.put_env(:barkpark, persistence, dir: dir)

    previous = Application.fetch_env(:barkpark, :search_retrievers)
    engines = Application.get_env(:barkpark, :search_retrievers, %{})
    Application.put_env(:barkpark, :search_retrievers, Map.put(engines, "indx", Engine))

    on_exit(fn ->
      :persistent_term.put(@pointer, pointers)

      case previous_dir do
        {:ok, original} -> Application.put_env(:barkpark, persistence, original)
        :error -> Application.delete_env(:barkpark, persistence)
      end

      case previous do
        {:ok, original} -> Application.put_env(:barkpark, :search_retrievers, original)
        :error -> Application.delete_env(:barkpark, :search_retrievers)
      end
    end)

    blocks = [
      %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Open heading"},
      %{
        "id" => "p",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => @body}]
      }
    ]

    titles = [{"indx-reader-first", "Open heading"}, {"indx-reader-second", "Pier"}]

    papers =
      for {slug, heading} <- titles do
        [h, p] = blocks
        attrs = LabelFixtures.paper_attrs(%{slug: slug, blocks: [%{h | "text" => heading}, p]})
        {:ok, paper} = Content.upsert_paper(attrs)
        paper
      end

    schema(scope, [])
    rebuild(scope, papers)
    assert Retriever.ready?(@ds, scope)
    %{papers: papers, scope: scope}
  end

  defp schema(scope, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => fields},
        @ds,
        scope
      )
  end

  defp set_title(paper, title, content) do
    content = Map.put(content, "preview", %{"title" => title})

    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^paper.id),
        set: [title: title, content: content]
      )
  end

  # A preview copies the column. Only the explicit title makes this rename
  # independently readable while the heading stays unchanged.
  defp set_public_title(paper, title) do
    set_title(paper, title, Map.put(paper.content, "title", title))
  end

  defp search(scope, term, caller, extra) do
    opts = [engine: "indx", caller_context: caller] ++ extra ++ scope
    {docs, count, meta} = Content.search_documents(term, @ds, opts)
    assert meta.engine_used == "postgres"
    {Enum.map(docs, & &1.doc_id), count, meta.highlights}
  end

  test "ordinary public titles keep native Indx matches and highlights", ctx do
    [paper | _] = ctx.papers
    opts = [engine: "indx", type: "paper", caller_context: CallerContext.anonymous()] ++ ctx.scope
    {[hit], 1, meta} = Content.search_documents("Open", @ds, opts)
    assert_received {:searched, _}
    assert meta.engine_used == "indx"
    assert hit.doc_id == paper.doc_id
    assert meta.highlights[hit.doc_id]["title"] =~ "<mark>open</mark>"
  end

  test "a title-only repair bypasses the stale index until a fresh rebuild", ctx do
    [paper, other] = ctx.papers
    id = paper.doc_id
    reader = CallerContext.anonymous()
    opts = [engine: "indx", type: "paper", caller_context: reader, limit: 1] ++ ctx.scope

    set_public_title(paper, "Zoralpha")
    stale = index(paper, ctx.scope, "rebuild")
    assert stale.title == "Zoralpha"
    rebuild(ctx.scope, [stale, other])

    assert {[%{doc_id: ^id}], 1, %{engine_used: "indx"}} =
             Content.search_documents("Zoralpha", @ds, opts)

    assert_received {:searched, _}

    # Withdraw the explicit source first. The column, preview and live
    # index still agree, but the heading is now the only readable title.
    set_title(paper, "Zoralpha", paper.content)
    before = Repo.reload!(paper)
    refute ReaderTitle.saved_title?(before)
    refute Retriever.ready?(@ds, ctx.scope)

    # Repair only the column and preview. The index is now stale even
    # though the database has a provably readable title again.
    set_title(paper, paper.title, paper.content)
    repaired = Repo.reload!(paper)
    assert ReaderTitle.saved_title?(repaired)
    assert {repaired.rev, repaired.updated_at} == {before.rev, before.updated_at}
    assert Map.delete(repaired.content, "preview") == Map.delete(before.content, "preview")

    {docs, count, meta} = Content.search_documents("Zoralpha", @ds, opts)
    assert {Enum.map(docs, & &1.doc_id), count} == {[], 0}
    assert meta.engine_used == "postgres"
    assert meta.highlights == %{}
    assert {[^id], 1, _} = search(ctx.scope, "Open", reader, type: "paper", suggest: true)
    refute Retriever.ready?(@ds, ctx.scope)
    refute_received {:searched, _}

    rebuild(ctx.scope, [index(paper, ctx.scope, "rebuild"), other])
    assert Retriever.ready?(@ds, ctx.scope)

    assert {[%{doc_id: ^id}], 1, %{engine_used: "indx"}} =
             Content.search_documents("Open", @ds, opts)

    assert_received {:searched, _}
  end

  test "a stale exact title cannot displace a current match on the first page", ctx do
    [paper, other] = ctx.papers
    set_public_title(paper, "Pier")
    rebuild(ctx.scope, [index(paper, ctx.scope, "upsert"), other])
    opts = [type: "paper", limit: 1, client: Engine] ++ ctx.scope
    parsed = %{terms: ["Pier"]}
    assert {[first], 2, _} = Retriever.search(@ds, parsed, %{}, opts)
    assert first.doc_id == paper.doc_id
    assert_received {:searched, _}

    set_title(paper, paper.title, paper.content)
    assert {[winner], 1, _} = Retriever.search(@ds, parsed, %{}, opts)
    assert winner.doc_id == other.doc_id
    assert {[], 1, _} = Retriever.search(@ds, parsed, %{}, [offset: 1] ++ opts)
    refute_received {:searched, _}
  end

  test "a stale engine response cannot rank against a matching stored fingerprint", ctx do
    [paper, other] = ctx.papers
    key = Indexer.index_key(@ds, ctx.scope)
    dataset = Indexer.current_dataset(key)
    id = Indexer.key_for_id(paper.doc_id)
    {:ok, [record]} = Engine.get_json(dataset, [id], [])
    Engine.update_json_record(dataset, id, %{record | "title" => "Pier"}, [])
    assert Retriever.ready?(@ds, ctx.scope)

    assert {[winner], 1, _} = search(ctx.scope, "Pier", CallerContext.anonymous(), limit: 1)
    assert_received {:searched, _}
    assert winner == other.doc_id
  end

  test "only a confirmed update restores Indx and its proof survives restart", ctx do
    [paper | _] = ctx.papers
    key = Indexer.index_key(@ds, ctx.scope)
    dataset = Indexer.current_dataset(key)
    set_public_title(paper, "Harbour")
    changed = index(paper, ctx.scope, "upsert")
    refute Retriever.ready?(@ds, ctx.scope)

    Process.put(:index_status, %{"isIndexed" => true, "reIndexRequired" => true})
    assert {:reindex_required, _} = Indexer.upsert_record(key, changed, client: Engine)
    refute Retriever.ready?(@ds, ctx.scope)

    Process.delete(:index_status)
    assert :ok = Indexer.upsert_record(key, changed, client: Engine)
    assert Retriever.ready?(@ds, ctx.scope)
    :persistent_term.put(@pointer, Map.delete(:persistent_term.get(@pointer), key))
    assert :ok = Indexer.restore_pointer(key, dataset)
    assert Retriever.ready?(@ds, ctx.scope)

    Repo.delete!(paper)
    refute Retriever.ready?(@ds, ctx.scope)
    assert :ok = Indexer.delete_record(key, paper.doc_id, client: Engine)
    assert Retriever.ready?(@ds, ctx.scope)
  end

  test "matching index proofs cannot authorize a column-only title", ctx do
    [paper, other] = ctx.papers
    key = Indexer.index_key(@ds, ctx.scope)
    reader = CallerContext.anonymous()

    set_title(paper, "Harbour", paper.content)
    changed = index(paper, ctx.scope, "upsert")
    assert :ok = Indexer.upsert_record(key, changed, client: Engine)
    {dataset, titles} = Indexer.live_index(key)
    assert titles[paper.doc_id] == PaperTitles.fingerprint("Harbour")
    refute Retriever.ready?(@ds, ctx.scope)
    :persistent_term.put(@pointer, Map.delete(:persistent_term.get(@pointer), key))
    assert :ok = Indexer.restore_pointer(key, dataset)
    assert Indexer.live_index(key) == {dataset, titles}
    refute Retriever.ready?(@ds, ctx.scope)
    assert {[], 0, marks} = search(ctx.scope, "Harbour", reader, type: "paper")
    assert marks == %{}

    set_title(paper, "Pier", paper.content)
    rebuild(ctx.scope, [index(paper, ctx.scope, "rebuild"), other])
    {_, titles} = Indexer.live_index(key)
    assert titles[paper.doc_id] == PaperTitles.fingerprint("Pier")
    refute Retriever.ready?(@ds, ctx.scope)
    opts = [type: "paper", limit: 1, client: Engine, caller_context: reader] ++ ctx.scope
    parsed = %{terms: ["Pier"]}
    assert {[winner], 1, _} = Retriever.search(@ds, parsed, %{}, opts)
    assert winner.doc_id == other.doc_id
    assert {[], 1, _} = Retriever.search(@ds, parsed, %{}, [offset: 1] ++ opts)
    refute_received {:searched, _}
  end

  test "an unverified rebuild or legacy pointer cannot authorize Paper search", ctx do
    key = Indexer.index_key(@ds, ctx.scope)
    {:ok, pending} = Indexer.rebuild(key, ctx.papers, client: Engine, poll_attempts: 0)
    Indexer.swap(key, pending)
    refute Retriever.ready?(@ds, ctx.scope)
    Indexer.swap(key, %{new_dataset: pending.new_dataset, key_map: pending.key_map})
    refute Retriever.ready?(@ds, ctx.scope)
    assert :ok = Indexer.upsert_record(key, hd(ctx.papers), client: Engine)
    refute Retriever.ready?(@ds, ctx.scope)
  end

  test "swapping hidden titles preserves hits, order, pages, counts and highlights", ctx do
    [a, b] = ctx.papers

    # Keep two matching public papers in the same result set. A blanket
    # refusal or an empty index must not satisfy the equality assertion.
    controls =
      for {slug, name} <- [{"indx-east", "Beacon"}, {"indx-west", "Seashell"}] do
        [heading, body] = a.content["blocks"]
        blocks = [%{heading | "text" => name}, body]
        {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))
        slug
      end

    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    binding = %{"type" => "field-string", "fieldName" => "description", "value" => "Pinned"}
    content = Map.update!(a.content, "blocks", &(&1 ++ [binding]))
    needle = "Zoralpha"
    reader = CallerContext.anonymous()

    [first, second] =
      for {winner, other} <- [{a, b}, {b, a}] do
        set_title(winner, "#{@body} #{needle}", content)
        set_title(other, "Breakwater", content)
        refute Retriever.ready?(@ds, ctx.scope)

        {ids, 1, highlights} = search(ctx.scope, needle, @admin, type: "paper")
        assert ids == [winner.doc_id]
        assert highlights[winner.doc_id]["title"] =~ "<mark>zoralpha</mark>"

        for opts <- [[], [type: "paper"], [type: "paper", suggest: true]] do
          assert {[], 0, _} = search(ctx.scope, needle, reader, opts)
          {ids, count, marks} = search(ctx.scope, @body, reader, opts)
          assert Enum.all?([a.doc_id, b.doc_id | controls], &(&1 in ids))
          assert count == length(ids)
          refute Enum.any?(marks, fn {_, fields} -> Map.has_key?(fields, "title") end)
          page = search(ctx.scope, @body, reader, [limit: 1, offset: 1] ++ opts)
          assert {[second_id], ^count, _} = page
          assert second_id == Enum.at(ids, 1)
          excluded = search(ctx.scope, "#{@body} -#{needle}", reader, opts)
          assert {^ids, ^count, _} = excluded
          {ids, count, marks, page, excluded}
        end
      end

    assert first == second
  end

  test "a hidden paragraph value leaves the visible heading and body searchable", ctx do
    [paper | _] = ctx.papers
    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    [heading, body] = paper.content["blocks"]

    ref = %{
      "type" => "valueref",
      "target" => paper.doc_id,
      "field" => "description",
      "fallback" => "Secretmooring"
    }

    title = "Harbour guide"
    text = %{"type" => "text", "value" => "Quayside"}
    blocks = [%{heading | "text" => title}, %{body | "content" => [text, ref]}]
    set_title(paper, title, Map.put(paper.content, "blocks", blocks))
    reader = CallerContext.anonymous()
    id = paper.doc_id

    for opts <- [[], [type: "paper"], [type: "paper", suggest: true]] do
      assert {[^id], 1, marks} = search(ctx.scope, "Harbour", reader, opts)
      assert marks[id]["title"] =~ "<mark>harbour</mark>"
      assert {[^id], 1, _} = search(ctx.scope, "Quayside", reader, opts)
      assert {[], 0, _} = search(ctx.scope, "Secretmooring", reader, opts)
    end

    assert [%{id: ^id, title: ^title}] = Content.search_papers("Harbour", @ds, ctx.scope)
    assert [%{doc_id: ^id}] = Content.search_documents_across_types("Harbour", @ds, ctx.scope)
  end

  test "a matching fallback cannot restore a redacted title source" do
    title = "Harbour guide"
    heading = %{"type" => "heading", "text" => title}
    bound = %{"type" => "field-string", "fieldName" => "title", "value" => title}
    paper = %{title: title, content: %{"blocks" => [bound, heading]}}
    fields = %{"title" => title, "blocks" => [%{bound | "value" => ""}, heading]}

    refute ReaderTitle.readable?(paper, fields)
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

      refute ReaderTitle.readable?(paper, fields)
    end
  end

  test "matching a visible fallback after a blank title cannot affect Indx queries", ctx do
    [paper, other] = ctx.papers
    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    [heading, body] = paper.content["blocks"]
    fallback = "Harbour guide"
    reader = CallerContext.anonymous()
    order = [type: "paper", order: {{:field, "title", :asc}, nil}]
    set_title(other, "Rates", %{"blocks" => [%{heading | "text" => "Rates"}, body]})

    [first, second] =
      for title <- [fallback, "Zorpetrel"] do
        attrs = %{"target" => paper.doc_id, "field" => "description", "fallback" => title}
        mark = %{"type" => "valueref", "attrs" => attrs}
        leaf = %{"type" => "text", "value" => title, "marks" => [mark]}
        blank = %{"id" => "blank", "type" => "heading", "role" => "title", "text" => ""}
        source = %{"id" => "source", "type" => "heading", "content" => [leaf]}
        blocks = [blank, source, %{heading | "text" => fallback}, body]
        assert Content.Papers.BlockOps.heading_title(blocks) == title
        set_title(paper, title, Map.put(paper.content, "blocks", blocks))

        {admin_ids, 2, _} = search(ctx.scope, @body, @admin, order)
        visible = [paper.doc_id, other.doc_id]
        assert admin_ids == if(title == fallback, do: visible, else: Enum.reverse(visible))

        assert [] = Content.search_papers("Harbour", @ds, ctx.scope)
        assert [] = Content.search_documents_across_types("Harbour", @ds, ctx.scope)
        assert {[], 0, _} = search(ctx.scope, "Zorpetrel", reader, type: "paper")
        {ids, 2, marks} = search(ctx.scope, @body, reader, order)
        assert ids == [other.doc_id, paper.doc_id]
        # The later heading is visible body text in both variants.
        {[hit], 1, highlights} = search(ctx.scope, "Harbour", reader, type: "paper")
        assert hit == paper.doc_id
        {ids, marks, highlights}
      end

    assert first == second
  end

  test "a private blocks rule hides a heading stored only under body", ctx do
    [paper | _] = ctx.papers
    schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "private" => true}])
    reader = CallerContext.anonymous()
    title = "Zoralpha plan"
    blocks = [%{"type" => "heading", "text" => title}]
    id = paper.doc_id

    for body <- [%{"blocks" => blocks}, blocks, "# " <> title] do
      set_title(paper, title, %{"body" => body, "summary" => "Quayside"})
      assert {[], 0, _} = search(ctx.scope, "Zoralpha", reader, type: "paper")
      assert {[^id], 1, _} = search(ctx.scope, "Quayside", reader, type: "paper")
      assert {[^id], 1, _} = search(ctx.scope, "Zoralpha", @admin, type: "paper")
    end
  end

  test "a legacy body with a hidden binding still matches its public words", ctx do
    [paper | _] = ctx.papers
    schema(ctx.scope, [%{"name" => "description", "type" => "string", "private" => true}])
    reader = CallerContext.anonymous()
    id = paper.doc_id
    binding = %{"type" => "field-string", "fieldName" => "description", "value" => "Zoralpha"}
    text = %{"type" => "text", "value" => "Quayside"}
    paragraph = %{"type" => "paragraph", "content" => [text]}
    blocks = [binding, paragraph]

    for body <- [%{"blocks" => blocks}, blocks] do
      set_title(paper, "Zoralpha plan", %{"body" => body})
      assert {[], 0, _} = search(ctx.scope, "Zoralpha", reader, type: "paper")
      assert {[^id], 1, _} = search(ctx.scope, "Quayside", reader, type: "paper")
    end
  end

  test "a visible heading cannot authorize cached copies of private paragraph text", ctx do
    [paper | _] = ctx.papers
    private = %{"name" => "content", "type" => "array", "private" => true}
    item = %{"type" => "object", "fields" => [private]}
    schema(ctx.scope, [%{"name" => "blocks", "type" => "array", "of" => item}])
    {:ok, schema} = Content.Schema.get_schema_for_redaction("paper", @ds, ctx.scope)
    reader = CallerContext.anonymous()
    refute Retriever.ready?(@ds, ctx.scope)

    title = "Harbour guide"
    heading = %{"type" => "heading", "text" => title}
    text = %{"type" => "text", "value" => "Zorbeta"}
    blocks = [heading, %{"type" => "paragraph", "content" => [text]}]
    id = paper.doc_id
    row = from(d in Document, where: d.id == ^paper.id)

    # Exercise each copy independently, including legacy promotion to blocks.
    variants = [
      %{"blocks" => blocks, "body_html" => "<h1>Harbour guide</h1><p>Zorbeta</p>"},
      %{"blocks" => blocks, "preview" => %{"description" => "Zorbeta"}},
      %{"body" => %{"blocks" => blocks}}
    ]

    for variant <- variants do
      content = Map.put(variant, "summary", "Quayside")
      {1, _} = Repo.update_all(row, set: [title: title, content: content])
      stored = Repo.one!(row)
      fields = Envelope.render(stored, schema, reader)
      assert ReaderTitle.readable?(stored, fields)
      refute Jason.encode!(fields) =~ "Zorbeta"

      for engine <- ~w(postgres indx) do
        opts = [engine: engine, type: "paper", caller_context: reader] ++ ctx.scope
        assert {[], 0, meta} = Content.search_documents("Zorbeta", @ds, opts)
        assert meta.engine_used == "postgres"
        assert meta.highlights == %{}
        refute meta.paper_titles_partial
        assert {[%{doc_id: ^id}], 1, _} = Content.search_documents("Quayside", @ds, opts)
      end

      assert {[^id], 1, _} = search(ctx.scope, "Zorbeta", @admin, type: "paper")
    end
  end

  test "both engines drop legacy body and HTML copies under either heading restriction", ctx do
    [paper | _] = ctx.papers
    owner = %CallerContext{principal_type: :user, user_id: Ecto.UUID.generate()}
    row = from(d in Document, where: d.id == ^paper.id)
    {1, _} = Repo.update_all(row, set: [owner_id: owner.user_id])

    content = %{
      "body" => [%{"type" => "heading", "text" => "Zoralpha"}],
      "body_html" => "<h1>Zoralpha</h1>",
      "summary" => "Quayside"
    }

    private_body = %{"name" => "body", "type" => "array", "visibility" => "private"}
    owner_blocks = %{"name" => "blocks", "type" => "array", "visibility" => "owner_only"}

    for fields <- [[@private, private_body], [@private, owner_blocks], [owner_blocks]] do
      schema(ctx.scope, fields)
      set_title(paper, "Zoralpha", content)

      for engine <- ~w(postgres indx) do
        opts = [engine: engine, type: "paper", caller_context: owner] ++ ctx.scope
        assert {[], 0, _} = Content.search_documents("Zoralpha", @ds, opts)
        assert {[_], 1, _} = Content.search_documents("Quayside", @ds, opts)
      end

      assert {[_], 1, _} = search(ctx.scope, "Zoralpha", @admin, type: "paper")
    end
  end

  test "the projection ceiling masks unchecked titles and reports overflow once", ctx do
    key = :paper_title_projection_limit
    previous = Application.fetch_env(:barkpark, key)
    Application.put_env(:barkpark, key, 1)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:barkpark, key, value)
        :error -> Application.delete_env(:barkpark, key)
      end
    end)

    [checked, unchecked] = Enum.sort_by(ctx.papers, & &1.id)
    binding = %{"type" => "field-string", "fieldName" => "description", "value" => "Pinned"}
    [_, paragraph] = checked.content["blocks"]
    content = %{"blocks" => [paragraph, binding]}
    set_title(checked, "Moorings", content)

    reader = CallerContext.anonymous()
    opts = [engine: "indx", type: "paper", caller_context: reader] ++ ctx.scope
    event = [:barkpark, :search, :paper_titles_partial]
    handler = make_ref()

    :telemetry.attach(
      handler,
      event,
      fn _, measurements, _, owner -> send(owner, {:partial_titles, measurements}) end,
      self()
    )

    try do
      {[_], 1, exact} = Content.search_documents("Moorings", @ds, opts)
      refute exact.paper_titles_partial
      refute_received {:partial_titles, _}

      set_title(unchecked, "Zorpetrel", content)
      {docs, 2, meta} = Content.search_documents("#{@body} zzqxxy", @ds, opts)
      assert meta.recovery == "match_any"
      assert meta.paper_titles_partial
      assert Enum.any?(docs, &(&1.doc_id == unchecked.doc_id))
      assert_received {:partial_titles, %{count: 1}}
      refute_received {:partial_titles, _}

      envelope =
        Barkpark.Search.HitEnvelope.build(docs, 2, @body, meta,
          caller_context: reader,
          schema_resolver: fn _ -> nil end
        )

      assert envelope.paperTitlesPartial
      assert Barkpark.Search.HitEnvelope.rekey_federated(envelope).paperTitlesPartial
      assert {[], 0, _} = search(ctx.scope, "Zorpetrel", reader, type: "paper")
      filter = [type: "paper", filter_map: %{"title" => "Zorpetrel"}]
      assert {[], 0, _} = search(ctx.scope, @body, reader, filter)
      assert {[_], 1, _} = search(ctx.scope, @body, @admin, filter)
      assert {[_], 1, _} = search(ctx.scope, "Moorings", reader, type: "paper")
      assert {[_], 1, _} = search(ctx.scope, "Zorpetrel", @admin, type: "paper")
    after
      :telemetry.detach(handler)
    end
  end

  test "Indx retries share one projection and the next channel search starts fresh", ctx do
    [paper | _] = ctx.papers
    binding = %{"type" => "field-string", "fieldName" => "description", "value" => "Pinned"}
    content = Map.update!(paper.content, "blocks", &(&1 ++ [binding]))
    set_title(paper, paper.title, content)
    owner = self()
    handler = make_ref()

    :telemetry.attach(
      handler,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        if self() == owner and meta.query =~ "jsonb_build_object('blocks'," do
          send(owner, :title_projection)
        end
      end,
      nil
    )

    try do
      opts = [engine: "indx", caller_context: CallerContext.anonymous()] ++ ctx.scope

      for _ <- 1..2 do
        {hits, _, meta} = Content.search_documents("#{@body} zzqxxy", @ds, opts)
        assert meta.recovery == "match_any"
        assert Enum.any?(hits, &(&1.doc_id == paper.doc_id))
        assert_received :title_projection
        refute_received :title_projection
      end
    after
      :telemetry.detach(handler)
    end
  end

  test "a bound title follows the target policy even without a rebuild", ctx do
    [paper | _] = ctx.papers
    field = %{"name" => "description", "type" => "string"}
    schema(ctx.scope, [Map.put(field, "private", true)])
    ref = %{"type" => "valueref", "target" => paper.doc_id, "field" => "description"}
    [heading, body] = paper.content["blocks"]
    para = Map.update!(body, "content", &(&1 ++ [Map.put(ref, "fallback", "Pinned")]))
    set_title(paper, "Harbourmaster", Map.put(paper.content, "blocks", [heading, para]))

    refute Retriever.ready?(@ds, ctx.scope)
    reader = CallerContext.anonymous()
    assert {[], 0, _} = search(ctx.scope, "Harbourmaster", reader, type: "paper")
    indexed = index(paper, ctx.scope, "upsert")
    assert indexed.title == "Open heading"
    refute Jason.encode!(indexed.content) =~ "Harbourmaster"
    refute Jason.encode!(indexed.content) =~ "Pinned"

    schema(ctx.scope, [field])
    assert {[id], 1, _} = search(ctx.scope, "Harbourmaster", reader, type: "paper")
    assert id == paper.doc_id
  end

  test "rebuild and upsert omit a private title and its preview but retain public text", ctx do
    [paper | _] = ctx.papers
    set_title(paper, "Zoralpha", paper.content)
    schema(ctx.scope, [@private])
    refute Retriever.ready?(@ds, ctx.scope)
    assert {[], 0, _} = search(ctx.scope, "Zoralpha", CallerContext.anonymous(), type: "paper")
    {ids, _, _} = search(ctx.scope, @body, CallerContext.anonymous(), type: "paper")
    assert paper.doc_id in ids
    refute_received {:searched, _}
    assert {[_], 1, _} = search(ctx.scope, "Zoralpha", @admin, type: "paper")

    for finder <- [&Content.search_papers/3, &Content.search_documents_across_types/3] do
      assert [] = finder.("Zoralpha", @ds, ctx.scope)
      assert [_] = finder.("Zoralpha", @ds, [caller_context: @admin] ++ ctx.scope)
    end

    for op <- ["upsert", "rebuild"] do
      indexed = index(paper, ctx.scope, op)
      assert indexed.title == nil
      refute Jason.encode!(indexed.content) =~ "Zoralpha"
      assert Jason.encode!(indexed.content) =~ @body
    end
  end

  defp index(paper, scope, op) do
    assert :ok =
             perform_job(IndexerWorker, %{
               "op" => op,
               "scope" => @ds,
               "types" => ["paper"],
               "_id" => paper.doc_id,
               "workspace_id" => scope[:workspace_id],
               "project_id" => scope[:project_id],
               "indexer" => "Barkpark.Search.IndxReaderTitleTest.Capture"
             })

    assert_received {:indexed, docs}
    Enum.find(docs, &(&1.doc_id == paper.doc_id))
  end
end
