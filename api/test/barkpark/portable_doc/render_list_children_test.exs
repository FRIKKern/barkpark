defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  # A list item may hold blocks under its text. The reader (article) and the
  # email view draw every one of them, in stored order, not only nested lists.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp text(value), do: [%{"type" => "text", "value" => value}]

  defp paragraph(value), do: %{"type" => "paragraph", "content" => text(value)}

  defp nested_list(value), do: %{"type" => "list", "ordered" => false, "items" => [text(value)]}

  defp list_with(children) do
    %{
      "type" => "list",
      "ordered" => false,
      "items" => [%{"content" => text("item text"), "children" => children}]
    }
  end

  defp position(html, needle) do
    case :binary.match(html, needle) do
      {at, _} -> at
      :nomatch -> flunk("#{inspect(needle)} is not drawn in:\n#{html}")
    end
  end

  for style <- [:article, :email] do
    @style style

    test "a list item's paragraph is drawn in #{style} style" do
      html =
        list_with([nested_list("nested word"), paragraph("after word")])
        |> Render.render_block(%{style: @style})

      assert position(html, "item text") < position(html, "nested word")
      assert position(html, "nested word") < position(html, "after word")
    end

    test "a paragraph before a nested list keeps its stored order in #{style} style" do
      html =
        list_with([paragraph("before word"), nested_list("nested word")])
        |> Render.render_block(%{style: @style})

      assert position(html, "before word") < position(html, "nested word")
    end
  end
end
