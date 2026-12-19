defmodule Barkpark.PortableDoc.FromMarkdownTextWorkTest do
  @moduledoc """
  The Markdown import counts its work from the text alone and cuts where
  `@portable-doc/text` cuts. The cases are portable-doc's
  `fixtures/text-work/work-cases.json`, copied by
  `scripts/copy-portable-doc-cases.mjs` (never by hand; its SOURCE records
  the portable-doc commit, and `shared_cases_copy_test.exs` checks the copy).
  """
  use ExUnit.Case, async: false

  alias Barkpark.PortableDoc.FromMarkdown
  alias Barkpark.PortableDoc.FromMarkdown.TextWork

  @copy Path.expand(
          "../../support/fixtures/portable-doc-text-work/text-work/work-cases.json",
          __DIR__
        )
  @pack Path.expand(
          "../../../priv/portable_doc/spec/text-work.rules.json",
          __DIR__
        )
  @external_resource @copy
  @external_resource @pack

  @shared @copy |> File.read!() |> Jason.decode!()
  @cases @shared["cases"]

  # The bounds of the markdown_too_costly net (FromMarkdown.Budget, #27337,
  # branch feat-markdown-budget): 1,000,000,000 reductions, 256,000,000 bytes
  # of memory and a result of at most 40 x 500,000 bytes in external term
  # format. Its watchdog polls the worker while it runs and kills it when
  # `reductions > max` or `memory + every binary's size > max` (no binary
  # deduplicated), and the worker's max_heap_size caps its total heap at the
  # same bytes. The net is not on main; these are its stated bounds and its
  # formula, read here as numbers.
  @net_reductions 1_000_000_000
  @net_bytes 256_000_000
  @net_output_bytes 40 * 500_000

  @disagreement TextWork.disagreement_cases()

  # A text too big to store is named by how it is built (portable-doc's
  # fixtures/text-work/cases.mjs WORK_GENERATED); each is built again here.
  @generators %{
    "'> ' x 300 + 'l0', then '\\n> l' + i for i = 1, 2, … until 500,000 characters" =>
      {:up_to, "\n> l"},
    "'> ' x 300 + 'l0', then '\\nl' + i for i = 1, 2, … until 500,000 characters (lazy lines)" =>
      {:up_to, "\nl"},
    "'- ' x 250,000 + 'end' (one line)" => :one_line,
    "120,000 items of '- a' + i + '\\n  - b\\n\\n  c' + i, joined by '\\n'" => :split_items,
    "'# T\\n\\n' + 'a *b* ' x 70,000 + '\\n\\nafter'" => :marked_paragraph
  }

  defp markdown(%{"markdown" => md}), do: md
  defp markdown(%{"generator" => name}), do: build(Map.fetch!(@generators, name))

  defp build({:up_to, sep}) do
    Stream.iterate(1, &(&1 + 1))
    |> Enum.reduce_while(String.duplicate("> ", 300) <> "l0", fn i, s ->
      if byte_size(s) < 500_000, do: {:cont, s <> sep <> Integer.to_string(i)}, else: {:halt, s}
    end)
  end

  defp build(:one_line), do: String.duplicate("- ", 250_000) <> "end"

  defp build(:split_items),
    do: Enum.map_join(0..(120_000 - 1), "\n", &"- a#{&1}\n  - b\n\n  c#{&1}")

  defp build(:marked_paragraph),
    do: "# T\n\n" <> String.duplicate("a *b* ", 70_000) <> "\n\nafter"

  defp cut_cases, do: Enum.filter(@cases, fn {_, c} -> c["cut"] != nil end)

  test "the copy holds cases, every generator is known, and its rules are the pack's, word for word" do
    assert map_size(@cases) >= 60
    assert length(cut_cases()) >= 5

    for {name, c} <- @cases, Map.has_key?(c, "generator") do
      assert Map.has_key?(@generators, c["generator"]), "unknown generator #{inspect(name)}"
      md = markdown(c)
      assert byte_size(md) == c["bytes"], name
      assert length(TextWork.lines(md)) == c["lines"], name
    end

    pack = @pack |> File.read!() |> Jason.decode!()
    assert pack["budget"] == TextWork.budget()
    assert pack["rule"] == TextWork.rules()
    assert map_size(@shared["rules"]) >= 4
    for {key, text} <- @shared["rules"], do: assert(pack["rule"][key] == text, key)
    assert pack["rule"]["blankLine"] =~ "empty or holds only spaces and tabs"
    assert pack["rule"]["blockStart"] =~ "right after a blank line"
  end

  test "every shared case: each line's depth, the work and the cut line are portable-doc's" do
    for {name, c} <- @cases do
      plan = TextWork.plan(markdown(c))
      assert plan.work == c["work"], "#{name}: work #{plan.work}, portable-doc #{c["work"]}"

      assert plan.cut == c["cut"],
             "#{name}: cut #{inspect(plan.cut)}, portable-doc #{inspect(c["cut"])}"

      if c["depths"], do: assert(plan.depths == c["depths"], "#{name}: depths differ")
    end
  end

  describe "FromMarkdown cuts at the shared cut line" do
    for {name, c} <- @shared["cases"], c["cut"] != nil do
      @tag timeout: 120_000
      test name do
        c = @cases[unquote(name)]
        md = markdown(c)
        {head, tail} = md |> TextWork.lines() |> Enum.split(c["cut"])
        {head_blocks, kept} = head |> Enum.join("\n") |> FromMarkdown.read()

        rest =
          case tail |> Enum.join(" ") |> String.split() |> Enum.join(" ") do
            "" ->
              []

            text ->
              [%{"type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}]
          end

        assert FromMarkdown.read(md) == {head_blocks ++ rest, kept}
      end
    end
  end

  @tag timeout: 600_000
  test "each shape the budget is meant for is cut by it before the markdown_too_costly net would fire" do
    rows =
      for {name, c} <- cut_cases() do
        md = markdown(c)
        net = net_reading(fn -> FromMarkdown.read(md) end)
        plan = TextWork.plan(md)

        IO.puts(
          "text-work #{inspect(name)}: work #{plan.work} (budget #{TextWork.budget()}), cut at line #{c["cut"]}; " <>
            "net peaks over #{net.samples} samples: #{net.reductions} reductions of #{@net_reductions}, " <>
            "memory + binaries #{net.memory} of #{@net_bytes}, binaries #{net.binary}, " <>
            "heap #{net.heap} of #{@net_bytes}, result #{net.output} of #{@net_output_bytes} bytes"
        )

        {name, plan.work, net}
      end

    assert length(rows) >= 5

    for {name, work, net} <- rows do
      assert work > TextWork.budget(), name
      assert net.samples >= 2, "#{name}: #{net.samples} samples"
      assert net.reductions > 0 and net.heap > 0, "#{name}: nothing read"
      assert net.reductions < @net_reductions, "#{name}: #{net.reductions} reductions"
      assert net.memory < @net_bytes, "#{name}: memory + binaries #{net.memory} bytes"
      assert net.binary < @net_bytes, "#{name}: binaries #{net.binary} bytes"
      assert net.heap < @net_bytes, "#{name}: heap #{net.heap} bytes"
      assert net.output < @net_output_bytes, "#{name}: result #{net.output} bytes"
    end
  end

  # What the net's watchdog reads, read the same way: the import runs in a
  # worker of its own, polled without pause from start to finish, and read
  # once more at the end with its result still alive. Each reading keeps the
  # peak of the worker's reductions, its memory plus every binary it holds
  # (summed, none deduplicated, as the watchdog sums them), the binaries
  # alone, and its total heap in bytes (what max_heap_size caps).
  defp net_reading(fun) do
    parent = self()

    worker =
      spawn(fn ->
        receive do
          :go -> :ok
        end

        result = fun.()
        send(parent, {:done, self(), :erlang.external_size(result)})

        receive do
          :release -> :erlang.phash2(result)
        end
      end)

    ref = Process.monitor(worker)
    send(worker, :go)
    net = poll(worker, %{samples: 0, reductions: 0, memory: 0, binary: 0, heap: 0, output: nil})
    send(worker, :release)

    receive do
      {:DOWN, ^ref, :process, ^worker, :normal} -> net
      {:DOWN, ^ref, :process, ^worker, reason} -> flunk("the import died: #{inspect(reason)}")
    after
      120_000 -> flunk("the import did not end")
    end
  end

  defp poll(worker, net) do
    receive do
      {:done, ^worker, output} -> %{sample(worker, net) | output: output}
      {:DOWN, _, :process, ^worker, reason} -> flunk("the import died: #{inspect(reason)}")
    after
      0 -> poll(worker, sample(worker, net))
    end
  end

  @word :erlang.system_info(:wordsize)

  defp sample(worker, net) do
    case Process.info(worker, [:reductions, :memory, :binary, :total_heap_size]) do
      [reductions: r, memory: memory, binary: bins, total_heap_size: words] ->
        binary = Enum.reduce(bins, 0, fn {_id, size, _refs}, sum -> sum + size end)

        %{
          net
          | samples: net.samples + 1,
            reductions: max(net.reductions, r),
            memory: max(net.memory, memory + binary),
            binary: max(net.binary, binary),
            heap: max(net.heap, words * @word)
        }

      nil ->
        net
    end
  end

  describe "the count is never below Earmark's own per-line work" do
    test "the disagreement shapes are shared cases" do
      for name <- @disagreement, do: assert(Map.has_key?(@cases, name), name)
    end

    for name <- @disagreement do
      test name do
        md = markdown(@cases[unquote(name)])
        lines = TextWork.lines(md)
        %{depths: depths} = TextWork.plan(md)
        {by_line, parses} = earmark_work(md)

        assert parses >= 1
        assert map_size(by_line) > 0

        for lnb <- Map.keys(by_line),
            do: assert(lnb in 1..length(lines), "Earmark read line #{lnb}, not in the text")

        rows =
          for {{line, d}, i} <- Enum.with_index(Enum.zip(lines, depths)) do
            {i, (d + 1) * (2 + byte_size(line)), Map.get(by_line, i + 1, 0)}
          end

        IO.puts(
          "text-work #{inspect(unquote(name))}: #{length(rows)} lines, #{parses} parses; per line " <>
            Enum.map_join(rows, ", ", fn {i, w, e} -> "#{i}: #{w} >= #{e}" end)
        )

        below =
          for {i, w, e} <- rows, w < e, do: "line #{i}: the count #{w} is below Earmark's #{e}"

        assert below == [], Enum.join(below, "; ")
      end
    end
  end

  # What Earmark scans to read `markdown`, line by line: every line its line
  # scanner types, lookahead included, at every level it re-reads (a quote's
  # or list item's lines are scanned again, their markers stripped), each
  # 2 + its bytes after Earmark expands its tabs, as markdown-it's own count
  # takes a line and its characters. Each scanned line carries its line
  # number in the text (from 1): a parse of k lines starting at line L
  # numbers them L .. L + k - 1. Each Parser.parse/3 (one per level read)
  # wraps its lines in two empty lines of its own, numbered L - 1 and L + k;
  # they are not lines of the text, so they are not counted. Returns the
  # work per line number and the number of parses.
  @scan {EarmarkParser.LineScanner, :type_of, 3}
  @parse {EarmarkParser.Parser, :parse, 3}

  defp earmark_work(markdown) do
    parent = self()

    pid =
      spawn(fn ->
        receive do
          :go -> :ok
        end

        EarmarkParser.as_ast(markdown, gfm: true, smartypants: false)
        send(parent, {:parsed, self()})
      end)

    # A pattern set on a module not yet loaded matches nothing.
    for {mod, _, _} = mfa <- [@scan, @parse] do
      Code.ensure_loaded!(mod)
      assert :erlang.trace_pattern(mfa, true, [:local]) == 1
    end

    :erlang.trace(pid, true, [:call])
    send(pid, :go)

    reading = collect(pid, {%{}, 0, MapSet.new()})
    for mfa <- [@scan, @parse], do: :erlang.trace_pattern(mfa, false, [:local])
    {by_line, parses, _wrappers} = reading
    {by_line, parses}
  end

  defp collect(pid, reading) do
    receive do
      {:trace, ^pid, :call, call} ->
        collect(pid, scanned(call, reading))

      {:parsed, ^pid} ->
        drain(pid, :erlang.trace_delivered(pid), reading)
    after
      60_000 -> flunk("Earmark did not finish")
    end
  end

  # A parse's lines are all scanned before any level inside it is parsed,
  # so the wrapper numbers of the latest parse are the ones in play.
  defp scanned({EarmarkParser.Parser, :parse, [lines, options, _]}, {by_line, parses, _}),
    do: {by_line, parses + 1, MapSet.new([options.line - 1, options.line + length(lines)])}

  defp scanned({EarmarkParser.LineScanner, :type_of, [{line, lnb} | _]}, {by_line, parses, wrap}) do
    if line == "" and MapSet.member?(wrap, lnb) do
      {by_line, parses, MapSet.delete(wrap, lnb)}
    else
      cost = 2 + byte_size(EarmarkParser.Helpers.expand_tabs(line))
      {Map.update(by_line, lnb, cost, &(&1 + cost)), parses, wrap}
    end
  end

  # Every trace message the parse sent is in the mailbox once trace_delivered answers.
  defp drain(pid, ref, reading) do
    receive do
      {:trace, ^pid, :call, call} ->
        drain(pid, ref, scanned(call, reading))

      {:trace_delivered, _, ^ref} ->
        reading
    end
  end
end
