defmodule BarkparkWeb.Studio.DeskPresenceFieldTest do
  @moduledoc """
  WP12 (task-0f177cafe17f0fed): presence carries the focused field, and the
  navbar's Global presence menu opens someone's document at it, as the
  TanStack Studio's (`Presence.tsx`: `/structure/<type>;<id>,path=<field>`;
  barkpark-studio e2e `presence-leave.spec.ts`, "who's online opens the other
  editor's document at their field").

  `bp-desk-presence.js` sends the field (`desk-presence-field`); its path
  grammar and its focus are held by `__desk_presence_field.test.mjs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Presence

  @dataset "production"
  @type_name "desk_presence_field"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Desk presence field",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "excerpt", "title" => "Excerpt", "type" => "text"}
          ]
        },
        @dataset
      )

    n = System.unique_integer([:positive])

    for {id, title} <- [{"dpf-a-#{n}", "Alpha field"}, {"dpf-b-#{n}", "Beta field"}] do
      {:ok, _doc} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{@type_name}"

    {:ok, conn: conn, base: base, a: "dpf-a-#{n}", b: "dpf-b-#{n}"}
  end

  defp person(conn, name) do
    raw = "desk-dpf-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "desk-dpf", @dataset, ["read", "write", "admin"], ws.id)

    conn
    |> Plug.Test.init_test_session(%{"api_token" => raw})
    |> put_connect_params(%{"user_id" => "dpf-#{name}-#{System.unique_integer([:positive])}"})
  end

  defp open(conn, url) do
    {:ok, view, _html} = live(conn, url)
    render_async(view, 5_000)
    view
  end

  defp second(), do: person(BarkparkWeb.ConnCase.scoped_conn(), "b")

  # Presence travels by broadcast: poll for the value itself.
  defp eventually(fun),
    do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  # This page's own presence meta, as the room holds it.
  defp own_meta(view) do
    %{presence_topic: topic, user_id: user_id} = :sys.get_state(view.pid).socket.assigns
    [meta] = Presence.get_by_key(topic, user_id)[:metas] || [nil]
    meta
  end

  defp row(view, a), do: element(view, ~s(#dk-who-menu .who-row[phx-value-doc-id="#{a}"]))

  test "B's focused field opens on A's desk from the Global presence menu, focused", c do
    %{conn: conn, base: base, a: a} = c
    va = open(person(conn, "a"), base)
    vb = open(second(), "#{base};#{a}")

    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => "excerpt"})
    assert own_meta(vb)[:field] == "excerpt"

    assert eventually(fn -> has_element?(va, ~s(.who-row[phx-value-field="excerpt"])) end),
           "A's Global presence row carries no field for B"

    render_click(row(va, a))
    to = assert_patch(va)
    # The document's place in the desk, as the Studio's jump finds it, at the field.
    assert String.ends_with?(to, ";#{@type_name};#{a},path=excerpt"), to

    render_async(va, 5_000)
    # The pane `bp-desk-presence.js` focuses the field in.
    assert has_element?(
             va,
             ~s([data-pane-editing][data-pane="doc:#{a}"][data-desk-path="excerpt"])
           )
  end

  test "someone in a document but no field opens it at its top", c do
    %{conn: conn, base: base, a: a} = c
    va = open(person(conn, "a"), base)
    _vb = open(second(), "#{base};#{a}")

    assert eventually(fn -> has_element?(va, ~s(.who-row[phx-value-doc-id="#{a}"])) end)
    refute has_element?(va, ".who-row[phx-value-field]")

    render_click(row(va, a))
    assert String.ends_with?(assert_patch(va), ";#{@type_name};#{a}")
  end

  test "a field is kept only for the open document, and only as a path of its schema", c do
    %{conn: conn, base: base, a: a, b: b} = c
    vb = open(person(conn, "b"), "#{base};#{a}")

    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => "title"})
    assert own_meta(vb)[:field] == "title"

    # A send taken in another document, or that is no path, changes nothing.
    for bad <- [
          %{"doc" => b, "path" => "excerpt"},
          %{"doc" => a, "path" => String.duplicate("x", 257)},
          %{"doc" => a, "path" => "ex\ncerpt"},
          %{"doc" => a, "path" => ""},
          %{"doc" => a, "path" => "nope"},
          %{"doc" => a, "path" => %{"x" => 1}},
          %{"path" => "excerpt"}
        ] do
      render_hook(vb, "desk-presence-field", bad)
      assert own_meta(vb)[:field] == "title", inspect(bad)
    end

    # The meta holds the path as the schema prints it, never the text sent.
    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => "excerpt<b>x</b>"})
    assert own_meta(vb)[:field] == "excerpt"
    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => "title"})

    # The draft id names the same document.
    render_hook(vb, "desk-presence-field", %{"doc" => "drafts." <> a, "path" => "excerpt"})
    assert own_meta(vb)[:field] == "excerpt"

    # Focus out of the form: no field.
    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => nil})
    assert own_meta(vb)[:field] == nil
  end

  test "moving to another document leaves the field behind", c do
    %{conn: conn, base: base, a: a, b: b} = c
    vb = open(person(conn, "b"), "#{base};#{a}")

    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => "excerpt"})
    assert own_meta(vb)[:field] == "excerpt"

    render_patch(vb, "#{base};#{b}")
    render_async(vb, 5_000)
    assert own_meta(vb)[:doc_id] == b
    assert own_meta(vb)[:field] == nil
  end

  test "a link with a field opens its pane on it", %{conn: conn, base: base, a: a} do
    va = open(person(conn, "a"), "#{base};#{a},path=excerpt")
    assert has_element?(va, ~s([data-pane-editing][data-desk-path="excerpt"]))
    # The script that focuses it, and sends the field this tab is in.
    assert has_element?(va, ~s(#desk-panes[data-desk-presence*="bp-desk-presence.js"]))
  end

  # The editing pane's `data-desk-others` (`Desk.PresenceOthers`), decoded.
  defp others(view) do
    html = view |> element("[data-pane-editing]") |> render()

    case Regex.run(~r/data-desk-others="([^"]*)"/, html) do
      [_, raw] ->
        raw
        |> String.replace(["&quot;", "&#39;", "&lt;", "&gt;", "&amp;"], fn
          "&quot;" -> ~s(")
          "&#39;" -> "'"
          "&lt;" -> "<"
          "&gt;" -> ">"
          "&amp;" -> "&"
        end)
        |> Jason.decode!()

      nil ->
        []
    end
  end

  test "the others in the document reach the pane, each at their field, for the hints", c do
    %{conn: conn, base: base, a: a, b: b} = c
    va = open(person(conn, "a"), "#{base};#{a}")
    vb = open(second(), "#{base};#{a}")
    vc = open(person(BarkparkWeb.ConnCase.scoped_conn(), "c"), "#{base};#{b}")

    # The layer the script draws in, left alone by the patches.
    assert has_element?(
             va,
             ~s([data-pane-editing] [data-desk-presence-layer][phx-update="ignore"])
           )

    # Someone in the document but in no field: nothing to draw.
    assert eventually(fn -> has_element?(va, ~s(.who-row[phx-value-doc-id="#{a}"])) end)
    assert others(va) == []

    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => "excerpt"})
    # In another document, a field is not drawn here.
    render_hook(vc, "desk-presence-field", %{"doc" => b, "path" => "title"})

    assert eventually(fn -> others(va) != [] end), "B's field never reached A's pane"

    assert [%{"f" => "excerpt", "n" => name, "i" => initials, "c" => "#" <> _, "k" => key}] =
             others(va)

    assert is_binary(name) and is_binary(initials) and is_binary(key)
    refute key =~ "dpf-", "the key does not carry the account id"

    # Not oneself: B's own pane draws nobody (A is in no field).
    assert others(vb) == []

    # B leaves the field: gone from A's pane.
    render_hook(vb, "desk-presence-field", %{"doc" => a, "path" => nil})
    assert eventually(fn -> others(va) == [] end)
  end
end
