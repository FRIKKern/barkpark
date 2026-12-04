defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader (article) and the
  # email view draw every one of them, in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp list do
    %{
      "type" => "list",
      "items" => [
        %{
          "text" => "item text",
          "children" => [
            %{"type" => "paragraph", "text" => "held paragraph"},
            %{"type" => "list", "items" => ["nested item"]}
          ]
        }
      ]
    }
  end

  defp at(html, needle) do
    {at, _} = :binary.match(html, needle)
    at
  end

  test "a list item's paragraph is drawn in article and email style" do
    for style <- [:article, :email] do
      html = Render.render_block(list(), %{style: style})

      assert html =~ "item text"
      assert html =~ "held paragraph"
      assert html =~ "nested item"
      assert at(html, "item text") < at(html, "held paragraph")
      assert at(html, "held paragraph") < at(html, "nested item")
    end
  end
end
