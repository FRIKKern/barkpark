defmodule Barkpark.Content.EmptyImageRowsTest do
  @moduledoc """
  task-55c5fa3274ae1182: Remove leaves an image's row in the list, empty, and
  publish refuses it as it refuses an empty text or an empty reference
  (`EmptyListMembers`, owner ruling #47). The draft keeps it.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.EmptyListMembers

  @caption %{"name" => "caption", "type" => "string"}
  @image %{"type" => "image", "fields" => [@caption]}

  @empty [
    nil,
    "",
    %{"_key" => "k", "_type" => "image"},
    %{"_key" => "k", "_type" => "image", "caption" => "Words"},
    %{"url" => "", "assetId" => "", "alt" => "Words"}
  ]

  @images [
    "/a.jpg",
    %{"url" => "/a.jpg"},
    %{"_key" => "k", "_type" => "image", "asset" => %{"_ref" => "image-a"}},
    # Written past the Studio: not known, so not called empty.
    %{"src" => "/a.jpg"}
  ]

  defp found(of, rows) do
    list = %{"name" => "pics", "title" => "Pics", "type" => "arrayOf", "of" => of}
    box = %{"name" => "box", "title" => "Box", "type" => "composite", "fields" => [list]}
    content = %{"pics" => rows, "box" => %{"pics" => rows}}
    for f <- EmptyListMembers.findings(content, %{"fields" => [list, box]}), do: f.message
  end

  test "each row without a picture is named, at the top and in an object" do
    for of <- [@image, [@image]], empty <- @empty do
      assert found(of, ["/a.jpg", empty]) == [
               "Pics row 2 is empty, fill it in or remove it",
               "Box › Pics row 2 is empty, fill it in or remove it"
             ],
             inspect(empty)
    end
  end

  test "an image is not" do
    for of <- [@image, [@image], %{"type" => "image"}], do: assert(found(of, @images) == [])
  end
end
