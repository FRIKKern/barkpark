defmodule Barkpark.Content.Papers.StaleTitleAuditTest do
  use Barkpark.DataCase, async: false

  import Ecto.Query
  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.Content.Document
  alias Barkpark.Content.Papers.StaleTitleAudit

  @hidden "Zorpetrel"

  defp paper(slug, blocks) do
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))
    paper
  end

  defp set_title(id, title) do
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^id), set: [title: title])
  end

  # Synthetic fixtures: a stale copy of a hidden bound heading, a
  # column-only rename, and a paper that follows the save rule.
  setup do
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Open heading"}
    attrs = %{"target" => "audit-stale", "field" => "description", "fallback" => @hidden}

    leaf = %{
      "type" => "text",
      "value" => @hidden,
      "marks" => [%{"type" => "valueref", "attrs" => attrs}]
    }

    source = %{"id" => "source", "type" => "heading", "level" => 2, "content" => [leaf]}

    stale = paper("audit-stale", [source, heading])
    assert stale.title == @hidden

    assert {:ok, _} =
             Content.apply_paper_block_op("audit-stale", %{
               "op" => "remove-block",
               "id" => "source"
             })

    set_title(stale.id, @hidden)

    renamed = paper("audit-renamed", [heading])
    set_title(renamed.id, "Harbour almanac")

    plain = paper("audit-plain", [heading])

    %{stale: stale, renamed: renamed, plain: plain}
  end

  test "the dry run reports counts and ids, never titles", ctx do
    before =
      Repo.all(from(d in Document, order_by: d.id, select: {d.id, d.rev, d.title, d.content}))

    result = StaleTitleAudit.run()

    assert result.candidate_ids == [ctx.stale.id]
    assert result.candidates == 1
    assert result.unbound >= 3
    assert result.unbound_mismatched >= 2

    assert Map.keys(result) |> Enum.sort() ==
             ~w(bound_mismatched candidate_ids candidates unbound unbound_mismatched)a

    refute inspect(result) =~ @hidden
    refute inspect(result) =~ "Harbour"
    refute inspect(result) =~ "audit-"

    assert Repo.all(
             from(d in Document, order_by: d.id, select: {d.id, d.rev, d.title, d.content})
           ) ==
             before
  end

  test "the census transaction refuses writes", ctx do
    assert_raise Postgrex.Error, ~r/read-only transaction/, fn ->
      StaleTitleAudit.read_only(fn -> set_title(ctx.plain.id, "Written") end)
    end

    assert Repo.get!(Document, ctx.plain.id).title == "Open heading"
  end

  test "the mix task takes no arguments, so it has no write mode" do
    assert_raise Mix.Error, fn -> Mix.Tasks.Barkpark.Paper.StaleTitleAudit.run(["--apply"]) end
  end
end
