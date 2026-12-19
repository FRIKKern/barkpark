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

  # The bounds of the markdown_too_costly net (FromMarkdown.Budget, #27337:
  # 1,000,000,000 reductions and 256,000,000 bytes per import). The net is
  # not on main; these are its stated bounds, read here as numbers.
  @net_reductions 1_000_000_000
  @net_bytes 256_000_000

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
        {reductions, bytes} = net_reading(fn -> FromMarkdown.read(md) end)
        plan = TextWork.plan(md)
        read = plan.depths |> Enum.take(c["cut"]) |> length()

        IO.puts(
          "text-work #{inspect(name)}: work #{plan.work} (budget #{TextWork.budget()}), cut at line #{c["cut"]} " <>
            "(#{read} lines read); net reading #{reductions} reductions of #{@net_reductions}, " <>
            "#{bytes} bytes of #{@net_bytes}"
        )

        {name, plan.work, reductions, bytes}
      end

    assert length(rows) >= 5

    for {name, work, reductions, bytes} <- rows do
      assert work > TextWork.budget(), name
      assert reductions < @net_reductions, "#{name}: #{reductions} reductions"
      assert bytes < @net_bytes, "#{name}: #{bytes} bytes"
    end
  end

  # The reductions an import spends and the memory its process holds at the
  # end, the import's result still alive: what the net reads.
  defp net_reading(fun) do
    parent = self()

    spawn_link(fn ->
      {:reductions, r0} = Process.info(self(), :reductions)
      result = fun.()
      {:reductions, r1} = Process.info(self(), :reductions)
      {:memory, heap} = Process.info(self(), :memory)
      {:binary, bins} = Process.info(self(), :binary)
      bin_bytes = bins |> Enum.uniq_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      _ = :erlang.phash2(result)
      send(parent, {:reading, r1 - r0, heap + bin_bytes})
    end)

    receive do
      {:reading, r, b} -> {r, b}
    after
      120_000 -> flunk("the import did not finish")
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
        step = max(1, div(length(lines), 6))

        readings =
          for n <- Enum.uniq(Enum.to_list(1..length(lines)//step) ++ [length(lines)]) do
            part = lines |> Enum.take(n) |> Enum.join("\n")
            {n, TextWork.plan(part).work, earmark_work(part)}
          end

        IO.puts(
          "text-work #{inspect(unquote(name))}: " <>
            Enum.map_join(readings, ", ", fn {n, w, e} ->
              "first #{n} lines count #{w} >= Earmark #{e}"
            end)
        )

        for {n, work, earmark} <- readings do
          assert earmark > 0

          assert work >= earmark,
                 "first #{n} lines: the count #{work} is below Earmark's #{earmark}"
        end
      end
    end
  end

  # What Earmark scans to read `markdown`: every line its line scanner types,
  # lookahead included, at every level it re-reads (a quote's or list item's
  # lines are scanned again, their markers stripped), each 2 + its bytes after
  # Earmark expands its tabs, as markdown-it's own count takes a line and its
  # characters. Each Parser.parse/3 (one per level read) wraps its lines in
  # two empty lines of its own, ["" | lines ++ [""]]; they are not lines of
  # the text, so their 2 + 2 is taken off once per parse.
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

    work = collect(pid, 0)
    for mfa <- [@scan, @parse], do: :erlang.trace_pattern(mfa, false, [:local])
    work
  end

  defp collect(pid, work) do
    receive do
      {:trace, ^pid, :call, call} ->
        collect(pid, work + scanned(call))

      {:parsed, ^pid} ->
        drain(pid, :erlang.trace_delivered(pid), work)
    after
      60_000 -> flunk("Earmark did not finish")
    end
  end

  defp scanned({EarmarkParser.LineScanner, :type_of, [{line, _lnb} | _]}),
    do: 2 + byte_size(EarmarkParser.Helpers.expand_tabs(line))

  defp scanned({EarmarkParser.Parser, :parse, _}), do: -4

  # Every trace message the parse sent is in the mailbox once trace_delivered answers.
  defp drain(pid, ref, work) do
    receive do
      {:trace, ^pid, :call, call} ->
        drain(pid, ref, work + scanned(call))

      {:trace_delivered, _, ^ref} ->
        work
    end
  end
end
