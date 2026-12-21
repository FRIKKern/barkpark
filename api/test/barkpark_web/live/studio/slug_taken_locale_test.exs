defmodule BarkparkWeb.Studio.SlugTakenLocaleTest do
  @moduledoc """
  task-dde11dc316d0267b: the refusal for a paper whose public `/papers/<slug>`
  another project of the Default workspace owns (`Papers.SlugOwner`) was the
  server's English sentence in a Norwegian Studio, beside sibling reasons that
  are translated. In an nb-NO workspace, the Studio bulk flash, the desk bulk
  summary and the paper pane's single publish now say it in Norwegian
  (`Shared.BulkTally`). The English wording is pinned by
  `bulk_publish_slug_taken_test.exs`, `desk_bulk_publish_slug_taken_test.exs`
  and `paper_slug_owner_test.exs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, LabelFixtures, Tenancy, TenancyFixtures}

  @owned "et annet prosjekt i dette arbeidsområdet publiserer allerede"

  setup %{conn: conn} do
    prev = System.get_env("BARKPARK_PAPER_CANVAS")
    System.put_env("BARKPARK_PAPER_CANVAS", "1")

    on_exit(fn ->
      if prev,
        do: System.put_env("BARKPARK_PAPER_CANVAS", prev),
        else: System.delete_env("BARKPARK_PAPER_CANVAS")
    end)

    {ws, p1} = TenancyFixtures.ensure_default_scope!()
    {:ok, ws} = Tenancy.set_workspace_locale(ws, "nb-NO")
    p2 = TenancyFixtures.create_project!(ws)
    ds = Content.paper_default_dataset()
    for p <- [p1, p2], do: schema!(ws, p, ds)
    LabelFixtures.register_tags!(ds)
    n = System.unique_integer([:positive])

    raw = "stl-token-" <> Ecto.UUID.generate()
    {:ok, _} = Barkpark.Auth.create_token(raw, "stl", ds, ~w(read write admin), ws.id)

    c = %{
      conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
      ws: ws,
      p1: p1,
      p2: p2,
      ds: ds,
      taken: "stl-taken-#{n}",
      free: "stl-free-#{n}"
    }

    # The other project owns the slug; this project has a draft at it.
    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{
          "slug" => c.taken,
          "title" => "Theirs",
          "dataset" => ds,
          "workspace_id" => ws.id,
          "project_id" => p2.id,
          "blocks" => blocks("Their words")
        })
      )

    draft!(c, c.taken, "Ours taken")
    draft!(c, c.free, "Ours free")
    c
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

  defp studio(c, path), do: "/w/#{c.ws.slug}/p/#{c.p1.slug}/d/#{c.ds}/studio#{path}"

  test "the Studio bulk publish names the taken slug in Norwegian", c do
    {:ok, view, _html} = live(c.conn, studio(c, "/paper"))

    for id <- [c.taken, c.free], do: render_click(view, "toggle-doc-checkbox", %{"id" => id})
    render_click(view, "bulk-publish", %{})
    html = BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert html =~ "1 ikke publisert: #{@owned} /papers/#{c.taken}."
    refute html =~ "another project"
  end

  test "the desk bulk summary gives the taken slug's reason in Norwegian", c do
    {:ok, view, _html} = live(c.conn, studio(c, "/_desk/paper"))
    render_async(view, 5_000)
    [_, pane] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})

    for id <- [c.taken, c.free] do
      view
      |> element(~s([data-pane-index="1"] .bulk-check input[phx-value-id="#{id}"]))
      |> render_click(%{"id" => id})
    end

    render_click(view, "bulk-publish", %{"pane" => pane})
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert_push_event(view, "desk:bulk-toast", %{title: title, description: said}, 5_000)
    assert title == "Publiserte 1 av 2"
    assert said == "1 mislyktes: #{@owned} /papers/#{c.taken}, så den ble ikke publisert"
  end

  test "the paper pane's Publish says the slug is taken in Norwegian", c do
    {:ok, view, _html} = live(c.conn, studio(c, "/paper/#{c.taken}"))

    BarkparkWeb.PublishReviewTestHelpers.publish_on(
      view,
      element(view, ~s(button[data-test-id="paper-publish"]))
    )

    assert :sys.get_state(view.pid).socket.assigns.flash["error"] ==
             "Publisering blokkert: Et annet prosjekt i dette arbeidsområdet publiserer " <>
               "allerede en artikkel på /papers/#{c.taken}. Ingenting ble publisert. Bruk en " <>
               "annen slug, eller be det prosjektet om å avpublisere artikkelen sin."
  end
end
