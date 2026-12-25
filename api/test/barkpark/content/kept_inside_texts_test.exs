defmodule Barkpark.Content.KeptInsideTextsTest do
  @moduledoc """
  task-e3b226e2f1f90700: with `:canonical_shape_writes` off, as Barkpark ships,
  the form takes a rich text inside an object or a row as the save stores it
  (`Forms.with_seen_blocks/4`). It took the posted HTML, and a plain box was
  drawn where the editor was.

  Synchronous: it flips that application-wide flag. No database.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Content.{Forms, PortableText}

  @note %{"name" => "note", "type" => "string"}
  @story %{"name" => "story", "type" => "richText"}
  @inside %{"type" => "composite", "fields" => [@note, @story]}
  @schema %{
    fields: [
      Map.put(@inside, "name", "object"),
      %{"name" => "rows", "type" => "arrayOf", "of" => @inside}
    ]
  }

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
    Application.put_env(:barkpark, :canonical_shape_writes, false)
  end

  defp form(posted, seen),
    do: posted |> Forms.coerce_params(@schema) |> Forms.with_seen_blocks(posted, seen, @schema)

  defp object(story), do: %{"object" => %{"note" => "a", "story" => story}}
  defp row(key, story), do: %{"_key" => key, "note" => "a", "story" => story}

  defp hello, do: PortableText.from_html("<p>Hello</p>")

  test "a text in an object: emptied, written in again, left alone" do
    assert form(object("<p><br></p>"), object(hello())) == object([])
    assert form(object("<p><br></p>"), object([])) == object([])

    assert form(object("<p>Again</p>"), object([])) ==
             object(PortableText.from_html("<p>Again</p>"))

    # Blocks the editor does not draw all of stay as they are stored.
    marked = put_in(hello(), [Access.at(0), "level"], 3)
    assert form(object(PortableText.to_html(marked)), object(marked)) == object(marked)
  end

  test "a text in a row is read against the row of its key" do
    seen = %{"rows" => [row("a", hello()), row("b", [])]}
    posted = %{"rows" => %{"0" => row("b", "<p>Again</p>"), "1" => row("a", "<p><br></p>")}}

    assert form(posted, seen) ==
             %{"rows" => [row("b", PortableText.from_html("<p>Again</p>")), row("a", [])]}
  end

  test "a row without a key is read by its place, and not in a list that grew" do
    keyless = &Map.delete(row("", &1), "_key")
    posted = &%{"rows" => Map.new(Enum.with_index(&1), fn {r, i} -> {"#{i}", keyless.(r)} end)}

    assert form(posted.(["<p><br></p>"]), %{"rows" => [keyless.(hello())]}) ==
             %{"rows" => [keyless.([])]}

    grown = ["<p>Hello</p>", "<p>New</p>"]

    assert form(posted.(grown), %{"rows" => [keyless.(hello())]}) ==
             %{"rows" => Enum.map(grown, keyless)}
  end

  test "a text stored as HTML, or not stored, stays as it was posted" do
    for seen <- [object("<p>Hello</p>"), %{"object" => %{"note" => "a"}}, %{}] do
      assert form(object("<p>More</p>"), seen) == object("<p>More</p>")
    end
  end
end
