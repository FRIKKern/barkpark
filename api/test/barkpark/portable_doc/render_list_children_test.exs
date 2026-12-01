defmodule Barkpark.PortableDoc.RenderListChildrenTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  defp list_with(children),
    do: %{"type" => "list", "items" => [%{"text" => "Leadword", "children" => children}]}

  defp position(html, needle) do
    assert {at, _} = :binary.match(html, needle)
    at
  end

  @nested %{"type" => "list", "items" => ["Innerword"]}
  @paragraph %{"type" => "paragraph", "text" => "Held paragraph"}

  test "a list item's paragraph is drawn in article and email style" do
    for style <- [:article, :email] do
      html = Render.render_block(list_with([@nested, @paragraph]), %{style: style})
      assert position(html, "Leadword") < position(html, "Innerword")
      assert position(html, "Innerword") < position(html, "Held paragraph")
    end
  end

  test "a list item's child blocks draw in stored order" do
    for style <- [:article, :email] do
      html = Render.render_block(list_with([@paragraph, @nested]), %{style: style})
      assert position(html, "Held paragraph") < position(html, "Innerword")
    end
  end
end
