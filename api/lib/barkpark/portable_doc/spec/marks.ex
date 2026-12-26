defmodule Barkpark.PortableDoc.Spec.Marks do
  @moduledoc """
  The inline marks a span can carry, as `definitions.marks` in the block spec.
  A style mark changes how its text looks. A link-like mark points somewhere
  or stands for a value. The break mark makes the newline it sits on a line
  break. An alias is another spelling of a mark and renders as it (`x-alias-of`). The names are the ones the inline renderer reads.
  This module names no other module, so the spec reads it without a cycle.
  """

  @style ~w(strong em underline strike code highlight sub sup)
  @link_like ~w(link wikilink blockref tag valueref)
  @aliases %{"bold" => "strong", "italic" => "em", "s" => "strike", "strikethrough" => "strike"}

  @break %{
    "x-kind" => "break",
    "description" =>
      "The writer's own line break. Exactly {\"type\":\"text\",\"value\":\"\\n\"," <>
        "\"marks\":[{\"type\":\"br\"}]}; a writer puts br after any other mark. " <>
        "A \"\\n\" without it is not a break. A reader that does not know br draws " <>
        "that \"\\n\" as any other. On any other text the words are drawn and br is ignored."
  }

  def definitions do
    marks =
      Map.new(@style, &{&1, %{"x-kind" => "style"}})
      |> Map.merge(Map.new(@link_like, &{&1, %{"x-kind" => "link-like"}}))
      |> Map.put("br", @break)

    Map.merge(
      marks,
      Map.new(@aliases, fn {spelling, target} ->
        {spelling, Map.put(Map.fetch!(marks, target), "x-alias-of", target)}
      end)
    )
  end
end
