defmodule Barkpark.Content.Forms.NumberTextTest do
  @moduledoc """
  `Forms.NumberText`: the texts in a post's number fields that are not
  numbers and that the document does not already hold (task-10e123c846032ec6).
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms
  alias Barkpark.Content.Forms.NumberText

  @number %{"name" => "n", "type" => "number"}
  @row %{"type" => "composite", "fields" => [@number, %{"name" => "label", "type" => "string"}]}
  @schema %{
    fields: [
      %{"name" => "count", "type" => "number"},
      %{"name" => "note", "type" => "string"},
      Map.put(@row, "name", "meta"),
      %{"name" => "rows", "type" => "arrayOf", "of" => @row},
      %{"name" => "nums", "type" => "arrayOf", "of" => %{"type" => "number"}},
      %{"name" => "mixed", "type" => "arrayOf", "of" => [Map.put(@row, "name", "part")]}
    ]
  }

  defp found(params, stored \\ []),
    do: params |> NumberText.new(@schema, stored) |> Enum.map(&{&1.unit, &1.where, &1.text})

  test "a number, a blank, a cleared value and text in a string field are not named" do
    for value <- [5, 1.5, "5", " 5 ", "-3", "+3", "7.50", "1e3", "", nil, Forms.unset()],
        do: assert(found(%{"count" => value, "note" => "abc"}) == [], inspect(value))
  end

  test "text is named by its place and by the part of the document that waits for it" do
    assert found(%{"count" => "abc"}) == [{["count"], "count", "abc"}]
    assert found(%{"count" => "5 kr"}) == [{["count"], "count", "5 kr"}]
    assert found(%{"meta" => %{"n" => "x"}}) == [{["meta", "n"], "meta.n", "x"}]
    assert found(%{"rows" => [%{"n" => 1}, %{"n" => "x"}]}) == [{["rows"], "rows[1].n", "x"}]
    assert found(%{"nums" => %{"0" => "1", "1" => "x"}}) == [{["nums"], "nums[1]", "x"}]

    rows = [%{"_type" => "part", "n" => "x"}, %{"_type" => "gone", "n" => "x"}]
    assert found(%{"mixed" => rows}) == [{["mixed"], "mixed[0].n", "x"}]
  end

  test "text the document holds at the same place is not new, in a moved row either" do
    stored = [%{"count" => "abc", "rows" => [%{"n" => "x"}, %{"n" => 1}]}]

    assert found(%{"count" => "abc", "rows" => [%{"n" => 1}, %{"n" => "x"}]}, stored) == []
    assert found(%{"count" => "abcd"}, stored) == [{["count"], "count", "abcd"}]
    assert found(%{"meta" => %{"n" => "abc"}}, stored) == [{["meta", "n"], "meta.n", "abc"}]
  end

  test "a type with no schema names nothing" do
    assert NumberText.new(%{"count" => "abc"}, nil, []) == []
  end

  test "a number not typed to its end" do
    for text <- ["-", "+", ".", "-.", "1.", "-1.", "1e", "1E-", "1.5e+", " "],
        do: assert(NumberText.unfinished?(text), text)

    for text <- ["abc", "1,5", "1.2.3", "--1", "5 kr", "e", "1.e"],
        do: refute(NumberText.unfinished?(text), text)
  end
end
