defmodule Barkpark.Content.Papers.PublishDropsSpacersTest do
  @moduledoc """
  #36585: a publish drops a Paper's empty top-level paragraphs; a draft save
  and an editor op keep them.

    * Studio Publish (`Content.publish_document/4`, a `drafts.<id>` row
      moving to its published id): the draft holds them, the published row
      does not.
    * Bulldocs publish (`Content.upsert_paper/2`, the in-place publish every
      Bulldocs ingest, BPML ingest and chat writer reaches): the stored row
      does not hold them, through the wall and with `bypass_wall: true`.
    * The ops door (`Content.apply_paper_block_op/4`, the canvas and
      `/ops`): an editor session, so an inserted empty paragraph stays as
      the cursor target it is.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, LabelFixtures}

  @dataset "publish_drops_spacers_test"

  defp t(v), do: %{"type" => "text", "value" => v}
  defp para(id, text), do: %{"id" => id, "type" => "paragraph", "content" => [t(text)]}
  defp empty(id), do: %{"id" => id, "type" => "paragraph", "content" => []}
  defp ids(blocks), do: Enum.map(blocks, & &1["id"])

  defp title(text),
    do: %{
      "id" => "tpl-title",
      "type" => "heading",
      "level" => 1,
      "role" => "title",
      "locked" => true,
      "text" => text
    }

  # Leading (right after the title), between two blocks, and trailing.
  defp spaced_blocks(name) do
    [
      title(name),
      empty("lead"),
      para("a", "First paragraph of #{name}."),
      empty("mid"),
      para("b", "Second paragraph of #{name}."),
      empty("tail")
    ]
  end

  setup do
    Content.upsert_schema(
      %{"name" => "paper", "title" => "Paper", "visibility" => "public", "fields" => []},
      @dataset
    )

    LabelFixtures.register_tags!(@dataset)
    :ok
  end

  defp labels, do: LabelFixtures.paper_attrs(%{"dataset" => @dataset})

  describe "Studio Publish (Lifecycle.publish_document)" do
    test "the draft keeps its empty paragraphs; the published version drops them" do
      id = "studio-spacers-#{System.unique_integer([:positive])}"
      blocks = spaced_blocks("Studio spacers #{id}")

      content =
        labels() |> Map.take(["tags", "description"]) |> Map.put("blocks", blocks)

      {:ok, draft} =
        Content.create_document(
          "paper",
          %{"_id" => id, "title" => "Studio spacers #{id}", "content" => content},
          @dataset
        )

      # A draft save is an editor session: every scaffold is still there.
      assert ids(draft.content["blocks"]) == ["tpl-title", "lead", "a", "mid", "b", "tail"]

      assert {:ok, published} = Content.publish_document(id, "paper", @dataset)
      assert ids(published.content["blocks"]) == ["tpl-title", "a", "b"]

      {:ok, reread} = Content.get_document(id, "paper", @dataset)
      assert ids(reread.content["blocks"]) == ["tpl-title", "a", "b"]
    end
  end

  describe "Bulldocs publish (BlockOps.upsert_paper)" do
    test "a walled publish stores no empty top-level paragraph" do
      slug = "bulldocs-spacers-#{System.unique_integer([:positive])}"

      attrs =
        LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "dataset" => @dataset,
          "blocks" => spaced_blocks("Bulldocs spacers #{slug}")
        })

      assert {:ok, paper} = Content.upsert_paper(attrs)
      assert ids(paper.content["blocks"]) == ["tpl-title", "a", "b"]
      assert ids(Content.get_paper(slug, @dataset).content["blocks"]) == ["tpl-title", "a", "b"]
    end

    test "a republish drops them too, and nested ones are left to their container" do
      slug = "bulldocs-respacers-#{System.unique_integer([:positive])}"
      base = %{"slug" => slug, "dataset" => @dataset}

      {:ok, _} =
        Content.upsert_paper(
          LabelFixtures.paper_attrs(
            Map.put(base, "blocks", [title("Re #{slug}"), para("a", "A.")])
          )
        )

      section = %{
        "id" => "s",
        "type" => "section",
        "title" => "Section",
        "blocks" => [para("x", "Inside."), empty("nested")]
      }

      blocks = [title("Re #{slug}"), para("a", "A."), empty("new"), section]

      assert {:ok, paper} =
               Content.upsert_paper(LabelFixtures.paper_attrs(Map.put(base, "blocks", blocks)))

      assert ids(paper.content["blocks"]) == ["tpl-title", "a", "s"]
      assert ids(Enum.at(paper.content["blocks"], 2)["blocks"]) == ["x", "nested"]
    end

    test "the audited bypass_wall writers drop them as well" do
      slug = "bypass-spacers-#{System.unique_integer([:positive])}"

      assert {:ok, paper} =
               Content.upsert_paper(
                 %{
                   "slug" => slug,
                   "dataset" => @dataset,
                   "blocks" => spaced_blocks("Bypass spacers #{slug}")
                 },
                 bypass_wall: true
               )

      assert ids(paper.content["blocks"]) == ["tpl-title", "a", "b"]
    end
  end

  describe "the ops door (canvas and /ops) is an editor session" do
    test "an inserted empty paragraph stays as the cursor target" do
      slug = "ops-spacers-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.upsert_paper(
          LabelFixtures.paper_attrs(%{
            "slug" => slug,
            "dataset" => @dataset,
            "blocks" => [title("Ops #{slug}"), para("a", "A.")]
          })
        )

      op = %{"op" => "insert-after", "afterId" => "a", "block" => empty("cursor")}
      assert {:ok, _} = Content.apply_paper_block_op(slug, op, @dataset)

      assert ids(Content.get_paper(slug, @dataset).content["blocks"]) ==
               ["tpl-title", "a", "cursor"]
    end
  end
end
