defmodule Barkpark.Content.PaperSlugOwnerTest do
  @moduledoc """
  task-cac83d1d04df31c4, owner ruling 2026-11-29: in the Default workspace one
  project owns a public `/papers/<slug>` at a time. A second project's first
  publish of an owned slug is refused (409 `slug_taken`) and nothing is
  published, so the owner's unpublish and republish keep the URL.

  Unpublish and publish go through `Content.apply_mutations/3`: a direct
  lifecycle call under the sandbox broadcasts nothing, and the open-reader
  tests need the frame (see `bulldocs_reader_delete_sibling_test.exs`).
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.{DedupWall, Document, Errors}
  alias Barkpark.Content.Papers.SlugOwner
  alias Barkpark.{LabelFixtures, PaperSlugFixtures, Repo, TenancyFixtures}
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    {ws, p1} = TenancyFixtures.ensure_default_scope!()
    p2 = TenancyFixtures.create_project!(ws)
    ds = Content.paper_default_dataset()
    for p <- [p1, p2], do: schema!(ws, p, ds)
    LabelFixtures.register_tags!(ds)
    %{ws: ws, p1: p1, p2: p2, ds: ds, slug: "pso-#{System.unique_integer([:positive])}"}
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

  # The ingest / `bp paper push` door: `upsert_paper` writes the published row.
  defp upsert(c, p, text, slug \\ nil, ws \\ nil) do
    Content.upsert_paper(
      LabelFixtures.paper_attrs(%{
        "slug" => slug || c.slug,
        "title" => "T",
        "dataset" => c.ds,
        "workspace_id" => (ws || c.ws).id,
        "project_id" => p.id,
        "blocks" => blocks(text)
      })
    )
  end

  defp scope(c, p), do: [source: :api, workspace_id: c.ws.id, project_id: p.id]

  # The lifecycle door (Studio, /v1 mutate, bulk, scheduled, bp doc publish).
  defp draft!(c, p, text) do
    {:ok, draft} =
      Content.create_document(
        "paper",
        %{"_id" => c.slug, "title" => "T", "blocks" => blocks(text)}
        |> Map.merge(LabelFixtures.with_registered_labels(%{}, c.ds, 3)),
        c.ds,
        workspace_id: c.ws.id,
        project_id: p.id
      )

    draft
  end

  defp publish(c, p) do
    Content.apply_mutations(
      [%{"publish" => %{"id" => c.slug, "type" => "paper"}}],
      c.ds,
      scope(c, p)
    )
  end

  defp unpublish!(c, p) do
    assert {:ok, _} =
             Content.apply_mutations(
               [%{"unpublish" => %{"id" => c.slug, "type" => "paper"}}],
               c.ds,
               scope(c, p)
             )
  end

  defp published_in(c, p) do
    Repo.all(
      from(d in Document,
        where: d.doc_id == ^c.slug and d.project_id == ^p.id and d.status == "published"
      )
    )
  end

  defp public_project(c) do
    case Content.get_public_paper(c.slug, c.ds) do
      nil -> nil
      doc -> doc.project_id
    end
  end

  defp settle(view) do
    _ = :sys.get_state(view.pid)
    render(view)
  end

  defp fresh_get(c), do: get(build_conn(), "/papers/#{c.slug}")

  test "a second project's publish of an owned slug is refused 409 slug_taken; nothing is published",
       c do
    assert {:ok, _} = upsert(c, c.p1, "P1 words")
    draft!(c, c.p2, "P2 words")

    assert {:error, {:slug_taken, %{slug: slug}} = reason} = publish(c, c.p2)
    assert slug == c.slug

    env = Errors.to_envelope({:error, reason})
    assert env.status == 409
    assert env.code == "slug_taken"
    assert env.message =~ "Another project in this workspace already publishes"
    assert env.details == %{slug: c.slug}

    assert published_in(c, c.p2) == []

    assert {:ok, _draft_kept} =
             Content.get_document("drafts." <> c.slug, "paper", c.ds, scope(c, c.p2))

    assert public_project(c) == c.p1.id
  end

  test "the ingest and bp paper push door (upsert_paper) refuses the same way", c do
    draft!(c, c.p1, "P1 words")
    assert {:ok, _} = publish(c, c.p1)

    assert {:error, {:slug_taken, %{slug: slug}}} = upsert(c, c.p2, "P2 words")
    assert slug == c.slug
    assert published_in(c, c.p2) == []
    assert public_project(c) == c.p1.id
  end

  test "the owner's unpublish and republish keep the URL; an open reader and a fresh load agree",
       %{conn: conn} = c do
    draft!(c, c.p1, "P1 words")
    assert {:ok, _} = publish(c, c.p1)
    draft!(c, c.p2, "P2 words")
    assert {:error, {:slug_taken, _}} = publish(c, c.p2)

    {:ok, view, html} = live(conn, "/papers/#{c.slug}")
    assert html =~ "P1 words"

    unpublish!(c, c.p1)
    out = settle(view)
    refute out =~ "P1 words"
    refute out =~ "P2 words"
    assert out =~ ~s(id="paper-empty")
    assert {404, _, _} = assert_error_sent(404, fn -> fresh_get(c) end)

    draft!(c, c.p1, "P1 again")
    assert {:ok, _} = publish(c, c.p1)
    assert public_project(c) == c.p1.id

    out = settle(view)
    assert out =~ "P1 again"
    refute out =~ "P2 words"

    fresh = fresh_get(c)
    assert fresh.status == 200
    assert fresh.resp_body =~ "P1 again"
    refute fresh.resp_body =~ "P2 words"
  end

  test "a project that publishes while the owner is unpublished takes the slug", c do
    draft!(c, c.p1, "P1 words")
    assert {:ok, _} = publish(c, c.p1)
    unpublish!(c, c.p1)

    assert {:ok, _} = upsert(c, c.p2, "P2 words")
    draft!(c, c.p1, "P1 again")
    assert {:error, {:slug_taken, _}} = publish(c, c.p1)
    assert public_project(c) == c.p2.id
  end

  test "legacy same-slug rows in two projects: each project still republishes its own row", c do
    assert {:ok, _} = upsert(c, c.p1, "P1 words")
    {:ok, born} = upsert(c, c.p2, "P2 words", c.slug <> "-twin")
    PaperSlugFixtures.legacy_twin!(born, c.slug)

    draft!(c, c.p2, "P2 again")
    assert {:ok, _} = publish(c, c.p2)
    assert {:ok, _} = upsert(c, c.p1, "P1 again")
    assert [%{id: id2, content: %{"body_html" => p2_html}}] = published_in(c, c.p2)
    assert id2 == born.id and p2_html =~ "P2 again"
    assert [%{content: %{"body_html" => p1_html}}] = published_in(c, c.p1)
    assert p1_html =~ "P1 again"
    assert public_project(c) == c.p1.id
  end

  test "another workspace is not checked: two of its projects publish one slug", c do
    ws2 = TenancyFixtures.create_workspace!()
    [q1, q2] = for _ <- 1..2, do: TenancyFixtures.create_project!(ws2)
    for q <- [q1, q2], do: schema!(ws2, q, c.ds)

    assert {:ok, %{project_id: id1}} = upsert(c, q1, "Q1 words", c.slug, ws2)
    assert {:ok, %{project_id: id2}} = upsert(c, q2, "Q2 words", c.slug, ws2)
    assert {id1, id2} == {q1.id, q2.id}
  end

  test "check/5 holds the publish-scope lock until its transaction ends", c do
    key = DedupWall.publish_scope_lock_key("paper", c.ds, c.ws.id)

    other_session_can_lock? = fn ->
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        {:ok, got} =
          Repo.transaction(fn ->
            %{rows: [[got]]} =
              Repo.query!("SELECT pg_try_advisory_xact_lock(hashtext($1))", [key])

            got
          end)

        got
      end)
      |> Task.await()
    end

    {:ok, other_got_it?} =
      Repo.transaction(fn ->
        :ok = SlugOwner.check("paper", c.slug, c.ds, c.ws.id, c.p1.id)
        other_session_can_lock?.()
      end)

    refute other_got_it?,
           "another session took the scope lock while check/5's transaction was open"
  end
end
