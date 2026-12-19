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
  """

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
  # greedy pick could take the one block another fence needed.
  defp mark(fences, stored) do
    {_count, olds} = best(Enum.map(fences, &candidates(&1, stored)), MapSet.new())
    Enum.zip(olds, fences)
  end

  defp best([], _used), do: {0, []}

  # Earlier fences win a tie: a fence is matched when it can be without
  # matching fewer in all, and only a repeat beyond the stored copies is new.
  defp best([cands | rest] = all, used) do
    goal = length(all)

    picked =
      Enum.reduce_while(cands, nil, fn cand, acc ->
        if MapSet.disjoint?(cand, used) do
          {m, olds} = best(rest, MapSet.union(used, cand))
          pick = if acc == nil or m + 1 > elem(acc, 0), do: {m + 1, [true | olds]}, else: acc
          if elem(pick, 0) == goal, do: {:halt, pick}, else: {:cont, pick}
        else
          {:cont, acc}
        end
      end)

    case picked do
      {^goal, _} -> picked
      _ -> better(picked, rest, used)
    end
  end

  defp better(picked, rest, used) do
    {n, olds} = best(rest, used)
    if picked == nil or n > elem(picked, 0), do: {n, [false | olds]}, else: picked
  end

  defp candidates(%{source: source}, stored) do
    codes =
      for {%{"type" => "code", "value" => ^source}, i} <- Enum.with_index(stored),
          do: MapSet.new([i])

    codes ++ runs(stored, source)
  end

  defp runs(stored, source) do
    case Jason.decode(source) do
      {:ok, [_ | _] = blocks} ->
        n = length(blocks)

        for i <- 0..(length(stored) - n)//1,
            Enum.all?(Enum.zip(Enum.slice(stored, i, n), blocks), fn {k, b} -> same?(k, b) end),
            do: MapSet.new(i..(i + n - 1))

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp same?(block, block) when is_map(block), do: true

  defp same?(%{"id" => _} = kept, %{} = block) when not is_map_key(block, "id"),
    do: Map.delete(kept, "id") == block

  defp same?(_kept, _block), do: false

  defp top_level(stored) when is_list(stored), do: stored
  defp top_level(_stored), do: []
end
