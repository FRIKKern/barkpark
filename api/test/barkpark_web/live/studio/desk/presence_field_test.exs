defmodule BarkparkWeb.Studio.Desk.PresenceFieldTest do
  @moduledoc """
  WP12 (task-0f177cafe17f0fed): the field that goes into a person's presence
  meta, which everyone else in the room reads, is a path of the open
  document's schema, printed from it, never the browser's own text.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.Desk.PresenceField

  @schema %{
    fields: [
      %{"name" => "title", "type" => "string"},
      %{"name" => "body", "type" => "richText"},
      %{
        "name" => "meta",
        "type" => "composite",
        "fields" => [
          %{"name" => "label", "type" => "string"},
          %{
            "name" => "rows",
            "type" => "arrayOf",
            "of" => %{
              "type" => "composite",
              "name" => "row",
              "fields" => [%{"name" => "rt", "type" => "richText"}]
            }
          }
        ]
      },
      %{
        "name" => "sections",
        "type" => "arrayOf",
        "of" => [
          %{
            "type" => "composite",
            "name" => "hero",
            "fields" => [%{"name" => "heading", "type" => "string"}]
          },
          %{
            "type" => "composite",
            "name" => "quote",
            "fields" => [%{"name" => "text", "type" => "text"}]
          }
        ]
      },
      %{"name" => "tags", "type" => "array", "of" => [%{"type" => "string"}]}
    ]
  }

  defp clean(path), do: PresenceField.clean(path, @schema)

  test "a path the schema names is kept as it was sent" do
    for path <- [
          "title",
          "body",
          ~s(body[_key=="b1"]),
          "meta",
          "meta.label",
          "meta.rows",
          ~s(meta.rows[_key=="r1"]),
          ~s(meta.rows[_key=="r1"].rt),
          ~s(meta.rows[_key=="r-1_x"].rt[_key=="b9"]),
          ~s(sections[_key=="s1"].heading),
          ~s(sections[_key=="s2"].text),
          ~s(tags[_key=="t1"])
        ] do
      assert clean(path) == path, path
    end
  end

  test "a path whose first name is no field, or that is too long, is no path" do
    for path <- ["nope", "", ".title", "[_key==\"a\"]", "ti tle", "<b>title</b>", "Title"] do
      assert clean(path) == nil, inspect(path)
    end

    assert clean("title" <> String.duplicate(".x", 126)) == nil
    assert clean(String.duplicate("a", 257)) == nil
    assert clean(nil) == nil
    assert clean(%{"a" => 1}) == nil
    assert PresenceField.clean("title", nil) == nil
    assert PresenceField.clean("title", %{}) == nil
  end

  test "the path stops at the first place the schema does not name: the text sent is never kept" do
    assert clean("title.nope") == "title"
    assert clean("meta.label<script>") == "meta.label"
    assert clean("meta.nope.label") == "meta"
    assert clean("meta.label\nexcerpt") == "meta.label"
    # A key on what is no list, a key with a quote or a space, an index for a key.
    assert clean(~s(title[_key=="a"])) == "title"
    assert clean(~s(meta.rows[_key=="a b"].rt)) == "meta.rows"
    assert clean(~s(meta.rows[_key=="a\\"].rt)) == "meta.rows"
    assert clean(~s(meta.rows[0].rt)) == "meta.rows"
    assert clean(~s(meta.rows[_key=="#{String.duplicate("k", 65)}"])) == "meta.rows"
    # A block's span is no schema field.
    assert clean(~s(body[_key=="b1"].children[_key=="s1"])) == ~s(body[_key=="b1"])
  end
end
