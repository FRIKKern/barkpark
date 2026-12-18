defmodule BarkparkWeb.Studio.DeskBulkPublishSlugTakenTest do
  @moduledoc """
  task-5b2f3ffd56a57023: a desk bulk publish that holds a paper whose public
  `/papers/<slug>` another project of the Default workspace owns
  (`Papers.SlugOwner`) says so in its summary, as the Studio list's bulk
  publish does (`Shared.BulkTally`). It read "1 failed: Barkpark refused the
  change".
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, LabelFixtures, TenancyFixtures}

  @list ~s([data-pane-index="1"])

  setup %{conn: conn} do
    {ws, p1} = TenancyFixtures.ensure_default_scope!()
    p2 = TenancyFixtures.create_project!(ws)
    ds = Content.paper_default_dataset()
    for p <- [p1, p2], do: schema!(ws, p, ds)
    LabelFixtures.register_tags!(ds)
    n = System.unique_integer([:positive])

    raw = "dbst-token-" <> Ecto.UUID.generate()
    {:ok, _} = Barkpark.Auth.create_token(raw, "dbst", ds, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    %{
      conn: conn,
      ws: ws,
      p1: p1,
      p2: p2,
      ds: ds,
      base: "/w/#{ws.slug}/p/#{p1.slug}/d/#{ds}/studio/_desk",
      taken: "dbst-taken-#{n}",
      free: "dbst-free-#{n}"
    }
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

  test "the summary says another project owns /papers/<slug> and that paper was not published",
       c do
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

    {:ok, view, _html} = live(c.conn, "#{c.base}/paper")
    render_async(view, 5_000)
    [_, pane] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))

    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})

    for id <- [c.taken, c.free] do
      view
      |> element(~s(#{@list} .bulk-check input[phx-value-id="#{id}"]))
      |> render_click(%{"id" => id})
    end

    render_click(view, "bulk-publish", %{"pane" => pane})
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert_push_event(view, "desk:bulk-toast", %{title: title, description: said}, 5_000)
    assert title == "Published 1 of 2"

    assert said ==
             "1 failed: another project in this workspace already publishes " <>
               "/papers/#{c.taken}, so it was not published"
  end
end
