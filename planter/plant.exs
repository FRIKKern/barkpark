# From api/: elixir ../planter/plant.exs <sjekk | f>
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

  @groq "test/barkpark_web/controllers/groq_large_dataset_test.exs"
  @source "lib/barkpark/groq/document_source.ex"
  @batch "lib/barkpark/groq/document_source/batch_probe.ex"
  @strict ~S"""
  "jsonb_path_query_array(?, 'strict $.** \\? (exists(@._ref))._ref') \\?| ?",
  """
  @lax ~S"""
  "jsonb_path_query_array(?, 'lax $.** \\? (exists(@._ref))._ref') \\?| ?",
  """

  defp plants do
    [
      %{
        id: "references-index",
        group: "f",
        rule: "references() can use its index, fault in document_source.ex only (as before)",
        tests: [@groq <> ":170"],
        expect: "green, as it was on c928b383: then the shorter test files did not cause it",
        edits: [{@source, @strict, @lax}]
      },
      %{
        id: "references-index-batch",
        group: "f",
        rule: "references() can use its index, fault in batch_probe.ex only",
        tests: [@groq <> ":170"],
        expect: "unknown: shows which of the two places the test looks at",
        edits: [{@batch, @strict, @lax}]
      },
      %{
        id: "references-index-both",
        group: "f",
        rule: "references() can use its index, fault in both places",
        tests: [@groq <> ":170"],
        expect: "red: no query names documents_content_refs_idx",
        edits: [{@source, @strict, @lax}, {@batch, @strict, @lax}]
      }
    ]
  end
end

Plant.run(System.argv())
