defmodule Barkpark.Content.HtmlStringTest do
  @moduledoc """
  task-17e71e1567aa0ab3: which stored HTML strings can be Portable Text with
  nothing lost, and that the answer is right: a text called whole has the same
  words, marks, links and list items as an HTML5 parser finds in the string.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{HtmlEntities, HtmlString, LegacyRichHtml, PortableText}

  defp drawn(html) do
    assert {:ok, blocks} = HtmlString.blocks(html), "called lossy: #{html}"
    PortableText.to_html(blocks)
  end

  for {name, html, drawn} <- [
        {"a plain paragraph", "<p>Hello there</p>", "<p>Hello there</p>"},
        {"words outside a paragraph", "Hello", "<p>Hello</p>"},
        {"marks", "<p>a <b>b</b> <i>c</i> <u>d</u> <del>e</del> <code>f</code></p>",
         "<p>a <strong>b</strong> <em>c</em> <u>d</u> <s>e</s> <code>f</code></p>"},
        {"letters written as entities", "<p>Bl&aring;b&aelig;r &ndash; 5&#160;kr &#8364;</p>",
         "<p>Blåbær – 5\u00A0kr €</p>"},
        {"an entity's own name as text", "<p>&amp;aring; AT&T R&D 5 < 6</p>",
         "<p>&amp;aring; AT&amp;T R&amp;D 5 &lt; 6</p>"},
        {"paragraphs in list items", "<ul>\n<li>\n<p>One</p></li><li><p>Two</p></li></ul>",
         "<ul><li>One</li><li>Two</li></ul>"},
        {"a list in a list",
         "<ul><li>a<ol><li>b</li></ol></li><li>c</li></ul><ol><li>d</li></ol>",
         "<ul><li>a<ol><li>b</li></ol></li><li>c</li></ul><ol><li>d</li></ol>"},
        {"a paragraph in a quote", "<blockquote><p>q</p></blockquote>",
         "<blockquote>q</blockquote>"},
        {"line ends in the source", "<h2>H</h2>\r\n\r\n<p>one\n  two<br>three</p>\n",
         "<h2>H</h2><p>one two<br>three</p>"},
        {"an empty line", "<p>a</p><p><br></p><p>b</p>", "<p>a</p><p></p><p>b</p>"},
        {"a div around paragraphs", "<div><p>a</p><p>b</p></div>", "<p>a</p><p>b</p>"},
        {"nothing", "<p><br></p>", ""}
      ] do
    test "whole: #{name}" do
      assert drawn(unquote(html)) == unquote(drawn)
    end
  end

  test "whole: a link keeps its address" do
    assert {:ok, [%{"markDefs" => [%{"href" => "https://a.no/?a=1&b=2"}]}]} =
             HtmlString.blocks(~s(<p><a href="https://a.no/?a=1&amp;b=2">x</a></p>))
  end

  @lossy [
    "<table><tr><td>Name</td><td>Price</td></tr></table>",
    "<td>Name</td><td>Price</td>",
    ~s(<p>Before</p><img src="/cat.png" alt="A cat"><p>After</p>),
    ~s(<p class="lead">a</p>),
    ~s(<p><span style="color:red">a</span></p>),
    ~s(<p><a href="/x" target="_blank">a</a></p>),
    ~s(<p><a name="top"></a>a</p>),
    ~s(<p>a<a href="/x"> </a></p>),
    ~s(<p><a href="javascript:alert(1\)">a</a></p>),
    ~s(<ol start="3"><li>a</li></ol>),
    "<ul><li>a</li></ul><ul><li>b</li></ul>",
    "<ul><li>a<ul><li>b</li></ul></li></ul><ul><li>c</li></ul>",
    "<ul><li>a</li></ul><div><ul><li>b</li></ul></div>",
    "<ul><li><p>a</p><p>b</p></li></ul>",
    "<ol><li>a</li></ol><ul></ul><ol><li>b</li></ol>",
    "<p><b>a<br></b><br></p>",
    "<p>a<b><br></b><br></p>",
    "<p>a<br><b><br></b></p>",
    ~s(<p><a href="#internal:sec1">a</a></p>),
    ~s(<p><a href="https://a.no/?data-link-kind='dam'">a</a></p>),
    "<blockquote><p>a</p><p>b</p></blockquote>",
    "<p>H<sub>2</sub>O</p>",
    "<p>a</p><hr><p>b</p>",
    "<pre>a\n  b</pre>",
    "<p>a</p><!-- wp:more -->",
    "<p>a<br><br></p>",
    "<p>a &check; b</p>",
    "<p>a &copy b</p>",
    "<p>a <b>b</p>",
    "<p>a",
    "<b><p>a</p></b>",
    "<iframe src=\"https://a.no\"></iframe>",
    ~s(<p title="a>b">c</p>)
  ]

  for html <- @lossy do
    test "lossy: #{html}" do
      assert HtmlString.blocks(unquote(html)) == :lossy
    end
  end

  # An annotation list that has no link has no place for an address.
  test "lossy: a link in a field that declares none" do
    field = %{"type" => "richText", "name" => "t", "blocks" => %{"annotations" => []}}
    assert HtmlString.blocks(~s(<p><a href="/x">a</a></p>), field) == :lossy
    assert {:ok, _} = HtmlString.blocks("<p>a</p>", field)
  end

  test "each entity is the character the parser reads" do
    for {name, char} <- HtmlEntities.named() do
      assert LazyHTML.text(LazyHTML.from_fragment("<p>&#{name};</p>")) == char, name
    end
  end

  test "the editor draws a whole string from its blocks, with no name of a part in it" do
    field = %{"type" => "richText", "name" => "t"}
    html = ~s(<div>a\nb <a href="/x">c</a></div>)
    assert LegacyRichHtml.for_editor(html, html, field) == ~s(<p>a b <a href="/x">c</a></p>)
    # A legacy `body` is drawn as before.
    assert LegacyRichHtml.for_editor(html, html, %{field | "name" => "body"}) == html
  end

  # ── Random texts against the parser ──────────────────────────────────────

  @tags ~w(b strong i em u s strike del code span)
  @words [
    "Tea",
    " ",
    "a b",
    "Bl&aring;",
    "&amp;",
    " &ndash; ",
    "\n",
    "x  y",
    "&nbsp;",
    "5 < 6",
    "AT&T",
    "&check;",
    "&copy",
    "&#229;",
    "&lt;b&gt;"
  ]
  @odd [
    "<img src=x>",
    ~s(<span class="q">z</span>),
    "<sup>2</sup>",
    "<!-- c -->",
    "<b>",
    "</i>",
    "<hr>",
    "<td>a</td>",
    "<p>a"
  ]
  @links [
    "/x",
    "https://a.no/?a=1&amp;b=2",
    "javascript:x",
    "",
    "mailto:a@b.no",
    "#internal:sec1",
    "https://a.no/?data-link-kind='dam'"
  ]

  test "random texts: a whole one says what the parser reads, and none is whole by luck" do
    :rand.seed(:exsss, {17, 71, 1567})

    whole =
      for _ <- 1..5_000, html = blocks(2), {:ok, blocks} <- [HtmlString.blocks(html)] do
        out = PortableText.to_html(blocks)
        assert facts(out) == facts(html), "#{html}\nbecame\n#{out}"
        refute Jason.encode!(blocks) =~ ~r/"linkType":"(internal|dam)"/, html
        assert PortableText.from_html(out, blocks) == blocks, html
      end

    assert length(whole) > 500
    refute Enum.any?(@odd, &match?({:ok, _}, HtmlString.blocks("<p>a</p>" <> &1)))
  end

  defp many(max, fun), do: Enum.map_join(1..Enum.random(1..max), fn _ -> fun.() end)

  defp inline(0), do: Enum.random(@words)

  defp inline(n) do
    case Enum.random(1..15) do
      15 ->
        # A line break in a mark and one after it.
        Enum.random(["<b>a<br></b><br>", "<br><i><br></i>", "a<br><br>"])

      k when k in 1..7 ->
        Enum.random(@words)

      k when k in 8..10 ->
        t = Enum.random(@tags)
        "<#{t}>#{many(3, fn -> inline(n - 1) end)}</#{t}>"

      11 ->
        "<br>"

      k when k in 12..13 ->
        ~s(<a href="#{Enum.random(@links)}">#{many(2, fn -> inline(n - 1) end)}</a>)

      14 ->
        Enum.random(@odd)
    end
  end

  defp words(n), do: many(3, fn -> inline(n) end)

  defp blocks(0), do: "<p>#{words(1)}</p>"
  defp blocks(n), do: many(3, fn -> block(n - 1) end)

  defp block(n) do
    case Enum.random(1..10) do
      10 -> Enum.random(["<ul></ul>", "<ol>\n</ol>"])
      1 -> "<p>#{words(2)}</p>"
      2 -> "<h2>#{words(1)}</h2>"
      3 -> "<div>#{Enum.random([words(1), blocks(n)])}</div>"
      4 -> "<blockquote>#{Enum.random([words(1), "<p>#{words(1)}</p>"])}</blockquote>"
      k when k in 5..6 -> list(n)
      7 -> words(1)
      8 -> Enum.random(["\n", "<p></p>", "<p><br></p>"])
      9 -> "<p>#{words(0)}</p>"
    end
  end

  defp list(n) do
    tag = Enum.random(~w(ul ol))

    items =
      many(3, fn ->
        text = Enum.random([words(1), "<p>#{words(1)}</p>", "\n<p>a</p>\n"])

        "<li>" <>
          text <> if(n > 0 and Enum.random([true, false]), do: list(n - 1), else: "") <> "</li>"
      end)

    "<#{tag}>#{items}</#{tag}>"
  end

  # Every word and drawn line break with the elements around it, as the parser
  # builds them, with how many lists and items there are. `b` is `strong`; a
  # paragraph, a div and a span say nothing.
  @same %{"b" => "strong", "i" => "em", "strike" => "s", "del" => "s"}

  defp facts(html) do
    tree = html |> LazyHTML.from_fragment() |> LazyHTML.to_tree()
    count = fn tag -> html |> LazyHTML.from_fragment() |> LazyHTML.query(tag) |> Enum.count() end

    {tree |> lines([]) |> Enum.reject(&match?({_, ""}, &1)) |> joined(),
     Enum.map(~w(ul ol li), count)}
  end

  defp joined(words) do
    words
    |> Enum.reduce([], fn
      {in_, text}, [{in_, before} | rest] -> [{in_, before <> text} | rest]
      word, acc -> [word | acc]
    end)
    |> Enum.reverse()
  end

  @block ~w(p div ul ol li h2 blockquote hr td)

  # What stands between two blocks is a line of its own; a browser does not
  # draw one break at the end of a line.
  defp lines(nodes, in_) do
    nodes
    |> Enum.chunk_by(&match?({tag, _, _} when tag in @block, &1))
    |> Enum.flat_map(&(&1 |> around(in_) |> undrawn()))
  end

  defp undrawn(words) do
    case words |> Enum.reverse() |> Enum.drop_while(&match?({_, ""}, &1)) do
      [{_, "⏎"} | rest] -> Enum.reverse(rest)
      _ -> words
    end
  end

  defp around(nodes, in_), do: Enum.flat_map(nodes, &one(&1, in_))

  defp one(text, in_) when is_binary(text),
    do: [{in_ |> Enum.uniq() |> Enum.sort(), String.replace(text, ~r/[ \n]+/, "")}]

  defp one({:comment, text}, _in), do: [{[:comment], text}]
  # Its marks say nothing: it is drawn the same in and out of them.
  defp one({"br", _, _}, _in), do: [{[:br], "⏎"}]
  defp one({"span", _, nodes}, in_), do: around(nodes, in_)
  defp one({tag, _, nodes}, in_) when tag in ~w(p div), do: lines(nodes, in_)

  defp one({tag, _, nodes}, in_) when tag in ~w(ul ol),
    do: around(nodes, [{tag, Enum.count(in_, &is_tuple/1)} | in_])

  defp one({"a", attrs, nodes}, in_),
    do: around(nodes, ["a " <> (attrs |> Map.new() |> Map.get("href", "")) | in_])

  defp one({tag, _, []}, _in) when tag in ~w(hr img), do: [{[tag], "!"}]
  defp one({tag, _, nodes}, in_) when tag in @block, do: lines(nodes, [tag | in_])
  defp one({tag, _, nodes}, in_), do: around(nodes, [Map.get(@same, tag, tag) | in_])
end
