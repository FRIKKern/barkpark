defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its own text. The reader (article) and the
  # email view draw every one of them in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp text(value), do: [%{"type" => "text", "value" => value}]

  defp list_with_item_blocks do
    %{
      "type" => "list",
      "items" => [
        %{
          "text" => "Top item",
          "children" => [
            %{"type" => "paragraph", "content" => text("Before the sublist")},
            %{"type" => "list", "items" => [text("Nested point")]},
            %{"type" => "paragraph", "content" => text("After the sublist")}
          ]
        }
      ]
    }
  end

  test "a list item's paragraph is drawn in article and email style" do
    for style <- [:article, :email] do
      html = Render.render_block(list_with_item_blocks(), %{style: style})

      positions =
        for word <- ["Top item", "Before the sublist", "Nested point", "After the sublist"] do
          case :binary.match(html, word) do
            {at, _} -> at
            :nomatch -> flunk("#{style}: #{inspect(word)} is not drawn in #{html}")
          end
        end

      assert positions == Enum.sort(positions), "#{style}: blocks out of stored order"
    end
  end
end
