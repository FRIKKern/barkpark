defmodule Barkpark.PortableDoc.BpmlEveryBlockTest do
  @moduledoc """
  What the printer writes, the parser reads. Every block kind Barkpark knows
  (`Spec.Fields.all/0`, and every block golden) prints and reads back, or is on
  `@refused`: the printer says it has no BPML for that kind. A kind that is
  neither, a new one too, fails here.

  `task` on a checklist's `<ul>` was printed and refused by the parser, so a
  Paper holding a checklist could not be pulled or saved as text.
  """
  use ExUnit.Case, async: true

  alias Barkpark.BpmlCorpus
  alias Barkpark.PortableDoc.{Bpml, Spec}
  alias Barkpark.PortableDoc.Bpml.{ListItems, UnprintableError}

  @goldens Path.expand(
             "../../../priv/{portable_doc,portable_doc_app_packs}/goldens/blocks/*.golden.json",
             __DIR__
           )

  # No BPML spelling: the printer refuses these kinds by name, on purpose.
  @refused ~w(
    api-endpoint arrayOf chat-approval chat-plan chat-question chat-thinking chat-todo
    chat-tool-diff code-tabs codelist composite criteria-progress diff duel embed equation
    field-boolean field-color field-datetime field-image field-number field-ref field-reference
    field-select field-slug field-string field-text filetree footnote form gauge-list heatmap
    image localizedText pre-gate-badge questionnaire roadmap sheet stage stat status-legend tabs
    task-board task-detail task-list tasks video
  )

  defp t(value), do: %{"type" => "text", "value" => value}

  # Kinds with no golden, or whose golden holds something else BPML has no spelling for.
  defp examples do
    [
      %{
        "id" => "k",
        "type" => "card",
        "slots" => %{"body" => [%{"type" => "paragraph", "content" => [t("Words.")]}]}
      },
      %{"id" => "m", "type" => "master-ref", "master" => "prices", "version" => "3"},
      %{"id" => "f", "type" => "field-ref", "path" => "/title"}
    ]
  end

  defp cases do
    goldens =
      for path <- @goldens |> Path.wildcard() |> Enum.sort(),
          %{"input" => %{"type" => _} = block} <- [path |> File.read!() |> Jason.decode!()],
          do: {"golden " <> Path.basename(path, ".golden.json"), block}

    shapes = for {name, block} <- BpmlCorpus.shapes(), do: {"shape " <> name, block}
    own = for block <- examples(), do: {"example " <> block["type"], block}
    goldens ++ shapes ++ own
  end

  # :read, {:refused, kind} or {:unread, errors}
  defp read_back(block) do
    case [block] |> Bpml.print_blocks() |> Bpml.parse_copy_blocks() do
      {:ok, [_ | _]} -> :read
      other -> {:unread, other}
    end
  rescue
    e in UnprintableError -> {:refused, {e.kind, to_string(e.type)}}
  end

  test "whatever is printed is read back" do
    unread =
      for {name, block} <- cases(), {:unread, why} <- [read_back(block)], do: {name, why}

    assert unread == []
  end

  test "every kind reads back, or is refused on purpose" do
    results = for {_name, block} <- cases(), do: {block["type"], read_back(block)}
    read = for {kind, :read} <- results, uniq: true, do: kind
    refused = for {kind, {:refused, {:block, kind}}} <- results, uniq: true, do: kind
    known = Enum.uniq(Map.keys(Spec.Fields.all()) ++ Enum.map(results, &elem(&1, 0)))

    undecided = Enum.sort(known -- (read ++ @refused))
    not_refused = Enum.sort(@refused -- refused)

    assert undecided == [],
           "neither read back nor on @refused; add an example or decide: #{inspect(undecided)}"

    assert not_refused == [],
           "on @refused, but the printer does not refuse them by name: #{inspect(not_refused)}"
  end

  # ── checklists ──────────────────────────────────────────────────────────────

  defp checklist(items, extra \\ %{}) do
    Map.merge(
      %{"id" => "c", "type" => "list", "ordered" => false, "task" => true, "items" => items},
      extra
    )
  end

  # A block as the text tells it: an item that only says `checked: false` is the plain item.
  defp told(%{"items" => items} = list), do: Map.put(list, "items", Enum.map(items, &told_item/1))

  defp told_item(%{} = item) do
    item = if item["checked"] == false, do: Map.delete(item, "checked"), else: item

    item =
      if item["children"],
        do: Map.update!(item, "children", fn c -> Enum.map(c, &told/1) end),
        else: item

    if Map.keys(item) == ["content"], do: item["content"], else: item
  end

  defp told_item(item), do: item

  test "a checklist reads back as it was, checked and unchecked, nested, empty, with a link and an id" do
    link = %{"type" => "link", "href" => "https://example.com", "children" => [t("there")]}
    inner = checklist([%{"content" => [t("Under")], "checked" => true}]) |> Map.delete("id")
    item = %{"content" => [t("One")], "checked" => false}

    for {name, block} <- [
          {"unchecked", checklist([item])},
          {"checked", checklist([%{item | "checked" => true}])},
          {"no checked key", checklist([Map.delete(item, "checked")])},
          {"plain item", checklist([[t("One")]])},
          {"both", checklist([item, %{item | "checked" => true}])},
          {"item id", checklist([Map.put(item, "id", "i1")])},
          {"empty", checklist([%{item | "content" => []}])},
          {"link", checklist([%{"content" => [t("See "), link], "checked" => true}])},
          {"nested checklist", checklist([Map.put(item, "children", [inner])])},
          {"nested list",
           checklist([Map.put(item, "children", [%{"type" => "list", "items" => [[t("U")]]}])])},
          {"task false", checklist([[t("One")]], %{"task" => false})}
        ] do
      assert {name, Bpml.parse_copy_blocks(Bpml.print_blocks([block]))} ==
               {name, {:ok, [told(block)]}}

      # What the text leaves out, `checked: false`, comes back with the item's id.
      if name == "item id" do
        {:ok, read} = Bpml.parse_copy_blocks(Bpml.print_blocks([block]))
        assert ListItems.carry(read, [block]) == [block]
      end
    end
  end

  test "a `task` that is not true or false reads back as the text it printed" do
    for value <- ["yes", "", "TRUE"] do
      block = checklist([[t("One")]], %{"task" => value})
      assert Bpml.parse_copy_blocks(Bpml.print_blocks([block])) == {:ok, [block]}
    end

    # Absent stays absent: the plain list does not become a checklist.
    plain = checklist([[t("One")]]) |> Map.delete("task")
    refute Bpml.print_blocks([plain]) =~ "task"
    assert Bpml.parse_copy_blocks(Bpml.print_blocks([plain])) == {:ok, [plain]}
  end

  test "a list whose `task` is a number, a list or a map is kept and named, not written wrong" do
    for value <- [1, 0, 1.5, [], ["true"], %{}, %{"a" => 1}] do
      list = checklist([[t("One")]], %{"task" => value})
      inside = %{"id" => "o", "type" => "list", "items" => [%{"children" => [list]}]}

      for {id, block} <- [{"c", list}, {"o", inside}] do
        bpml = Bpml.print_blocks([block])

        assert bpml =~
                 ~r/\A<kept id="#{id}" type="list" why="[^"]*its task is not true or false[^"]*"\/>\n\z/

        assert {:ok, [_kept]} = Bpml.parse_copy_blocks(bpml)
      end

      # With no id a push could not match it back, so the pull is refused.
      assert_raise UnprintableError, fn -> Bpml.print_blocks([Map.delete(list, "id")]) end
    end
  end

  test "an attribute the printer does not write is still refused on <ul>" do
    assert {:error, [%{code: "unknown-attr", message: message}]} =
             Bpml.parse_copy_blocks(~s(<ul tasks="true"><li>One</li></ul>))

    assert message =~ "tasks="
  end
end
