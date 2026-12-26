defmodule BarkparkWeb.Studio.PaperEditor.BlockEditorStringsTest do
  @moduledoc """
  A canvas (`<bp-paper-canvas>`) and an editor of one block (`<bp-paper-editor>`)
  read their words from the nearest element above them that carries them. The
  paper editor's outer element sends the canvas's map once, in the viewer's
  Studio language, for every canvas and every such editor on the page.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias BarkparkWeb.Studio.StudioLive.Components.PaperEditor
  alias BarkparkWeb.StudioLocale
  alias Phoenix.LiveView.Rendered

  @outer "#paper-editor-block-editor-strings"
  @wrapper "[phx-hook='BarkparkPaperEditor']"
  @canvas "[data-test-id='paper-canvas-run']"

  @body %{
    "id" => "body",
    "type" => "paragraph",
    "content" => [%{"type" => "text", "value" => "Made-up words"}]
  }
  @card %{
    "id" => "card",
    "type" => "card",
    "slots" => %{
      "title" => [%{"type" => "heading", "level" => 3, "text" => "Tea"}],
      "body" => [
        %{
          "id" => "card-body",
          "type" => "paragraph",
          "content" => [%{"type" => "text", "value" => "Made-up words"}]
        }
      ]
    }
  }
  @table %{
    "id" => "table",
    "type" => "table",
    "rows" => [[[%{"type" => "text", "value" => "Tea"}]]]
  }
  @section %{
    "id" => "section",
    "type" => "section",
    "layout" => %{"kind" => "grid", "tracks" => 2},
    "blocks" => [Map.put(@table, "id", "section-table")]
  }

  for {locale, menu} <- [{"nb_NO", "Sett inn blokk"}, {"en", "Insert block"}] do
    test "each of the three wrappers stands under the words in #{locale}, sent once" do
      Gettext.with_locale(BarkparkWeb.Gettext, unquote(locale), fn ->
        tree = render_editor([@body, @card, @table], false)

        for test_id <-
              ~w(paper-block-editor-wc paper-card-body-editor paper-table-contextual-editor) do
          wrapper = "[data-test-id='#{test_id}']#{@wrapper}"

          assert Enum.count(LazyHTML.query(tree, "#{@outer}[data-strings] #{wrapper}")) == 1,
                 "#{test_id} has no words above it"

          assert Enum.empty?(LazyHTML.query(tree, "#{wrapper}[data-strings]"))
        end

        assert [strings] = maps(tree)
        assert strings["Insert block"] == unquote(menu)
      end)
    end
  end

  test "a page with canvases and editors of one block sends the words once" do
    tree = render_editor([@body, @table, Map.put(@body, "id", "after"), @section], true)
    canvases = tree |> LazyHTML.query(@canvas) |> Enum.count()

    assert canvases >= 2
    assert length(maps(tree)) == 1
    assert Enum.count(LazyHTML.query(tree, "#{@outer}[data-strings] #{@canvas}")) == canvases

    wrappers = tree |> LazyHTML.query(@wrapper) |> Enum.count()
    assert wrappers == 2
    assert Enum.count(LazyHTML.query(tree, "#{@outer}[data-strings] #{@wrapper}")) == wrappers
  end

  test "three canvases share one map, and each stands under the element that has it" do
    tree =
      render_editor(
        [
          @body,
          @table,
          Map.put(@body, "id", "second"),
          Map.put(@table, "id", "second-table"),
          Map.put(@body, "id", "third")
        ],
        true
      )

    assert Enum.count(LazyHTML.query(tree, @canvas)) == 3
    assert length(maps(tree)) == 1
    assert Enum.count(LazyHTML.query(tree, "#{@outer}[data-strings] #{@canvas}")) == 3

    # Nothing between the outer element and a canvas has words of its own: a
    # canvas would read those instead.
    assert Enum.empty?(LazyHTML.query(tree, "#{@canvas}[data-strings]"))
    assert Enum.empty?(LazyHTML.query(tree, "#{@outer} [data-strings] #{@canvas}"))
  end

  test "a change to the blocks does not send the words again" do
    assigns = %{blocks: [@body], __changed__: %{blocks: true}}

    page = ~H"""
    <PaperEditor.paper_block_editor slug="block-editor-strings" blocks={@blocks} />
    """

    assert [%Rendered{} = editor] = page.dynamic.(true)

    # The outer element's own values; what is nested below it is a struct.
    own = fn track_changes? ->
      track_changes?
      |> editor.dynamic.()
      |> Enum.filter(&(is_binary(&1) or is_list(&1)))
      |> IO.iodata_to_binary()
    end

    assert own.(false) =~ "&quot;Insert block&quot;"
    refute own.(true) =~ "&quot;Insert block&quot;"
  end

  # Every copy of the canvas's map on the page; a picker's data-strings is another map.
  defp maps(tree) do
    sent = Jason.decode!(StudioLocale.component_strings(:paper_canvas))

    tree
    |> LazyHTML.query("[data-strings]")
    |> LazyHTML.attribute("data-strings")
    |> Enum.map(&Jason.decode!/1)
    |> Enum.filter(&(&1 == sent))
  end

  defp render_editor(blocks, canvas?) do
    render_component(&PaperEditor.paper_block_editor/1,
      slug: "block-editor-strings",
      blocks: blocks,
      canvas_eligible: canvas?,
      paper_rev: 1
    )
    |> LazyHTML.from_fragment()
  end
end
