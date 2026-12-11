defmodule Barkpark.Content.Papers.SpacersTest do
  @moduledoc """
  #36585: the predicate and the two drops that keep empty top-level paragraphs
  out of a published Paper. Pure functions; the seams are pinned in
  `publish_drops_spacers_test.exs` and `bulldocs_publish_spacers_test.exs`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Papers.Spacers

  defp t(v), do: %{"type" => "text", "value" => v}
  defp para(id, text), do: %{"id" => id, "type" => "paragraph", "content" => [t(text)]}
  defp empty(id), do: %{"id" => id, "type" => "paragraph", "content" => []}
  defp ids(blocks), do: Enum.map(blocks, & &1["id"])

  describe "scaffold?/1" do
    test "the audit's empty shapes are scaffolds" do
      assert Spacers.scaffold?(%{"type" => "paragraph"})
      assert Spacers.scaffold?(%{"type" => "paragraph", "content" => []})
      assert Spacers.scaffold?(%{"type" => "paragraph", "content" => nil, "text" => "  "})
      assert Spacers.scaffold?(%{"id" => "tpl-body", "type" => "paragraph", "content" => []})
      assert Spacers.scaffold?(%{"type" => "paragraph", "content" => [], "align" => "center"})
    end

    test "anything carrying text, an inline node or structure is kept" do
      refute Spacers.scaffold?(para("p", "Prose."))
      refute Spacers.scaffold?(%{"type" => "paragraph", "text" => "Prose."})
      # The documented ingest dialect carries prose under `value`.
      refute Spacers.scaffold?(%{"type" => "paragraph", "value" => "Prose."})
      # An inline node with no text (a valueref, a mention) is content to readers.
      refute Spacers.scaffold?(%{"type" => "paragraph", "content" => [%{"type" => "valueref"}]})
      # A whitespace leaf is not the audit's shape; the drop stays that narrow.
      refute Spacers.scaffold?(%{"type" => "paragraph", "content" => [t(" ")]})
      refute Spacers.scaffold?(%{"type" => "paragraph", "content" => [], "field" => "summary"})
      refute Spacers.scaffold?(%{"type" => "paragraph", "content" => [], "locked" => true})
      refute Spacers.scaffold?(%{"type" => "paragraph", "content" => [], "role" => "lead"})
      refute Spacers.scaffold?(%{"type" => "paragraph", "text" => 7})
      refute Spacers.scaffold?(%{"type" => "heading", "text" => ""})
      refute Spacers.scaffold?("paragraph")
    end
  end

  describe "drop_for_publish/2" do
    test "drops every top-level scaffold, wherever it sits" do
      blocks = [empty("lead"), para("a", "A."), empty("mid"), para("b", "B."), empty("tail")]
      content = %{"blocks" => blocks, "style" => "article"}

      assert %{"blocks" => kept, "style" => "article"} =
               Spacers.drop_for_publish(content, "paper")

      assert ids(kept) == ["a", "b"]
    end

    test "a Paper whose only block is a scaffold publishes no blocks" do
      assert Spacers.drop_for_publish(%{"blocks" => [empty("only")]}, "paper") == %{
               "blocks" => []
             }
    end

    test "nested scaffolds, other types and block-less content pass through unchanged" do
      section = %{"id" => "s", "type" => "section", "blocks" => [empty("n"), para("x", "X.")]}
      content = %{"blocks" => [section]}
      assert Spacers.drop_for_publish(content, "paper") == content

      task = %{"blocks" => [empty("e")]}
      assert Spacers.drop_for_publish(task, "task") == task

      assert Spacers.drop_for_publish(%{"body_html" => "<p>x</p>"}, "paper") == %{
               "body_html" => "<p>x</p>"
             }

      assert Spacers.drop_for_publish(nil, "paper") == nil
    end
  end

  describe "drop_new/2" do
    test "drops only scaffolds the stored Paper does not already hold" do
      stored = [para("a", "A."), empty("old")]
      target = [para("a", "A."), empty("old"), empty("new"), %{"type" => "paragraph"}]

      assert ids(Spacers.drop_new(target, stored)) == ["a", "old"]
    end

    test "a paragraph emptied by the push is dropped (it was not a stored scaffold)" do
      stored = [para("a", "A."), para("b", "B.")]
      target = [para("a", "A."), empty("b")]

      assert ids(Spacers.drop_new(target, stored)) == ["a"]
    end
  end
end
