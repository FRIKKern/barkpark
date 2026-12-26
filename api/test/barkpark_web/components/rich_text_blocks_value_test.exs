defmodule BarkparkWeb.Components.RichTextBlocksValueTest do
  @moduledoc """
  A plain richText field whose stored value is block content (a list), not an
  HTML string, renders read-only instead of crashing the editor.

  Stranger walk (2026-09-30): `bp make schema widget` → `bp schema apply` →
  `bp seed widget` stores `content` (richText) as Portable Text blocks; opening
  the document in Studio answered a 500 — `ArgumentError … lists in
  Phoenix.HTML and templates may only contain integers …` — because the
  HTML-string editor's `value` attribute got the list.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Components.FieldInputs

  @blocks [
    %{
      "_type" => "block",
      "_key" => "seedblk1",
      "style" => "normal",
      "markDefs" => [],
      "children" => [
        %{"_type" => "span", "_key" => "s1", "text" => "Hello blocks", "marks" => []}
      ]
    }
  ]

  defp render_rt(value) do
    render_component(&FieldInputs.input/1, %{
      field: %{"type" => "richText", "name" => "content"},
      editor_form: %{"content" => value}
    })
  end

  # Owner ruling #44: Portable Text is the canonical value, so the editor
  # opens it as HTML and the save turns the HTML back into blocks.
  test "a Portable Text value opens in the rich-text editor as HTML" do
    html = render_rt(@blocks)

    assert html =~ "<bp-rich-text-editor"
    assert html =~ ~s(name="doc[content]")
    assert html =~ "&lt;p&gt;Hello blocks&lt;/p&gt;"
    refute html =~ ~s(data-readonly-field="content")
  end

  test "a list that is not Portable Text still renders read-only" do
    html = render_rt([%{"type" => "paragraph", "text" => "x"}])
    assert html =~ ~s(data-readonly-field="content")
    refute html =~ ~s(name="doc[content]")
  end

  test "an HTML string still gets the rich-text editor, unchanged" do
    html = render_rt("<p>Hi</p>")

    assert html =~ "<bp-rich-text-editor"
    assert html =~ ~s(name="doc[content]")
  end

  # What a save stores when all the text is deleted (task-e3b226e2f1f90700).
  test "a text stored empty gets the editor, empty, and posts what reads as empty" do
    html = render_rt([])

    assert html =~ ~r/<bp-rich-text-editor[^>]* value=""/
    assert [_, posted] = Regex.run(~r/name="doc\[content\]" value="([^"]*)"/, html)

    assert Barkpark.Content.PortableText.from_html(
             String.replace(posted, "&lt;", "<")
             |> String.replace("&gt;", ">")
           ) == []

    refute html =~ "data-readonly-field"
  end

  for {what, name, more, admin} <- [
        {"block-editor blocks", "content", %{"format" => "portableDoc"}, true},
        {"a legacy body", "body", %{}, true},
        {"a legacy blocks", "blocks", %{}, true},
        {"a field this person may only read", "content", %{"readOnly" => true}, false},
        {"a field a rule has locked", "content", %{"readOnly" => true, "lockedByRule" => true},
         true}
      ] do
    test "stored empty, #{what}: no editor, and nothing is posted" do
      name = unquote(name)
      field = Map.merge(%{"type" => "richText", "name" => name}, unquote(Macro.escape(more)))

      html =
        render_component(&FieldInputs.input/1, %{
          field: field,
          editor_form: %{name => []},
          schema_admin: unquote(admin)
        })

      refute html =~ "<bp-rich-text-editor"
      refute html =~ ~s(name="doc[)
    end
  end

  test "stored empty in the block editor's own field: its canvas, no other editor" do
    html =
      render_component(&FieldInputs.input/1, %{
        field: %{"type" => "richText", "name" => "content", "editor" => "blocks"},
        editor_form: %{"content" => []}
      })

    assert html =~ "<bp-paper-canvas"
    refute html =~ "<bp-rich-text-editor"
  end

  test "an absent value gets the editor, empty" do
    html =
      render_component(&FieldInputs.input/1, %{
        field: %{"type" => "richText", "name" => "content"},
        editor_form: %{}
      })

    assert html =~ "<bp-rich-text-editor"
  end
end
