defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader (article) and the
  # email view draw every one of them in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Render, Validate}

  @too_deep "Nested too deep to show"

  defp list_with_children(children) do
    %{"type" => "list", "items" => [%{"text" => "parent", "children" => children}]}
  end

  test "a list item's paragraph is drawn in article and email style" do
    block =
      list_with_children([
        %{"type" => "paragraph", "text" => "first para"},
        %{"type" => "list", "items" => ["nested item"]},
        %{"type" => "paragraph", "text" => "last para"}
      ])

    for style <- [:article, :email] do
      html = Render.render_block(block, %{style: style})

      positions =
        for word <- ["parent", "first para", "nested item", "last para"] do
          match = :binary.match(html, word)
          assert match != :nomatch, "#{style}: #{word} missing"
          elem(match, 0)
        end

      assert positions == Enum.sort(positions), "#{style}: not in stored order"
    end
  end

  test "a block past the depth limit inside a list item still shows the notice" do
    nest = fn nest, n ->
      if n == 0,
        do: %{"type" => "paragraph", "text" => "leaf"},
        else: list_with_children([nest.(nest, n - 1)])
    end

    deepest = nest.(nest, Validate.max_depth())

    for style <- [:article, :email] do
      html = Render.render_block(deepest, %{style: style})
      assert html =~ @too_deep
      refute html =~ "leaf"
    end
  end
end
