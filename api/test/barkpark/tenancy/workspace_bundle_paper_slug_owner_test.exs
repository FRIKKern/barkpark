defmodule Barkpark.Tenancy.WorkspaceBundlePaperSlugOwnerTest do
  @moduledoc """
  task-86282a1c190bd937: a bundle import writes document rows with a raw COPY,
  past the publish door that keeps one project the owner of a public
  `/papers/<slug>` in the Default workspace (`Papers.SlugOwner`,
  task-cac83d1d04df31c4). So an import could make a second project publish a
  paper at a slug another project owns. Both import doors now refuse that
  bundle, and write nothing:

    * a dataset remap into a Default-workspace project
      (`import_bundle(…, into_dataset: …)`), with `DatasetRemapError`
      `paper_slug_taken`;
    * a restore of the Default workspace itself (`import_bundle/2`), with
      `InvalidBundleError` `paper_slug_taken`, when the bundle would give a
      project its first published paper at a slug a resident paper the
      bundle does not carry holds. That is the publish door's rule.

  A bundle that carries both rows of an old same-slug pair (rows written
  before the rule, `PaperSlugFixtures`) still restores: it brings back what
  was there, it makes no new owner.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Content, LabelFixtures, PaperSlugFixtures, Repo, Tenancy}
  alias Barkpark.Content.Document
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.{DatasetRemapError, InvalidBundleError}

  setup do
    {ws, p1} = ensure_default_scope!()
    ds = Content.paper_default_dataset()
    schema!(ws, p1, ds)
    LabelFixtures.register_tags!(ds)
    %{ws: ws, p1: p1, ds: ds, slug: "bps-#{System.unique_integer([:positive])}"}
  end

  defp schema!(ws, p, ds) do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        ds,
        workspace_id: ws.id,
        project_id: p.id
      )
  end

  defp blocks(text) do
    [
      %{"id" => "h-1", "type" => "heading", "text" => "Title"},
      %{"id" => "b-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    ]
  end

  defp paper!(ws, p, ds, slug, text, upsert \\ &Content.upsert_paper/1) do
    {:ok, doc} =
      upsert.(
        LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "title" => text,
          "dataset" => ds,
          "workspace_id" => ws.id,
          "project_id" => p.id,
          "blocks" => blocks(text)
        })
      )

    doc
  end

  defp published_projects(ws, ds, slug) do
    Repo.all(
      from(d in Document,
        where:
          d.doc_id == ^slug and d.type == "paper" and d.status == "published" and
            d.dataset == ^ds and d.workspace_id == ^ws.id,
        select: d.project_id
      )
    )
    |> Enum.sort()
  end

  describe "a dataset remap into a Default-workspace project" do
    test "a published paper at a slug another project owns refuses the remap; nothing lands", c do
      src_ws = create_workspace!("bps-src-#{System.unique_integer([:positive])}")
      src_p = create_project!(src_ws)
      src_ds = "bps-src"
      {:ok, _} = Tenancy.get_or_create_dataset(src_p.id, src_ds)
      schema!(src_ws, src_p, src_ds)
      LabelFixtures.register_tags!(src_ds)
      paper!(src_ws, src_p, src_ds, c.slug, "Theirs")
      {:ok, bundle} = WorkspaceBundle.export(src_ws.id, dataset: src_ds)

      # P1 owns the slug in the Default workspace.
      paper!(c.ws, c.p1, c.ds, c.slug, "Ours")
      p2 = create_project!(c.ws)

      e =
        assert_raise DatasetRemapError, fn ->
          WorkspaceBundle.import_bundle(bundle,
            into_dataset: [workspace_id: c.ws.id, project_id: p2.id, slug: c.ds]
          )
        end

      assert e.code == "paper_slug_taken"
      assert e.message =~ "/papers/#{c.slug}"
      assert published_projects(c.ws, c.ds, c.slug) == [c.p1.id]
      refute Repo.exists?(from(d in "datasets", where: d.project_id == type(^p2.id, :binary_id)))
    end

    test "the same remap with no owner of the slug lands its published paper", c do
      src_ws = create_workspace!("bps-src-#{System.unique_integer([:positive])}")
      src_p = create_project!(src_ws)
      src_ds = "bps-src"
      {:ok, _} = Tenancy.get_or_create_dataset(src_p.id, src_ds)
      schema!(src_ws, src_p, src_ds)
      LabelFixtures.register_tags!(src_ds)
      paper!(src_ws, src_p, src_ds, c.slug, "Theirs")
      {:ok, bundle} = WorkspaceBundle.export(src_ws.id, dataset: src_ds)

      p2 = create_project!(c.ws)

      assert {:ok, _} =
               WorkspaceBundle.import_bundle(bundle,
                 into_dataset: [workspace_id: c.ws.id, project_id: p2.id, slug: c.ds]
               )

      assert published_projects(c.ws, c.ds, c.slug) == [p2.id]
    end
  end

  describe "a restore of the Default workspace" do
    test "a bundle paper at a slug a resident project the bundle does not carry owns is refused",
         c do
      paper!(c.ws, c.p1, c.ds, c.slug, "Ours")
      {:ok, bundle} = WorkspaceBundle.export(c.ws.id)

      # After the export: P1's paper goes, and a project the bundle does not
      # carry publishes the slug through the real door.
      Repo.delete_all(
        from(d in Document, where: d.doc_id == ^c.slug and d.project_id == ^c.p1.id)
      )

      p3 = create_project!(c.ws)
      schema!(c.ws, p3, c.ds)
      paper!(c.ws, p3, c.ds, c.slug, "Newer")

      e =
        assert_raise InvalidBundleError, fn ->
          WorkspaceBundle.import_bundle(bundle, mode: :merge)
        end

      assert e.code == "paper_slug_taken"
      assert e.message =~ "/papers/#{c.slug}"
      assert published_projects(c.ws, c.ds, c.slug) == [p3.id]
    end

    # The door lets a project that already holds a published row publish
    # again (`SlugOwner.check/5`), so the restore does too.
    test "a backup from before an old same-slug pair, carrying only P1's row, restores", c do
      paper!(c.ws, c.p1, c.ds, c.slug, "First")
      {:ok, bundle} = WorkspaceBundle.export(c.ws.id)
      p2 = create_project!(c.ws)
      schema!(c.ws, p2, c.ds)
      paper!(c.ws, p2, c.ds, c.slug, "Twin", &PaperSlugFixtures.upsert_paper/1)

      assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)
      assert published_projects(c.ws, c.ds, c.slug) == Enum.sort([c.p1.id, p2.id])
    end

    test "a full backup restores over an unscoped legacy paper at the slug", c do
      paper!(c.ws, c.p1, c.ds, c.slug, "Ours")
      seed = paper!(c.ws, c.p1, c.ds, c.slug <> "-u", "Unscoped")

      {1, _} =
        Repo.update_all(from(d in Document, where: d.id == ^seed.id),
          set: [doc_id: c.slug, workspace_id: nil, project_id: nil, dataset_id: nil]
        )

      {:ok, bundle} = WorkspaceBundle.export(c.ws.id)

      assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)
      assert published_projects(c.ws, c.ds, c.slug) == [c.p1.id]
    end

    test "a bundle that carries both rows of an old same-slug pair restores", c do
      p2 = create_project!(c.ws)
      schema!(c.ws, p2, c.ds)
      paper!(c.ws, c.p1, c.ds, c.slug, "First")
      paper!(c.ws, p2, c.ds, c.slug, "Twin", &PaperSlugFixtures.upsert_paper/1)
      {:ok, bundle} = WorkspaceBundle.export(c.ws.id)

      assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)
      assert published_projects(c.ws, c.ds, c.slug) == Enum.sort([c.p1.id, p2.id])
    end
  end
end
