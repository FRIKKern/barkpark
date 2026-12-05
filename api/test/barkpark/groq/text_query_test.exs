defmodule Barkpark.Groq.TextQueryTest do
  @moduledoc """
  `text::query()` searches the current document's text: its string leaves and
  the plain text of its block arrays (Portable Text and PortableDoc). In a
  filter every term must match; inside `score()` it weighs as `match`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Groq.{Evaluator, MemorySource, Parser}

  defp pt(text) do
    [
      %{
        "_type" => "block",
        "_key" => "b1",
        "style" => "normal",
        "children" => [%{"_type" => "span", "_key" => "s1", "text" => text}]
      }
    ]
  end

  defp portable_doc(text) do
    inline = [%{"type" => "text", "value" => text}]
    %{"blocks" => [%{"type" => "paragraph", "content" => inline}]}
  end

  @docs [
    %{"_id" => "both", "_type" => "post", "title" => "Fjord walks"},
    %{"_id" => "body", "_type" => "post", "title" => "Coast"},
    %{"_id" => "none", "_type" => "post", "title" => "Mountain"},
    %{"_id" => "doc", "_type" => "post", "title" => "Lake"},
    %{"_id" => "fjord-id", "_type" => "post", "title" => "Hidden"}
  ]

  defp docs do
    [both, body, none, doc, hidden] = @docs

    [
      Map.put(both, "body", pt("The fjord at dawn")),
      Map.put(body, "body", pt("A quiet fjord")),
      Map.put(none, "body", pt("Snow and rock")),
      Map.put(doc, "body", portable_doc("Fjord water is cold")),
      # `_id` and other `_` keys are not text: this one must not match.
      Map.put(hidden, "body", pt("Nothing here"))
    ]
  end

  defp eval!(query) do
    {:ok, tree} = Parser.parse(query, %{})
    {:ok, value} = Evaluator.evaluate(tree, source: MemorySource.new(docs()))
    value
  end

  test "a filter keeps only the documents whose text holds every term" do
    assert eval!(~s|*[text::query("fjord")] \| order(_id)._id|) == ["body", "both", "doc"]
    assert eval!(~s|*[text::query("FJORD dawn")]._id|) == ["both"]
    assert eval!(~s|*[text::query("fjord snow")]._id|) == []
    assert eval!(~s|*[text::query("fjo*")] \| order(_id)._id|) == ["body", "both", "doc"]
  end

  test "score() ranks a title-and-body match above a body-only one" do
    [first, second | _] = eval!(~s|*[_id in ["body", "both"]] \| score(text::query("fjord"))|)

    assert first["_id"] == "both"
    assert second["_id"] == "body"
    assert first["_score"] > second["_score"]
    assert second["_score"] > 0
  end

  test "a document with no match scores 0" do
    [hit] = eval!(~s|*[_id == "none"] \| score(text::query("fjord"))|)
    assert hit["_score"] == 0
  end

  test "a non-string argument gives null" do
    assert eval!(~s|*[_id == "both"][0]{"q": text::query(1)}|) == %{"q" => nil}
    assert eval!(~s|*[text::query(1)]|) == []
  end
end
