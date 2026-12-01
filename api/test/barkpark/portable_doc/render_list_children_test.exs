defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader (article) and the
  # email view draw every one of them, in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp item_list(children) do
    %{"type" => "list", "items" => [%{"text" => "Item", "children" => children}]}
  end

  test "a list item's paragraph is drawn in article and email style" do
    nested = %{"type" => "list", "items" => [[%{"type" => "text", "value" => "Nested"}]]}
    held = %{"type" => "paragraph", "text" => "Held"}

    for style <- [:article, :email] do
      html = Render.render_block(item_list([nested, held]), %{style: style})
      assert html =~ "Item"
      assert html =~ "Nested"
      assert html =~ "Held"
      assert :binary.match(html, "Nested") < :binary.match(html, "Held")

      html = Render.render_block(item_list([held, nested]), %{style: style})
      assert :binary.match(html, "Held") < :binary.match(html, "Nested")
    end
  end
end
