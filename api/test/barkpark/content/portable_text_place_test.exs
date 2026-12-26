defmodule Barkpark.Content.PortableTextPlaceTest do
  @moduledoc """
  Which annotation, inline object or custom block a dialog is for, when several
  paragraphs use one `_key` (task-0d92fbfe339e82d6). Where it cannot be known, the
  answer says so, and never names the first one.

  Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableText.Place

  @kinds [:annotation, :inline, :block]

  defp value(:annotation, n), do: %{"_type" => "note", "_key" => "m", "text" => "N#{n}"}
  defp value(:inline, n), do: %{"_type" => "chip", "_key" => "m", "label" => "C#{n}"}
  defp value(:block, n), do: %{"_type" => "pic", "_key" => "m", "caption" => "P#{n}"}

  defp paragraph(key, n, defs, more) do
    words = %{"_type" => "span", "_key" => "a", "text" => "før#{n} ", "marks" => []}

    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => defs,
      "children" => [words | more]
    }
  end

  defp text(kind, ns, key \\ &"k#{&1}") do
    Enum.flat_map(ns, fn n ->
      value = value(kind, n)
      marked = %{"_type" => "span", "_key" => "b", "text" => "mark#{n}", "marks" => ["m"]}

      case kind do
        :annotation -> [paragraph(key.(n), n, [value], [marked])]
        :inline -> [paragraph(key.(n), n, [], [value])]
        :block -> [paragraph(key.(n), n, [], []), value]
      end
    end)
  end

  # Where the page says number `n` of them is in the text it posts.
  defp here(html, kind, n) do
    tag = %{
      annotation: "<span data-pt-def=",
      inline: "<span data-pt-object=",
      block: "<div data-pt-block="
    }

    html |> :binary.matches(tag[kind]) |> Enum.at(n - 1) |> elem(0)
  end

  defp pressed(blocks, kind, n, html \\ nil) do
    html = html || PortableText.to_html(blocks)
    Place.pressed(blocks, kind, "m", html, here(html, kind, n), [])
  end

  test "each of several is the one pressed, and only it is replaced" do
    for kind <- @kinds, n <- 1..3 do
      blocks = text(kind, 1..3)
      want = value(kind, n)
      assert {:ok, %{value: ^want, only: false} = place} = pressed(blocks, kind, n)
      assert {:ok, entry} = Place.find(blocks, place)
      new = Map.put(want, "new", "å")
      saved = Place.put(blocks, entry, place, new)

      assert for({_i, _k, v} <- Place.all(saved, kind, "m"), do: v) ==
               for(i <- 1..3, do: if(i == n, do: new, else: value(kind, i)))

      assert Place.put(saved, {elem(entry, 0), nil, new}, place, want) == blocks
    end
  end

  test "as a browser spells the text, with letters of more than one byte before it" do
    blocks = text(:annotation, 1..3)
    html = blocks |> PortableText.to_html() |> String.replace(" <", "&nbsp;<")
    want = value(:annotation, 3)
    assert {:ok, %{value: ^want}} = pressed(blocks, :annotation, 3, html)
  end

  test "the only one needs no place; one of several without a right place is not guessed" do
    for kind <- @kinds do
      blocks = text(kind, 1..2)
      html = PortableText.to_html(blocks)
      want = value(kind, 1)

      assert {:ok, %{value: ^want, only: true}} =
               Place.pressed(text(kind, [1]), kind, "m", nil, nil, [])

      for bad <- [nil, -1, 0, 5, byte_size(html), "7", 1.5],
          do: assert(Place.pressed(blocks, kind, "m", html, bad, []) == :unsure)

      assert Place.pressed(blocks, kind, "m", nil, 3, []) == :unsure
      assert Place.pressed(blocks, kind, "other", html, 3, []) == :gone
    end

    # The page shows two boxes and the text has one: which one is not known.
    html = PortableText.to_html(text(:block, 1..2))
    one = text(:block, [1])
    assert Place.pressed(one, :block, "m", html, here(html, :block, 2), []) == :unsure
  end

  # A browser leaves the link in the new paragraph too, with no words in it.
  test "a link with its own key opens after Enter at its end" do
    link = %{"_type" => "link", "_key" => "m", "href" => "https://1.example/"}
    marked = %{"_type" => "span", "_key" => "b", "text" => "world", "marks" => ["m"]}
    stored = [paragraph("p1", 1, [link], [marked])]
    a = ~s(<a href="https://1.example/" data-pt-def="m">)

    for empty <- ["<br>", " ", "&nbsp;"], n <- [1, 2] do
      html = "<p>før1 #{a}world</a></p><p>#{a}#{empty}</a></p>"
      {at, _} = html |> :binary.matches("<a ") |> Enum.at(n - 1)
      assert {:ok, %{value: ^link}} = Place.pressed(stored, :annotation, "m", html, at, [])
    end

    # And when it is split in two with words in both, before the split is stored.
    html = "<p>før1 #{a}wor</a></p><p>#{a}ld</a></p>"

    for {at, _} <- :binary.matches(html, "<a "),
        do: assert({:ok, %{value: ^link}} = Place.pressed(stored, :annotation, "m", html, at, []))
  end

  # Backspace between two paragraphs, or a link dragged into the paragraph of a note:
  # the text as read keeps both, the second under a key of its own, and the page has
  # "m" on both. It says so with -1.
  test "two brought together in one paragraph are not opened, before and after the save" do
    a = fn n -> ~s(<a href="https://#{n}.example/" data-pt-def="m">words#{n}</a>) end

    link =
      &%{"_type" => "link", "_key" => "m", "href" => "https://#{&1}.example/", "why" => "w#{&1}"}

    words = %{"_type" => "span", "_key" => "b", "text" => "words", "marks" => ["m"]}
    links = for n <- 1..3, do: paragraph("p#{n}", n, [link.(n)], [words])
    note = paragraph("p2", 2, [value(:annotation, 2)], [words])
    span = ~s(<span data-pt-def="m">second</span>)
    opts = [field: %{"blocks" => %{"annotations" => ["link", "note"]}}]

    for {stored, html} <- [
          {Enum.take(links, 2), "<p>før1 #{a.(1)} før2 #{a.(2)}</p>"},
          {links, "<p>før1 #{a.(1)} før2 #{a.(2)}</p><p>før3 #{a.(3)}</p>"},
          {[hd(links), note], "<p>før1 </p><p>#{a.(1)} #{span}</p>"},
          {[hd(links), note], "<p>før1 </p><p>#{span} #{a.(1)}</p>"}
        ] do
      saved = PortableText.from_html(html, stored, opts)
      defs = Enum.flat_map(saved, & &1["markDefs"])
      assert length(defs) == length(stored), html
      assert Enum.count(defs, &(&1["_key"] == "m")) == length(stored) - 1

      for text <- [stored, saved],
          do: assert(Place.pressed(text, :annotation, "m", html, -1, opts) == :unsure)
    end
  end

  # The words of two notes carry nothing but the key. Until the text is saved the
  # stored one has both, and the page does not say whose words were pressed.
  test "two notes brought together are not opened until one is stored for both" do
    stored = text(:annotation, 1..3)
    span = ~s(<span data-pt-def="m">)
    joined = "<p>før1 #{span}mark1</span> før2 #{span}mark2</span></p>"
    html = joined <> "<p>før3 #{span}mark3</span></p>"

    for {at, _} <- :binary.matches(html, span),
        do: assert(Place.pressed(stored, :annotation, "m", html, at, []) == :unsure)

    saved = PortableText.from_html(html, stored, [])

    assert [one, one, three] =
             for(
               {at, _} <- :binary.matches(html, span),
               do: Place.pressed(saved, :annotation, "m", html, at, [])
             )

    assert {:ok, %{value: %{"text" => "N1"}}} = one
    assert {:ok, %{value: %{"text" => "N3"}}} = three
  end

  # The third paragraph has the same as the second, as a copy of it does.
  test "one of two brought together is gone, and a third like it is still there" do
    link =
      &%{"_type" => "link", "_key" => "m", "href" => "https://a.example/", "why" => "w#{&1}"}

    for {tag, value} <- [
          {~s(<span data-pt-def="m">), &value(:annotation, &1)},
          {~s(<a href="https://a.example/" data-pt-def="m">), link}
        ] do
      stored =
        for {n, same} <- [{1, 1}, {2, 2}, {3, 2}] do
          words = %{"_type" => "span", "_key" => "b", "text" => "mark#{n}", "marks" => ["m"]}
          paragraph("p#{n}", n, [value.(same)], [words])
        end

      close = if tag =~ "<a", do: "</a>", else: "</span>"
      marked = fn n -> "før#{n} #{tag}mark#{n}#{close}" end
      html = "<p>#{marked.(1)} #{marked.(2)}</p><p>#{marked.(3)}</p>"

      assert [one, two, _three] =
               for(
                 {at, _} <- :binary.matches(html, tag),
                 do: Place.pressed(stored, :annotation, "m", html, at, [])
               )

      assert {one, two} == {:unsure, :unsure}
    end
  end

  test "one note cut in pieces by bold words, right in the text and in no paragraph" do
    link = %{"_type" => "link", "_key" => "m", "href" => "https://1.example/"}
    a = ~s(<a href="https://1.example/" data-pt-def="m">)

    html =
      "#{a}one</a><strong>#{a}bold</a></strong><p>før2 <span data-pt-def=\"m\">two</span></p>"

    stored = PortableText.from_html(html, [], defs: %{"m" => link})
    [first, second] = [hd(stored), hd(text(:annotation, [2]))]

    for {at, _} <- :binary.matches(html, "<a ") do
      assert {:ok, %{value: ^link} = place} =
               Place.pressed([first, second], :annotation, "m", html, at, [])

      assert {:ok, entry} = Place.find([first, second], place)
      assert [without, ^second] = Place.drop([first, second], entry)
      assert Enum.map(without["children"], & &1["marks"]) == [[], ["strong"]]
    end
  end

  test "one just made is known by the paragraph it was made in" do
    blocks = [one, two] = text(:annotation, 1..2)
    place = Place.made([one], :annotation, "m", value(:annotation, 1))
    copied = %{two | "markDefs" => one["markDefs"]}
    changed = put_in(one, ["markDefs", Access.at(0), "text"], "by another")
    assert {:ok, {0, "k1", _}} = Place.find([changed, copied], place)
    assert Place.find([two], place) == :gone
    assert Place.find([], Place.made([], :annotation, "m", value(:annotation, 1))) == :gone
    assert length(blocks) == 2
  end

  test "a text changed since: moved, edited, taken out" do
    for kind <- [:annotation, :inline] do
      blocks = [one, two, three] = text(kind, 1..3)
      {:ok, place} = pressed(blocks, kind, 2)
      want = value(kind, 2)

      assert {:ok, {0, "k2", ^want}} = Place.find([two, one, three], place)
      assert Place.find([one, three], place) == :gone
      assert Place.find([one], place) == :gone
      assert Place.find([], place) == :gone

      # Somebody else edited it: still that paragraph's.
      edited = put_in(place.value["by"], "other")
      assert {:ok, {1, "k2", ^want}} = Place.find(blocks, edited)
    end
  end

  test "the only one, in a paragraph that got another key" do
    [one] = text(:annotation, [1])
    {:ok, place} = Place.pressed([one], :annotation, "m", nil, nil, [])
    renamed = %{one | "_key" => "new"}
    assert {:ok, {0, "new", _}} = Place.find([renamed], place)
    # Another one with that key in another paragraph is not it.
    assert Place.find(text(:annotation, [2]), place) == :gone
  end

  test "paragraphs with one key, or with none, are told apart by what was opened" do
    for kind <- [:annotation, :inline], key <- ["same", nil] do
      blocks = text(kind, 1..3, fn _n -> key end)
      want = value(kind, 2)
      assert {:ok, %{value: ^want, paragraph: nil} = place} = pressed(blocks, kind, 2)
      assert {:ok, {1, ^key, ^want}} = Place.find(blocks, place)

      twins = text(kind, [1, 1], fn _n -> key end)
      assert pressed(twins, kind, 2) == :unsure
      assert Place.find([Enum.at(blocks, 1), Enum.at(blocks, 1)], place) == :unsure
    end
  end

  test "two with one key in one paragraph" do
    [block] = text(:inline, [1])
    block = Map.update!(block, "children", &(&1 ++ [value(:inline, 2)]))
    assert pressed([block], :inline, 2) == :unsure
  end

  test "taking one off leaves its words, and the others" do
    blocks = [one, two, three] = text(:annotation, 1..3)
    {:ok, place} = pressed(blocks, :annotation, 2)
    {:ok, entry} = Place.find(blocks, place)
    assert [^one, without, ^three] = Place.drop(blocks, entry)
    assert without["markDefs"] == []
    assert Enum.map(without["children"], & &1["text"]) == Enum.map(two["children"], & &1["text"])
    assert Enum.all?(without["children"], &(&1["marks"] == []))
  end
end
