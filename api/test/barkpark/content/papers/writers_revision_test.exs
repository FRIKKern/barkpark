defmodule Barkpark.Content.Papers.WritersRevisionTest do
  @moduledoc """
  Each writer `Papers.Writers` marks as recording leaves exactly one revision
  row per accepted write of a Paper, and none for a write it did not accept
  (#28410). The proposal, composition migration and doctrine backfill wrote
  none before #28410.
  """
  use Barkpark.DataCase, async: true

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.Papers.{CompositionMigration, DoctrineBackfill, Proposals}
  alias Barkpark.Content.Revision
  alias Barkpark.Repo

  @dataset "production"

  defp rows(slug) do
    Repo.all(
      from(r in Revision,
        where: r.doc_id == ^slug and r.type == "paper",
        order_by: [asc: r.inserted_at, asc: r.id]
      )
    )
  end

  # Runs `write`, then answers the rows it added.
  defp added(slug, write) do
    before = rows(slug) |> Enum.map(& &1.id) |> MapSet.new()
    write.()
    Enum.reject(rows(slug), &MapSet.member?(before, &1.id))
  end

  defp stored(slug), do: Content.get_paper(slug)

  defp upsert_paper!(slug, blocks) do
    {:ok, doc} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{slug: slug, style: "article", blocks: blocks})
      )

    doc
  end

  defp paragraph(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}

  defp slug(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  describe "BlockOps.write_blocks_doc_row (the Paper upsert)" do
    test "a create and an update each leave one row of what they wrote" do
      slug = slug("writers-upsert")

      assert [created] = added(slug, fn -> upsert_paper!(slug, [paragraph("p1", "one")]) end)
      assert created.action == "create"
      assert created.rev == stored(slug).rev

      assert [updated] = added(slug, fn -> upsert_paper!(slug, [paragraph("p1", "two")]) end)
      assert updated.action == "update"
      assert updated.rev == stored(slug).rev
    end
  end

  describe "Writer and Lifecycle (the core write path)" do
    test "a draft create, a draft update and a publish each leave one row" do
      slug = slug("writers-core")
      Barkpark.LabelFixtures.register_tags!(@dataset, ["writers-axis", "writers-second"])

      content = %{
        "description" => "A description long enough for the paper wall to pass.",
        "tags" => [
          %{
            "tag" => "writers-axis",
            "strength" => 90,
            "rationale" => "The primary axis of this probe."
          },
          %{
            "tag" => "writers-second",
            "strength" => 40,
            "rationale" => "A second axis so the count fits."
          }
        ]
      }

      assert [%{action: "create"}] =
               added(slug, fn ->
                 {:ok, _} =
                   Content.create_document(
                     "paper",
                     %{"_id" => slug, "title" => "Writers #{slug}", "content" => content},
                     @dataset
                   )
               end)

      assert [%{action: "update"}] =
               added(slug, fn ->
                 {:ok, _} =
                   Content.upsert_document(
                     "paper",
                     %{
                       "doc_id" => "drafts." <> slug,
                       "title" => "Writers again #{slug}",
                       "content" => content
                     },
                     @dataset
                   )
               end)

      assert [%{action: "publish"} = published] =
               added(slug, fn -> {:ok, _} = Content.publish_document(slug, "paper", @dataset) end)

      assert published.rev == stored(slug).rev
    end
  end

  describe "Proposals.write_proposed_blocks" do
    test "an accepted proposal leaves one row of the draft; a replay leaves none" do
      slug = slug("writers-proposal")
      source = slug("writers-proposal-source")
      upsert_paper!(slug, [paragraph("intro", "Canonical prose.")])
      upsert_paper!(source, [paragraph("s1", "Source.")])

      ops = [%{"op" => "append-block", "block" => paragraph("proposed-1", "A proposal.")}]
      src = %{"doc_id" => source, "agent" => "agent-x"}

      assert [row] =
               added(slug, fn ->
                 {:ok, _} = Proposals.propose_paper_blocks(slug, ops, src, @dataset)
               end)

      draft = Content.get_paper("drafts." <> slug)
      assert row.action == "proposal"
      assert row.status == "draft"
      assert row.rev == draft.rev

      assert [] =
               added(slug, fn ->
                 {:ok, _} = Proposals.propose_paper_blocks(slug, ops, src, @dataset)
               end)
    end
  end

  describe "CompositionMigration.persist" do
    test "--apply leaves one row of what it wrote; the second run leaves none" do
      slug = slug("writers-compmig")

      upsert_paper!(slug, [
        %{
          "id" => "wc-1",
          "type" => "cards",
          "items" => [%{"title" => "Alpha", "text" => "First card"}]
        }
      ])

      assert [row] = added(slug, fn -> {:ok, _} = CompositionMigration.run(dry_run: false) end)
      assert row.action == "composition-migration"
      assert row.rev == stored(slug).rev
      assert row.content == stored(slug).content

      assert [] = added(slug, fn -> {:ok, _} = CompositionMigration.run(dry_run: false) end)
    end
  end

  describe "DoctrineBackfill.persist" do
    test "--apply leaves one row of what it wrote; the second run leaves none" do
      slug = slug("writers-doctrine")
      upsert_paper!(slug, [paragraph("p1", "body")])

      assert [row] = added(slug, fn -> {:ok, _} = DoctrineBackfill.run(dry_run: false) end)
      assert row.action == "doctrine-backfill"
      assert row.rev == stored(slug).rev
      assert row.title == stored(slug).title

      assert [] = added(slug, fn -> {:ok, _} = DoctrineBackfill.run(dry_run: false) end)
    end
  end
end
