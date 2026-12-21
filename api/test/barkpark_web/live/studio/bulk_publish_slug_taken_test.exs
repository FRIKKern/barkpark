defmodule BarkparkWeb.Studio.BulkPublishSlugTakenTest do
  @moduledoc """
  task-68f4d06aaf347ded: a Studio bulk publish that holds a paper whose public
  `/papers/<slug>` another project of the Default workspace owns
  (`Papers.SlugOwner`, task-cac83d1d04df31c4) says why that paper was not
  published, as the single publish does. It used to fall to the bulk reduce's
  catch-all and read only "(1 failed)".
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, LabelFixtures, TenancyFixtures}

  @admin_token "bulk-slug-taken-admin"

  setup do
    {ws, p1} = TenancyFixtures.ensure_default_scope!()
    p2 = TenancyFixtures.create_project!(ws)
    ds = Content.paper_default_dataset()
    for p <- [p1, p2], do: schema!(ws, p, ds)
    LabelFixtures.register_tags!(ds)
    n = System.unique_integer([:positive])
    %{ws: ws, p1: p1, p2: p2, ds: ds, taken: "bst-taken-#{n}", free: "bst-free-#{n}"}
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

  defp draft!(c, slug, text) do
    {:ok, _} =
      Content.create_document(
        "paper",
        %{"_id" => slug, "title" => text, "blocks" => blocks(text)}
        |> Map.merge(LabelFixtures.with_registered_labels(%{}, c.ds, 3)),
        c.ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )
  end

  defp admin_conn(conn, c) do
    {:ok, _} =
      Barkpark.Auth.create_token(
        @admin_token,
        "bulk slug taken",
        c.ds,
        ~w(read write admin),
        c.ws.id
      )

    Plug.Test.init_test_session(conn, %{"api_token" => @admin_token})
  end

  test "a bulk publish says another project owns /papers/<slug> and that paper was not published",
       %{conn: conn} = c do
    # The other project owns the slug.
    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{
          "slug" => c.taken,
          "title" => "Theirs",
          "dataset" => c.ds,
          "workspace_id" => c.ws.id,
          "project_id" => c.p2.id,
          "blocks" => blocks("Their words")
        })
      )

    draft!(c, c.taken, "Ours taken")
    draft!(c, c.free, "Ours free")

    {:ok, view, _html} = live(admin_conn(conn, c), scoped_studio("/d/#{c.ds}/studio/paper"))

    for id <- [c.taken, c.free], do: render_click(view, "toggle-doc-checkbox", %{"id" => id})
    render_click(view, "bulk-publish", %{})
    html = BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert html =~ "Published 1 of 2"

    assert html =~
             "1 not published: another project in this workspace already publishes /papers/#{c.taken}"

    refute html =~ "failed"
  end
end
