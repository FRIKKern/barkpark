defmodule Barkpark.Content.EditorDayPtProbeTest do
  use ExUnit.Case, async: true
  alias Barkpark.Content.PortableText, as: PT

  defp span(t, m \\ [], k \\ "s"), do: %{"_type" => "span", "_key" => k, "text" => t, "marks" => m}
  defp block(t, more \\ %{}), do: Map.merge(%{"_type" => "block", "_key" => "a", "style" => "normal", "markDefs" => [], "children" => [span(t)]}, more)
  defp show(name, v), do: IO.puts("OBS pt #{name}: #{inspect(v, limit: :infinity, printable_limit: :infinity)}")

  test "probes" do
    # a pause after a space
    one = PT.from_html("<p>Hello&nbsp;</p>", [])
    two = PT.from_html("<p>Hello world</p>", one)
    show("pause after space", Enum.map(two, &Enum.map(&1["children"], fn c -> c["text"] end)))
    show("nbsp still differs from post on third save", PT.from_html("<p>Hello world again</p>", two) |> hd() |> get_in(["children", Access.at(0), "text"]))

    lead = [block("Intro words", %{"style" => "lead", "align" => "center"})]
    show("custom style drawn", PT.to_html(lead))
    show("custom style edited", PT.from_html("<p>Intro words!</p>", lead))
    show("h2 edited", PT.from_html("<h2>Intro!</h2>", [block("Intro", %{"style" => "h2"})]) |> hd() |> Map.get("style"))
    show("custom list edited", PT.from_html("<ul><li>one!</li></ul>", [block("one", %{"listItem" => "check", "level" => 1, "checked" => true})]))

    for {n, html} <- [
          {"text", "First line\nSecond line\n\nThird & 5 < 6 <ok>"},
          {"li p", "<ul><li><p>One</p></li><li><p>Two</p></li></ul>"},
          {"table", "<table><tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>"},
          {"img", "<p>Before</p><img src=\"/a.png\" alt=\"A cat\"><p>After</p>"},
          {"figure", "<figure><img src=\"/a.png\"><figcaption>Cap</figcaption></figure>"},
          {"entities", "<p>Bl&aring;b&aelig;r &ndash; 5&nbsp;kr &#8211; &hellip; &rsquo;</p>"},
          {"pre", "<pre>a\n  b\nc</pre>"},
          {"hr", "<p>a</p><hr><p>b</p>"},
          {"iframe", "<p>a</p><iframe src=\"https://player.example/1\"></iframe>"},
          {"quote p", "<blockquote><p>One</p><p>Two</p></blockquote>"},
          {"sup", "<p>H<sub>2</sub>O m<sup>2</sup></p>"},
          {"style", "<style>p{color:red}</style><p>a</p>"},
          {"dl", "<dl><dt>Term</dt><dd>Words</dd></dl>"},
          {"h2 in li", "<ul><li><h2>One</h2></li></ul>"},
          {"attr gt", "<p>See <a href=\"/a\" title=\"a > b\">link</a> now</p>"},
          {"section", "<section>One</section><section>Two</section>"}
        ] do
      show("new " <> n, PT.from_html(html, []) |> Enum.map(fn b -> {b["style"], b["listItem"], Enum.map(b["children"] || [], & &1["text"])} end))
    end

    obj = %{"_type" => "price", "_key" => "o", "label" => "a > b", "n" => 1}
    b = [block("x", %{"children" => [span("Buy "), obj, span(" now", [], "t")]})]
    html = PT.to_html(b)
    raw = String.replace(html, "&gt;", ">")
    show("inline object raw gt", PT.from_html(String.replace(raw, " now", " now!"), b))
    show("inline object ok", PT.from_html(String.replace(html, " now", " now!"), b))
    # duplicated paragraph with a link; split of a block; joined blocks
    link = %{"_type" => "link", "_key" => "l1", "href" => "/a", "rel" => "x"}
    lb = [block("", %{"children" => [span("See ", [], "s1"), span("this", ["l1"], "s2"), span(" page", [], "s3")], "markDefs" => [link]})]
    h = PT.to_html(lb)
    show("link drawn", h)
    show("split in link", PT.from_html("<p>See <a href=\"/a\" data-pt-def=\"l1\">th</a></p><p><a href=\"/a\" data-pt-def=\"l1\">is</a> page</p>", lb))
    show("table text typed", PT.from_html("<p>a</p><p><br></p><p>b</p>", [block("a")]))
    show("emoji", PT.from_html("<p>Hi 👩‍👩‍👧 there😀</p>", [block("Hi 👩‍👩‍👧 there")]) |> hd() |> Map.get("children"))
    show("combining", PT.from_html("<p>e\u0301a</p>", [block("ea")]) |> hd() |> Map.get("children"))
    show("nfd", PT.from_html("<p>cafe\u0301 x</p>", [block("cafe x")]) |> hd() |> Map.get("children"))
    show("only br lines", PT.from_html("<p>a<br>b<br></p>", [block("a\nb")]))
    show("leading ws", PT.from_html("<p>\u00A0a</p>", [block(" a")]))
  end
end
