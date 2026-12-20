defmodule Barkpark.Content.Papers.StaleTitleRoutesTest do
  @moduledoc """
  Reads that print a Paper title outside the envelope: backlink cards, tag
  detail and related. A Paper without bindings whose stored title does not
  follow the save rule shows the save-rule title there too. Rows are
  inserted directly, as in `RelatedTest`, to reproduce a stored state the
  write paths no longer produce.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Document, Envelope, Graph, Related}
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

  defp insert!(doc_id, title, content, tags) do
    Repo.insert!(%Document{
      doc_id: doc_id,
      type: "paper",
      dataset: @ds,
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
end
