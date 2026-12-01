defmodule BarkparkWeb.Studio.DeskBackFocusHeaderTest do
  @moduledoc """
  The root layout's `bp:focus-doc-header` listener (Back from a field, a desk
  search hit, a publish) focused `.pane-header.editor-header`. The desk keeps
  that header in the page but hides it (`Desk.Style`), so `focus()` did
  nothing and focus stayed on the page body. The desk's own document header
  is the target now; the old Studio keeps its editor header.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @target ~s(section.dk-doc[data-pane-editing] > .pane-header[data-focus-doc-header][tabindex="-1"])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "bf_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Back #{type}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "bf-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Here"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    raw = "desk-back-focus-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "desk-back-focus",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, type: type, id: id}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  test "desk focus-doc-header target is visible and focusable", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{c.id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # The desk's own document header carries the mark and takes focus, and
    # nothing inside the hidden editor header does.
    assert has_element?(view, @target)
    refute has_element?(view, ".editor-header[data-focus-doc-header]")
    refute has_element?(view, ".editor-panel [data-focus-doc-header]")

    # The desk draws that header; it hides only the editor panel's.
    css = rendered_to_string(BarkparkWeb.Studio.Desk.Style.sheet(%{}))
    assert css =~ ".dk .dk-doc > .pane-header { flex: none;"
    refute css =~ ~r/\.dk-doc > \.pane-header \{[^}]*visibility: hidden/

    # The listener asks for the mark first, then the old Studio's header.
    root_path = Path.expand("../../../../lib/barkpark_web/layouts/root.html.heex", __DIR__)
    marker = ~s{window.addEventListener("phx:bp:focus-doc-header"}
    [_, listener] = String.split(File.read!(root_path), marker, parts: 2)

    assert listener =~
             ~s{document.querySelector("[data-focus-doc-header]") || document.querySelector(".pane-header.editor-header")}
  end

  # Control: the old Studio has no desk header, so the listener keeps
  # focusing its editor header.
  test "the old Studio keeps its editor header as the target", c do
    {:ok, view, html} =
      live(c.conn, String.replace(c.base, "/_desk", "") <> "/#{c.type}/#{c.id}")

    assert html =~ ~r/<div[^>]*class="pane-header editor-header"[^>]*tabindex="-1"/
    refute has_element?(view, "[data-focus-doc-header]")
  end
end
