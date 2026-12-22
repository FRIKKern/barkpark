defmodule BarkparkWeb.Studio.EditorSchemaHtmlTextsTest do
  @moduledoc """
  task-17e71e1567aa0ab3: which rich texts the editor's copy of the schema calls
  long texts, and for how long.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.EditorSchema
  alias BarkparkWeb.Studio.StudioLive.Handlers.{PlainRowText, RemoteValues, RowPath}

  @table "<table><tr><td>a</td></tr></table>"
  @story %{"name" => "story", "title" => "S", "type" => "richText", "format" => "portableText"}
  @object %{"name" => "o", "type" => "composite", "fields" => [@story]}
  @schema %{fields: [@story, @object, %{@story | "name" => "other"}]}

  defp types(%{fields: [story, %{"fields" => [inside]}, other]}),
    do: Enum.map([story, inside, other], & &1["type"])

  defp marked(content, schema \\ @schema, unsaved \\ []),
    do: EditorSchema.html_texts(schema, content, unsaved)

  test "one that cannot be blocks, at the top level and in an object" do
    schema = marked(%{"story" => @table, "o" => %{"story" => @table}, "other" => "<p>a</p>"})
    assert types(schema) == ["text", "text", "richText"]
    assert hd(schema.fields)["title"] == "S"
    assert EditorSchema.html_text?(hd(schema.fields))
    assert RemoteValues.free_text_at?(schema, "story")
    assert RemoteValues.free_text_at?(schema, ["o", "story"])
    assert EditorSchema.stored(schema) == @schema
  end

  test "a document with none is not touched" do
    blocks = [%{"_type" => "block", "children" => []}]
    assert marked(%{"story" => blocks, "o" => %{"story" => "<p>a</p>"}}) == @schema
    assert marked(nil) == @schema
    assert EditorSchema.html_texts(nil, %{}) == nil
  end

  test "it stays while the page is open, until the store holds blocks and nothing is unsaved" do
    schema = marked(%{"story" => @table})
    assert marked(%{"story" => "<p>a</p>"}, schema) == schema
    assert marked(%{}, schema) == schema
    blocks = %{"story" => [%{"_type" => "block", "children" => []}]}
    assert marked(blocks, schema, MapSet.new(["story"])) == schema
    assert marked(blocks, schema) == @schema
  end

  test "a row's HTML string is a text to the reads two editors' posts take, blocks are not" do
    row = %{"type" => "composite", "fields" => [@story]}
    schema = %{fields: [%{"name" => "rows", "type" => "arrayOf", "of" => row}]}
    blocks = [%{"_type" => "block", "children" => []}]
    keyed = [%{"_key" => "a", "story" => @table}, %{"_key" => "b", "story" => blocks}]
    assert RowPath.units(schema, %{"rows" => keyed}) == [["rows", 0, "story"]]
    bare = Enum.map(keyed, &Map.delete(&1, "_key"))
    assert PlainRowText.units(schema, %{"rows" => bare}) == [["rows", 0, "story"]]
  end
end
