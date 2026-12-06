defmodule BarkparkWeb.Studio.DeskFieldDiffSectionTest do
  @moduledoc """
  Review changes on a PortableDoc section: a section keeps its heading and
  paragraphs in `blocks`, so an edit to an inner paragraph shows its words.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.Desk.FieldDiff

  defp section(paragraph) do
    %{
      "type" => "section",
      "id" => "s1",
      "blocks" => [
        %{
          "type" => "heading",
          "level" => 2,
          "id" => "h1",
          "content" => [%{"type" => "text", "value" => "Intro"}]
        },
        %{
          "type" => "paragraph",
          "id" => "p1",
          "content" => [%{"type" => "text", "value" => paragraph}]
        }
      ]
    }
  end

  test "block_text/1 of a section includes its heading and paragraph text" do
    assert FieldDiff.block_text(section("The old words")) == "Intro\nThe old words"
  end

  test "an edit inside a section is a change with the removed and added words" do
    assert [%{kind: :changed, segments: segments}] =
             FieldDiff.blocks_diff([section("The old words")], [section("The new words")])

    removed = for {:removed, t} <- segments, do: t
    added = for {:added, t} <- segments, do: t

    assert Enum.join(removed) =~ "old"
    assert Enum.join(added) =~ "new"
    refute Enum.join(removed) =~ "new"
  end
end
