defmodule Barkpark.PortableDoc.FromMarkdownKeptBackTest do
  @moduledoc """
  `FromMarkdown.KeptBack`: the portabledoc fences an import keeps back, and the
  errors of their own blocks, at the place the blocks would have taken.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Content.Warnings
  alias Barkpark.PortableDoc.FromMarkdown
  alias Barkpark.PortableDoc.FromMarkdown.KeptBack

  @bad ~s([{"id": "h", "type": "heading", "level": 9, "text": "Nine"}])
  @markdown "# Plan\n\nText.\n\n```portabledoc\n#{@bad}\n```\n"

  test "read lists the kept-back fence at its code block and keeps blocks/1's output" do
    {blocks, fences} = KeptBack.read(@markdown)
    assert blocks == FromMarkdown.blocks(@markdown)
    assert Enum.at(blocks, 2) == %{"type" => "code", "value" => @bad}
    assert fences == [%{source: @bad, path: "/blocks/2"}]
  end

  test "a spliced fence, a plain code fence and a non-list fence report nothing" do
    good = ~s([{"type": "divider"}])
    assert {_, []} = KeptBack.read("```portabledoc\n#{good}\n```\n\n```\n#{@bad}\n```\n")

    {_, fences} =
      KeptBack.read(
        "```portabledoc\n{\"type\": \"divider\"}\n```\n\n```portabledoc\nnot json\n```"
      )

    assert length(fences) == 2
    assert KeptBack.errors(fences) == []
  end

  test "a fence's errors sit where its blocks would have been" do
    second = ~s([{"type": "divider"}, {"type": "heading", "level": 0, "text": "x"}])
    {_, fences} = KeptBack.read("Text.\n\n```portabledoc\n#{second}\n```\n")

    assert [%{code: :value_not_allowed, path: "/blocks/2/level"}] = KeptBack.errors(fences)
  end

  test "check reports a new fence error once, and not again over a paper that holds it" do
    Warnings.reset()
    {blocks, fences} = KeptBack.read(@markdown)

    assert KeptBack.check([], fences) == :ok

    assert [%{code: "portable_doc_invalid", violations: [%{path: "/blocks/2/level"}]}] =
             Warnings.drain()

    assert KeptBack.check(blocks, fences) == :ok
    assert Warnings.drain() == []
  end

  # A fence an earlier import spliced, before #27350 refused `from: 0`, is
  # stored as its own blocks. The same fence is now kept back: its errors are
  # the stored blocks' own, so they stay old.
  describe "a fence the stored blocks hold spliced" do
    setup do
      previous = Application.get_env(:barkpark, :portable_doc_refuse_new_errors)
      Application.put_env(:barkpark, :portable_doc_refuse_new_errors, true)
      on_exit(fn -> Application.put_env(:barkpark, :portable_doc_refuse_new_errors, previous) end)
      :ok
    end

    @legacy ~s([{"type": "code", "value": "x = 1", "emphasis": [{"from": 0, "tone": "comment"}]}])

    defp legacy_markdown(text), do: "# Plan\n\n#{text}\n\n```portabledoc\n#{@legacy}\n```\n"

    # What the import stored before: the heading, the paragraph, then the
    # fence's blocks in place of a code block (a write may mint an id).
    defp legacy_stored(ids?) do
      {blocks, [%{path: "/blocks/2"}]} = KeptBack.read(legacy_markdown("Text."))
      spliced = Jason.decode!(@legacy)
      spliced = if ids?, do: Enum.map(spliced, &Map.put(&1, "id", "b-2")), else: spliced
      Enum.take(blocks, 2) ++ spliced
    end

    test "re-publishing the same Markdown adds no error" do
      {_, fences} = KeptBack.read(legacy_markdown("Text."))
      assert [%{code: :value_not_allowed}] = KeptBack.errors(fences)

      assert KeptBack.check(legacy_stored(false), fences) == :ok
      assert KeptBack.check(legacy_stored(true), fences) == :ok
    end

    test "unchanged mixed fences keep a multi-block run and a literal code block" do
      run = Jason.decode!(@legacy) ++ [%{"type" => "divider"}]
      source = Jason.encode!(run)
      markdown = "```portabledoc\n#{source}\n```\n\n```portabledoc\n#{@bad}\n```\n"
      {blocks, fences} = KeptBack.read(markdown)
      stored = run ++ [List.last(blocks)]

      assert KeptBack.preserve_unchanged(stored, blocks, fences) == stored
      assert KeptBack.preserve_unchanged(tl(stored), blocks, fences) == blocks
      assert KeptBack.preserve_unchanged(stored ++ run, blocks, fences) == blocks

      appended = blocks ++ [%{"type" => "divider"}]
      assert KeptBack.preserve_unchanged(stored, appended, fences) == appended
    end

    test "an edited callout returns the original import for the normal write path" do
      callout = ~s([{"type":"callout","text":"Edited"}])
      markdown = legacy_markdown("```portabledoc\n#{callout}\n```")
      {blocks, fences} = KeptBack.read(markdown)

      stored_callout = %{
        "type" => "callout",
        "content" => [%{"type" => "text", "value" => "Note"}]
      }

      stored = List.replace_at(legacy_stored(true), 1, stored_callout)

      assert KeptBack.preserve_unchanged(stored, blocks, fences) == blocks
    end

    test "a plain code fence with identical JSON stays literal" do
      markdown = "```\n#{@legacy}\n```\n\n```portabledoc\n#{@bad}\n```\n"
      {blocks, fences} = KeptBack.read(markdown)
      stored = Jason.decode!(@legacy) ++ [List.last(blocks)]
      assert KeptBack.preserve_unchanged(stored, blocks, fences) == blocks
    end

    test "an unrelated edit adds no error" do
      {_, fences} = KeptBack.read(legacy_markdown("Other text.\n\nAnd a new paragraph."))
      assert [%{path: "/blocks/3/emphasis/0/from"}] = KeptBack.errors(fences)

      assert KeptBack.check(legacy_stored(false), fences) == :ok
      assert KeptBack.check(legacy_stored(true), fences) == :ok
    end

    test "a fresh invalid fence beside it is still refused" do
      fresh = ~s([{"type": "heading", "level": 9, "text": "Nine"}])
      {_, fences} = KeptBack.read(legacy_markdown("Text.") <> "\n```portabledoc\n#{fresh}\n```\n")
      assert length(fences) == 2

      assert {:error, {:halted, message}} = KeptBack.check(legacy_stored(false), fences)
      assert message =~ "adds 1 PortableDoc error(s): value_not_allowed at /blocks/3/level"
      refute message =~ "emphasis"
    end

    test "one stored run exempts one fence: a duplicate of it is new" do
      md = legacy_markdown("Text.") <> "\n```portabledoc\n#{@legacy}\n```\n"
      {_, fences} = KeptBack.read(md)
      assert [%{path: "/blocks/2"}, %{path: "/blocks/3"}] = fences

      for ids? <- [false, true] do
        assert {:error, {:halted, message}} = KeptBack.check(legacy_stored(ids?), fences)

        assert message =~
                 "adds 1 PortableDoc error(s): value_not_allowed at /blocks/3/emphasis/0/from"
      end

      assert KeptBack.check(legacy_stored(false) ++ Jason.decode!(@legacy), fences) == :ok
    end

    test "one stored code block exempts one fence: a duplicate of it is new" do
      md = legacy_markdown("Text.") <> "\n```portabledoc\n#{@legacy}\n```\n"
      {blocks, fences} = KeptBack.read(legacy_markdown("Text."))
      assert [_] = fences
      {_, two} = KeptBack.read(md)

      assert KeptBack.check(blocks, fences) == :ok
      assert {:error, {:halted, message}} = KeptBack.check(blocks, two)

      assert message =~
               "adds 1 PortableDoc error(s): value_not_allowed at /blocks/3/emphasis/0/from"
    end

    test "matches never share a stored block, and every fence that can be matched is" do
      a = hd(Jason.decode!(@legacy))
      b = %{"type" => "code", "value" => @legacy}
      first = %{source: @legacy, path: "/blocks/0"}
      second = %{source: Jason.encode!([b, a]), path: "/blocks/1"}
      assert [_] = KeptBack.errors([second])

      assert KeptBack.check([a, b, a], [first, second]) == :ok
      assert {:error, {:halted, _}} = KeptBack.check([a, b], [first, second])
    end

    test "a fence matched to a run it shares with a later fence keeps the later one new" do
      a = hd(Jason.decode!(@legacy))
      b = %{"type" => "code", "value" => @legacy}

      fences = [
        %{source: @legacy, path: "/blocks/0"},
        %{source: Jason.encode!([b, a]), path: "/blocks/1"}
      ]

      assert {:error, {:halted, message}} = KeptBack.check([b, a], fences)

      assert message =~
               "adds 1 PortableDoc error(s): value_not_allowed at /blocks/2/emphasis/0/from"
    end

    test "on a tie in count, the earlier fence is the one matched" do
      a = hd(Jason.decode!(@legacy))
      b = %{"type" => "code", "value" => @legacy, "emphasis" => a["emphasis"]}

      fences = [
        %{source: @legacy, path: "/blocks/0"},
        %{source: Jason.encode!([b]), path: "/blocks/1"},
        %{source: Jason.encode!([a]), path: "/blocks/2"}
      ]

      assert {:error, {:halted, message}} = KeptBack.check([b, a], fences)

      assert message =~
               "adds 1 PortableDoc error(s): value_not_allowed at /blocks/2/emphasis/0/from"

      refute message =~ "/blocks/1/"
    end

    test "11 copies of a fence over 10 stored copies: only the 11th is new, at once" do
      stored = List.duplicate(%{"type" => "code", "value" => @legacy}, 10)
      fences = for i <- 0..10, do: %{source: @legacy, path: "/blocks/#{i}"}

      {micros, result} = :timer.tc(fn -> KeptBack.check(stored, fences) end)
      assert {:error, {:halted, message}} = result

      assert message =~
               "adds 1 PortableDoc error(s): value_not_allowed at /blocks/10/emphasis/0/from"

      assert micros < 500_000
    end

    # Three groups that want no stored block in common: 15 copies of a fence
    # over 15 stored copies, a fence nothing holds, and the [A, B, A] case a
    # greedy pick gets wrong. Each is matched apart from the others.
    defp three_groups(order) do
      dup = String.replace(@legacy, "x = 1", "y = 2")
      fresh = ~s([{"type": "heading", "level": 9, "text": "Nine"}])
      a = hd(Jason.decode!(@legacy))
      b = %{"type" => "code", "value" => @legacy}

      groups = %{
        dups: {List.duplicate(dup, 15), List.duplicate(%{"type" => "code", "value" => dup}, 15)},
        unmatched: {[fresh], []},
        aba: {[@legacy, Jason.encode!([b, a])], [a, b, a]}
      }

      {sources, stored} =
        Enum.reduce(order, {[], []}, fn name, {sources, stored} ->
          {more_sources, more_stored} = Map.fetch!(groups, name)
          {sources ++ more_sources, stored ++ more_stored}
        end)

      fences = Enum.with_index(sources, &%{source: &1, path: "/blocks/#{&2}"})
      {stored, fences}
    end

    test "15 copies, an unmatched fence and [A, B, A]: only the unmatched one is new" do
      {stored, fences} = three_groups([:dups, :unmatched, :aba])

      {micros, result} = :timer.tc(fn -> KeptBack.check(stored, fences) end)
      assert {:error, {:halted, message}} = result

      assert message =~ "adds 1 PortableDoc error(s): value_not_allowed at /blocks/15/level"
      assert message =~ "(it keeps 17 old error(s)"
      assert micros < 500_000
    end

    test "the same three groups in another order: still only the unmatched one is new" do
      {stored, fences} = three_groups([:aba, :unmatched, :dups])

      assert {:error, {:halted, message}} = KeptBack.check(stored, fences)

      assert message =~ "adds 1 PortableDoc error(s): value_not_allowed at /blocks/2/level"
      assert message =~ "(it keeps 17 old error(s)"
    end

    test "a fence with no candidate inside a run of repeats: each stored copy is matched once" do
      fresh = ~s([{"type": "heading", "level": 9, "text": "Nine"}])
      stored = List.duplicate(%{"type" => "code", "value" => @legacy}, 4)
      sources = List.duplicate(@legacy, 3) ++ [fresh] ++ List.duplicate(@legacy, 2)
      fences = Enum.with_index(sources, &%{source: &1, path: "/blocks/#{&2}"})

      assert {:error, {:halted, message}} = KeptBack.check(stored, fences)
      assert message =~ "adds 2 PortableDoc error(s)"
      assert message =~ "value_not_allowed at /blocks/3/level"
      assert message =~ "value_not_allowed at /blocks/5/emphasis/0/from"
      assert message =~ "(it keeps 4 old error(s)"
    end

    test "an edited fence is new, and so is one over blocks that only partly match" do
      edited = String.replace(@legacy, "x = 1", "x = 2")
      {_, fences} = KeptBack.read("# Plan\n\nText.\n\n```portabledoc\n#{edited}\n```\n")
      assert {:error, {:halted, _}} = KeptBack.check(legacy_stored(false), fences)

      {_, fences} = KeptBack.read(legacy_markdown("Text."))
      other = Enum.map(legacy_stored(false), &Map.put(&1, "lang", "py"))
      assert {:error, {:halted, _}} = KeptBack.check(other, fences)
    end
  end
end
