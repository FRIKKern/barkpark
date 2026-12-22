defmodule Barkpark.Content.ValidationBlankImageTest do
  @moduledoc """
  task-55c5fa3274ae1182: an image that names no picture does not pass for a
  required one. A list keeps a row whose image was taken away (`_key`,
  `_type`), and an image field keeps the words written before one is chosen.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Validation

  @caption %{"name" => "caption", "type" => "string"}

  # A plain image, and one with fields of its own, which is walked another way.
  @images [%{"type" => "image"}, %{"type" => "image", "fields" => [@caption]}]

  @blank [
    nil,
    "",
    %{},
    %{"_key" => "k", "_type" => "image"},
    %{"_type" => "image", "alt" => "Words"},
    %{"url" => "", "assetId" => "", "alt" => "Words", "width" => 3},
    %{"_type" => "image", "asset" => %{"_type" => "reference"}},
    %{"_type" => "image", "asset" => %{"_type" => "reference", "_ref" => ""}, "hotspot" => %{}}
  ]

  @pictures [
    "/a.jpg",
    %{"url" => "/a.jpg"},
    %{"assetId" => "a"},
    %{"id" => "a", "url" => ""},
    %{"asset" => %{"_ref" => "image-a"}},
    # Written past the Studio: not known, so not called blank.
    %{"asset" => %{"url" => "/a.jpg"}},
    %{"src" => "/a.jpg"}
  ]

  defp errors(field, value) do
    schema = %{"name" => "t", "fields" => [Map.put(field, "name", "pic")]}
    inspect(Validation.validate(%{"pic" => value}, "T", schema))
  end

  defp required(image), do: Map.put(image, "validation", %{"required" => true})

  test "an image field and a list's row: blank without a picture, whatever is written on it" do
    for image <- @images, place <- [& &1, &%{"type" => "arrayOf", "of" => &1}] do
      field = image |> required() |> place.()
      in_place = if field["type"] == "arrayOf", do: &[&1], else: & &1

      for value <- @blank,
          do: assert(errors(field, in_place.(value)) =~ "Required", inspect(value))

      for value <- @pictures,
          do: refute(errors(field, in_place.(value)) =~ "Required", inspect(value))
    end
  end

  test "a declared caption alone is no picture; a declared field named as one still is" do
    [_, captioned] = @images
    assert errors(required(captioned), %{"_type" => "image", "caption" => "Words"}) =~ "Required"

    named = %{"type" => "image", "fields" => [%{"name" => "url", "type" => "string"}]}
    refute errors(required(named), %{"url" => "/a.jpg"}) =~ "Required"
  end

  # The row stays in the list when its image is taken away.
  test "an empty row of images that need an alt text needs none; an image, or words, do" do
    alt = %{"name" => "alt", "type" => "string", "validation" => %{"required" => true}}
    list = %{"type" => "arrayOf", "of" => %{"type" => "image", "fields" => [alt, @caption]}}

    for row <- [nil, %{"_key" => "k"}, %{"_key" => "k", "_type" => "image"}],
        do: refute(errors(list, [row]) =~ "Required", inspect(row))

    for row <- ["", %{"_key" => "k", "caption" => "Words"}, %{"_key" => "k", "url" => "/a.jpg"}],
        do: assert(errors(list, [row]) =~ "/pic/0/alt", inspect(row))
  end

  test "an image that is not required may be blank" do
    for image <- @images, value <- @blank, do: refute(errors(image, value) =~ "Required")
  end
end
