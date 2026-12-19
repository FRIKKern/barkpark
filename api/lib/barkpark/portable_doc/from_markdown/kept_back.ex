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
  minted).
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
    held = code_values(stored)
    {old, new} = Enum.split_with(fences, &held?(&1, held, stored))
    NewErrors.judge(errors(new), errors(old))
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

  defp held?(%{source: source}, held, stored) do
    MapSet.member?(held, source) or spliced?(source, stored)
  end

  # The fence's blocks sit in `stored` as a run of top-level blocks.
  defp spliced?(source, stored) when is_list(stored) do
    case Jason.decode(source) do
      {:ok, [_ | _] = blocks} -> run?(stored, blocks, length(blocks))
      _ -> false
    end
  end

  defp spliced?(_source, _stored), do: false

  defp run?(stored, blocks, n) when length(stored) >= n do
    {head, _} = Enum.split(stored, n)

    Enum.all?(Enum.zip(head, blocks), fn {kept, block} -> same?(kept, block) end) or
      run?(tl(stored), blocks, n)
  end

  defp run?(_stored, _blocks, _n), do: false

  defp same?(block, block), do: true

  defp same?(%{"id" => _} = kept, %{} = block) when not is_map_key(block, "id"),
    do: Map.delete(kept, "id") == block

  defp same?(_kept, _block), do: false

  # The sources of the stored top-level code blocks: a kept-back fence is one.
  defp code_values(stored) when is_list(stored),
    do: MapSet.new(for(%{"type" => "code", "value" => value} <- stored, do: value))

  defp code_values(_stored), do: MapSet.new()
end
