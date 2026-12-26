defmodule Barkpark.PortableDoc.OwnLineBreakTest do
  @moduledoc """
  The writer's own line break: the text is exactly a newline and carries the
  object mark `br` (`Spec.Marks`). The web reader and the mail draw it, BPML
  carries it both ways, the card check takes it, and a newline without the mark
  gives the bytes it always gave.

  The shared case is the golden `limits/own-line-break`; the other engines hold
  the same rows: js/packages/react/tests/own-line-break.test.ts,
  internal/pdrender/own_break_test.go, apps/mobile/__tests__/ownLineBreak.test.tsx.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.PortableDoc.{Bpml, Render}

  @br %{"type" => "br"}

  defp text(value), do: %{"type" => "text", "value" => value}
  defp text(value, marks), do: %{"type" => "text", "value" => value, "marks" => marks}
  defp own, do: text("\n", [@br])
  defp p(content), do: %{"id" => "p", "type" => "paragraph", "content" => content}
  defp web(block), do: Render.render_block(block, %{style: :article})
  defp mail(block), do: Render.render_block(block, %{style: :email})

  describe "the web reader and the mail" do
    test "a marked newline is a line break, in a paragraph, a list item and a link" do
      line = [text("one"), own(), text("two")]
      link = %{"type" => "link", "href" => "https://example.com", "children" => line}

      assert web(p(line)) == "<p>one<br>two</p>"
      assert mail(p(line)) =~ "one<br>two"

      for block <- [%{"type" => "list", "items" => [line]}, p([link])] do
        assert web(block) =~ ">one<br>two<"
        assert mail(block) =~ "one<br>two"
      end
    end

    test "another mark on the break opens no element around it" do
      strong = %{"type" => "strong"}
      bold = [text("one", [strong]), text("\n", [strong, @br]), text("two", [strong])]
      marked_link = %{"type" => "link", "attrs" => %{"href" => "https://example.com"}}

      assert web(p(bold)) =~ "one</span><br><span"
      linked = [text("one"), text("\n", [marked_link, @br]), text("two")]
      assert web(p(linked)) == "<p>one<br>two</p>"
    end

    test "br on any other text is ignored, and a mark with words of its own wins" do
      assert web(p([text("one", [@br]), text(" two")])) == "<p>one two</p>"
      assert web(p([text("a\nb", [@br])])) == "<p>a\nb</p>"
      tag = %{"type" => "tag", "attrs" => %{"name" => "x"}}
      html = web(p([text("\n", [tag, @br])]))
      assert html =~ "#x"
      refute html =~ "<br>"
    end

    test "a newline without the mark gives the bytes it always gave" do
      for content <- [[text("one\ntwo")], [text("one"), text("\n"), text("two")]] do
        assert web(p(content)) == "<p>one\ntwo</p>"
        assert mail(p(content)) =~ "one\ntwo"
      end

      # Only the object spelling is the break: a bare name is an unknown mark.
      assert web(p([text("one"), text("\n", ["br"]), text("two")])) == "<p>one\ntwo</p>"
      refute web(%{"type" => "code", "value" => "a\nb"}) =~ "<br>"
    end

    test "a paragraph of breaks alone is the empty paragraph" do
      assert web(p([own()])) == ""
      assert web(p([text(" "), own(), own()])) == ""
    end

    test "every other prose spot keeps the words" do
      line = [text("one"), own(), text("two")]

      for block <- [
            %{"type" => "heading", "level" => 2, "content" => line},
            %{"type" => "blockquote", "content" => line},
            %{"type" => "pullquote", "content" => line},
            %{"type" => "callout", "tone" => "info", "content" => line},
            %{"type" => "table", "rows" => [[line]]}
          ],
          html <- [web(block), mail(block)] do
        assert html =~ "one", block["type"]
        assert html =~ "two", block["type"]
        refute html =~ "Unsupported block", block["type"]
      end
    end
  end

  describe "BPML" do
    defp round_trip(block) do
      bpml = Bpml.print_blocks([block])
      assert {:ok, [back]} = Bpml.parse_blocks(bpml)
      {bpml, back}
    end

    test "the break prints as <br/> and comes back as the same block" do
      block = p([text("one"), own(), text("two")])
      assert round_trip(block) == {~s(<p id="p">one<br/>two</p>\n), block}

      link = %{
        "type" => "link",
        "href" => "https://example.com",
        "children" => [text("one"), own(), text("two")]
      }

      bold = [text("one", ["strong"]), text("\n", ["strong", @br]), text("two", ["strong"])]

      for content <- [[link], bold, [own(), own()]] do
        assert {_, %{"content" => ^content}} = round_trip(p(content))
      end

      list = %{"id" => "l", "type" => "list", "ordered" => false, "items" => [block["content"]]}
      assert {_, %{"items" => [item]}} = round_trip(list)
      assert item == block["content"]
    end

    test "a newline without the mark prints and reads as it always did" do
      block = p([text("one\ntwo")])
      assert round_trip(block) == {~s(<p id="p">one\ntwo</p>\n), block}
    end

    test "a br BPML cannot write keeps its block, and does not stop the pull" do
      heading = %{
        "id" => "h",
        "type" => "heading",
        "level" => 2,
        "content" => [text("one"), own(), text("two")]
      }

      assert Bpml.print_blocks([heading, p([text("next")])]) =~
               ~r|\A<kept id="h" type="heading" why="[^"]*line break[^"]*"/>\n<p id="p">next</p>\n\z|

      # On other words, or before another mark: no spelling reads back the same.
      for content <- [[text("one", [@br])], [text("\n", [@br, "strong"])]] do
        assert Bpml.print_blocks([p(content)]) =~ ~s(<kept id="p" type="paragraph")
      end
    end

    test "<br/> takes no attribute, and <br> says how to write it" do
      assert {:error, [%{line: 1} | _]} = Bpml.parse_blocks(~s(<p id="p">a<br id="x"/>b</p>))
      assert {:error, errors} = Bpml.parse_blocks(~s(<p id="p">a<br>b</p>))
      assert Enum.any?(errors, &(to_string(&1.hint) =~ "<br/>"))
    end
  end

  describe "the card check" do
    defp card_body(content) do
      card = %{"id" => "c", "type" => "card", "slots" => %{}}
      op = %{"op" => "patch-card-body", "id" => "c", "content" => content}
      BlockOps.lower_editor_op([card], op)
    end

    test "takes the break, bare and inside a link, and stores it as sent" do
      link = %{"type" => "link", "href" => "https://example.com", "children" => [own()]}

      for content <- [[text("one"), own(), text("two")], [link]] do
        assert {:ok, %{"patch" => %{"slots" => %{"body" => [body]}}}} = card_body(content)
        assert body["content"] == content
      end
    end

    test "takes nothing else it did not take" do
      for node <- [
            text("one", [@br]),
            text("\n", ["br"]),
            text("\n", []),
            text("\n", [@br, @br]),
            text("\n", ["strong", @br]),
            text("\n", [%{"type" => "br", "x" => 1}]),
            Map.put(own(), "x", 1)
          ] do
        assert {:error, {:invalid_op, _}} = card_body([node])
      end
    end
  end
end
