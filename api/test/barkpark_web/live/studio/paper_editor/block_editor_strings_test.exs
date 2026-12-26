defmodule BarkparkWeb.Studio.PaperEditor.BlockEditorStringsTest do
  @moduledoc """
  An editor of one block (`<bp-paper-editor>`) reads its words from its own
  wrapper: on a page with no canvas nothing else sends them. Each of the three
  wrappers (a rich body, a Card's body, a Table) carries the canvas's map, in
  the viewer's Studio language.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Studio.StudioLive.Components.PaperEditor
  alias BarkparkWeb.StudioLocale

  @wrapper "[phx-hook='BarkparkPaperEditor']"
  @source Path.expand(
            "../../../../../lib/barkpark_web/live/studio/studio_live/components/paper_editor.ex",
            __DIR__
          )

  @blocks %{
    "paper-block-editor-wc" => %{
      "id" => "body",
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Made-up words"}]
    },
    "paper-card-body-editor" => %{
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
    },
    "paper-table-contextual-editor" => %{
      "id" => "table",
      "type" => "table",
      "rows" => [[[%{"type" => "text", "value" => "Tea"}]]]
    }
  }

  for {locale, menu} <- [{"nb_NO", "Sett inn blokk"}, {"en", "Insert block"}],
      test_id <- Map.keys(@blocks) do
    test "#{test_id} sends the words in #{locale}" do
      Gettext.with_locale(BarkparkWeb.Gettext, unquote(locale), fn ->
        wrapper =
          @blocks
          |> Map.fetch!(unquote(test_id))
          |> render_editor()
          |> LazyHTML.query("[data-test-id='#{unquote(test_id)}']#{@wrapper}")

        assert [strings] = LazyHTML.attribute(wrapper, "data-strings")
        strings = Jason.decode!(strings)
        assert strings == Jason.decode!(StudioLocale.component_strings(:paper_canvas))
        assert strings["Insert block"] == unquote(menu)
      end)
    end
  end

  test "no other wrapper mounts the editor without its words" do
    source = File.read!(@source)
    mounts = Regex.scan(~r/phx-hook="BarkparkPaperEditor"[^>]*>/, source)
    assert length(mounts) == map_size(@blocks)

    for [mount] <- mounts do
      assert mount =~ "data-strings={BarkparkWeb.StudioLocale.component_strings(:paper_canvas)}"
    end
  end

  defp render_editor(block) do
    render_component(&PaperEditor.paper_block_editor/1,
      slug: "block-editor-strings",
      blocks: [block],
      paper_rev: 1
    )
    |> LazyHTML.from_fragment()
  end
end
