defmodule BarkparkWeb.Studio.DeskBackFocusHeaderTest do
  @moduledoc """
  Back from a field, a publish and a desk search hit ask the page to focus the
  document's header (`bp:focus-doc-header`, root layout). The listener took
  `.pane-header.editor-header`, which the desk hides (`Desk.Style`), so
  `focus()` did nothing and focus stayed on `<body>`. The desk's own document
  header is a focus target, and the listener takes the visible one.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @target ~s([data-pane-editing].dk-edit > .pane-header[tabindex="-1"][data-focus-doc-header])
  @root Path.expand("../../../../lib/barkpark_web/layouts/root.html.heex", __DIR__)
  @listen ~s{window.addEventListener("phx:bp:focus-doc-header"}

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "back_focus_#{n}"
    id = "back-focus-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Back focus",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Fjellet"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-back-focus-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-back-focus", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     path: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}"}
  end

  defp poll(view, fun, tries \\ 50) do
    render_async(view, 5_000)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && poll(view, fun, tries - 1)
    end
  end

  test "desk focus-doc-header target is visible and focusable", c do
    {:ok, view, _} = live(c.conn, c.path)
    assert poll(view, fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # The desk's document header can take focus.
    assert has_element?(view, @target)

    # The desk hides the form's header, never its own document header.
    css = BarkparkWeb.Studio.Desk.Style.sheet(%{}) |> rendered_to_string()
    assert css =~ ".dk .dk-edit .editor-panel[role=main] > .editor-header { visibility: hidden;"
    refute css =~ ~r/\.dk-(edit|doc) > \.pane-header \{[^}]*visibility: hidden/

    # The listener selects that header, and skips a header it cannot focus.
    [_, listener] = String.split(File.read!(@root), @listen, parts: 2)
    [listener | _] = String.split(listener, "\n    });\n", parts: 2)
    assert listener =~ ".dk-edit > .pane-header[data-focus-doc-header]"
    assert listener =~ ~s{getComputedStyle(h).visibility !== "hidden"}
  end
end
