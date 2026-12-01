defmodule Barkpark.PortableDoc.Render.RenderListChildrenTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp para(text), do: %{"type" => "paragraph", "text" => text}
  defp list(items), do: %{"type" => "list", "items" => items}

  defp position!(html, word) do
    case :binary.match(html, word) do
      {at, _} -> at
      :nomatch -> flunk("#{inspect(word)} is not drawn in #{html}")
    end
  end

  test "a list item's paragraph is drawn in article and email style" do
    block =
      list([
        %{"text" => "First parent", "children" => [list(["Nested one"]), para("Para after")]},
        %{"text" => "Second parent", "children" => [para("Para before"), list(["Nested two"])]}
      ])

    for style <- [:article, :email] do
      html = Render.render_block(block, %{style: style})

      assert position!(html, "First parent") < position!(html, "Nested one")
      assert position!(html, "Nested one") < position!(html, "Para after")
      assert position!(html, "Para after") < position!(html, "Second parent")
      assert position!(html, "Second parent") < position!(html, "Para before")
      assert position!(html, "Para before") < position!(html, "Nested two")
    end
  end
end
