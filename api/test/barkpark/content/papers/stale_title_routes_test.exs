defmodule Barkpark.Content.Papers.StaleTitleRoutesTest do
  @moduledoc """
  Reads that print a Paper title outside the envelope: backlink cards, tag
  detail and related. A Paper without bindings whose stored title does not
  follow the save rule shows the save-rule title there too. Rows are
  inserted directly, as in `RelatedTest`, to reproduce a stored state the
  write paths no longer produce.
  """
  # One test sets the scan cap in the application environment.
  use Barkpark.DataCase, async: false

  import Ecto.Query
  alias Barkpark.Content
  alias Barkpark.Content.{BoundBodyQuery, CallerContext, Document, Envelope, Graph, Related}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Repo

  @ds "stale-title-routes"
  @hidden "Zorpetrel"

  setup do
    {:ok, schema} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => []},
        @ds
      )

    tags = %{"tags" => [%{"tag" => "ferry", "strength" => 3, "rationale" => "r"}]}

    stale =
      insert!(
        "stale-routes-source",
        @hidden,
        %{
          "blocks" => [heading("Open heading")],
          "preview" => %{"title" => @hidden, "image" => %{"alt" => @hidden}}
        },
        tags
      )

    target = insert!("stale-routes-target", "Rates", %{"blocks" => [heading("Rates")]}, tags)

    [{:ok, _}] =
      Content.add_edges(
        [%{from_id: stale.doc_id, to_id: target.doc_id, kind: "references"}],
        dataset: @ds
      )

    %{stale: stale, target: target, schema: schema}
  end

  defp heading(text), do: %{"id" => "h", "type" => "heading", "level" => 1, "text" => text}

  defp insert!(doc_id, title, content, tags, extra \\ []) do
    Repo.insert!(%Document{
      id: Keyword.get(extra, :id),
      doc_id: doc_id,
      type: "paper",
      dataset: Keyword.get(extra, :dataset, @ds),
      title: title,
      status: "published",
      content: Map.merge(content, tags),
      rev: Content.Writer.generate_rev()
    })
  end

  test "masked SQL titles are filled with the save-rule title only without bindings", ctx do
    rows = [%{id: ctx.stale.id, title: nil}, %{id: ctx.target.id, title: "Rates"}]
    filled = ReaderTitle.fill_saved_titles(rows, "paper", @ds, [])
    assert [%{title: "Open heading"}, %{title: "Rates"}] = filled

    valueref = %{"type" => "valueref", "target" => "x", "field" => "y"}
    bound = Map.put(ctx.stale.content, "blocks", [heading("Open heading"), valueref])
    ctx.stale |> Ecto.Changeset.change(content: bound) |> Repo.update!()
    assert [%{title: nil}, _] = ReaderTitle.fill_saved_titles(rows, "paper", @ds, [])

    admin = [caller_context: %CallerContext{is_admin: true}]
    assert ReaderTitle.fill_saved_titles(rows, "paper", @ds, admin) == rows
  end

  test "a display refill cannot fetch a title outside the selected dataset" do
    other = insert!("out-of-scope", @hidden, %{"title" => @hidden}, %{}, dataset: "other-set")
    rows = [%{id: other.id, title: nil}]
    assert ReaderTitle.fill_saved_titles(rows, "paper", @ds, []) == rows
  end

  test "backlink cards print the save-rule title", ctx do
    for opts <- [
          [dataset: @ds],
          [dataset: @ds, published_only: true, card_schemas: %{"paper" => ctx.schema}]
        ] do
      cards = Graph.reverse_referencers(ctx.target.doc_id, opts)
      assert [%{title: "Open heading"}] = cards
      refute inspect(cards) =~ @hidden
    end
  end

  test "tag detail prints the save-rule title and no content", _ctx do
    docs = Content.docs_with_tag("ferry", ["paper"], @ds, order: :strength, published_only: true)
    titles = Enum.map(docs, & &1.title)
    assert "Open heading" in titles
    refute @hidden in titles
    refute Enum.any?(docs, &(Map.has_key?(&1, :content) or Map.has_key?(&1, :id)))
  end

  test "related entries print the save-rule title", ctx do
    entries = Related.related_documents(ctx.target.doc_id, @ds)
    assert Enum.any?(entries, &(&1.title == "Open heading"))
    refute inspect(entries) =~ @hidden
  end

  test "the envelope drops the preview title and image alt copies", ctx do
    rendered = Envelope.render(ctx.stale)
    assert rendered["title"] == "Open heading"
    refute inspect(rendered) =~ @hidden
  end

  test "a NULL column cannot leave either preview copy in the envelope", ctx do
    rendered = Envelope.render(%{ctx.stale | title: nil})
    assert rendered["title"] == "Open heading"
    refute inspect(rendered) =~ @hidden
  end

  test "preview predicates and order inputs require both copies to be safe", ctx do
    title = "Open heading"
    path = "content.preview.title"
    opts = [filter_map: %{path => title}]
    query = from(d in Document, where: d.id == ^ctx.stale.id)
    visible = fn -> Repo.exists?(BoundBodyQuery.scope(query, "paper", @ds, opts)) end

    ordered = fn ->
      content = BoundBodyQuery.masked_content("paper", @ds, opts, [path])
      row = query |> select(^%{content: content}) |> Repo.one!()
      row.content["preview"]
    end

    for {name, alt, readable} <- [
          {title, title, true},
          {title, @hidden, false},
          {@hidden, title, false}
        ] do
      preview = %{"title" => name, "image" => %{"alt" => alt}}
      content = Map.put(ctx.stale.content, "preview", preview)
      {1, _} = Repo.update_all(query, set: [content: content, title: title])
      assert visible.() == readable
      assert ordered.() == if(readable, do: preview, else: nil)
    end
  end

  test "a card never rebuilds a private title from raw content" do
    ds = "stale-title-private"

    {:ok, schema} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string", "private" => true}]
        },
        ds
      )

    content = %{"title" => "Secret plan", "blocks" => [heading("Public heading")]}
    source = insert!("private-source", "Secret plan", content, %{}, dataset: ds)

    target =
      insert!("private-target", "Rates", %{"blocks" => [heading("Rates")]}, %{}, dataset: ds)

    [{:ok, _}] =
      Content.add_edges(
        [%{from_id: source.doc_id, to_id: target.doc_id, kind: "references"}],
        dataset: ds
      )

    for opts <- [
          [dataset: ds],
          [dataset: ds, published_only: true, card_schemas: %{"paper" => schema}]
        ] do
      cards = Graph.reverse_referencers(target.doc_id, opts)
      assert [%{title: "private-source"}] = cards
      refute inspect(cards) =~ "Secret plan"
    end
  end

  # Cap the scan at one row. The lowest id is a stale Paper; the next one
  # follows the save rule through an unknown inline mark, which SQL cannot
  # decide. What a title search returns must not depend on the stale title.
  test "the capped scan does not depend on a title predicate" do
    ds = "stale-title-cap"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => []},
        ds
      )

    previous = Application.get_env(:barkpark, :paper_title_projection_limit)
    Application.put_env(:barkpark, :paper_title_projection_limit, 1)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:barkpark, :paper_title_projection_limit, previous),
        else: Application.delete_env(:barkpark, :paper_title_projection_limit)
    end)

    stale =
      insert!("cap-stale", "ferry stale", %{"blocks" => [heading("Open")]}, %{},
        id: "00000000-0000-4000-8000-000000000001",
        dataset: ds
      )

    inline = %{
      "id" => "h",
      "type" => "heading",
      "level" => 1,
      "content" => [
        %{"type" => "future", "children" => [%{"type" => "text", "value" => "ferry guide"}]}
      ]
    }

    insert!("cap-visible", "ferry guide", %{"blocks" => [inline]}, %{},
      id: "00000000-0000-4000-8000-000000000002",
      dataset: ds
    )

    hits = fn ->
      from(d in Document, where: d.dataset == ^ds and ilike(d.title, "%ferry%"))
      |> Barkpark.Search.PaperTitles.readable("paper", ds,
        caller_context: CallerContext.anonymous()
      )
      |> Repo.all()
      |> Enum.map(& &1.doc_id)
    end

    assert hits.() == []

    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^stale.id),
        set: [title: "harbour stale"]
      )

    assert hits.() == []
    Application.put_env(:barkpark, :paper_title_projection_limit, 2)
    assert hits.() == ["cap-visible"]
  end
end
