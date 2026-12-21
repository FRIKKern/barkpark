defmodule Barkpark.Plugins.Tickets.InboxCloseConfirmTest do
  @moduledoc """
  The Studio inbox's Close asks on the server before it closes. No page loads
  phoenix_html.js, so the old `data-confirm` never asked and Close acted on
  one click. The ask reads the ticket through the same scoped lookup as the
  close, so a token that cannot close a ticket cannot ask to either.
  """
  use BarkparkWeb.ConnCase, async: false

  # The Tickets plugin's routes.
  @moduletag :requires_plugins

  import Barkpark.TenancyFixtures
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Plugins.Tickets.Thread

  @own "close-own"
  @prod "production"

  setup do
    ws = create_workspace!("tickets-close-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")

    tickets =
      for ds <- [@prod, @own], into: %{} do
        {:ok, _} = Tenancy.get_or_create_dataset(proj, ds)

        for schema_def <- Barkpark.Plugins.Tickets.register_schemas([]) do
          attrs =
            schema_def
            |> Map.from_struct()
            |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
            |> Map.new(fn {k, v} -> {to_string(k), v} end)

          {:ok, _} = Content.upsert_schema(attrs, ds, workspace_id: ws.id)
        end

        key = %{id: "key-#{ds}", name: "Kari", workspace_id: ws.id, dataset: ds}
        {:ok, ticket} = Thread.create(key, %{subject: "Ticket in #{ds}", body: "hello"})
        {ds, Content.published_id(ticket.doc_id)}
      end

    {:ok, ws: ws, tickets: tickets}
  end

  defp open(ws, id, opts \\ []) do
    raw = "tickets-close-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "operator", @own, ["read", "write", "admin"], ws.id, opts)
    conn = scoped_conn() |> Plug.Test.init_test_session(%{"api_token" => raw})
    {:ok, view, _} = live(conn, "/w/#{ws.slug}/p/default/studio/tickets?dataset=#{@own}")
    render_click(view, "open_thread", %{"id" => id})
    view
  end

  defp status(ws, id, ds) do
    {:ok, ticket} = Thread.get_for_operator(id, ds, workspace_id: ws.id)
    %{status: status} = Thread.to_map(ticket)
    status
  end

  test "the first click only asks; the ticket stays open", %{ws: ws, tickets: t} do
    view = open(ws, t[@own])
    refute has_element?(view, ~s([data-test-id="close-confirm"]))

    html = view |> element(~s([data-test-id="close-btn"])) |> render_click()

    assert html =~ "Close this ticket without answering?"

    # Touch: the confirm's buttons are 44 px on a coarse pointer.
    assert has_element?(view, ~s|[data-test-id="close-confirm"].bp-touch-confirm|)

    assert view |> element(~s|[data-test-id="close-confirm"]|) |> render() =~
             ~r/@media \(pointer: coarse\) \{ \.bp-touch-confirm button \{ min-width: 44px; min-height: 44px; \} \}/

    assert has_element?(view, ~s([data-test-id="close-confirm-btn"]))
    refute has_element?(view, ~s([data-test-id="close-btn"]))
    assert status(ws, t[@own], @own) == "open"
  end

  test "Cancel and Escape keep it open", %{ws: ws, tickets: t} do
    view = open(ws, t[@own])

    view |> element(~s([data-test-id="close-btn"])) |> render_click()
    view |> element(~s([data-test-id="close-cancel-btn"])) |> render_click()
    refute has_element?(view, ~s([data-test-id="close-confirm"]))
    assert has_element?(view, ~s([data-test-id="close-btn"]))

    view |> element(~s([data-test-id="close-btn"])) |> render_click()

    assert has_element?(
             view,
             ~s([data-test-id="close-confirm"][phx-window-keydown="ask_cancel"][phx-key="Escape"])
           )

    render_keydown(view, "ask_cancel", %{"key" => "Escape"})
    refute has_element?(view, ~s([data-test-id="close-confirm"]))
    assert status(ws, t[@own], @own) == "open"
  end

  test "the confirm closes it", %{ws: ws, tickets: t} do
    view = open(ws, t[@own])

    view |> element(~s([data-test-id="close-btn"])) |> render_click()
    html = view |> element(~s([data-test-id="close-confirm-btn"])) |> render_click()

    assert html =~ "Ticket closed."
    assert status(ws, t[@own], @own) == "closed"
  end

  test "a lone close_ticket event closes nothing", %{ws: ws, tickets: t} do
    view = open(ws, t[@own])
    render_click(view, "close_ticket", %{"id" => t[@own]})
    assert status(ws, t[@own], @own) == "open"
  end

  test "a token bound to another dataset can neither ask nor close", %{ws: ws, tickets: t} do
    view = open(ws, t[@own], dataset_bound: true)

    render_click(view, "ask_close", %{"id" => t[@prod]})
    refute has_element?(view, ~s([data-test-id="close-confirm"]))

    render_click(view, "close_ticket", %{"id" => t[@prod]})
    assert status(ws, t[@prod], @prod) == "open"
  end
end
