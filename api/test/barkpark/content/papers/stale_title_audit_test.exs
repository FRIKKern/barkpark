defmodule Barkpark.Content.Papers.StaleTitleAuditTest do
  use Barkpark.DataCase, async: false

  import Ecto.Query
  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.Content.Document
  alias Barkpark.Content.Papers.StaleTitleAudit
  alias Barkpark.BootModeSandbox

  @hidden "Zorpetrel"

  defp paper(slug, blocks) do
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))
    paper
  end

  defp heading(text), do: %{"id" => "h", "type" => "heading", "level" => 1, "text" => text}

  defp body(text) do
    %{"id" => "p", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
  end

  defp set_title(id, title) do
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^id), set: [title: title])
  end

  # A Paper saved with a hidden bound first heading, after that heading was
  # removed. Before #37319 the removal kept the column, so put it back.
  defp stale(slug) do
    attrs = %{"target" => slug, "field" => "description", "fallback" => @hidden}

    leaf = %{
      "type" => "text",
      "value" => @hidden,
      "marks" => [%{"type" => "valueref", "attrs" => attrs}]
    }

    source = %{"id" => "source", "type" => "heading", "level" => 2, "content" => [leaf]}
    paper = paper(slug, [source, heading("Open " <> slug), body("Body of " <> slug)])
    assert paper.title == @hidden

    op = %{"op" => "remove-block", "id" => "source"}
    assert {:ok, _} = Content.apply_paper_block_op(slug, op)
    paper
  end

  # Synthetic fixtures: a stale column, a stale preview copy behind a fixed
  # column, a column-only rename, and a Paper that follows the save rule.
  setup do
    column = stale("audit-stale")
    set_title(column.id, @hidden)

    preview = stale("audit-preview")
    doc = Repo.get!(Document, preview.id)
    copy = Map.put(doc.content, "preview", %{"title" => @hidden, "image" => %{"alt" => @hidden}})
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^doc.id), set: [content: copy])

    renamed = paper("audit-renamed", [heading("Renamed heading"), body("Renamed body")])
    set_title(renamed.id, "Harbour almanac")

    plain = paper("audit-plain", [heading("Plain heading"), body("Plain body")])

    %{column: column, preview: preview, renamed: renamed, plain: plain}
  end

  test "the dry run reports counts and ids, never titles", ctx do
    before =
      Repo.all(from(d in Document, order_by: d.id, select: {d.id, d.rev, d.title, d.content}))

    result = StaleTitleAudit.run()

    assert result.candidate_ids == Enum.sort([ctx.column.id, ctx.preview.id])
    assert result.candidates == 2
    assert result.unbound >= 4
    assert result.unbound_mismatched >= 2

    assert Map.keys(result) |> Enum.sort() ==
             ~w(bound_mismatched candidate_ids candidates unbound unbound_mismatched)a

    refute ctx.renamed.id in result.candidate_ids
    refute ctx.plain.id in result.candidate_ids
    refute inspect(result) =~ @hidden
    refute inspect(result) =~ "Harbour"
    refute inspect(result) =~ "audit-"

    after_run =
      Repo.all(from(d in Document, order_by: d.id, select: {d.id, d.rev, d.title, d.content}))

    assert after_run == before
  end

  test "the census transaction refuses writes", ctx do
    assert_raise Postgrex.Error, ~r/read-only transaction/, fn ->
      StaleTitleAudit.read_only(fn -> set_title(ctx.plain.id, "Written") end)
    end

    assert Repo.get!(Document, ctx.plain.id).title == "Plain heading"

    # The census transaction was rolled back: the read-only mode ended with it.
    assert StaleTitleAudit.read_only(fn -> :done end) == :done
    set_title(ctx.plain.id, "Written outside")
    assert Repo.get!(Document, ctx.plain.id).title == "Written outside"
  end

  # The entry point an operator runs. It must start no application tree:
  # the one-shot tree's schema bootstrap can rewrite a schema before the
  # read-only transaction begins. `OneShot.boot!/0` marks the boot mode, so
  # an unchanged mode shows the task never booted it.
  test "the mix task starts only the repo and leaves a private schema unchanged" do
    {:ok, schema} =
      Content.upsert_schema(
        %{
          "name" => "stale_audit_secret",
          "title" => "Secret",
          "visibility" => "private",
          "fields" => [%{"name" => "note", "type" => "string"}]
        },
        "production"
      )

    stored = fn -> schema |> Repo.reload!() |> Map.take([:visibility, :fields, :updated_at]) end
    before = stored.()

    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)

    BootModeSandbox.protecting(fn ->
      mode = Application.get_env(:barkpark, :boot_mode)
      Mix.Tasks.Barkpark.Paper.StaleTitleAudit.run([])
      assert Application.get_env(:barkpark, :boot_mode) == mode
    end)

    assert_received {:mix_shell, :info, ["candidates=" <> _]}
    assert stored.() == before
    assert before.visibility == "private"
  end
end
