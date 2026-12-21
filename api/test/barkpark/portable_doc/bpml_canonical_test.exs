defmodule Barkpark.PortableDoc.BpmlCanonicalTest do
  @moduledoc """
  `Bpml.Canonical.normalize/1`, the rewrites its moduledoc lists (`rules/0`)
  and nothing more. Over every stored document the suite carries, and in each
  rule's own case, nothing is lost: no character, no mark on a character, no
  link, no checked state, no block, no item child, no slot. Each alias the
  printer reads moves its body whole; and a block whose two names hold
  different bodies is not normalised away, so a push may not change it.
  """
  use ExUnit.Case, async: true

  alias Barkpark.BpmlStoredDocuments
  alias Barkpark.PortableDoc.Bpml
  alias Barkpark.PortableDoc.Bpml.{Canonical, ListItems, Printer, WriteWall}
  alias Barkpark.PortableDoc.Bpml.Canonical.AliasKey
  alias Barkpark.PortableDoc.Render

  @printer Path.expand("../../../lib/barkpark/portable_doc/bpml/printer.ex", __DIR__)

  defp t(v), do: %{"type" => "text", "value" => v}

  defp carried!(blocks) do
    printed = Bpml.print_blocks(blocks)
    assert {:ok, parsed} = Bpml.parse_blocks(printed)
    assert parsed == Canonical.normalize(blocks)
    parsed
  end

  # The print does not carry all of the block: a push may not change it.
  defp unshown!([block]) do
    paths = WriteWall.unshown(block, block)
    assert paths != []
    paths
  end

  # The count is read from the list, so no test types it.
  test "the definition is closed: the moduledoc numbers rules/0, in order" do
    {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(Canonical)
    listed = Regex.scan(~r/^\s*(\d+)\. `:(\w+)`/m, doc, capture: :all_but_first)

    assert Enum.map(listed, fn [n, _] -> String.to_integer(n) end) ==
             Enum.to_list(1..length(Canonical.rules()))

    assert Enum.map(listed, fn [_, name] -> String.to_atom(name) end) == Canonical.rules()
  end

  # ── rule 6: one table, read by the printer and by the normal form ────────────

  # A key list written at one of printer.ex's reads, a call split over lines too.
  defp literal_reads(source \\ File.read!(@printer)) do
    ~r/(?:alias_get|plain_alias|plain_body|aliased|plain_aliased)\(\s*\w+,\s*\[[^\]]*"[^\]]*\]/s
    |> Regex.scan(source)
    |> List.flatten()
  end

  # Each `{block type, key}` printer.ex names where it reads the table.
  defp table_reads(source \\ File.read!(@printer)) do
    ~r/(?:aliased|plain_aliased|plain_body|alias_keys)\(\s*(?:\w+,\s*)?"([^"]+)",\s*"([^"]+)"\s*\)/s
    |> Regex.scan(source, capture: :all_but_first)
    |> Enum.map(&List.to_tuple/1)
  end

  test "the scans find a key list and a table read, each split over lines" do
    source = """
    alias_get(
      b,
      ["one", "two"]
    )
    aliased(
      b,
      "code",
      "value"
    )
    """

    assert [_] = literal_reads(source)
    assert table_reads(source) == [{"code", "value"}]
  end

  test "printer.ex reads every alias from Printer.aliases/0, and the normal form has no copy" do
    assert literal_reads() == [],
           "printer.ex writes a key list at a read; put it in Printer.aliases/0"

    rows = MapSet.new(Printer.aliases(), fn {type, _scope, key, _keys, _shape} -> {type, key} end)
    named = table_reads()
    assert length(named) >= 20

    for pair <- named do
      assert pair in rows, "printer.ex reads #{inspect(pair)}; Printer.aliases/0 lacks it"
    end

    assert {:module, AliasKey} = Code.ensure_loaded(AliasKey)
    refute function_exported?(AliasKey, :reads, 0)
  end

  # One case per aliased key: a golden block with its body moved from the key
  # the parser writes to the alias prints, round-trips, and normalizes to the
  # golden itself.
  @golden_for %{"quote" => "blockquote"}

  # Goldens that do not print at all (a heading with no level in the section
  # golden, a link annotation mark in the paragraph golden): a plain sample.
  @plain_para %{
    "type" => "paragraph",
    "content" => [%{"type" => "text", "value" => "Plain words."}]
  }
  @samples %{
    "section" => %{"type" => "section", "blocks" => [@plain_para]},
    "paragraph" => @plain_para
  }

  for {type, scope, key, order, _shape} <- Printer.aliases(), ak <- order, ak != key do
    test "#{type}: a body under #{inspect(ak)} moves whole to #{inspect(key)}" do
      type = unquote(type)

      golden =
        Map.get_lazy(@samples, type, fn ->
          BpmlStoredDocuments.golden(Map.get(@golden_for, type, type)) |> Map.put("type", type)
        end)

      aliased = move_key(golden, unquote(Macro.escape(scope)), unquote(key), unquote(ak))

      refute aliased == golden
      carried!([aliased])
      assert Canonical.normalize([aliased]) == Canonical.normalize([golden])
    end
  end

  defp move_key(m, :block, from, to), do: rename(m, from, to)

  defp move_key(m, {:each, list_key}, from, to),
    do: Map.update!(m, list_key, &Enum.map(&1, fn item -> rename(item, from, to) end))

  defp rename(m, from, to) when is_map_key(m, from) do
    {v, rest} = Map.pop!(m, from)
    Map.put(rest, to, v)
  end

  defp rename(m, _from, _to), do: m

  # A plain-text body flattens to its string only when each run is exactly
  # type and value (marks empty); a run holding any other key keeps its shape.
  for {type, scope, _key, order, :plain} <- Printer.aliases(), ak <- order do
    test "#{type}: a run holding a key besides type, value and marks under #{inspect(ak)} is not flattened" do
      scope = unquote(Macro.escape(scope))
      plain = put_body(unquote(type), scope, unquote(ak), [t("words")])
      keyed = put_body(unquote(type), scope, unquote(ak), [Map.put(t("words"), "_key", "k1")])

      refute inspect(Canonical.normalize([plain])) =~ "\"type\" => \"text\""
      assert inspect(Canonical.normalize([keyed])) =~ ~s("_key" => "k1")
    end
  end

  defp put_body(type, :block, key, body), do: %{"type" => type, key => body}

  defp put_body(type, {:each, list_key}, key, body),
    do: %{"type" => type, list_key => [%{key => body}]}

  test "a block whose two names hold different bodies is not normalised away, and is unshown" do
    both = %{"type" => "paragraph", "content" => [t("shown")], "text" => "dropped by the print"}
    assert Canonical.normalize([both]) == [both]
    assert ".text" in unshown!([both])

    heading = %{"type" => "heading", "level" => 2, "text" => "shown", "content" => [t("hidden")]}
    unshown!([heading])
  end

  test "the same body under both names is one body" do
    same = %{"type" => "paragraph", "content" => [t("one body")], "text" => "one body"}
    carried!([same])
  end

  # ── rules 7 and 8 ───────────────────────────────────────────────────────────

  test "rule 7: an empty text node with decorator marks only is dropped; one with an annotation is not" do
    decorated = %{
      "type" => "paragraph",
      "content" => [t("a"), %{"type" => "text", "value" => "", "marks" => ["strong"]}, t("b")]
    }

    assert [%{"content" => [%{"value" => "ab"}]}] = carried!([decorated])

    annotated = %{
      "type" => "paragraph",
      "content" => [t("a"), %{"type" => "text", "value" => "", "marks" => ["k1"]}]
    }

    assert Canonical.normalize([annotated]) |> hd() |> Map.get("content") |> length() == 2
  end

  test "rule 8: a step with no body has an empty one; no other absent list is filled" do
    steps = %{"type" => "steps", "steps" => [%{"title" => "No body"}]}
    assert [%{"steps" => [%{"blocks" => []}]}] = Canonical.normalize([steps])
    carried!([steps])

    list = %{"type" => "list"}
    assert Canonical.normalize([list]) == [list]
  end

  # ── rules 9 to 13 ───────────────────────────────────────────────────────────

  test "rule 9: an empty marks list is dropped" do
    para = %{
      "type" => "paragraph",
      "content" => [t("a"), %{"type" => "text", "value" => "b", "marks" => []}]
    }

    lossless!(para)
    assert [%{"content" => [%{"type" => "text", "value" => "ab"}]}] = carried!([para])
  end

  test "rule 10: a bare string beside inline nodes, and a single inline node, are inline lists" do
    mixed = %{"type" => "paragraph", "content" => ["hi < there ", t("friend")]}
    lossless!(mixed)
    assert [%{"content" => [%{"value" => "hi < there friend"}]}] = carried!([mixed])

    single = %{"type" => "paragraph", "content" => t("solo")}
    lossless!(single)
    assert [%{"content" => [%{"value" => "solo"}]}] = carried!([single])

    # A list of strings alone is not inline content (a byline's items).
    byline = %{"type" => "byline", "items" => ["a", "b"]}
    assert Canonical.normalize([byline], [:inline_shape]) == [byline]
  end

  test "rule 11: a byline value-map item is its string" do
    byline = %{"type" => "byline", "items" => [%{"value" => "Epic · wave 6"}, "plain"]}
    lossless!(byline)
    assert [%{"items" => ["Epic · wave 6", "plain"]}] = carried!([byline])

    other = %{"type" => "byline", "items" => [%{"value" => "v", "note" => "kept"}]}
    assert Canonical.normalize([other]) == [other]
  end

  test "rule 12: a bare-string note is a note with that text" do
    notes = %{"type" => "notes", "items" => ["A remedy < & >"]}
    lossless!(notes)
    assert [%{"items" => [%{"text" => "A remedy < & >"}]}] = carried!([notes])
  end

  test "rule 13: a step's nil or false children is dropped" do
    body = [%{"type" => "paragraph", "content" => [t("Visible legacy body")]}]

    for absent <- [nil, false] do
      steps = %{"type" => "steps", "steps" => [%{"children" => absent, "blocks" => body}]}
      lossless!(steps)
      assert [%{"steps" => [%{"blocks" => ^body} = step]}] = carried!([steps])
      refute is_map_key(step, "children")
    end
  end

  test "rule 14: a bare-string list item is the inline array of its text" do
    list = %{"type" => "list", "items" => ["Ship < it", "x"]}
    lossless!(list)
    assert [%{"items" => [[%{"value" => "Ship < it"}], [%{"value" => "x"}]]}] = carried!([list])
    assert Canonical.normalize([list], Canonical.rules() -- [:bare_item]) == [list]
  end

  test "rule 15: a list item's words only in text move to content" do
    plain = %{"type" => "list", "items" => [%{"text" => "Build"}]}
    lossless!(plain)
    assert [%{"items" => [[%{"value" => "Build"}]]}] = carried!([plain])

    ided = %{"type" => "list", "items" => [%{"id" => "b", "text" => "Build", "content" => []}]}
    lossless!(ided)

    assert [%{"items" => [%{"id" => "b", "content" => [%{"value" => "Build"}]} = it]}] =
             carried!([ided])

    refute is_map_key(it, "text")

    # Words in both, or a key the printer cannot spell, are not rewritten.
    both = %{"type" => "list", "items" => [%{"text" => "a", "content" => [t("b")]}]}
    other = %{"type" => "list", "items" => [%{"id" => "o", "text" => "a", "audit" => 1}]}
    assert Canonical.normalize([both]) == [both]
    assert Canonical.normalize([other]) == [other]
  end

  test "rule 16: a child list typed by an alias is a list" do
    child = fn type, extra ->
      Map.merge(%{"type" => type, "items" => [[t("Build")]]}, extra)
    end

    item = fn c -> %{"id" => "p", "content" => [t("Plan")], "children" => [c]} end

    for {type, extra, want} <- [
          {"bulletList", %{}, %{"type" => "list"}},
          {"ordered-list", %{}, %{"type" => "list", "ordered" => true}},
          {"numbered_list", %{}, %{"type" => "list", "ordered" => true}}
        ] do
      list = %{"type" => "list", "items" => [item.(child.(type, extra))]}
      lossless!(list)
      assert [%{"items" => [%{"children" => [got]}]}] = carried!([list])
      assert Map.take(got, ["type", "ordered"]) == want
    end

    # An ordered alias that already holds an `ordered` key is not rewritten.
    held = %{"type" => "list", "items" => [item.(child.("ordered-list", %{"ordered" => false}))]}
    assert Canonical.normalize([held]) == [held]
  end

  # Rule 1 rewrites only a mark node that is exactly its type and children, or
  # type, value and its own marks; any other key on the node is something the
  # print drops, so normalize leaves it and the wall refuses it.
  @strong_children [%{"type" => "text", "value" => "seen"}]
  @mark_node_extras [
    {"a strong node also holding a value", %{"value" => "HIDDEN"}},
    {"a strong node carrying its own em mark", %{"marks" => ["em"]}},
    {"a strong node carrying a link", %{"href" => "/x"}}
  ]

  for {name, extra} <- @mark_node_extras do
    test "rule 1 loses nothing: #{name} is not rewritten, and is unshown" do
      node =
        Map.merge(
          %{"type" => "strong", "children" => @strong_children},
          unquote(Macro.escape(extra))
        )

      block = %{"type" => "paragraph", "content" => [node]}
      lossless!(block)
      assert Canonical.normalize([block]) == [block]
      unshown!([block])
    end
  end

  test "rule 1 loses nothing: an em node carrying an annotation mark is not rewritten, and is unshown" do
    node = %{"type" => "em", "children" => @strong_children, "marks" => ["k1"]}
    block = %{"type" => "paragraph", "content" => [node]}
    lossless!(block)
    assert Canonical.normalize([block]) == [block]
    unshown!([block])
  end

  # ── the reader sees the same thing before and after ─────────────────────────

  test "rule 1: a code node and a code mark render the same" do
    node = %{
      "type" => "paragraph",
      "content" => [t("run "), %{"type" => "code", "value" => "mix test"}]
    }

    assert Render.render_blocks([node]) == Render.render_blocks(Canonical.normalize([node]))
  end

  test "rule 2: an expandable's children and blocks render the same" do
    golden = BpmlStoredDocuments.golden("expandable")
    children = rename(golden, "blocks", "children")

    assert Render.render_blocks([children]) ==
             Render.render_blocks(Canonical.normalize([children]))
  end

  # ── the property, over every stored-document fixture ────────────────────────

  test "no character, no mark on a character, no link, no checked state, no block, no item child, no slot" do
    {files, blocks} = sweep!(BpmlStoredDocuments.all())
    IO.puts("fixtures read: #{files}; blocks: #{blocks}")
  end

  test "the sweep fails when it reads no fixture or no block" do
    assert_raise ExUnit.AssertionError, ~r/read no stored-document fixture/, fn -> sweep!([]) end
    assert_raise ExUnit.AssertionError, ~r/read no block/, fn -> sweep!([{"empty.json", []}]) end
  end

  defp sweep!(documents) do
    assert documents != [], "the sweep read no stored-document fixture"

    checked =
      for {file, blocks} <- documents, {block, i} <- Enum.with_index(blocks) do
        lossless!(block, "#{file} blocks[#{i}]")
      end

    assert checked != [], "the sweep read no block"
    {length(documents), length(checked)}
  end

  defp lossless!(block, where \\ "the case") do
    after_ = Canonical.normalize([block])

    assert letters([block]) == letters(after_), "#{where}: a character changed"
    assert sub_multiset?(marks([block]), marks(after_)), "#{where}: a mark was lost"

    assert tally(collect([block], "href")) == tally(collect(after_, "href")),
           "#{where}: a link moved"

    assert count_checked([block]) == count_checked(after_), "#{where}: a checked state was lost"

    assert tally(block_types([block])) == tally(block_types(after_)),
           "#{where}: a block was lost"

    assert item_children([block]) == item_children(after_), "#{where}: an item child was lost"
    assert tally(slot_names([block])) == tally(slot_names(after_)), "#{where}: a slot was lost"
  end

  # Item children, counted wherever a list item holds them.
  defp item_children(%{"items" => items} = m) when is_list(items) do
    own = for %{"children" => c} <- items, is_list(c), reduce: 0, do: (n -> n + length(c))
    own + (m |> Map.values() |> Enum.map(&item_children/1) |> Enum.sum())
  end

  defp item_children(m) when is_map(m),
    do: m |> Map.values() |> Enum.map(&item_children/1) |> Enum.sum()

  defp item_children(l) when is_list(l), do: l |> Enum.map(&item_children/1) |> Enum.sum()
  defp item_children(_), do: 0

  defp slot_names(%{"slots" => %{} = slots} = m),
    do: Map.keys(slots) ++ (m |> Map.values() |> Enum.flat_map(&slot_names/1))

  defp slot_names(m) when is_map(m), do: m |> Map.values() |> Enum.flat_map(&slot_names/1)
  defp slot_names(l) when is_list(l), do: Enum.flat_map(l, &slot_names/1)
  defp slot_names(_), do: []

  # Every non-space character of every string, except keys that hold names
  # (`type`, `marks`) or numbers written as strings (`level`).
  defp letters(term),
    do:
      term
      |> strings()
      |> Enum.flat_map(&String.graphemes/1)
      |> Enum.reject(&(&1 =~ ~r/\s/))
      |> tally()

  defp strings(m) when is_map(m),
    do:
      m
      |> Enum.reject(fn {k, _} -> k in ["type", "marks", "level"] end)
      |> Enum.flat_map(fn {_, v} -> strings(v) end)

  defp strings(l) when is_list(l), do: Enum.flat_map(l, &strings/1)
  defp strings(s) when is_binary(s), do: [s]
  defp strings(_), do: []

  @mark_nodes ~w(strong em code underline strike)

  # The marks on visible text, one entry per mark per text run: a text node's
  # own marks, plus every mark of the mark nodes it sits in (a mark node's type
  # and its own `marks`), so a mark lost off a node shows as a missing entry.
  defp marks(term), do: marks(term, [])

  defp marks(%{"type" => "text", "value" => v} = n, held) when is_binary(v) and v != "",
    do: held ++ own_marks(n)

  defp marks(%{"type" => t, "value" => v} = n, held)
       when t in @mark_nodes and is_binary(v) and v != "",
       do: held ++ [t | own_marks(n)] ++ marks(Map.drop(n, ["type", "value", "marks"]), held)

  defp marks(%{"type" => t, "children" => cs} = n, held) when t in @mark_nodes,
    do:
      marks(cs, held ++ [t | own_marks(n)]) ++
        marks(Map.drop(n, ["type", "children", "marks"]), held)

  defp marks(m, held) when is_map(m), do: m |> Map.values() |> Enum.flat_map(&marks(&1, held))
  defp marks(l, held) when is_list(l), do: Enum.flat_map(l, &marks(&1, held))
  defp marks(_, _held), do: []

  defp own_marks(n), do: n |> Map.get("marks") |> List.wrap() |> Enum.filter(&is_binary/1)

  defp sub_multiset?(a, b) do
    tb = tally(b)
    Enum.all?(tally(a), fn {k, n} -> Map.get(tb, k, 0) >= n end)
  end

  defp collect(m, key) when is_map(m),
    do: List.wrap(Map.get(m, key)) ++ (m |> Map.values() |> Enum.flat_map(&collect(&1, key)))

  defp collect(l, key) when is_list(l), do: Enum.flat_map(l, &collect(&1, key))
  defp collect(_, _), do: []

  defp count_checked(term), do: term |> collect("checked") |> Enum.count(&(&1 == true))

  # Block types at block positions only: the top level, the keys that hold
  # blocks, slots, a step's body (any of its three keys) and list item children.
  # Inline content is never walked, so inline nodes are never counted.
  @block_keys ~w(blocks children child columns)

  defp block_types(l) when is_list(l), do: Enum.flat_map(l, &block_types/1)

  defp block_types(%{"type" => t} = b) when is_binary(t),
    do: [list_name(t, b) | nested_blocks(b)]

  defp block_types(%{} = m), do: nested_blocks(m)
  defp block_types(_), do: []

  defp nested_blocks(m) do
    from_keys =
      for k <- @block_keys, v = Map.get(m, k), is_list(v) or is_map(v), do: block_types(v)

    slots = for {_n, v} <- Map.get(m, "slots") || %{}, do: block_types(v)

    steps =
      for s <- List.wrap(Map.get(m, "steps")),
          is_map(s),
          k <- ["blocks", "children", "content"],
          is_list(s[k]),
          do: block_types(s[k])

    items =
      for it <- List.wrap(Map.get(m, "items")),
          is_map(it),
          do: block_types(Map.get(it, "children") || [])

    List.flatten([from_keys, slots, steps, items])
  end

  # A list under an alias name is the one list it was (rule 16 renames it).
  defp list_name(t, b), do: if(ListItems.list?(b), do: "list", else: t)

  defp tally(list), do: Enum.frequencies(list)
end
