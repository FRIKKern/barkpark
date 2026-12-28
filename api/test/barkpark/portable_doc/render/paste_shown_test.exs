defmodule Barkpark.PortableDoc.Render.PasteShownTest do
  @moduledoc """
  What the page shows of each block, for the paper editor's paste.

  A block copied out of a Paper into a field that does not hold it lands as its words, and only the
  words the page shows. The editor has a table of those (`paste-shown.js`), and this test keeps it true:
  it draws blocks with the page's own renderer and writes down which words show, in order, in
  `test/support/fixtures/paper-editor/paste-shown.json`. `__paste_every_block.test.mjs` pastes the same blocks and
  must land the same words.

  Nothing here lists the keys of a block. Every key the renderer's source reads, in any block, is put with
  a word of its own in every record of every block kind, records inside records too, beside what the
  block holds and alone, so a key shown only when another is empty is found. A key that starts to show
  changes the file, and this test is red until it is written again:

      PASTE_SHOWN=write mix test test/barkpark/portable_doc/render/paste_shown_test.exs

  The paste test is then red until `paste-shown.js` has the key.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  @fixture Path.expand("../../../support/fixtures/paper-editor/paste-shown.json", __DIR__)
  @goldens Path.expand("../../../support/fixtures/pd-parity/*.golden.json", __DIR__)
  @lib Path.expand("../../../../lib/barkpark/portable_doc", __DIR__)
  @priv Path.expand("../../../../priv", __DIR__)

  # A word that is nobody's: the page shows it, or it does not.
  @word "mzkq"

  # Records that are blocks of their own, or runs of text: they are drawn by their own kind.
  @own ~w(heading action paragraph text)

  # Kept or placed, never shown; and a list of blocks where a word would change the kind.
  @not_keys ~w(type unavailable)

  # Two keys that hold the same. Each value of the first beside a filled second.
  @pairs [
    {"code", ["value", "code"], "text"},
    {"code", ["code", "content"], "text"},
    {"code", ["content", "text"], "text"},
    {"blockquote", ["content", "text"], "inline"},
    {"blockquote", ["cite", "attribution"], "text"},
    {"pullquote", ["content", "text"], "inline"},
    {"paragraph", ["content", "text"], "inline"},
    {"heading", ["content", "text"], "inline"},
    {"callout", ["content", "text"], "inline"},
    {"note", ["text", "content"], "text"},
    {"expandable", ["children", "blocks"], "blocks"},
    {"terminal", ["children", "blocks"], "blocks"},
    {"table", ["head", "header"], "cells"},
    {"table", ["header", "columns"], "cells"}
  ]

  defp p(word), do: %{"id" => "x", "type" => "paragraph", "content" => inline(word)}
  defp inline(word), do: [%{"type" => "text", "value" => word}]

  # Blocks whose words show only on a condition, and copies of a list or a table stored another way.
  defp conditions do
    q = fn type, more ->
      Map.merge(%{"id" => "q", "type" => type, "prompt" => "aword", "options" => ["bword"]}, more)
    end

    [
      %{
        "type" => "toc",
        "items" =>
          for(
            {t, l} <- [{"aword", 1}, {"bword", 2}, {"cword", 3}],
            do: %{"text" => t, "level" => l}
          )
      },
      %{
        "type" => "toc",
        "depth" => 1,
        "items" => [%{"text" => "aword", "level" => 2}, %{"text" => "bword", "level" => 3}]
      },
      %{
        "type" => "form",
        "questions" => Enum.map(~w(single multi text yesno scale), &q.(&1, %{}))
      },
      %{
        "type" => "form",
        "questions" => [
          q.("scale", %{
            "scale" => %{"min" => 1, "max" => 3},
            "answer" => "cword",
            "key" => "dword"
          })
        ]
      },
      %{"type" => "image", "alt" => "aword", "caption" => "bword"},
      %{"type" => "api-endpoint", "params" => [%{"name" => "aword"}]},
      %{
        "type" => "field-select",
        "label" => "aword",
        "value" => "b",
        "options" => [
          %{"value" => "a", "label" => "cword"},
          %{"value" => "b", "label" => "dword"}
        ]
      },
      %{
        "type" => "field-select",
        "label" => "aword",
        "value" => "bword",
        "options" => ["cword", "bword"]
      },
      %{
        "type" => "field-select",
        "label" => "aword",
        "value" => "bword",
        "options" => [%{"value" => "bword"}]
      },
      %{
        "type" => "field-reference",
        "label" => "aword",
        "value" => "id-1",
        "_ref_title" => "bword"
      },
      %{"type" => "field-reference", "label" => "aword", "value" => "", "_ref_title" => "bword"},
      %{"type" => "codelist", "label" => "aword", "value" => "id-1", "_code_label" => "bword"},
      %{
        "type" => "task-list",
        "title" => "aword",
        "unavailable" => true,
        "snapshot" => [%{"title" => "bword", "status" => "open"}]
      },
      %{
        "type" => "steps",
        "steps" => [
          %{"title" => "aword", "children" => [], "blocks" => [p("bword")]},
          %{"title" => "cword", "blocks" => [p("dword")]}
        ]
      },
      %{
        "type" => "steps",
        "steps" => [%{"title" => "aword", "children" => [p("bword")], "blocks" => [p("cword")]}]
      },
      %{
        "type" => "tabs",
        "tabs" => [%{"label" => "aword", "children" => [p("bword")], "blocks" => [p("cword")]}]
      },
      %{
        "type" => "code-tabs",
        "tabs" => [%{"label" => "aword", "language" => "bword", "value" => "", "code" => "cword"}]
      },
      %{"type" => "code-tabs", "tabs" => [%{"label" => "aword", "code" => "cword"}]},
      %{
        "type" => "table",
        "head" => ["aword"],
        "rows" => [%{"cells" => ["bword"], "note" => "cword"}]
      },
      %{
        "type" => "table",
        "columns" => [%{"key" => "b", "label" => "aword"}, %{"key" => "a", "label" => "bword"}],
        "rows" => [%{"a" => "cword", "b" => "dword", "secret" => "eword"}]
      },
      %{"type" => "table", "columns" => [%{"key" => "aword"}], "rows" => [%{"aword" => "bword"}]},
      %{
        "type" => "table",
        "rows" => [["aword", %{"content" => [], "text" => "bword"}, %{"value" => "cword"}]]
      },
      %{
        "type" => "list",
        "items" => [%{"content" => [], "text" => "aword"}, %{"value" => "bword"}]
      },
      %{"type" => "table", "header" => true, "rows" => [["aword"], ["bword"]]},
      %{"type" => "table", "rows" => [%{"header" => true, "cells" => ["aword"]}, ["bword"]]},
      %{
        "type" => "table",
        "caption" => "cword",
        "rows" => [[%{"content" => inline("aword"), "note" => "dword"}, %{"text" => "bword"}]]
      },
      %{
        "type" => "list",
        "items" => [
          "aword",
          inline("bword"),
          %{"text" => "cword"},
          %{
            "content" => inline("dword"),
            "text" => "eword",
            "note" => "fword",
            "children" => [%{"type" => "list", "items" => ["gword"]}, p("hword")]
          }
        ]
      },
      %{
        "type" => "note",
        "text" => "cword",
        "slots" => %{
          "label" => [%{"content" => inline("aword")}],
          "body" => [%{"content" => inline("bword")}]
        }
      },
      %{
        "type" => "stage",
        "title" => "cword",
        "source" => true,
        "slots" => %{"title" => [%{"content" => inline("aword")}]}
      },
      %{
        "type" => "card",
        "title" => "eword",
        "slots" => %{
          "action" => [%{"type" => "action", "label" => "cword"}],
          "body" => [p("bword")],
          "title" => [%{"type" => "heading", "text" => "aword"}],
          "other" => [p("dword")]
        }
      },
      %{
        "type" => "callout",
        "title" => "aword",
        "text" => "bword",
        "slots" => %{"body" => [p("cword")], "other" => [p("dword")]}
      },
      %{"type" => "columns", "columns" => [[p("aword"), p("bword")], [], [p("cword")]]},
      %{"type" => "pullquote", "content" => inline("aword"), "cite" => "bword"},
      %{
        "type" => "figure",
        "caption" => "bword",
        "child" => %{"type" => "code", "value" => "aword", "code" => "cword"}
      }
    ]
  end

  # nil for a value of the wrong kind, which is refused before it is stored.
  defp drawn(block) do
    Render.render_block(block, %{style: :article})
  rescue
    _ -> nil
  end

  # The page's text. A tag parts two words; a drawing's source is drawn, not read.
  defp page(block) do
    (drawn(block) || "")
    |> String.replace(~r/<(style|script|title)\b[^>]*>.*?<\/\1>/s, " ")
    |> String.replace(~r/<pre class="mermaid"[^>]*>.*?<\/pre>/s, " ")
    |> String.replace(~r/<[^>]*>/, " ")
  end

  defp words(text), do: ~r/\b[a-h]word\b|#{@word}/ |> Regex.scan(text) |> List.flatten()

  defp shapes do
    [
      text: @word,
      number: 98_712,
      inline: inline(@word),
      blocks: [p(@word)],
      list: [@word],
      record: [%{"label" => @word, "text" => @word, "title" => @word, "name" => @word}]
    ]
  end

  defp kinds do
    for file <- Path.wildcard(@goldens),
        %{"input" => %{"type" => type} = block} <- [file |> File.read!() |> Jason.decode!()],
        do: {type, block}
  end

  # A block under an older name, holding what the one it is now holds. (`tasks` has a golden of its own.)
  defp aliases do
    now = Map.new(kinds())

    for type <- definitions("aliases") |> Map.keys() |> Enum.sort(), type not in Map.keys(now) do
      held =
        case type do
          "quote" -> "blockquote"
          "h" <> _ -> "heading"
          _ -> "list"
        end

      {type, Map.put(now[held], "type", type)}
    end
  end

  # A part of a line, in a paragraph of its own.
  defp marks do
    for type <- Enum.sort(Map.keys(definitions("marks"))) ++ ~w(chip equation mention),
        do: {type, %{"type" => "paragraph", "content" => [%{"type" => type}]}}
  end

  # What the definitions of the core and of every pack say, under "blocks" or "marks".
  defp definitions(part) do
    ["portable_doc/spec", "portable_doc/spec/packs", "portable_doc_app_packs"]
    |> Enum.flat_map(&Path.wildcard(Path.join([@priv, &1, "*.schema.json"])))
    |> Enum.map(&(&1 |> File.read!() |> Jason.decode!() |> get_in(["definitions", part]) || %{}))
    |> Enum.reduce(%{}, &Map.merge/2)
  end

  # Every key the renderer reads: its patterns, its Map calls and its word lists.
  defp keys do
    files = [Path.join(@lib, "slots.ex") | Path.wildcard(Path.join(@lib, "render/*.ex"))]
    source = Enum.map_join(files, "\n", &File.read!/1)

    read =
      ~r/(?:Map\.\w+\([^"\n]{0,80}|get\((?:\w+, )?|\[)"([a-z_][a-zA-Z_]*)"|"([a-z_][a-zA-Z_]*)"\s*=>/
      |> Regex.scan(source, capture: :all_but_first)
      |> Enum.map(&List.last/1)

    listed =
      ~r/~w\(([^)]*)\)/
      |> Regex.scan(source)
      |> Enum.flat_map(&(&1 |> List.last() |> String.split()))

    piped = ~r/get\("([a-z_][a-zA-Z_]*)"/ |> Regex.scan(source) |> Enum.map(&List.last/1)
    declared = for {_, block} <- kinds(), key <- Map.keys(block), do: key

    (read ++ listed ++ piped ++ declared)
    |> Enum.filter(&(&1 =~ ~r/^[a-zA-Z_]+$/))
    |> Enum.uniq()
    |> Enum.sort()
    |> Kernel.--(@not_keys)
  end

  # Every record in a block, as the way down to it, the block itself first.
  defp records(value, way \\ [])

  defp records(%{} = map, way) do
    if way != [] and map["type"] in @own,
      do: [],
      else: [Enum.reverse(way) | Enum.flat_map(map, fn {k, v} -> records(v, [k | way]) end)]
  end

  defp records([first | _], way), do: records(first, [0 | way])
  defp records(_, _), do: []

  defp in_record(block, [], change), do: change.(block)

  defp in_record(block, way, change),
    do: update_in(block, Enum.map(way, &if(&1 == 0, do: Access.at(0), else: &1)), change)

  defp at(block, way), do: Enum.reduce(way, block, &if(&1 == 0, do: hd(&2), else: &2[&1]))

  # For each record of each block kind: the keys that show there, in what shape, and beside what.
  defp sweep do
    keys = keys()

    for(
      {type, block} <- kinds() ++ aliases() ++ marks(),
      way <- records(block),
      do: {type, block, way}
    )
    |> Task.async_stream(
      fn {type, block, way} ->
        beside = Map.delete(at(block, way), "type")

        shown =
          for key <- keys,
              {shape, value} <- shapes(),
              {how, gone} <- [{"beside", []}, {"alone", Map.keys(beside)}],
              put = in_record(block, way, &(&1 |> Map.drop(gone) |> Map.put(key, value))),
              text = page(put),
              String.contains?(text, @word) or String.contains?(text, "98712"),
              do: %{key: key, shape: shape, how: how}

        {type, block, way, shown}
      end,
      ordered: true,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, found} -> found end)
  end

  defp pairs do
    for {type, [first, second], shape} <- @pairs, empty <- [nil, "", " ", [], :filled, :gone] do
      value = fn word ->
        case shape do
          "text" -> word
          "inline" -> inline(word)
          "blocks" -> [p(word)]
          "cells" -> [word]
        end
      end

      other = if second == "text" or shape == "text", do: "bword", else: value.("bword")
      block = %{"type" => type, second => other}
      block = if type == "table", do: Map.put(block, "rows", [["cword"]]), else: block

      case empty do
        :gone -> block
        :filled -> Map.put(block, first, value.("aword"))
        _ -> Map.put(block, first, empty)
      end
    end
  end

  # As it is stored: the same order of keys every time.
  defp ordered(%{} = map),
    do:
      map
      |> Enum.sort()
      |> Enum.map(fn {k, v} -> {k, ordered(v)} end)
      |> Jason.OrderedObject.new()

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value

  defp file do
    sweep = sweep()

    # One line for each record: its keys that show, and in what shape, beside the rest or alone.
    keys =
      for {type, block, way, shown} <- sweep do
        shows = Enum.group_by(shown, & &1.key, &"#{&1.shape} #{&1.how}")
        %{"type" => type, "way" => way, "block" => block, "shows" => shows}
      end

    whole =
      for block <- pairs() ++ conditions(),
          html = drawn(block),
          do: %{
            "block" => block,
            "shows" => words(page(block)),
            "page" => page(block) |> String.split() |> Enum.join(" "),
            "drawn" => html != ""
          }

    kinds =
      for {type, block} <- kinds() ++ aliases(),
          do: %{
            "type" => type,
            "block" => block,
            "page" => page(block) |> String.split() |> Enum.join(" ")
          }

    lines = fn rows -> Enum.map_join(rows, ",\n", &("    " <> Jason.encode!(ordered(&1)))) end

    """
    {
      "kinds": [
    #{lines.(kinds)}
      ],
      "whole": [
    #{lines.(whole)}
      ],
      "keys": [
    #{lines.(keys)}
      ],
      "read": #{Jason.encode!(keys())}
    }
    """
  end

  @tag timeout: 300_000
  test "the words the page shows of each block are the ones written down for the paste" do
    now = file()
    if System.get_env("PASTE_SHOWN") == "write", do: File.write!(@fixture, now)
    written = if File.exists?(@fixture), do: File.read!(@fixture), else: ""

    # A new key the renderer reads and does not show is no news for a paste.
    rows = fn text -> text |> String.split("\n") |> Enum.reject(&(&1 =~ ~r/^\s*"read":/)) end
    changed = rows.(now) -- rows.(written)
    gone = rows.(written) -- rows.(now)

    assert {changed, gone} == {[], []}, """
    The page shows other words than the paste was told. Write them down again (PASTE_SHOWN=write), and
    give each new key its place in assets/paper-editor/src/canvas/paste-shown.js.
    New: #{Enum.map_join(Enum.take(changed, 5), "\n", &String.slice(&1, 0, 300))}
    Gone: #{Enum.map_join(Enum.take(gone, 5), "\n", &String.slice(&1, 0, 300))}
    """
  end

  test "every block kind the definitions know is drawn here" do
    drawn = MapSet.new(kinds(), &elem(&1, 0))

    known = Map.keys(definitions("blocks"))

    assert length(known) > 70
    # A master is drawn as the blocks it stands for, before the page is.
    assert Enum.reject(known, &(&1 in drawn)) == ["master-ref"]
  end
end
