defmodule Barkpark.Content.RichTextDrawnSaveTest do
  @moduledoc """
  A Studio save of a rich text in which one thing was edited
  (task-1d3ebe3d1a3d910a), with `:canonical_shape_writes` off, as Barkpark is
  delivered, and on: at the top of a document, in an object and in a list row.
  `portable_text_drawn_comes_back_test.exs` tests the reading by itself, which
  the setting does not reach.

  Synchronous: it flips an application-wide flag for its own duration.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.{Forms, PortableText}

  @ds "rich-text-drawn"
  @nbsp "\u00A0"

  @text %{"name" => "text", "type" => "richText"}
  @object %{"type" => "composite", "fields" => [@text]}
  @fields [
    %{"name" => "title", "type" => "string"},
    @text,
    Map.put(@object, "name", "object"),
    %{"name" => "rows", "type" => "arrayOf", "of" => @object}
  ]
  @schema %{fields: @fields}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "drawn", "title" => "D", "visibility" => "public", "fields" => @fields},
        @ds
      )

    :ok
  end

  defp block(key, children, defs \\ [], more \\ %{}) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => defs,
        "children" => children
      },
      more
    )
  end

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  defp link(key, href), do: %{"_type" => "link", "_key" => key, "href" => href, "why" => "w"}
  defp chip(more), do: Map.merge(%{"_type" => "chip", "label" => "Chip"}, more)

  # A browser from before 2025 posts a `>` in an attribute as it is.
  defp raw(html),
    do: Regex.replace(~r/"[^"]*"/, html, &String.replace(&1, "&gt;", ">"))

  # `{stored, what is typed: [{from, to}], what is stored after}`.
  defp edit("a `>` in an object's value and in an address") do
    was = fn word ->
      [
        block(
          "p",
          [
            span("a", word <> " "),
            chip(%{"_key" => "o", "url" => "a > b"}),
            span("b", "go", ["m"])
          ],
          [link("m", "https://x.example/?a=1>2")]
        )
      ]
    end

    {was.("word"), [{"word", "wordXX"}], was.("wordXX")}
  end

  defp edit("two paragraphs with one key") do
    was = fn word ->
      for {n, first} <- [{1, word}, {2, "second"}] do
        block(
          "k#{n}",
          [span("a", first <> " "), chip(%{"_key" => "o", "n" => n}), span("b", "go", ["m"])],
          [link("m", "https://x.example/#{n}")]
        )
      end
    end

    {was.("first"), [{"first", "firstXX"}], was.("firstXX")}
  end

  defp edit("an object with no key") do
    was = &[block("p", [span("a", &1 <> " "), chip(%{"ref" => 9})])]
    {was.("word"), [{"word", "wordXX"}], was.("wordXX")}
  end

  defp edit("Enter inside a link") do
    m = [link("m", "https://x.example/")]
    r = %{"remark" => "r"}
    was = [span("a", "First "), span("b", "annotated", ["m"]), span("c", " second")]
    enter = ~s(anno</a></p><p><a href="https://x.example/" data-pt-def="m">tated)

    {[block("p", was, m, r)], [{"annotated", enter}],
     [
       block("p", [span("a", "First "), span("b", "anno", ["m"])], m, r),
       block("b1", [span("b1s0", "tated", ["m"]), span("b1s1", " second")], m)
     ]}
  end

  defp edit("a new link before the first one made in Studio") do
    old = link("b0m0", "https://old.example/")
    new = %{"_type" => "link", "_key" => "b0m1", "href" => "https://new.example/"}

    {[block("b0", [span("a", "one "), span("b", "old", ["b0m0"])], [old])],
     [{"one", ~s(<a href="https://new.example/">one</a>)}],
     [
       block(
         "b0",
         [span("b0s3", "one", ["b0m1"]), span("b0s4", " "), span("b", "old", ["b0m0"])],
         [new, old]
       )
     ]}
  end

  defp edit("a word in a paragraph with a style of the site's own") do
    was = &[block("p", [span("a", &1)], [], %{"style" => "lead"})]
    {was.("The lead"), [{"The lead", "The leadXX"}], was.("The leadXX")}
  end

  defp edit("a space, a pause, a word") do
    {[block("p", [span("a", "Hello")])],
     [{"Hello", "Hello&nbsp;"}, {"Hello&nbsp;", "Hello world"}],
     [block("p", [span("a", "Hello world")])]}
  end

  defp put(:top, text), do: %{"text" => text}
  defp put(:object, text), do: %{"object" => %{"text" => text}}
  defp put(:row, text), do: %{"rows" => [%{"_key" => "r", "text" => text}]}

  defp post(:row, html), do: %{"rows" => %{"0" => %{"_key" => "r", "text" => html}}}
  defp post(place, html), do: put(place, html)

  defp save!(doc, params) do
    {:ok, saved, _} =
      Forms.upsert_draft(doc, "drawn", @schema, Map.put(params, "title", "T"), @ds)

    saved
  end

  defp doc!(content) do
    {:ok, doc} =
      Content.upsert_document(
        "drawn",
        %{
          "doc_id" => "drafts.drawn-#{System.unique_integer([:positive])}",
          "title" => "T",
          "content" => content
        },
        @ds
      )

    doc
  end

  for shapes <- [false, true],
      place <- [:top, :object, :row],
      what <- [
        "a `>` in an object's value and in an address",
        "two paragraphs with one key",
        "an object with no key",
        "Enter inside a link",
        "a new link before the first one made in Studio",
        "a word in a paragraph with a style of the site's own",
        "a space, a pause, a word"
      ] do
    @shapes shapes
    @place place
    @what what

    test "canonical shapes #{shapes}, #{place}: #{what}" do
      Application.put_env(:barkpark, :canonical_shape_writes, @shapes)
      {stored, typed, want} = edit(@what)

      # The page is not drawn again between two saves of its own.
      Enum.reduce(typed, {doc!(put(@place, stored)), PortableText.to_html(stored)}, fn
        {from, to}, {doc, html} ->
          html = html |> raw() |> String.replace(from, to)
          {save!(doc, post(@place, html)), html}
      end)
      |> then(fn {doc, _html} -> assert doc.content == put(@place, want) end)
    end
  end
end
