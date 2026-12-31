# From api/: elixir ../planter/plant.exs <sjekk | group e>
# Plants one fault at a time, runs the tests that are left for that rule, and puts the file back.
# RED = a named test failed. GREEN = the fault was not seen. NO RUN = it did not compile, or ran out of time.
defmodule Plant do
  def run(["sjekk"]) do
    bad = for p <- plants(), {f, old, _new} <- p.edits, n = count(f, old), n != 1, do: {p.id, f, n}
    IO.puts("#{length(plants())} plants, #{length(bad)} with a text that is not there exactly once")
    Enum.each(bad, &IO.inspect/1)
    if bad != [], do: System.halt(1)
  end

  def run([group]) do
    list = Enum.filter(plants(), &(&1.group == group))
    if list == [], do: raise("no plants in group #{group}")
    lines = list |> Enum.flat_map(& &1.tests) |> Enum.uniq()
    {kind, out} = mix(lines)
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
      IO.puts("\n=== #{kind} #{p.id}: #{p.rule}\n    expected: #{p.expect}\n    #{sum(out)}")
      for [_, name] <- Regex.scan(~r/^ +\d+\) (test .*)$/m, out), do: IO.puts("    failed: #{name}")
      IO.puts(if kind == "RED", do: first_failure(out), else: tail(out, 25))
      kind
    after
      for {f, text} <- was, do: File.write!(f, text)
    end
  end

  defp mix(args) do
    {out, code} = System.cmd("timeout", ["420", "mix", "test" | args], stderr_to_stdout: true)

    cond do
      sum(out) == "" -> {"NO RUN", out}
      code == 0 -> {"GREEN", out}
      code == 124 -> {"NO RUN", out}
      true -> {"RED", out}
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

  @pool "test/barkpark/search/documents_retriever_bounded_pool_test.exs"
  @explain ~S"""
    test "EXPLAIN gate: the word match and the title match each use their own index" do
  """

  defp plants do
    [
      %{
        id: "title-index-gin",
        group: "e",
        rule: "the title match has its index, only the GIN index gone",
        tests: [@pool <> ":168"],
        expect: "red where the test asks for documents_title_trgm_idx by name",
        edits: [
          {@pool, @explain,
           @explain <> ~s|    Repo.query!("DROP INDEX documents_title_trgm_idx")\n|}
        ]
      }
    ]
  end
end

Plant.run(System.argv())
