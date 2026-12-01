defmodule BarkparkWeb.Studio.NestedRowMovedFocusTest do
  @moduledoc """
  `RowMovedFocusTest` one level down (#31279 review, task-7248f171e93b95db).
  Sections hold items. A's caret rests in item i1's label; B puts item i0
  in front of i1. The push of the label at items[0] names its innermost
  row, i0 (`RemoteValues.with_row_key/3`), so the page's `takeFocused`
  leaves A's i1 input alone. With no key it set B's i0 label in A's
  focused input, and A's next key saved it into i1, with no banner.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [setup_doc: 1, eventually: 1]
  import BarkparkWeb.RowRejoinPage, only: [tab: 2, assigns: 1, drawn: 1]
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  defp member(name, fields),
    do: %{"type" => "composite", "name" => name, "title" => name, "fields" => fields}

  defp array(name, of), do: %{"name" => name, "title" => name, "type" => "arrayOf", "of" => [of]}
  defp str(n), do: %{"name" => n, "title" => n, "type" => "string"}

  setup %{conn: conn} do
    c = setup_doc(conn)

    fields = [
      str("title"),
      array(
        "sections",
        member("section", [str("note"), array("items", member("item", [str("label")]))])
      )
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "N", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp item(k, l), do: %{"_type" => "item", "_key" => k, "label" => l}
  defp sec(items), do: %{"_type" => "section", "_key" => "s1", "note" => "n1", "items" => items}

  defp store_s(c, items),
    do:
      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{
            "doc_id" => "drafts." <> c.id,
            "title" => "T0",
            "content" => %{"sections" => [sec(items)]}
          },
          "production"
        )

  # Sections of their own keys (#31729 review: Duplicate copies a section's
  # items with their `_key`s).
  defp sec(k, items),
    do: %{"_type" => "section", "_key" => k, "note" => "n" <> k, "items" => items}

  defp store_secs(c, secs) do
    doc = %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => secs}}
    {:ok, _} = Content.upsert_document(c.type, doc, "production")
  end

  defp by_section(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    for s <- doc.content["sections"], i <- s["items"], do: {s["_key"], i["_key"], i["label"]}
  end

  defp keys(secs),
    do: Enum.map(secs || [], &{&1["_key"], Enum.map(&1["items"] || [], fn i -> i["_key"] end)})

  defp b_stores(c, a, secs) do
    store_secs(c, secs)

    assert eventually(fn ->
             render(a) && keys(assigns(a).editor_form["sections"]) == keys(secs)
           end)
  end

  defp labels(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    for s <- doc.content["sections"], i <- s["items"], do: {i["_key"], i["label"]}
  end

  defp label_inputs(view) do
    html = view |> render() |> LazyHTML.from_fragment()

    for li <- LazyHTML.query(html, "#editor-form li[data-row-key] li[data-row-key]"),
        [key] = LazyHTML.attribute(li, "data-row-key"),
        input <- LazyHTML.query(li, ~s(input[name$=".label"])),
        into: %{} do
      [id] = LazyHTML.attribute(input, "id")
      [name] = LazyHTML.attribute(input, "name")
      {id, %{name: name, value: List.first(LazyHTML.attribute(input, "value")), key: key}}
    end
  end

  defp seen(view) do
    [value] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(input[name="_bp_seen"]))
      |> LazyHTML.attribute("value")

    Jason.decode!(value)
  end

  defp opened(c, surface, key), do: opened_where(c, surface, &(&1.key == key))

  defp opened_where(c, surface, mine?) do
    a = tab(c, surface)
    assert_push_event(a, "bp:form-born", %{seqs: seqs}, 3_000)
    seen = Enum.reduce(seqs, Map.put(seen(a), "v", 2), fn {n, s}, acc -> Map.put(acc, n, s) end)
    {id, el} = Enum.find(label_inputs(a), fn {_id, el} -> mine?.(el) end)
    {a, %{id: id, name: el.name, value: el.value, key: el.key, seen: seen, pushes: []}}
  end

  defp patched(a, focus) do
    case label_inputs(a)[focus.id] do
      %{} = el -> %{focus | name: el.name, key: el.key}
      nil -> flunk("the patch removed A's focused input")
    end
  end

  # takeFocused + recordSeen, as RowMovedFocusTest models it.
  defp pushes(a, focus) do
    %{proxy: {ref, _topic, _}} = a

    receive do
      {^ref, {:push_event, "bp:form-remote-values", %{values: values} = p}} ->
        focus = %{focus | pushes: focus.pushes ++ [values]}

        focus =
          case values[focus.name] do
            %{value: v, was: w} = change when is_binary(v) and w == focus.value ->
              if is_binary(change[:key]) and change[:key] != focus.key,
                do: focus,
                else: %{focus | value: v}

            _ ->
              focus
          end

        drawn = drawn(a)

        seen =
          Enum.reduce(p[:seqs] || %{}, focus.seen, fn {name, [was_seq, now]}, seen ->
            shown = if name == focus.name, do: focus.value, else: drawn[name]

            cond do
              shown == values[name].value -> Map.put(seen, name, now)
              Map.has_key?(seen, name) -> seen
              true -> Map.put(seen, name, was_seq)
            end
          end)

        pushes(a, %{focus | seen: seen})

      {^ref, {:push_event, _, _}} ->
        pushes(a, focus)
    after
      300 -> focus
    end
  end

  defp b_inserts(c, a) do
    store_s(c, [item("i0", "l0"), item("i1", "l1")])

    assert eventually(fn ->
             render(a)

             Enum.map(
               get_in(assigns(a).editor_form, ["sections", Access.at(0), "items"]) || [],
               & &1["_key"]
             ) == ["i0", "i1"]
           end)
  end

  defp types(a, focus, text) do
    params =
      a
      |> drawn()
      |> Map.put(focus.name, focus.value <> text)
      |> Map.merge(%{"_target" => [focus.name], "_bp_seen" => Jason.encode!(focus.seen)})

    EditorPost.hook(a, "autosave", params)
  end

  for surface <- [:desk, :studio] do
    @surface surface
    test "#{surface}: push read before the patch: A's input keeps A's words", c do
      store_s(c, [item("i1", "l1")])
      {a, focus} = opened(c, @surface, "i1")
      b_inserts(c, a)
      focus = pushes(a, focus)

      mine = for p <- focus.pushes, Map.has_key?(p, focus.name), do: p[focus.name]

      assert Enum.map(mine, & &1[:key]) == ["i0"],
             "the push of A's nested input names its row: #{inspect(focus.pushes)}"

      before = focus.value
      focus = patched(a, focus)
      assert focus.key == "i1"
      types(a, focus, "X")
      assert before == "l1", "the push set B's words in A's focused input: #{before}"
      assert eventually(fn -> labels(c) == [{"i0", "l0"}, {"i1", "l1X"}] end), inspect(labels(c))
    end

    test "#{surface}: the patch then the push", c do
      store_s(c, [item("i1", "l1")])
      {a, focus} = opened(c, @surface, "i1")
      b_inserts(c, a)
      focus = a |> patched(focus) |> then(&pushes(a, &1))
      assert focus.key == "i1"
      types(a, focus, "X")
      assert eventually(fn -> labels(c) == [{"i0", "l0"}, {"i1", "l1X"}] end), inspect(labels(c))
    end
  end

  @copies [
    swap: "B swaps two sections that hold copies of i1",
    front: "B puts a new section with a copy of i1 in front"
  ]

  defp copies(:swap),
    do:
      {[sec("s1", [item("i1", "a")]), sec("s2", [item("i1", "b")])],
       [sec("s2", [item("i1", "b")]), sec("s1", [item("i1", "a")])],
       [{"s2", "i1", "b"}, {"s1", "i1", "aX"}]}

  defp copies(:front),
    do:
      {[sec("s1", [item("i1", "a")])],
       [sec("s0", [item("i1", "z")]), sec("s1", [item("i1", "a")])],
       [{"s0", "i1", "z"}, {"s1", "i1", "aX"}]}

  # The push of a nested string names its innermost row alone, so it is
  # sent only while the rows it sits in stayed in place (#31729 review).
  for surface <- [:desk, :studio], {kind, name} <- @copies do
    @surface surface
    @kind kind
    test "#{surface}: #{name}: A's input keeps A's words", c do
      {before, b_after, want} = copies(@kind)
      store_secs(c, before)
      {a, focus} = opened_where(c, @surface, &(&1.name == "doc[sections][0].items[0].label"))
      b_stores(c, a, b_after)
      focus = pushes(a, focus)
      shown = focus.value
      assert shown == "a", "A's focused input took #{inspect(shown)}: #{inspect(focus.pushes)}"
      types(a, patched(a, focus), "X")
      assert eventually(fn -> by_section(c) == want end), inspect(by_section(c))
    end
  end
end
