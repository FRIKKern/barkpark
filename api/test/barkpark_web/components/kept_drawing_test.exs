defmodule BarkparkWeb.Components.KeptDrawingTest do
  @moduledoc """
  task-e3b226e2f1f90700: the HTML a save drew of a rich text is given to the
  render of the same callback (`CompositeField.keep_drawn/1`), for that very
  text and no longer than that callback. No database.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{PortableText, WriteScope}
  alias BarkparkWeb.Components.Fields.CompositeField

  defp text(words, key \\ "a") do
    [
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => [],
        "children" => [%{"_type" => "span", "_key" => "s", "text" => words, "marks" => []}]
      }
    ]
  end

  defp kept, do: WriteScope.request_memo([], :drawn_rich_text, fn -> nil end)

  test "the kept text is given as it was drawn, any other text is drawn" do
    WriteScope.with_process_memo(fn ->
      CompositeField.keep_drawn(text("one"))
      assert {_, html} = kept()
      assert html == PortableText.to_html(text("one"))

      for value <- [text("one"), text("two"), text("one", "b"), [], nil, ""] do
        drawn = if value in [[], nil, ""], do: "", else: PortableText.to_html(value)
        assert CompositeField.drawn_html(value) == drawn
      end

      CompositeField.keep_drawn(text("two"))
      assert kept() == {text("two"), PortableText.to_html(text("two"))}
      assert CompositeField.drawn_html(text("one")) == PortableText.to_html(text("one"))
    end)
  end

  test "nothing is kept past the callback, nor in a process without the memo" do
    WriteScope.with_process_memo(fn ->
      CompositeField.keep_drawn(text("one"))
      WriteScope.reset_request_memo()
      assert kept() == nil
    end)

    CompositeField.keep_drawn(text("one"))
    assert kept() == nil
    assert CompositeField.drawn_html(text("one")) == PortableText.to_html(text("one"))
  end
end
