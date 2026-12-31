# From api/: elixir ../planter/plant.exs <sjekk | all | a group: 1 2 3 6 7 8>
# Plants one fault at a time in lib/, runs the tests that guard it, and puts the file back.
# CAUGHT = a test failed with the text we expect. OTHER RED = red for another reason: read it.
# A killed run does not put the file back: git diff --exit-code -- lib after each group.
# NOT SEEN = green with the fault in. NOT VALID = it did not compile, ran no test, or ran out of time.
defmodule Plant do
  def run(["sjekk"]) do
    bad =
      for p <- plants(), {f, old, _new} <- p.edits, n = count(f, old), n != 1, do: {p.id, f, n}

    IO.puts(
      "#{length(plants())} plants, #{length(bad)} with a text that is not there exactly once"
    )

    Enum.each(bad, &IO.inspect/1)
    if bad != [], do: System.halt(1)
  end

  def run(["all"]), do: plants() |> Enum.map(& &1.group) |> Enum.uniq() |> Enum.each(&run([&1]))

  def run([group]) do
    list = Enum.filter(plants(), &(&1.group == group))
    if list == [], do: raise("no plants in group #{group}")
    {kind, out} = list |> Enum.flat_map(& &1.tests) |> Enum.uniq() |> mix()
    IO.puts("CONTROL group #{group}: #{kind} #{sum(out)}")

    if kind != "GREEN" do
      IO.puts(tail(out, 80))
      System.halt(1)
    end

    kinds = Enum.map(list, &one/1)
    IO.puts("SUM group #{group}: " <> inspect(Enum.frequencies(kinds)))
  end

  defp one(p) do
    was = for {f, _, _} <- p.edits, uniq: true, do: {f, File.read!(f)}

    try do
      for {f, old, new} <- p.edits do
        if count(f, old) != 1, do: raise("#{p.id}: the text is not there exactly once in #{f}")
        File.write!(f, String.replace(File.read!(f), old, new))
      end

      {kind, out} = mix(p.tests)

      result =
        case kind do
          "GREEN" -> "NOT SEEN"
          "NO RUN" -> "NOT VALID"
          "RED" -> if out =~ p.red, do: "CAUGHT", else: "OTHER RED"
        end

      IO.puts(
        "\n=== #{result} #{p.id}: #{sum(out)}\n    rule: #{p.rule}\n    person: #{p.person}"
      )

      for [_, name] <- Regex.scan(~r/^ +\d+\) (test .*)$/m, out),
          do: IO.puts("    failed: #{name}")

      IO.puts(if kind == "RED", do: first_failure(out), else: tail(out, 25))
      result
    after
      for {f, text} <- was, do: File.write!(f, text)
    end
  end

  defp mix(args) do
    {out, code} = System.cmd("timeout", ["600", "mix", "test" | args], stderr_to_stdout: true)

    cond do
      code == 124 or ran(out) < 1 -> {"NO RUN", out}
      code == 0 -> {"GREEN", out}
      true -> {"RED", out}
    end
  end

  # Tests that ran: the ones a tag left out are not a green.
  defp ran(out) do
    case Regex.run(~r/(\d+) tests?, \d+ failures?/, sum(out)) do
      [_, n] ->
        left = for [_, m] <- Regex.scan(~r/(\d+) (?:excluded|skipped|invalid)/, sum(out)), do: m
        String.to_integer(n) - Enum.sum(Enum.map(left, &String.to_integer/1))

      nil ->
        0
    end
  end

  defp count(f, text), do: length(String.split(File.read!(f), text)) - 1
  defp tail(out, n), do: out |> String.split("\n") |> Enum.take(-n) |> Enum.join("\n")

  defp sum(out) do
    case Regex.run(~r/^.*\btests?, \d+ failures?.*$/m, out) do
      [line] -> line
      nil -> ""
    end
  end

  defp first_failure(out) do
    lines = String.split(out, "\n")
    at = Enum.find_index(lines, &(&1 =~ ~r/^ +1\) test /)) || 0
    lines |> Enum.slice(at, 22) |> Enum.map_join("\n", &("    | " <> String.slice(&1, 0, 220)))
  end

  @studio "test/barkpark_web/live/studio/"
  @remote "lib/barkpark_web/live/studio/studio_live/handlers/rich_text_remote.ex"
  @shift "lib/barkpark_web/live/studio/studio_live/handlers/rich_text_remote/keyless_shift.ex"
  @search "lib/barkpark_web/live/studio/desk/list_search.ex"

  defp plants do
    [
      %{
        id: "2a-title-match-loses-its-place",
        group: "2",
        rule: "a title that matches stands before a newer row that matches elsewhere",
        person: "the document you typed the name of is under newer ones that only mention it",
        tests: [@studio <> "desk_list_search_test.exs:264"],
        red: ~r/left: +\["Delta memo", "Beta note"\]/,
        edits: [{@search, "    terms = words(q)\n", "    terms = q |> words() |> Enum.take(0)\n"}]
      },
      %{
        id: "2b-last-hit-missing",
        group: "2",
        rule: "a search shows every row it found",
        person: "a document that matches is not in the list",
        tests: [
          @studio <> "desk_list_search_test.exs:192",
          @studio <> "desk_list_search_test.exs:222",
          @studio <> "desk_list_search_test.exs:327"
        ],
        red: ~r/Alpha note|Beta note/,
        edits: [
          {@search, "entries: Rows.published(entries, type, dataset, scope),",
           "entries: Rows.published(Enum.drop(entries, -1), type, dataset, scope),"}
        ]
      },
      %{
        id: "7a-move-in-two-saves-not-seen",
        group: "7",
        rule: "a row B put in and then typed in still counts as moved in front of A's",
        person: "A's words land inside the row B just wrote, with no warning",
        tests: [@studio <> "keyless_row_two_save_insert_test.exs"],
        red: ~r/A's words were merged into B's row/,
        edits: [
          {@shift, "        at_first in RowDraws.firsts(socket, path) or\n",
           "        at_first == RowDraws.first(socket, path, drawn(socket.assigns.editor_form, path)) or\n"}
        ]
      },
      %{
        id: "7b-push-lost",
        group: "7",
        rule: "A's page is sent every number A's socket gives",
        person: "B's words never show in A's open editor",
        tests: [@studio <> "keyless_row_two_save_insert_test.exs"],
        red: ~r/A's page was never sent number/,
        edits: [
          {@remote, "    send_values(socket, values)\n  end\n\n  defp log(",
           "    if flags == %{}, do: socket, else: send_values(socket, values)\n  end\n\n  defp log("}
        ]
      },
      %{
        id: "8a-banner-without-Bs-words",
        group: "8",
        rule: "the hold after a rejoin shows B's words",
        person: "A is told of a conflict but not what B wrote, and types over it",
        tests: [@studio <> "rejoin_api_write_test.exs"],
        red: ~r/banner without B's words/,
        edits: [
          {@remote,
           "  defp banner_texts(:unknown, theirs, view),\n    do: PortableTextMerge.banner(list(view), list(theirs))\n",
           "  defp banner_texts(:unknown, _theirs, _view),\n    do: []\n"}
        ]
      },
      %{
        id: "8b-post-before-the-hold-is-drawn-is-saved",
        group: "8",
        rule: "a key typed before the page drew the hold is held again",
        person: "B's words are gone after A's next key, before A saw them",
        tests: [@studio <> "rejoin_api_write_test.exs"],
        # The assertion right after the wait that was a 200 ms sleep.
        red: ~r/left: +\["one A X"\]/,
        edits: [
          {@remote, "%{seq: seq} = h, _later) when n < seq,",
           "%{seq: seq} = h, _later) when n < 0 and is_integer(seq),"}
        ]
      },
      %{
        id: "1-ceiling-one-too-low",
        group: "1",
        rule: "exactly as many paper titles as the ceiling are read",
        person: "a search stops finding papers by title one paper too early",
        tests: ["test/barkpark/search/paper_title_boundary_test.exs"],
        red: ~r/test saved bound at 19/,
        edits: [
          {"lib/barkpark/search/paper_titles.ex",
           "      n when is_integer(n) and n in 1..@projection_limit -> n\n",
           "      n when is_integer(n) and n in 1..@projection_limit -> n - 1\n"}
        ]
      },
      %{
        id: "3-cancelled-lookup-is-retried",
        group: "3",
        rule: "a lookup the database cut off is not tried again",
        person: "one slow document keeps the database busy again and again",
        tests: ["test/barkpark/edge_projector/reproject_linkers_test.exs:454"],
        red: ~r/left: +\{:error, :statement_timeout\}/,
        edits: [
          {"lib/barkpark/edge_projector/reproject_linkers_worker.ex",
           "        {:cancel, :statement_timeout}\n", "        {:error, :statement_timeout}\n"}
        ]
      },
      %{
        id: "6-workspace-dropped-from-the-read",
        group: "6",
        rule: "a GROQ read stays inside the URL's workspace",
        person: "one customer's query shows another customer's document",
        tests: ["test/barkpark_web/controllers/groq_controller_test.exs:266"],
        red: ~r/\["First"/,
        edits: [
          {"lib/barkpark/groq/document_source.ex",
           "    |> Scope.scope_to_workspace(Keyword.get(opts, :workspace_id), Keyword.get(opts, :project_id))\n    # Typeless read:",
           "    # Typeless read:"}
        ]
      }
    ]
  end
end

Plant.run(System.argv())
