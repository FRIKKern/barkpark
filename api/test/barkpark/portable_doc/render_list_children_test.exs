defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader (article) and the
  # email view draw every one of them, in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Render, Validate}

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

  # #27774: every block kind a list item can hold is drawn under the item, in
  # stored order, after the item's own text.
  test "a list item's heading, callout and code block are drawn under it, in order" do
    item = %{
      "text" => "item text",
      "children" => [
        %{"type" => "paragraph", "text" => "held paragraph"},
        %{"type" => "heading", "level" => 3, "text" => "held heading"},
        %{"type" => "callout", "tone" => "info", "text" => "held callout"},
        %{"type" => "code", "code" => "held_code()"},
        %{"type" => "list", "items" => ["nested item"]}
      ]
    }

    order = [
      "item text",
      "held paragraph",
      "held heading",
      "held callout",
      "held_code()",
      "nested item"
    ]

    for style <- [:article, :email] do
      html = Render.render_block(%{"type" => "list", "items" => [item]}, %{style: style})
      at = Enum.map(order, &at(html, &1))
      assert at == Enum.sort(at), "#{style}: #{inspect(Enum.zip(order, at))}"
    end
  end

  # #27774: a list nested past the depth limit is cut, and the notice stands in
  # its place exactly once.
  test "a list nested past the depth limit shows the notice exactly once" do
    deep =
      Enum.reduce(1..Validate.max_depth(), %{"type" => "list", "items" => ["leaf"]}, fn _,
                                                                                        inner ->
        %{"type" => "list", "items" => [%{"text" => "level", "children" => [inner]}]}
      end)

    for style <- [:article, :email] do
      html = Render.render_block(deep, %{style: style})
      assert length(String.split(html, "Nested too deep to show")) == 2
      refute html =~ "leaf"
    end
  end
end
