defmodule BarkparkWeb.Studio.DeskVisionSavedTest do
  @moduledoc """
  The desk Vision's personal saved queries (`Desk.VisionSaved`, J37,
  task-e3b1be08a06dac4c), kept in the editor's `"vision-queries"` pref as
  TanStack's are. Each step `vision-saved.spec.ts:8` takes that the desk can
  take: save, "Query already saved", rename (still there after a reload),
  search, load, Sanity's Edited and Update, delete. The page side
  (`bp-desk-vision-saved.js`) sends the query as the script holds it; here
  the events carry it as that script sends them.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Tenancy
  alias Barkpark.UserPrefs

  @dataset "production"
  @panel ~s(aside#dk-vision-saved[aria-label="Saved queries"])

  setup %{conn: conn} do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    workspace = Tenancy.get_default_workspace()
    n = System.unique_integer([:positive])

    {:ok, user} =
      Accounts.register_user(%{
        email: "dvsq-#{n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Barkpark.Tenancy.Auth.create_membership(workspace.id, user.id, "admin", "user")
    vision = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/_tools/vision"

    {:ok,
     conn: session(conn, workspace, owner_user_id: user.id),
     user: user,
     ws: workspace,
     vision: vision}
  end

  defp session(conn, workspace, opts) do
    raw = "dvsq-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "dvsq", @dataset, ~w(read write admin), workspace.id, opts)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  defp q(query), do: %{"query" => query, "perspective" => "drafts", "dataset" => @dataset}

  defp stored(c),
    do: (UserPrefs.get(c.user.id, c.ws.id, @dataset, "vision-queries") || %{})["queries"] || []

  test "Save keeps the query in the editor's vision-queries pref; a rename is there after a reload",
       c do
    {:ok, view, _} = live(c.conn, c.vision)

    assert has_element?(
             view,
             ~s(#{@panel} button[aria-label="Save query"][data-vision-saved-save])
           )

    render_hook(view, "vision-saved-save", q("post?limit=3"))
    assert_push_event(view, "desk:field-toast", %{title: "Query saved"})

    assert [
             %{"title" => "Untitled", "query" => "post?limit=3", "perspective" => "drafts"} =
               saved
           ] = stored(c)

    # The same query again: "Query already saved", and nothing is added.
    render_hook(view, "vision-saved-save", q("post?limit=3"))
    assert_push_event(view, "desk:field-toast", %{title: "Query already saved"})
    assert length(stored(c)) == 1

    # Rename: the title is a button; its box takes the new title on Enter.
    view |> element(~s(#{@panel} button.dk-vision-saved-title), "Untitled") |> render_click()

    view
    |> form(~s(#{@panel} li form))
    |> render_submit(%{"key" => saved["key"], "title" => "Mine"})

    assert [%{"title" => "Mine"}] = stored(c)

    {:ok, again, _} = live(c.conn, c.vision)
    assert has_element?(again, ~s(#{@panel} button.dk-vision-saved-title), "Mine")

    assert has_element?(
             again,
             ~s(#{@panel} button[aria-label="Load query Mine"][title="production · post?limit=3"])
           )
  end

  test "Load sends the query to the page; a changed query shows Edited, and Update saves over it",
       c do
    {:ok, view, _} = live(c.conn, c.vision)
    render_hook(view, "vision-saved-save", q("post?limit=3"))
    [saved] = stored(c)

    view |> element(~s(#{@panel} button[aria-label="Load query Untitled"])) |> render_click()

    assert_push_event(view, "desk-vision-load", %{
      "query" => "post?limit=3",
      "dataset" => @dataset
    })

    refute has_element?(view, ~s(#{@panel} [role="img"][aria-label="Edited"]))

    render_hook(view, "vision-saved-current", q("post?limit=3&offset=1"))

    assert has_element?(view, ~s(#{@panel} li [role="img"][aria-label="Edited"]))

    render_hook(
      view,
      "vision-saved-update",
      Map.put(q("post?limit=3&offset=1"), "key", saved["key"])
    )

    assert [%{"key" => key, "query" => "post?limit=3&offset=1"}] = stored(c)
    assert key == saved["key"]
    refute has_element?(view, ~s(#{@panel} [role="img"][aria-label="Edited"]))
  end

  test "Search narrows by title, and Delete removes the row", c do
    {:ok, view, _} = live(c.conn, c.vision)
    render_hook(view, "vision-saved-save", q("post?limit=1"))
    render_hook(view, "vision-saved-save", q("post?limit=2"))
    [newest, _] = stored(c)

    view
    |> element(~s(#{@panel} button.dk-vision-saved-title[phx-value-key="#{newest["key"]}"]))
    |> render_click()

    view
    |> form(~s(#{@panel} li form))
    |> render_submit(%{"key" => newest["key"], "title" => "Findme"})

    view
    |> form(~s(#{@panel} form.dk-vision-saved-search))
    |> render_change(%{"search" => "findme"})

    assert has_element?(view, ~s(#{@panel} button.dk-vision-saved-title), "Findme")
    refute has_element?(view, ~s(#{@panel} button.dk-vision-saved-title), "Untitled")

    view
    |> element(~s(#{@panel} [role="menuitem"][phx-value-key="#{newest["key"]}"]), "Delete")
    |> render_click()

    assert [%{"query" => "post?limit=1"}] = stored(c)
  end

  test "a token with no owner keeps nothing: Save is off and says why", c do
    {:ok, view, _} = live(session(scoped_conn(), c.ws, []), c.vision)
    assert has_element?(view, ~s(#{@panel} button[aria-label="Save query"][disabled]))
    assert has_element?(view, ~s(#{@panel} .dk-vision-saved-note))
    render_hook(view, "vision-saved-save", q("post?limit=3"))
    refute has_element?(view, ~s(#{@panel} li))
  end
end
