defmodule Barkpark.Content.ValidationUniqueItemsTest do
  # Sanity's `Rule.unique()` on an array, with the message editors see
  # (task-bd4b556125fe702e: the Agency studio's `illustrators` must not list the
  # same person twice).
  use ExUnit.Case, async: true

  alias Barkpark.Content.Validation

  @schema %{
    "name" => "book",
    "fields" => [
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "illustrators",
        "type" => "arrayOf",
        "validation" => %{"unique" => true, "message" => "En illustratør kan bare stå én gang."},
        "of" => %{"type" => "reference", "refType" => "person"}
      },
      %{
        "name" => "tags",
        "type" => "arrayOf",
        "validation" => %{"unique" => true},
        "of" => %{"type" => "string"}
      },
      %{"name" => "notes", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ]
  }

  defp errors(content), do: Validation.check(content, "Bok", @schema).errors

  test "the same reference twice is one finding, in the schema's own words" do
    content = %{
      "illustrators" => [
        %{"_key" => "a", "_ref" => "person-1"},
        %{"_key" => "b", "_ref" => "person-2"},
        %{"_key" => "c", "_ref" => "person-1"}
      ]
    }

    assert Map.get(errors(content), "illustrators") == ["En illustratør kan bare stå én gang."]
  end

  test "different references, and rows told apart only by _key, are judged by what they hold" do
    assert Map.get(
             errors(%{
               "illustrators" => [
                 %{"_key" => "a", "_ref" => "p1"},
                 %{"_key" => "b", "_ref" => "p2"}
               ]
             }),
             "illustrators"
           ) == nil

    assert Map.get(errors(%{"tags" => ["a", "b", "a"]}), "tags") == ["Items must be unique"]
    assert Map.get(errors(%{"tags" => ["a", "b"]}), "tags") == nil
  end

  test "ref without an underscore is an ordinary field for uniqueness" do
    content = %{
      "illustrators" => [
        %{"_key" => "a", "ref" => "p1", "role" => "lead"},
        %{"_key" => "b", "ref" => "p1", "role" => "assistant"}
      ]
    }

    assert errors(content) == %{}
  end

  test "uniqueBy and unique report one finding when either rule detects a duplicate" do
    field = %{
      "name" => "rows",
      "type" => "arrayOf",
      "of" => %{"type" => "object"},
      "validation" => %{"uniqueBy" => "id", "unique" => true}
    }

    schema = %{"name" => "page", "fields" => [field]}

    for rows <- [
          [%{"name" => "same"}, %{"name" => "same"}, %{"id" => "different"}],
          [%{"id" => nil, "_key" => "a"}, %{"id" => nil, "_key" => "b"}],
          [%{"id" => "same", "name" => "first"}, %{"id" => "same", "name" => "second"}],
          [%{"id" => "same"}, %{"id" => "same"}]
        ] do
      content = %{"rows" => rows}

      assert {:error, %{"rows" => ["Items must be unique"]}} =
               Validation.validate(content, "", schema)

      assert %{errors: [%{path: "/rows", code: :list_not_unique}]} =
               Validation.check_findings(content, "", schema)
    end

    content = %{"rows" => [%{"name" => "first"}, %{"id" => "a"}, %{"name" => "second"}]}
    assert {:ok, ^content} = Validation.validate(content, "", schema)

    key_only = update_in(field["validation"], &Map.delete(&1, "unique"))
    repeated_without_id = %{"rows" => [%{"name" => "same"}, %{"name" => "same"}]}

    assert {:ok, ^repeated_without_id} =
             Validation.validate(repeated_without_id, "", %{schema | "fields" => [key_only]})
  end

  test "an array without the rule is not judged for duplicates" do
    assert Map.get(errors(%{"notes" => ["same", "same"]}), "notes") == nil
  end
end
