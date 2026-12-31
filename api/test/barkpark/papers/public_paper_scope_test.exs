defmodule Barkpark.Papers.PublicPaperScopeTest do
  @moduledoc """
  P0 cross-workspace read-leak guard for the PUBLIC `/papers/:slug` surface
  (barkpark-w9dg).

  Papers are stamped `workspace_id` on write and slugs are PER-WORKSPACE (the
  Wave-2 uniqueness flip lifted the old global `(doc_id, type, dataset)` index
  to a per-workspace `(doc_id, type, dataset_id)` one). Before this fix,
  `BulldocsLive.mount` called the bare `Content.get_paper(slug)` which runs
  UNSCOPED — `scope_to_workspace(query, nil, …)` returns the query untouched —
  so `Repo.one` resolved the slug across EVERY tenant. Any unauthenticated
  visitor could read any workspace's paper by slug, and on a same-slug
  collision the resolved row was non-deterministic.

  The fix routes the public surface through `Content.get_public_paper/2`, which
  resolves the slug ONLY within the seeded **Default** (public) workspace — the
  one deterministic public tenant (where the flat, unauthenticated paper
  ingest lands by Default fallback).

  These tests stand up the Default workspace plus a SEPARATE non-Default
  workspace, give each a paper under the SAME slug, and prove:

    1. `get_public_paper/2` resolves DETERMINISTICALLY to the Default-workspace
       (intentionally-public) paper, and
    2. it NEVER exposes the other workspace's paper for that slug, and
    3. a slug that exists ONLY in a non-Default workspace returns `nil` (not the
       private paper) from the public surface, and
    4. fail-closed: with no seeded Default workspace the public read is `nil`,
       never an unscoped all-tenant read.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Tenancy

  @slug "2026-05-25-leak-probe"

  @doc """
  Simulate "no seeded Default tenant" without an FK-entangled teardown: vacate
  the seat (`workspaces.is_default`, task-566dc5be4871353b) and nothing else.

  NO RENAME (task-8051eddcd3c9f30f). This used to also rename the Default's
  slug "so the row is unreachable by name" — nothing resolves the Default by
  name any more. The rename was a key-modifying UPDATE (`slug` has a unique
  index), i.e. FOR UPDATE on the SHARED Default row, taken while this test's
  sandbox transaction already held audit(Default) from the setup's
  `upsert_paper`. Every concurrent async test that wrote a row referencing the
  Default holds FOR KEY SHARE on it (the FK check) and then emits audit, so
  the two orders met and Postgres raised 40P01 — in this test or in theirs.
  Vacating updates only `is_default` (partial unique index, not a key column):
  FOR NO KEY UPDATE, which KEY SHARE does not block.
  """
  def retire_default_workspace! do
    vacate_default_seat!()
  end

  describe "get_public_paper/2 cross-workspace isolation" do
    setup do
      # The seeded Default workspace/project IS the public tenant.
      {default_ws, default_proj} = ensure_default_scope!()

      # A second, NON-Default workspace — its papers must never surface on the
      # public /papers/:slug read.
      other_ws = create_workspace!()
      other_proj = create_project!(other_ws)

      # Two papers under the SAME slug — one public (Default), one private
      # (other workspace). The per-workspace uniqueness flip lets them coexist.
      {:ok, public_paper} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            "slug" => @slug,
            "body_html" => "<article id=\"public\">PUBLIC default-workspace paper</article>",
            "workspace_id" => default_ws.id,
            "project_id" => default_proj.id
          })
        )

      {:ok, private_paper} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            "slug" => @slug,
            "body_html" => "<article id=\"private\">PRIVATE other-workspace paper</article>",
            "workspace_id" => other_ws.id,
            "project_id" => other_proj.id
          })
        )

      %{
        default_ws: default_ws,
        default_proj: default_proj,
        other_ws: other_ws,
        other_proj: other_proj,
        public_paper: public_paper,
        private_paper: private_paper
      }
    end

    test "resolves DETERMINISTICALLY to the Default (public) paper", ctx do
      paper = Content.get_public_paper(@slug)

      refute is_nil(paper)
      assert paper.workspace_id == ctx.default_ws.id
      assert paper.id == ctx.public_paper.id
      assert get_in(paper.content, ["body_html"]) =~ "PUBLIC default-workspace paper"
    end

    test "a slug that exists ONLY in a non-Default workspace returns nil publicly",
         ctx do
      private_only_slug = "2026-05-25-private-only"

      {:ok, _private_only} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            "slug" => private_only_slug,
            "body_html" => "<article>private only</article>",
            "workspace_id" => ctx.other_ws.id,
            "project_id" => ctx.other_proj.id
          })
        )

      # The private paper IS stored (proves the slug exists) — read it with its
      # OWN workspace+project scope (dataset resolution is project-scoped)...
      assert %{} =
               Content.get_paper(private_only_slug, Content.paper_default_dataset(),
                 workspace_id: ctx.other_ws.id,
                 project_id: ctx.other_proj.id
               )

      # ...but the PUBLIC surface must not see it.
      assert Content.get_public_paper(private_only_slug) == nil
    end
  end

  test "fails closed when there is no public workspace" do
    # Vacate before any paper write. The collision setup above takes the
    # Default audit lock, which can deadlock with a writer holding the Default
    # row and waiting to audit. Writes in this test use only the private scope.
    retire_default_workspace!()

    slug = "2026-05-25-failclosed"
    workspace = create_workspace!()
    project = create_project!(workspace)

    assert {:ok, %{id: paper_id}} =
             Content.upsert_paper(
               Barkpark.LabelFixtures.paper_attrs(%{
                 "slug" => slug,
                 "body_html" => "<article>Private paper</article>",
                 "workspace_id" => workspace.id,
                 "project_id" => project.id
               })
             )

    assert %{id: ^paper_id} =
             Content.get_paper(slug, Content.paper_default_dataset(),
               workspace_id: workspace.id,
               project_id: project.id
             )

    assert Tenancy.get_default_workspace() == nil
    assert Content.get_public_paper(slug) == nil
  end
end
