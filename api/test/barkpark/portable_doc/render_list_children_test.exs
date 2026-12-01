defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader (article style) and
  # the email view draw every one of them in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Render, Validate}

  defp paragraph(text), do: %{"type" => "paragraph", "text" => text}
  defp list(items), do: %{"type" => "list", "items" => items}

  defp position(html, word) do
    case :binary.match(html, word) do
      {at, _} -> at
      :nomatch -> flunk("#{inspect(word)} is not drawn in:\n#{html}")
    end
  end

  test "a list item's paragraph is drawn in article and email style" do
    item = %{
      "text" => "Item words",
      "children" => [
        paragraph("Paragraph before"),
        list(["Nested point"]),
        paragraph("Paragraph after")
      ]
    }

    for style <- [:article, :email] do
      html = Render.render_block(list([item]), %{style: style})

      words = ["Item words", "Paragraph before", "Nested point", "Paragraph after"]
      order = Enum.map(words, &position(html, &1))
      assert order == Enum.sort(order), "#{style}: children are not in stored order"
    end
  end

  test "a block past the depth limit inside a list item still shows the notice" do
    deepest =
      Enum.reduce(1..Validate.max_depth(), paragraph("leaf"), fn _, inner ->
        list([%{"text" => "level", "children" => [inner]}])
      end)

    for style <- [:article, :email] do
      html = Render.render_block(deepest, %{style: style})
      assert html =~ "Nested too deep to show"
      refute html =~ "leaf"
    end
  end
end
