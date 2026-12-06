defmodule BarkparkWeb.Studio.DeskDatetimeTextTest do
  @moduledoc """
  J31 (WP4): a date-time in the desk is the TanStack Studio's text box
  (`Fields.DeskDatetime`), not the browser's datetime-local.

    * The box is a text input named by the field, in a `phx-update="ignore"`
      part; the form posts only the hidden ISO instant, stored as posted.
    * An alert under the box is there, hidden, for a typo
      (`bp-datetime-field.js`'s text mode fills it).
    * A stored value the box cannot show (epoch ms) is kept on an edit
      elsewhere and on Save; another editor's date survives this page's next
      edit elsewhere.
    * The old Studio keeps its datetime-local.

  Rebuilt from #27657 (codelist-builder, never merged) on today's main.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @desk_form "[data-pane-editing] #editor-form"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "ddt_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dt #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "publishedAt", "title" => "Published at", "type" => "datetime"},
            %{"name" => "notes", "type" => "string"}
          ]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-ddt-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-ddt", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type}
  end

  defp doc!(c, content) do
    id = "ddt-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document(
        c.type,
        %{"doc_id" => id, "title" => "Post", "content" => Map.put(content, "notes", "0")},
        @dataset
      )

    id
  end

  defp open(c, :desk, id) do
    {:ok, view, _html} = live(c.conn, "#{c.root}/_desk/#{c.type};#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @desk_form) end)
    {view, @desk_form}
  end

  defp open(c, :studio, id) do
    {:ok, view, _html} = live(c.conn, "#{c.root}/#{c.type}/#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    {view, "#editor-form"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    doc.content || %{}
  end

  defp edit_notes(view, form, value) do
    view
    |> form(form, %{"doc" => %{"notes" => value}})
    |> render_change(%{"_target" => ["doc", "notes"]})
  end

  # The hook's write of the hidden input (a form helper refuses a hidden change).
  defp hook_post(view, form, name, value) do
    view |> form(form) |> render_change(%{"doc" => %{name => value}, "_target" => ["doc", name]})
  end

  defp save(view, form), do: view |> form(form) |> render_submit()

  test "desk: a date-time is a text box with a calendar button; the posted instant is stored, and an empty post clears it",
       c do
    id = doc!(c, %{"publishedAt" => "2026-09-06T09:00:00.000Z"})
    {view, form} = open(c, :desk, id)
    wrap = ~s(#{form} .datetime[phx-hook="BarkparkDatetimeField"])

    assert has_element?(view, ~s(#{wrap} input[type="hidden"][name="doc[publishedAt]"]))

    assert has_element?(
             view,
             ~s(#{wrap} [phx-update="ignore"] input[type="text"]#publishedAt[data-datetime-text][aria-label="Published at"])
           )

    assert has_element?(
             view,
             ~s(#{wrap} p.field-error[role="alert"][hidden][data-datetime-error])
           )

    assert has_element?(view, ~s(#{wrap}[data-strings]))
    refute has_element?(view, ~s(#{wrap} input[type="datetime-local"]))

    assert has_element?(
             view,
             ~s(#{wrap} [phx-update="ignore"] button[data-datetime-open][aria-label="Open calendar"][aria-expanded="false"])
           )

    assert has_element?(view, ~s(#{wrap}[data-picker-js$="/bp-desk-datepicker.js"]))

    hook_post(view, form, "publishedAt", "2026-09-07T09:00:00.000Z")
    assert stored(c, id)["publishedAt"] == "2026-09-07T09:00:00.000Z"

    edit_notes(view, form, "typed")
    assert stored(c, id)["publishedAt"] == "2026-09-07T09:00:00.000Z"

    hook_post(view, form, "publishedAt", "")
    refute Map.has_key?(stored(c, id), "publishedAt")
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: a date-time stored as epoch ms is kept on an edit and on Save, and a pick writes",
         c do
      id = doc!(c, %{"publishedAt" => 1_757_149_200_000})
      {view, form} = open(c, @surface, id)
      before = stored(c, id)

      edit_notes(view, form, "typed")
      assert stored(c, id) == Map.put(before, "notes", "typed")

      save(view, form)
      assert stored(c, id) == Map.put(before, "notes", "typed")

      hook_post(view, form, "publishedAt", "2026-09-07T09:00:00.000Z")
      assert stored(c, id)["publishedAt"] in ["2026-09-07T09:00:00.000Z", "2026-09-07T09:00:00Z"]
    end
  end

  test "desk: another editor's date survives this page's next edit elsewhere", c do
    id = doc!(c, %{"publishedAt" => "2026-09-06T09:00:00Z"})
    {view, form} = open(c, :desk, id)
    before = stored(c, id)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> id,
          "title" => "Post",
          "content" => Map.put(before, "publishedAt", "2026-10-10T08:10:00Z")
        },
        @dataset
      )

    render(view)
    edit_notes(view, form, "typed")

    assert stored(c, id)["publishedAt"] == "2026-10-10T08:10:00Z"
    assert stored(c, id)["notes"] == "typed"
  end

  test "studio: the old Studio keeps its datetime-local", c do
    id = doc!(c, %{"publishedAt" => "2026-09-06T09:00:00.000Z"})
    {view, _form} = open(c, :studio, id)

    assert has_element?(view, ~s(input[type="datetime-local"]))
    refute has_element?(view, ~s([data-datetime-text]))
  end
end
