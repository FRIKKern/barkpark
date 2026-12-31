defmodule Barkpark.Search.PaperTitleBoundaryTest do
  use Barkpark.DataCase, async: false
  import Ecto.Query

  alias Barkpark.{Content, Repo, Tenancy}
  alias Barkpark.Content.{CallerContext, Document, Query, Writer}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Search.{DocumentsRetriever, HitEnvelope, QueryParser, SurfaceConfigs}

  @ds "paper-title-boundary"
  @needle "Aardquillhaven"
  @moduletag timeout: 180_000, ownership_timeout: 180_000

  setup do
    assert Application.get_env(:barkpark, :paper_title_projection_limit) in [nil, 2_000]
    workspace = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    {:ok, ds} = Tenancy.get_or_create_dataset(project, @ds)
    scope = [workspace_id: workspace.id, project_id: project.id, dataset_id: ds.id]
    SurfaceConfigs.seed_defaults!()

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => []},
        @ds,
        scope
      )

    opts = [caller_context: CallerContext.anonymous(), perspective: :published] ++ scope

    %{
      opts: opts,
      scope: Map.new(scope),
      config: SurfaceConfigs.get("documents", @ds, workspace.id)
    }
  end

  defp id(i), do: "00000000-0000-4000-8000-" <> String.pad_leading(to_string(i), 12, "0")
  defp flat(s), do: %{"type" => "heading", "level" => 1, "id" => "h", "text" => s}
  defp leaf(s), do: %{"type" => "text", "value" => s}
  defp inline(nodes), do: %{"type" => "heading", "level" => 1, "id" => "h", "content" => nodes}

  defp body(:explicit, s), do: %{"title" => s, "blocks" => [flat("Other heading")]}
  defp body(:flat, s), do: %{"blocks" => [flat(s)]}
  defp body(:inline, s), do: %{"blocks" => [inline([leaf(s)])]}
  defp body(:second, s), do: %{"blocks" => [Map.put(flat(""), "id", "blank"), flat(s)]}
  defp body(:stale, _), do: body(:flat, "Replacement")

  defp body(kind, s) when kind in [:split, :nested] do
    {left, right} = String.split_at(s, 5)
    parts = [leaf(left), leaf(right)]
    nodes = if kind == :split, do: parts, else: [%{"type" => "strong", "children" => parts}]
    %{"blocks" => [inline(nodes)]}
  end

  defp body(:marks, s) do
    {left, right} = String.split_at(s, 2)
    strong = %{"type" => "strong", "children" => [leaf(left)]}
    link = %{"type" => "link", "content" => [%{"type" => "text", "text" => right}]}
    %{"blocks" => [inline([%{"type" => "em", "children" => [strong, link]}])]}
  end

  defp body(:unknown, s) do
    # Split the term so full-text body search cannot satisfy the title probe.
    {left, right} = String.split_at(s, 5)
    %{"blocks" => [inline([%{"type" => "future", "children" => [leaf(left), leaf(right)]}])]}
  end

  defp body(:bound, s) do
    binding = %{
      "type" => "field-string",
      "fieldName" => "description",
      "value" => "Pinned",
      "id" => "b"
    }

    %{"title" => s, "blocks" => [flat("Other heading"), binding]}
  end

  defp attrs(ctx, kind, i, title) do
    Map.merge(ctx.scope, %{
      doc_id: "doc-#{i}",
      title: title,
      type: "paper",
      status: "published",
      dataset: @ds,
      rev: Writer.generate_rev(),
      content: body(kind, title)
    })
  end

  # A legacy row bypasses the writer entirely. Its revision and content
  # must survive all three reads without gaining an attestation.
  defp target(ctx, :legacy, kind) do
    Repo.insert!(struct!(Document, Map.put(attrs(ctx, kind, 9000, @needle), :id, id(9000))))
  end

  defp target(ctx, :saved, kind) do
    %Document{id: id(9000)}
    |> Document.changeset(attrs(ctx, kind, 9000, @needle))
    |> Repo.insert!()
  end

  defp fill(ctx, kind, range) do
    now = DateTime.utc_now()

    rows =
      for i <- range do
        attrs(ctx, kind, i, "Zulu") |> Map.merge(%{id: id(i), inserted_at: now, updated_at: now})
      end

    assert {length(rows), nil} == Repo.insert_all(Document, rows)
  end

  for source <- [:legacy, :saved],
      kind <- [
        :explicit,
        :flat,
        :inline,
        :second,
        :split,
        :nested,
        :marks,
        :unknown,
        :bound,
        :stale
      ] do
    # Papers whose titles SQL cannot decide are the ones the scans count, page
    # by page: they run at the real ceiling. The others run at a smaller budget.
    limit = if kind == :unknown or {source, kind} == {:legacy, :bound}, do: 2_000, else: 20

    test "#{source} #{kind} at #{limit - 1} / #{limit} / #{limit + 1}", ctx do
      if unquote(limit) < 2_000, do: lower_limit(unquote(limit))
      check_boundary(ctx, unquote(source), unquote(kind), unquote(limit))
    end
  end

  defp lower_limit(limit) do
    previous = Application.get_env(:barkpark, :paper_title_projection_limit)
    Application.put_env(:barkpark, :paper_title_projection_limit, limit)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:barkpark, :paper_title_projection_limit, previous),
        else: Application.delete_env(:barkpark, :paper_title_projection_limit)
    end)
  end

  defp check_boundary(ctx, source, kind, limit) do
    doc = target(ctx, source, kind)

    assert is_binary(doc.paper_title_attestation) ==
             (source == :saved and kind not in [:bound, :stale])

    assert ReaderTitle.saved_title?(doc) == (kind != :stale)
    filler = if kind == :stale, do: :flat, else: kind

    for {n, range} <- [
          {limit - 1, 1..(limit - 2)},
          {limit, (limit - 1)..(limit - 1)},
          {limit + 1, limit..limit}
        ] do
      fill(ctx, filler, range)
      base = Query.scope_as_id_read(Document, @ds, ctx.opts)
      scan = ReaderTitle.saved_titles(base)
      overflow = kind == :unknown and source == :legacy and n > limit
      assert scan.partial == overflow
      assert scan.stale == if(kind == :stale, do: 1, else: 0)

      expected_keys =
        if kind == :unknown, do: min(n - if(source == :saved, do: 1, else: 0), limit), else: 0

      assert length(scan.keys) == expected_keys

      visible = kind != :stale and not overflow
      postgres(ctx, doc, visible, overflow)
      bound_overflow = kind == :bound and n > limit
      shared(ctx, doc, n, visible and not bound_overflow, overflow or bound_overflow)

      if source == :legacy and kind in [:nested, :marks, :stale] and n == limit + 1 do
        opts = [published_only: true] ++ ctx.opts
        hit = Content.Papers.resolve_wikilink(@needle, @ds, opts)
        assert hit == if(visible, do: %{id: doc.doc_id, title: @needle, kind: "paper"}, else: nil)
      end

      assert Repo.get!(Document, doc.id) == doc
    end
  end

  defp postgres(ctx, doc, visible, partial) do
    opts = ctx.opts
    ids = if visible, do: [doc.id], else: []

    assert Enum.map(Content.search_papers(@needle, @ds, opts), & &1.id) ==
             if(visible, do: [doc.doc_id], else: [])

    filtered = Query.list_documents("paper", @ds, [filter_map: %{"title" => @needle}] ++ opts)
    assert Enum.map(filtered, & &1.id) == ids

    [first] =
      Query.list_documents("paper", @ds, [order: {:field, "title", :asc}, limit: 1] ++ opts)

    assert visible == (first.id == doc.id)

    {hits, total, meta} =
      Content.search_documents(@needle, @ds, [type: "paper", engine: "postgres"] ++ opts)

    assert meta.engine_used == "postgres"
    assert total == length(ids)
    assert Enum.map(hits, & &1.id) == ids
    assert meta.paper_titles_partial == partial

    if partial do
      envelope =
        HitEnvelope.build(hits, total, @needle, meta,
          caller_context: opts[:caller_context],
          schema_resolver: fn _ -> nil end
        )

      assert envelope.paperTitlesPartial
    end
  end

  defp shared(ctx, doc, n, visible, partial) do
    search = fn term, extra ->
      {hits, total, meta} =
        DocumentsRetriever.search(
          @ds,
          QueryParser.parse(term),
          ctx.config,
          extra ++ [type: "paper", shared_index: true, limit: 1] ++ ctx.opts
        )

      assert meta.paper_titles_partial == partial
      {Enum.map(hits, & &1.id), total}
    end

    ids = if visible, do: [doc.id], else: []
    assert search.(@needle, []) == {ids, length(ids)}
    assert search.("", filter_map: %{"title" => @needle}) == {ids, length(ids)}
    {[first], ^n} = search.("", order: {{:field, "title", :asc}, nil})
    assert visible == (first == doc.id)
  end

  # No projected keys: the saved title must pass SQL on its own.
  defp sql_title(doc, policy \\ {:bindings, []}) do
    from(d in Document, where: d.id == ^doc.id)
    |> select(^%{title: ReaderTitle.column(policy)})
    |> Repo.one!()
    |> Map.fetch!(:title)
  end

  test "a forged proof in attributes or content never authorizes a stale column", ctx do
    attrs = attrs(ctx, :stale, 9000, @needle)

    forged =
      ReaderTitle.attestation("paper", attrs.doc_id, attrs.rev, @needle, body(:inline, @needle))

    assert is_binary(forged)

    input =
      attrs
      |> Map.put(:paper_title_attestation, forged)
      |> put_in([:content, "paper_title_attestation"], forged)

    doc = %Document{} |> Document.changeset(input) |> Repo.insert!()
    assert is_nil(doc.paper_title_attestation)
    assert is_nil(sql_title(doc))
    assert Content.search_papers(@needle, @ds, ctx.opts) == []
  end

  test "the proof cannot outlive its revision, title, content or reader permissions", ctx do
    doc = target(ctx, :saved, :unknown)
    assert sql_title(doc) == @needle
    assert is_nil(sql_title(doc, :restricted_blocks))
    assert is_nil(sql_title(doc, :private))
    assert is_nil(sql_title(doc, {:projected, []}))

    query = from d in Document, where: d.id == ^doc.id
    {1, _} = Repo.update_all(query, set: [rev: Writer.generate_rev()])
    assert is_nil(sql_title(doc))
    {1, _} = Repo.update_all(query, set: [rev: doc.rev, title: "Former heading"])
    assert is_nil(sql_title(doc))
    {1, _} = Repo.update_all(query, set: [title: doc.title, content: body(:stale, @needle)])
    assert is_nil(Repo.reload!(doc).paper_title_attestation)
    assert is_nil(sql_title(doc))
  end

  test "an unknown earlier heading blocks SQL approval of a later match", ctx do
    first = body(:unknown, "Earlier")["blocks"]
    input = attrs(ctx, :flat, 9000, @needle)
    input = update_in(input, [:content, "blocks"], &(first ++ &1))
    doc = Repo.insert!(struct!(Document, input))
    assert is_nil(sql_title(doc))
    assert Content.search_papers(@needle, @ds, ctx.opts) == []
  end

  test "SQL rejects unknown descendants and bindings instead of skipping to a match" do
    for child <- [
          %{"type" => "future", "value" => "Earlier"},
          %{"type" => "strong", "children" => [nil]},
          %{"type" => "valueref", "value" => "Pinned"},
          Map.put(leaf("Pinned"), "fieldName", "description"),
          Map.put(leaf("Pinned"), "marks", [%{"type" => "valueref"}]),
          Map.put(leaf("Pinned"), "marks", ["future"])
        ] do
      first = inline([%{"type" => "em", "content" => [leaf(" "), child]}])
      content = %{"blocks" => [first, flat(@needle)]}
      assert [[nil]] = Repo.query!("SELECT bp_paper_legacy_title($1, 'slug')", [content]).rows
    end

    assert [[nil]] =
             Repo.query!("SELECT bp_paper_legacy_title($1, 'slug')", [body(:bound, @needle)]).rows
  end

  test "nested formatting preserves precedence, spaces and order" do
    strong = %{
      "type" => "strong",
      "children" => [leaf(" First ")],
      "content" => [leaf("ignored")]
    }

    link = %{"type" => "link", "content" => [%{"type" => "text", "text" => " second "}]}
    last = %{"type" => "text", "value" => "third ", "text" => "ignored", "marks" => ["em"]}
    heading = inline([%{"type" => "em", "content" => [strong, link]}, last])
    content = %{"blocks" => [heading, flat(@needle)]}
    expected = ReaderTitle.save_title(content, "slug")
    assert expected == "First  second third"
    assert [[^expected]] = Repo.query!("SELECT bp_paper_legacy_title($1, 'slug')", [content]).rows
  end

  test "legacy SQL respects flat text precedence and trims only joined inline text" do
    for {blocks, expected} <- [
          {[flat(" "), flat(@needle)], " "},
          {[inline([leaf("\u00A0"), leaf("\u2009")]), flat(@needle)], @needle},
          {[inline([leaf("  First "), leaf(" word "), leaf("\u3000")])], "First  word"},
          {[Map.put(inline([leaf(@needle)]), "text", "First")], "First"},
          {[inline([])], "slug"}
        ] do
      content = %{"blocks" => blocks}
      assert ReaderTitle.save_title(content, "drafts.slug") == expected

      assert [[^expected]] =
               Repo.query!("SELECT bp_paper_legacy_title($1, 'drafts.slug')", [content]).rows
    end
  end

  test "the Paper writer attests the final derived title and rotates the proof on save" do
    blocks =
      body(:nested, @needle)["blocks"] ++
        [%{"type" => "paragraph", "id" => "p", "content" => [leaf("Body.")]}]

    input = Barkpark.LabelFixtures.paper_attrs(%{slug: "attested-paper", blocks: blocks})
    assert {:ok, first} = Content.upsert_paper(input)
    assert is_binary(first.paper_title_attestation)
    assert sql_title(first) == @needle

    outdated =
      first
      |> Document.changeset(%{
        content: Map.delete(first.content, "body_html_sv"),
        rev: Writer.generate_rev()
      })
      |> Repo.update!()

    assert {:ok, refreshed} =
             Content.Papers.CacheRefresh.refresh(
               outdated,
               outdated.content["blocks"],
               outdated.dataset
             )

    assert refreshed.rev != outdated.rev

    assert is_binary(refreshed.paper_title_attestation)
    assert refreshed.paper_title_attestation != outdated.paper_title_attestation
    assert sql_title(refreshed) == @needle

    assert {:ok, next} = Content.upsert_paper(Map.put(input, :title, "New name"))
    assert is_binary(next.paper_title_attestation)
    assert next.paper_title_attestation != refreshed.paper_title_attestation
    assert sql_title(next) == "New name"
  end
end
