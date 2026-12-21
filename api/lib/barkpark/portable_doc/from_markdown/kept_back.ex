defmodule Barkpark.PortableDoc.FromMarkdown.KeptBack do
  @moduledoc """
  The ` ```portabledoc ` fences a Markdown import kept back as code blocks, and
  the PortableDoc errors their own blocks carry: the one helper for every door
  that writes imported Markdown behind the ratchet (`Validate.NewErrors`).

  `FromMarkdown` never splices a fence whose blocks would not validate, so its
  output always validates and the ratchet's own check finds nothing. Before, it
  spliced such a fence and the ratchet named the error. `check/2` keeps the
  author told: each kept-back fence that holds a JSON list is validated as the
  blocks of a doc, and every error it gives counts, at the place the fence's
  blocks would have taken instead of its code block. A fence whose code block is
  at `/blocks/2` with a bad `level` in its first block reports `/blocks/2/level`.
  A fence that is not a JSON list gives no error, as before. A fence the stored
  blocks already hold keeps its errors as old ones, so re-publishing the same
  Markdown, or editing it elsewhere, adds none. The stored blocks hold a fence
  as a code block with the same source, or, when an earlier import spliced it
  before the schema refused it (#27350), as its own blocks in a row at the top
  level (a stored block may carry an id the fence's block lacks, which a write
  minted). Each stored code block or spliced run holds one fence only: a fence
  the Markdown repeats is old once per stored copy, and new after that. No
  two fences share a stored block, and as many fences are old as can be.
  Matching is solved per connected component: fences whose candidate stored
  blocks overlap, directly or through other fences, are matched together, and
  each component apart from the rest. A fence with no candidate is new and
  joins none. Only a component whose search passes 20 000 states falls back to
  a greedy pick, and only for its own fences.
  """

  import Bitwise

  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.PortableDoc.FromMarkdown
  alias Barkpark.PortableDoc.Validate
  alias Barkpark.PortableDoc.Validate.{Allowed, NewErrors}

  @type fence :: %{source: String.t(), path: String.t()}

  @doc "`FromMarkdown.read/1`: the blocks and the fences it kept back."
  @spec read(term()) :: {[map()], [fence()]}
  def read(markdown), do: FromMarkdown.read(markdown)

  @doc "The errors of each fence's own blocks, at the fence's place."
  @spec errors([fence()]) :: [Validate.error()]
  def errors(fences), do: Enum.flat_map(fences, &fence_errors/1)

  @doc """
  The ratchet's verdict on the kept-back `fences` of a write over `stored`
  blocks: `:ok`, a `portable_doc_invalid` warning, or `{:error, {:halted, _}}`,
  as `NewErrors.check/2` answers.
  """
  @spec check(term(), [fence()]) :: :ok | {:error, {:halted, String.t()}}
  def check(_stored, []), do: :ok

  def check(stored, fences) do
    marked = mark(fences, top_level(stored))
    {old, new} = Enum.split_with(marked, &elem(&1, 0))
    NewErrors.judge(errors(Enum.map(new, &elem(&1, 1))), errors(Enum.map(old, &elem(&1, 1))))
  end

  @doc """
  Reuse the stored blocks when the entire import matches in order, including
  fences that earlier imports spliced. Decoded JSON is only for comparison.
  """
  @spec preserve_unchanged([map()], [map()], [fence()]) :: [map()]
  def preserve_unchanged(_stored, blocks, []), do: blocks

  def preserve_unchanged(stored, blocks, fences) do
    sources = Map.new(fences, &{&1.path, &1.source})

    # Compare in the shape the paper writer saved, but pass edits through as imported.
    normalized = BlockOps.normalize_render_shapes(blocks)
    if unchanged?(stored, normalized, sources, 0), do: stored, else: blocks
  end

  defp unchanged?([], [], _sources, _index), do: true

  defp unchanged?([kept | rest] = stored, [block | blocks], sources, index) do
    if same?(kept, block) do
      unchanged?(rest, blocks, sources, index + 1)
    else
      with %{"type" => "code", "value" => source} <- block,
           {:ok, ^source} <- Map.fetch(sources, "/blocks/#{index}"),
           {:ok, [_ | _] = run} <- Jason.decode(source),
           {:ok, tail} <- after_run(stored, run) do
        unchanged?(tail, blocks, sources, index + 1)
      else
        _ -> false
      end
    end
  end

  defp unchanged?(_stored, _blocks, _sources, _index), do: false

  defp fence_errors(%{source: source, path: path}) do
    with {:ok, blocks} when is_list(blocks) <- Jason.decode(source),
         doc = FromMarkdown.Fence.document(blocks),
         [_ | _] = errors <- Validate.all_errors(doc) do
      Enum.map(errors, &(&1 |> Allowed.put(doc) |> Map.put(:path, rebase(&1.path, path))))
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  # The fence's block `j` takes the place `i + j` in the list its code block
  # sits in at `i`.
  defp rebase(error_path, code_path) do
    {prefix, [index]} = code_path |> String.split("/") |> Enum.split(-1)

    case Regex.run(~r{\A/blocks/(\d+)(.*)\z}s, error_path) do
      [_, j, rest] ->
        place = String.to_integer(index) + String.to_integer(j)
        Enum.join(prefix ++ [Integer.to_string(place)], "/") <> rest

      _ ->
        code_path
    end
  end

  # A fence is old when a stored code block with its source, or a run of
  # stored top-level blocks equal to its own, is matched to it. Matches never
  # share a stored block, and the fences matched are as many as can be: a
  # greedy pick could take the one block another fence needed. On a tie the
  # earlier fences are matched, so only a repeat beyond the stored copies is
  # new. Matching is solved per connected component: a fence with no
  # candidate is new and dropped first, and the rest are grouped by
  # overlapping candidates, each group in document order. Each component gets
  # its own search of up to @budget (20_000) states, and only a component past
  # it falls back to the greedy pick.
  @budget 20_000

  defp mark(fences, stored) do
    olds =
      fences
      |> Enum.map(&candidates(&1, stored))
      |> Enum.with_index()
      |> Enum.reject(&match?({[], _}, &1))
      |> components()
      |> Enum.flat_map(&match_component/1)
      |> Map.new()

    Enum.with_index(fences, fn fence, i -> {Map.get(olds, i, 0) == 1, fence} end)
  end

  # Two fences share a component when their candidates' unions overlap, or
  # through a chain of such fences.
  defp components(indexed) do
    indexed
    |> Enum.reduce([], fn {cands, _i} = fence, groups ->
      mask = Enum.reduce(cands, 0, &bor/2)
      {joined, apart} = Enum.split_with(groups, fn {m, _} -> band(m, mask) != 0 end)

      merged =
        Enum.reduce(joined, {mask, [fence]}, fn {m, members}, {acc_mask, acc} ->
          {bor(m, acc_mask), members ++ acc}
        end)

      [merged | apart]
    end)
    |> Enum.map(fn {_mask, members} -> Enum.sort_by(members, &elem(&1, 1)) end)
  end

  defp match_component(component) do
    {lists, indices} = Enum.unzip(component)

    olds =
      try do
        best(lists)
      catch
        :budget -> greedy(lists)
      end

    Enum.zip(indices, olds)
  end

  # Each fence's candidates are bitmasks of stored indices. The best answer is
  # the largest `{count, [1 | 0, ...]}`: most fences, then earliest ones.
  defp best(lists) do
    n = length(lists)
    union = fn cands, acc -> Enum.reduce(cands, acc, &bor/2) end
    futures = lists |> Enum.reverse() |> Enum.scan(0, union) |> Enum.reverse()
    same = Enum.zip_with(lists, tl(lists) ++ [nil], &(&1 == &2))

    ctx = %{
      n: n,
      cands: List.to_tuple(lists),
      futures: List.to_tuple(futures ++ [0]),
      same: List.to_tuple(same)
    }

    {{_count, olds}, _acc} = go(ctx, 0, 0, 0, {%{}, 0})
    olds
  end

  # Only the used blocks a later fence could want matter, so they key the memo.
  defp go(%{n: n}, n, _used, _floor, acc), do: {{0, []}, acc}

  defp go(ctx, idx, used, floor, {memo, steps}) do
    key = {idx, band(used, elem(ctx.futures, idx)), floor}

    case memo do
      %{^key => result} ->
        {result, {memo, steps}}

      _ ->
        if steps >= @budget, do: throw(:budget)
        {result, {memo, steps}} = solve(ctx, key, {memo, steps + 1})
        {result, {Map.put(memo, key, result), steps}}
    end
  end

  # A fence with the same candidates as the next one picks a lower candidate
  # than it, and a skip skips it too: swapping two such picks changes nothing.
  # The search stops once a pick reaches the best a fence could do.
  defp solve(ctx, {idx, used, floor}, acc) do
    left = ctx.n - idx
    reach = min(left, popcount(band(elem(ctx.futures, idx), bnot(used))))
    ideal = {reach, List.duplicate(1, reach) ++ List.duplicate(0, left - reach)}
    same? = elem(ctx.same, idx)

    picks =
      for {cand, p} <- Enum.with_index(elem(ctx.cands, idx)),
          floor != :stop and p >= floor and band(cand, used) == 0,
          do: {cand, p}

    {picked, acc} =
      Enum.reduce_while(picks, {nil, acc}, fn {cand, p}, {picked, acc} ->
        {{m, olds}, acc} = go(ctx, idx + 1, bor(used, cand), if(same?, do: p + 1, else: 0), acc)
        picked = top(picked, {m + 1, [1 | olds]})
        {if(picked == ideal, do: :halt, else: :cont), {picked, acc}}
      end)

    if picked == ideal do
      {picked, acc}
    else
      {{m, olds}, acc} = go(ctx, idx + 1, used, if(same?, do: :stop, else: 0), acc)
      {top(picked, {m, [0 | olds]}), acc}
    end
  end

  defp top(nil, result), do: result
  defp top(a, b), do: max(a, b)

  defp popcount(mask),
    do: for(<<bit::1 <- :binary.encode_unsigned(mask)>>, reduce: 0, do: (acc -> acc + bit))

  defp greedy(lists) do
    {olds, _used} =
      Enum.map_reduce(lists, 0, fn cands, used ->
        case Enum.find(cands, &(band(&1, used) == 0)) do
          nil -> {0, used}
          cand -> {1, bor(used, cand)}
        end
      end)

    olds
  end

  defp candidates(%{source: source}, stored) do
    codes =
      for {%{"type" => "code", "value" => ^source}, i} <- Enum.with_index(stored),
          do: bsl(1, i)

    codes ++ runs(stored, source)
  end

  defp runs(stored, source) do
    case Jason.decode(source) do
      {:ok, [_ | _] = blocks} ->
        n = length(blocks)

        for i <- 0..(length(stored) - n)//1,
            match?({:ok, _}, after_run(Enum.drop(stored, i), blocks)),
            do: bsl(bsl(1, n) - 1, i)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp after_run(stored, []), do: {:ok, stored}
  defp after_run([], [_ | _]), do: :error

  defp after_run([kept | rest], [block | blocks]) do
    if same?(kept, block), do: after_run(rest, blocks), else: :error
  end

  defp same?(block, block) when is_map(block), do: true

  defp same?(%{"id" => _} = kept, %{} = block) when not is_map_key(block, "id"),
    do: Map.delete(kept, "id") == block

  defp same?(_kept, _block), do: false

  defp top_level(stored) when is_list(stored), do: stored
  defp top_level(_stored), do: []
end
