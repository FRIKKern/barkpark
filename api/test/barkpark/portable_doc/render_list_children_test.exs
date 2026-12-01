defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item's child blocks draw in stored order in the reader (article) and
  # the email view: a nested list and a paragraph alike. A paragraph there was
  # stored and silently dropped before.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp list_with_children(children) do
    %{
      "type" => "list",
      "items" => [%{"text" => "Parent words", "children" => children}]
    }
  end

  defp nested_list, do: %{"type" => "list", "items" => ["Nested words"]}
  defp paragraph(text), do: %{"type" => "paragraph", "text" => text}

  defp position(html, word) do
    case :binary.match(html, word) do
      {at, _} -> at
      :nomatch -> flunk("#{inspect(word)} is not drawn")
    end
  end

  test "a list item's paragraph is drawn in article and email style" do
    block = list_with_children([nested_list(), paragraph("Paragraph words")])

    for style <- [:article, :email] do
      html = Render.render_block(block, %{style: style})

      assert position(html, "Parent words") < position(html, "Nested words")
      assert position(html, "Nested words") < position(html, "Paragraph words")
    end
  end

  test "a paragraph stored before the nested list draws before it" do
    block = list_with_children([paragraph("Paragraph words"), nested_list()])

    for style <- [:article, :email] do
      html = Render.render_block(block, %{style: style})
      assert position(html, "Paragraph words") < position(html, "Nested words")
    end
  end
end
