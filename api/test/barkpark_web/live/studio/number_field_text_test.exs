defmodule BarkparkWeb.Studio.NumberFieldTextTest do
  @moduledoc """
  Text typed in a `number` field is not stored (task-10e123c846032ec6).

  Typing "abc" in a number field stored the string "abc" in the draft, the
  footer said "Saved", and nothing marked the field. Publish refused it, the
  save did not.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"

  setup %{conn: conn} = context do
    n = System.unique_integer([:positive])
    type = "num_text_#{n}"
    doc_id = "num-text-#{n}"
    number = %{"name" => "n", "title" => "N", "type" => "number"}
    label = %{"name" => "label", "title" => "Label", "type" => "string"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Number text",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "count", "title" => "Count", "type" => "number"},
            %{"name" => "note", "title" => "Note", "type" => "string"},
            %{
              "name" => "meta",
              "title" => "Meta",
              "type" => "composite",
              "fields" => [number, label]
            },
            %{
              "name" => "rows",
              "title" => "Rows",
              "type" => "arrayOf",
              "of" => %{"type" => "composite", "fields" => [number, label]}
            }
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Fixture",
          "content" => %{
            "count" => Map.get(context, :count, 5),
            "note" => "N",
            "meta" => %{"n" => 1, "label" => "M"},
            "rows" => [%{"_key" => "a", "n" => 1, "label" => "R"}]
          }
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "num-text-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "num-text", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"
    {:ok, conn: conn, base: base, type: type, doc_id: doc_id}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}/#{c.doc_id}")
    view
  end

  defp open_desk(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/_desk/#{c.type};#{c.doc_id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp shown(view, name) do
    html = view |> element(~s(#editor-form input[name="doc[#{name}]"])) |> render()

    case Regex.run(~r/value="([^"]*)"/, html) do
      [_, value] -> value
      nil -> ""
    end
  end

  # The top-level inputs as the page shows them, with one changed.
  defp doc_form(view, changes),
    do: ~w(title count note) |> Map.new(&{&1, shown(view, &1)}) |> Map.merge(changes)

  defp change(view, name, value) do
    EditorPost.change(view, %{
      "_target" => ["doc", name],
      "doc" => doc_form(view, %{name => value})
    })
  end

  defp stored(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.doc_id, @dataset)
    Map.put(doc.content || %{}, "title", doc.title)
  end

  defp strip(html), do: html |> String.replace(~r/<[^>]+>/, "") |> String.trim()
  defp status(view), do: view |> element("#editor-form .save-status") |> render() |> strip()

  defp mark(view, name) do
    field = ~s|#editor-form .editor-field:has(input[name="doc[#{name}]"])|

    if has_element?(view, "#{field} .field-errors"),
      do: view |> element("#{field} .field-errors") |> render() |> strip(),
      else: nil
  end

  test "text in a number field is not stored, and the field says so", c do
    view = open(c)
    change(view, "count", "abc")

    assert stored(c)["count"] === 5
    assert shown(view, "count") == "abc"
    assert mark(view, "count") =~ "Not saved: Must be a number"
    assert status(view) == "Not saved: Count"
  end

  test "the other fields still save, and a number typed over the text saves", c do
    view = open(c)
    change(view, "count", "abc")
    change(view, "note", "N2")

    assert %{"count" => 5, "note" => "N2"} = stored(c)
    assert shown(view, "count") == "abc"
    assert status(view) == "Not saved: Count"

    change(view, "count", "7.5")

    assert stored(c)["count"] === 7.5
    assert mark(view, "count") == nil
    assert status(view) == "Saved"
  end

  test "an unfinished number stays on the page with no mark on the field", c do
    view = open(c)

    for text <- ["-", "1.", "1e"] do
      change(view, "count", text)

      assert stored(c)["count"] === 5
      assert shown(view, "count") == text
      assert mark(view, "count") == nil
      # Not stored, so the page does not say it is.
      assert status(view) == "Not saved: Count"
    end

    change(view, "count", "1e3")
    # The number, not its type: jsonb hands a float written as 1.0e3 back as 1000.
    assert stored(c)["count"] == 1000
    assert status(view) == "Saved"
  end

  test "an emptied field is cleared, also after text in it", c do
    view = open(c)
    change(view, "count", "abc")
    change(view, "count", "")

    assert stored(c)["count"] in [nil, ""]
    assert shown(view, "count") == ""
    assert mark(view, "count") == nil
    assert status(view) == "Saved"
  end

  @tag count: "old text"
  test "text stored earlier opens, is kept, and does not stop another field", c do
    view = open(c)
    assert shown(view, "count") == "old text"

    change(view, "note", "N2")
    assert %{"count" => "old text", "note" => "N2"} = stored(c)
    assert status(view) == "Saved"

    change(view, "count", "8")
    assert stored(c)["count"] === 8
  end

  test "the Save button saves the rest and keeps the text on the page", c do
    view = open(c)
    EditorPost.submit(view, %{"doc" => doc_form(view, %{"count" => "abc", "note" => "N2"})})

    assert %{"count" => 5, "note" => "N2"} = stored(c)
    assert shown(view, "count") == "abc"
    assert mark(view, "count") =~ "Not saved: Must be a number"
    assert status(view) == "Not saved: Count"
  end

  test "a number inside an object: only the text waits, its siblings save", c do
    view = open(c)

    typed = fn target, meta ->
      EditorPost.change(
        view,
        Map.merge(%{"_target" => [target], "doc" => doc_form(view, %{})}, meta)
      )
    end

    typed.("doc[meta].n", %{"doc[meta].n" => "abc", "doc[meta].label" => "M"})
    assert stored(c)["meta"] == %{"n" => 1, "label" => "M"}
    assert status(view) == "Not saved: Meta"

    typed.("doc[meta].label", %{"doc[meta].n" => "abc", "doc[meta].label" => "M2"})
    assert stored(c)["meta"] == %{"n" => 1, "label" => "M2"}
    assert status(view) == "Not saved: Meta"
    form = :sys.get_state(view.pid).socket.assigns.editor_form
    assert %{"n" => "abc", "label" => "M2"} = form["meta"]

    change(view, "note", "N2")
    assert stored(c)["note"] == "N2"
    assert status(view) == "Not saved: Meta"

    typed.("doc[meta].n", %{"doc[meta].n" => "2", "doc[meta].label" => "M2"})
    assert stored(c)["meta"]["n"] === 2
    assert stored(c)["meta"]["label"] == "M2"
    assert status(view) == "Saved"
  end

  test "a number inside a list: the list waits, and saves whole once it is fixed", c do
    view = open(c)

    typed = fn target, n, label ->
      EditorPost.change(view, %{
        "_target" => [target],
        "doc" => doc_form(view, %{}),
        "doc[rows][0]._key" => "a",
        "doc[rows][0].n" => n,
        "doc[rows][0].label" => label
      })
    end

    typed.("doc[rows][0].n", "abc", "R")
    typed.("doc[rows][0].label", "abc", "R2")

    assert stored(c)["rows"] == [%{"_key" => "a", "n" => 1, "label" => "R"}]
    assert status(view) == "Not saved: Rows"
    form = :sys.get_state(view.pid).socket.assigns.editor_form
    assert [%{"n" => "abc", "label" => "R2"}] = form["rows"]

    typed.("doc[rows][0].n", "2", "R2")
    assert [%{"_key" => "a", "n" => 2, "label" => "R2"}] = stored(c)["rows"]
    assert status(view) == "Saved"
  end

  test "the desk: the footer names the field and the tab-close guard asks", c do
    view = open_desk(c)
    change(view, "count", "abc")
    render_async(view, 5_000)

    assert stored(c)["count"] === 5
    assert shown(view, "count") == "abc"
    assert mark(view, "count") =~ "Not saved: Must be a number"

    footer = ~s([data-pane-editing] .dk-edit-footer [data-desk-footer-status])

    assert eventually(fn ->
             view |> element(footer) |> render() |> strip() == "Not saved: Count"
           end)

    assert has_element?(view, ~s([data-pane-editing][data-desk-save="Save failed"]))
  end
end
