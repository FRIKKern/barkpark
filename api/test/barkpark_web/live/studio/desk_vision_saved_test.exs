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
     project: proj,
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

  defp seed(c, rows) do
    assert {:ok, _} =
             UserPrefs.put(c.user.id, c.ws.id, @dataset, "vision-queries", %{"queries" => rows})
  end

  defp saved(key, fields \\ %{}) do
    q("post?author=#{key}")
    |> Map.merge(%{"key" => key, "title" => key, "savedAt" => "2026-10-06T07:25:00Z"})
    |> Map.merge(fields)
  end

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
      "key" => key,
      "query" => "post?limit=3",
      "dataset" => @dataset
    })

    assert key == saved["key"]
    refute has_element?(view, ~s(#{@panel} li[data-selected]))
    render_hook(view, "vision-saved-loaded", Map.put(q("post?limit=3"), "key", key))
    assert has_element?(view, ~s(#{@panel} li[data-selected]))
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

  test "an Update and a rename from stale tabs preserve each other's fields", c do
    original = saved("one", %{"sharedField" => true})
    seed(c, [original])
    {:ok, first, _} = live(c.conn, c.vision)
    {:ok, second, _} = live(c.conn, c.vision)

    render_hook(first, "vision-saved-title", %{"key" => "one", "title" => "Renamed"})

    updated = %{"query" => "*", "dataset" => "staging", "perspective" => "published"}
    render_hook(second, "vision-saved-update", Map.put(updated, "key", "one"))
    assert_push_event(second, "desk:field-toast", %{title: "Query saved"})

    assert [%{"title" => "Renamed", "savedAt" => stamp, "sharedField" => true} = row] = stored(c)
    assert Map.take(row, Map.keys(updated)) == updated
    assert stamp != original["savedAt"]

    # The first tab still has the old query and timestamp in its cached row.
    render_hook(first, "vision-saved-title", %{"key" => "one", "value" => "Renamed again"})
    assert stored(c) == [Map.put(row, "title", "Renamed again")]
  end

  test "a stale tab cannot save a duplicate with Save or Update", c do
    original = saved("one")
    seed(c, [original])
    {:ok, first, _} = live(c.conn, c.vision)
    {:ok, second, _} = live(c.conn, c.vision)

    render_hook(first, "vision-saved-save", q("*"))
    render_hook(second, "vision-saved-save", q(" * "))
    assert_push_event(second, "desk:field-toast", %{title: "Query already saved"})
    assert [%{"query" => "*"}, ^original] = stored(c)

    # Open a tab before yet another query is saved, then try to Update to it.
    {:ok, third, _} = live(c.conn, c.vision)
    render_hook(first, "vision-saved-save", q("post?limit=1"))
    render_hook(third, "vision-saved-update", Map.put(q("post?limit=1"), "key", "one"))
    assert_push_event(third, "desk:field-toast", %{title: "Query already saved"})
    assert [%{"query" => "post?limit=1"}, %{"query" => "*"}, ^original] = stored(c)
  end

  test "malformed rows stay out of rendering, search and duplicate detection", c do
    valid = saved("Valid")

    malformed = [
      false,
      Map.delete(saved("no-key"), "key"),
      saved("bad-title", %{"title" => %{}, "query" => "*"}),
      saved("bad-query", %{"query" => 42}),
      saved("bad-dataset", %{"dataset" => ["production"]}),
      saved("bad-perspective", %{"perspective" => nil}),
      saved("bad-time", %{"savedAt" => "not a timestamp"}),
      saved("no-time", %{"savedAt" => 123})
    ]

    seed(c, malformed ++ [valid])
    {:ok, view, _} = live(c.conn, c.vision)
    assert has_element?(view, ~s(#{@panel} li:only-child .dk-vision-saved-title), "Valid")

    view
    |> form(~s(#{@panel} form.dk-vision-saved-search))
    |> render_change(%{"search" => "valid"})

    assert has_element?(view, ~s(#{@panel} li:only-child .dk-vision-saved-title), "Valid")
    render_hook(view, "vision-saved-save", q("*"))
    assert_push_event(view, "desk:field-toast", %{title: "Query saved"})
  end

  test "rename only trims strings and enforces the title length", c do
    row = saved("one")
    seed(c, [row])
    {:ok, view, _} = live(c.conn, c.vision)

    render_hook(view, "vision-saved-title", %{"key" => "one", "title" => 42})
    render_hook(view, "vision-saved-title", %{"key" => "one", "value" => %{"bad" => true}})
    assert stored(c) == [row]

    title = String.duplicate("å", 120)
    render_hook(view, "vision-saved-title", %{"key" => "one", "value" => " #{title} "})
    assert stored(c) == [Map.put(row, "title", title)]

    render_hook(view, "vision-saved-title", %{"key" => "one", "title" => title <> "å"})

    assert_push_event(view, "desk:field-toast", %{
      title: "Query titles must be 120 characters or fewer."
    })

    assert stored(c) == [Map.put(row, "title", title)]
  end

  test "Save enforces the row limit against the current pref", c do
    seed(c, Enum.map(1..49, &saved("query-#{&1}")))
    {:ok, first, _} = live(c.conn, c.vision)
    {:ok, second, _} = live(c.conn, c.vision)

    render_hook(first, "vision-saved-save", q("*"))
    assert length(stored(c)) == 50
    render_hook(second, "vision-saved-save", q("post?limit=2"))

    assert_push_event(second, "desk:field-toast", %{
      title: "You can save up to 50 queries. Delete a saved query to make room."
    })

    assert [%{"query" => "*"} | _] = stored(c)
    assert length(stored(c)) == 50

    render_hook(first, "vision-saved-delete", %{"key" => "query-1"})
    render_hook(second, "vision-saved-save", q("post?limit=2"))
    assert_push_event(second, "desk:field-toast", %{title: "Query saved"})
    assert [%{"query" => "post?limit=2"} | _] = stored(c)
    assert length(stored(c)) == 50
  end

  test "an unavailable load leaves the selected query and its edits alone", c do
    {:ok, staging} =
      Tenancy.create_dataset(c.project.id, %{slug: "dvsq-staging", name: "Staging"})

    seed(c, [
      saved("one"),
      saved("gone", %{"dataset" => "missing"}),
      saved("locked", %{"dataset" => staging.slug}),
      saved("perspective", %{"perspective" => "legacy"})
    ])

    {:ok, view, _} =
      live(session(scoped_conn(), c.ws, owner_user_id: c.user.id, dataset_bound: true), c.vision)

    assert has_element?(
             view,
             ~s(select[data-vision-dataset] option[value="#{staging.slug}"][disabled])
           )

    render_hook(view, "vision-saved-load", %{"key" => "one"})
    assert_push_event(view, "desk-vision-load", %{"key" => "one"})
    render_hook(view, "vision-saved-loaded", Map.put(q("post?author=one"), "key", "one"))
    render_hook(view, "vision-saved-current", q("my unsaved edit"))

    for {key, reason} <- [
          {"gone", "dataset"},
          {"locked", "dataset"},
          {"perspective", "perspective"}
        ] do
      view |> element(~s(#{@panel} button[aria-label="Load query #{key}"])) |> render_click()

      message = "Could not load query. Its #{reason} is unavailable."
      assert_push_event(view, "desk:field-toast", %{title: ^message})

      refute_push_event(view, "desk-vision-load", %{})
      assert has_element?(view, ~s(#{@panel} li[data-selected] [data-vision-saved-update="one"]))
    end

    render_hook(view, "vision-saved-load-unavailable", %{"reason" => "dataset"})

    assert_push_event(view, "desk:field-toast", %{
      title: "Could not load query. Its dataset is unavailable."
    })

    assert has_element?(view, ~s(#{@panel} li[data-selected] [data-vision-saved-update="one"]))
  end

  test "a Norwegian workspace renders the saved date and duplicate notice in Norwegian", c do
    assert {:ok, _} = Tenancy.set_workspace_locale(c.ws, "nb-NO")
    row = saved("one")
    seed(c, [row])

    {:ok, view, _} = live(c.conn, c.vision)

    assert has_element?(
             view,
             ~s(#dk-vision-saved time[datetime="2026-10-06T07:25:00Z"]),
             "6. okt. 2026 kl. 07:25"
           )

    render_hook(view, "vision-saved-save", Map.take(row, ~w(query perspective dataset)))

    assert_push_event(view, "desk:field-toast", %{
      title: "Spørringen er allerede lagret",
      description: "one - 6. okt. 2026 kl. 07:25"
    })
  end

  test "the saved panel uses the workspace BarkUI skin and a neutral Delete menu item", c do
    assert {:ok, _} = Tenancy.set_workspace_theme(c.ws, "iris")
    seed(c, [saved("one")])
    {:ok, view, html} = live(c.conn, c.vision)

    assert has_element?(view, ~s(#{@panel}[data-skin="iris"]))

    links =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s(link[href="/barkui/tokens.css"]))

    assert Enum.count(links) == 1
    assert has_element?(view, ~s(#{@panel} [aria-label="Query actions"][aria-expanded="false"]))

    assert has_element?(
             view,
             ~s{#{@panel} .dk-vision-saved-menu [role="menuitem"]:not(.danger)},
             "Delete"
           )

    css = response(get(scoped_conn(), "/barkui/tokens.css"), 200)

    for theme <- Tenancy.known_themes() do
      assert css =~ ~s([data-skin="#{theme}"])
    end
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
