defmodule BarkparkWeb.Studio.DeskToastsTest do
  @moduledoc """
  The desk says what an action did as a Sanity-style toast at the bottom
  right (`Desk.Toasts`, after the TanStack Studio's `Toasts.tsx`), never as
  the Studio's full-width flash banner (task-f227aa4f6a593e09):

    * a publish says "<b>Title</b> was published", in the positive tone;
    * every other flash the desk raises is handed to the toast host's carrier
      (`#dk-flash`), info as a toast, error as a critical one, and
      `bp-desk-toast.js` shows it and clears the flash;
    * the old Studio keeps its banner.

  What only a browser does (the stack, the timed bar, Close, Details, the
  same key replacing, role=status/alert per toast) is checked in a browser.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "toast_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Toast #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "toast-#{n}"

    {:ok, _} =
      Content.create_document(type, %{"doc_id" => id, "title" => "Toasted"}, @dataset)

    {:ok, _} = Content.publish_document(id, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-toast-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-toast", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     scope: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio",
     type: type,
     id: id}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, "#{c.scope}/_desk/#{c.type};#{c.id}")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] #editor-form")
    view
  end

  defp press(view, label) do
    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s([data-pane-editing] .pane-header button[aria-label="#{label}"]))
    )
  end

  test "the desk draws the toast host and no flash banner", c do
    view = open(c)

    assert has_element?(view, ~s(#dk-toasts.dk-toasts[phx-update="ignore"][popover="manual"]))
    assert has_element?(view, ~s(#dk-toasts[data-close="Close"][data-details="Details"]))
    assert has_element?(view, "#dk-flash[hidden]")
    refute has_element?(view, "#studio-flash")
  end

  test "a publish says <title> was published as a positive toast, with no banner", c do
    view = open(c)
    view |> form("#editor-form") |> render_change(%{"doc" => %{"title" => "Toast to publish"}})

    press(view, "Publish")
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert_push_event(view, "desk:toast", %{
      tone: "positive",
      title: "%{title} was published",
      name: "Toast to publish"
    })

    refute has_element?(view, "#studio-flash")
    refute has_element?(view, "#dk-flash [data-kind]")
    {_doc, draft?, published?} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    assert published? and not draft?
  end

  test "another info flash goes to the toast carrier, not a banner", c do
    view = open(c)
    press(view, "Unpublish")

    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s([data-desk-dialog="unpublish"] button[data-desk-confirm="unpublish"]))
    )

    assert has_element?(view, ~s(#dk-flash [data-kind="info"]), "Unpublished")
    refute has_element?(view, "#studio-flash")
  end

  test "an error flash goes to the carrier as an error", c do
    view = open(c)
    {:ok, _} = Barkpark.Tenancy.Quota.suspend(Tenancy.get_default_workspace(), "probe")

    view |> form("#editor-form") |> render_change(%{"doc" => %{"title" => "Refused"}})

    assert has_element?(view, ~s(#dk-flash [data-kind="error"]), "suspended")
    refute has_element?(view, "#studio-flash")
  end

  test "the old Studio keeps its flash banner and has no toast host", c do
    {:ok, view, _html} = live(c.conn, c.scope)

    assert has_element?(view, "#studio-flash")
    refute has_element?(view, "#dk-toasts")
  end
end
