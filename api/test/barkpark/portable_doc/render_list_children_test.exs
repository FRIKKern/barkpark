defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader and the email view
  # draw every one of them in stored order, not only the nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  @list %{
    "type" => "list",
    "items" => [
      %{
        "text" => "Item",
        "children" => [
          %{"type" => "list", "items" => ["Nested point"]},
          %{"type" => "paragraph", "text" => "Held paragraph"}
        ]
      }
    ]
  }

  test "a list item's paragraph is drawn in article and email style" do
    for style <- [:article, :email] do
      html = Render.render_block(@list, %{style: style})
      assert html =~ "Item"
      assert html =~ "Nested point"
      assert html =~ "Held paragraph"

      {nested, _} = :binary.match(html, "Nested point")
      {para, _} = :binary.match(html, "Held paragraph")
      assert nested < para, "#{style}: blocks drawn out of stored order"
    end
  end
end
