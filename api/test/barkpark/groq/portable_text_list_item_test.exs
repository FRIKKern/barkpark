defmodule Barkpark.Groq.PortableTextListItemTest do
  @moduledoc """
  Search text (`pt::text` over a richText Paper, `PortableText.doc_text/1`)
  holds what the reader shows of a list item, not a `text` it does not show:
  an item with words in `content` keeps its `text` out of search, as the
  reader keeps it off the page (task-0b448ea0847a6b4f). An item with empty
  `content` reads its `text`, and nested list items count at any depth.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Groq.PortableText

  @golden Path.expand(
            "../../../priv/portable_doc/goldens/nested-list-carriers.json",
            __DIR__
          )

  test "search text does not read a text the reader does not show" do
    blocks = @golden |> File.read!() |> Jason.decode!() |> Map.fetch!("blocks")
    [%{"items" => [plan | _]}] = blocks
    assert plan["text"] == "Inactive parent fallback"

    search = PortableText.doc_text(blocks)

    assert search =~ "Plan"
    refute search =~ "Inactive"
  end

  test "search text holds the text of an item whose content is empty" do
    blocks = [
      %{
        "type" => "list",
        "items" => [
          %{"content" => [], "text" => "Empty content"},
          %{"text" => "No content"}
        ]
      }
    ]

    assert PortableText.doc_text(blocks) == "Empty content\n\nNo content"
  end

  test "search text holds nested list items at any depth" do
    blocks = [
      %{
        "type" => "list",
        "items" => [
          %{
            "content" => [%{"type" => "text", "value" => "One"}],
            "children" => [
              %{
                "type" => "ordered-list",
                "items" => [
                  %{
                    "text" => "Two",
                    "children" => [%{"type" => "list", "items" => ["Three"]}]
                  }
                ]
              }
            ]
          },
          "Four"
        ]
      }
    ]

    assert PortableText.doc_text(blocks) == "One\n\nTwo\n\nThree\n\nFour"

    golden = @golden |> File.read!() |> Jason.decode!() |> Map.fetch!("blocks")

    assert PortableText.doc_text(golden) ==
             Enum.join(
               ~w(Plan Build Verify Ship) ++ ["Flat sibling", "Fallback parent", "Alias child"],
               "\n\n"
             )
  end
end
