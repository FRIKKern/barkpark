defmodule BarkparkWeb.BulldocsBpmlPushRevFenceTest do
  @moduledoc """
  A write that names a BPML push's starting rev as its `ifRev` is refused as
  stale, with nothing written: a field batch (`fence: :blocks`), a patch
  (`"fence": "fields"`) and a `diffMatchPatch`, whether or not what it touches
  changed since. The push's revisions are not snapshots those checks read.

  The rev a push wrote is different once a draft was made from it: the first
  draft keeps the published text in the history, as a snapshot of that rev. A
  fields-fenced patch from it is then compared field by field (decision record
  0022). It applies when the fields it sets are unchanged since, and both
  changes stand. It is refused when one of them changed. Without that snapshot
  it is refused as stale, like a push's starting rev.

  Each Paper is pushed once before the push under test, so its starting rev is
  one that only a push wrote. The field-batch rows give the Paper schema a
  block-editor field, `aside`; the shipped Bulldocs schema has none.
  """
  # The BPML push this file drives over the sync route; see RULE 5 in
  # scripts/elixir-impacted-tests.sh.
  # @impacted-by lib/barkpark/portable_doc/bpml/
  # @impacted-by lib/barkpark/content/papers/bpml_view.ex
  # @impacted-by lib/barkpark/content/papers/push_revision.ex
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.Content.{DiffMatchPatch, Document, Revision}
  alias Barkpark.Content.Papers.PushRevision

  @ds "production"
  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"

  defp t(v), do: %{"type" => "text", "value" => v}
  defp para(id, text), do: %{"id" => id, "type" => "paragraph", "content" => [t(text)]}

  defp paper!(extra) do
    slug = "bpml-push-rev-fence-#{System.unique_integer([:positive])}"
    blocks = [para("p1", "Plain.")]
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: blocks}))

    content =
      paper.content |> Map.put("blocks", blocks) |> Map.delete("body_html") |> Map.merge(extra)

    paper |> Ecto.Changeset.change(content: content) |> Repo.update!()
    slug
  end

  defp bpml_push!(slug, from, to) do
    resp = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [rev] = get_resp_header(resp, "x-paper-rev")
    [view] = get_resp_header(resp, "x-bpml-view")

    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post("#{@ingest_path}/#{slug}/sync", %{
      "bpml" => String.replace(response(resp, 200), from, to),
      "baseRev" => rev,
      "bpmlView" => view
    })
    |> json_response(200)
  end

  # The Paper pushed once, then pushed again: the second push's starting rev.
  defp start_rev!(slug) do
    bpml_push!(slug, "Plain.", "Plain, one.")
    start = rev(slug)
    bpml_push!(slug, "Plain, one.", "Plain, two.")
    start
  end

  defp rev(slug),
    do:
      Repo.one!(from d in Document, where: d.doc_id == ^slug and d.type == "paper", select: d.rev)

  # Every row of the Paper, drafts too, as stored.
  defp stored(slug),
    do:
      Repo.all(
        from d in Document,
          where: d.doc_id in [^slug, ^("drafts." <> slug)] and d.type == "paper",
          order_by: d.doc_id,
          select: {d.doc_id, d.rev, d.title, d.content}
      )

  defp draft(slug),
    do: Repo.one!(from d in Document, where: d.doc_id == ^"drafts.#{slug}" and d.type == "paper")

  defp patch_block(id, text),
    do: %{"op" => "patch-block", "id" => id, "patch" => %{"content" => [t(text)]}}

  defp field_batch(doc_id, ops, opts),
    do: Content.apply_field_block_ops(doc_id, "paper", "aside", ops, @ds, opts)

  defp mutate(slug, set, extra \\ %{}),
    do:
      Content.apply_mutations(
        [%{"patch" => Map.merge(%{"id" => slug, "type" => "paper", "set" => set}, extra)}],
        @ds,
        []
      )

  setup do
    LabelFixtures.register_tags!(@ds)
    :ok
  end

  describe "a field batch from a push's starting rev" do
    setup do
      {:ok, schema} = Content.get_schema("paper", @ds)
      aside = %{"name" => "aside", "type" => "richText", "editor" => "blocks"}

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "paper",
            "title" => schema.title,
            "visibility" => schema.visibility,
            "fields" => schema.fields ++ [aside]
          },
          @ds,
          []
        )

      slug = paper!(%{"aside" => %{"blocks" => [para("a1", "one"), para("a2", "two")]}})
      start = start_rev!(slug)
      # The change made since: a field batch writes `drafts.<slug>`, which the
      # batches below name and edit.
      {:ok, _} = field_batch(slug, [patch_block("a1", "one by them")], if_rev: rev(slug))
      {:ok, slug: slug, start: start}
    end

    test "is refused when a block it touches changed since, and nothing is written",
         %{slug: slug, start: start} do
      before = stored(slug)

      assert {:error, {:rev_mismatch, %{expected: ^start}}} =
               field_batch("drafts." <> slug, [patch_block("a1", "one by me")],
                 if_rev: start,
                 fence: :blocks
               )

      assert stored(slug) == before
    end

    test "is refused when every block it touches is unchanged too, and nothing is written",
         %{slug: slug, start: start} do
      before = stored(slug)

      assert {:error, {:rev_mismatch, %{expected: ^start}}} =
               field_batch("drafts." <> slug, [patch_block("a2", "two by me")],
                 if_rev: start,
                 fence: :blocks
               )

      assert stored(slug) == before
    end
  end

  describe "a fields-fenced patch from a push's starting rev" do
    setup do
      slug = paper!(%{})
      start = start_rev!(slug)
      {:ok, slug: slug, start: start}
    end

    test "is refused when its Paper's blocks or a field it sets changed since, and nothing is written",
         %{slug: slug, start: start} do
      fenced = %{"ifRevisionID" => start, "fence" => "fields"}

      # The push changed the blocks: every patch reads them.
      before = stored(slug)

      assert {:error, {:rev_mismatch, %{expected: ^start}}} =
               mutate(slug, %{"description" => "mine"}, fenced)

      assert stored(slug) == before

      # Blocks back as they stood at the starting rev; `source_doc` changed since.
      bpml_push!(slug, "Plain, two.", "Plain, one.")
      {:ok, _} = mutate(slug, %{"source_doc" => "theirs"})
      before = stored(slug)

      assert {:error, {:rev_mismatch, %{expected: ^start}}} =
               mutate(slug, %{"source_doc" => "mine"}, fenced)

      assert stored(slug) == before
    end

    test "is refused when its Paper's blocks and every field it sets are unchanged too, and nothing is written",
         %{slug: slug, start: start} do
      bpml_push!(slug, "Plain, two.", "Plain, one.")
      {:ok, _} = mutate(slug, %{"source_doc" => "theirs"})
      before = stored(slug)

      assert {:error, {:rev_mismatch, %{expected: ^start}}} =
               mutate(slug, %{"description" => "mine"}, %{
                 "ifRevisionID" => start,
                 "fence" => "fields"
               })

      assert stored(slug) == before
    end
  end

  # The other editor's change makes the draft, and that keeps the text the push
  # wrote as a snapshot of `wrote`.
  describe "a fields-fenced patch from the rev a push wrote, the Paper changed since" do
    setup do
      base = "The quick brown fox jumps over the lazy dog."
      slug = paper!(%{"description" => base})
      bpml_push!(slug, "Plain.", "Plain, one.")
      wrote = rev(slug)
      {:ok, slug: slug, wrote: wrote, base: base}
    end

    test "applies when another field changed, and both changes stand",
         %{slug: slug, wrote: wrote} do
      {:ok, _} = mutate(slug, %{"source_doc" => "theirs"})
      before = draft(slug).content
      published = Enum.find(stored(slug), &(elem(&1, 0) == slug))

      assert {:ok, _} =
               mutate(slug, %{"description" => "mine"}, %{
                 "ifRevisionID" => wrote,
                 "fence" => "fields"
               })

      now = draft(slug).content
      assert now["source_doc"] == "theirs"
      assert now["description"] == "mine"
      assert now["blocks"] == before["blocks"]
      assert Enum.find(stored(slug), &(elem(&1, 0) == slug)) == published
    end

    test "is refused when the same field changed, and nothing is written",
         %{slug: slug, wrote: wrote} do
      {:ok, _} = mutate(slug, %{"description" => "theirs"})
      before = stored(slug)

      assert {:error, {:field_conflict, %{expected: ^wrote, fields: ["description"]}}} =
               mutate(slug, %{"description" => "mine"}, %{
                 "ifRevisionID" => wrote,
                 "fence" => "fields"
               })

      assert stored(slug) == before
      assert draft(slug).content["description"] == "theirs"
    end

    test "is refused when it is a diffMatchPatch on the changed field, and the other text stays",
         %{slug: slug, wrote: wrote, base: base} do
      theirs = "The quick brawn fox jumps over the lazy dog."
      {:ok, _} = mutate(slug, %{"description" => theirs})
      before = stored(slug)
      hunk = DiffMatchPatch.Make.text(~c"#{base}", ~c"The fox jumps over the lazy dog.")

      assert {:error, {:field_conflict, %{expected: ^wrote, fields: ["description"]}}} =
               Content.apply_mutations(
                 [
                   %{
                     "patch" => %{
                       "id" => slug,
                       "type" => "paper",
                       "diffMatchPatch" => %{"description" => hunk},
                       "ifRevisionID" => wrote,
                       "fence" => "fields"
                     }
                   }
                 ],
                 @ds,
                 []
               )

      assert stored(slug) == before
      assert draft(slug).content["description"] == theirs
    end

    test "is refused when the history holds no snapshot of that rev, and nothing is written",
         %{slug: slug, wrote: wrote} do
      # The Paper moved on in place, with no draft made from `wrote`, so only the
      # push's own rows hold that rev.
      paper = Repo.one!(from d in Document, where: d.doc_id == ^slug and d.type == "paper")

      paper
      |> Ecto.Changeset.change(
        rev: Ecto.UUID.generate() |> String.replace("-", ""),
        content: Map.put(paper.content, "source_doc", "theirs")
      )
      |> Repo.update!()

      held = from r in Revision, where: r.doc_id == ^slug and r.rev == ^wrote, select: r.action
      assert [_ | _] = actions = Repo.all(held)
      assert actions -- PushRevision.actions() == []
      before = stored(slug)

      assert {:error, {:rev_mismatch, %{expected: ^wrote}}} =
               mutate(slug, %{"description" => "mine"}, %{
                 "ifRevisionID" => wrote,
                 "fence" => "fields"
               })

      assert stored(slug) == before
    end
  end

  # A diffMatchPatch path is left out of the fields compare: it merges into the
  # text as it is now. From a push's starting rev it is refused, so a hunk made
  # against that rev cannot delete words another writer changed since.
  test "a diffMatchPatch from a push's starting rev is refused, and the change made since stays" do
    base = "The quick brown fox jumps over the lazy dog."
    theirs = "The quick brawn fox jumps over the lazy dog."
    slug = paper!(%{"description" => base})
    start = start_rev!(slug)
    bpml_push!(slug, "Plain, two.", "Plain, one.")
    {:ok, _} = mutate(slug, %{"description" => theirs})
    before = stored(slug)
    hunk = DiffMatchPatch.Make.text(~c"#{base}", ~c"The fox jumps over the lazy dog.")

    assert {:error, {:rev_mismatch, %{expected: ^start}}} =
             Content.apply_mutations(
               [
                 %{
                   "patch" => %{
                     "id" => slug,
                     "type" => "paper",
                     "diffMatchPatch" => %{"description" => hunk},
                     "ifRevisionID" => start,
                     "fence" => "fields"
                   }
                 }
               ],
               @ds,
               []
             )

    assert stored(slug) == before
    assert draft(slug).content["description"] == theirs
  end
end
