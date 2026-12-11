defmodule Barkpark.Content.Papers.Spacers do
  @moduledoc """
  Publish drops empty top-level paragraphs from a Paper (#36585).

  An empty paragraph is the editor's cursor target, never content. The canvas
  keeps it while a person edits; a publish does not. Web, email, React and the
  terminal reader already render it as nothing, but the mobile reader paints
  it as a blank gap, and the nightly structure audit
  (`scripts/paper_structure.py`, rule `empty_paragraph_spacer`) fails a
  published Paper that carries one.

  ## What counts as empty

  The same narrow shape the audit flags: a `paragraph` whose `content` is
  absent or `[]` and whose `text` is absent or blank. Two extra guards keep
  this a pure scaffold drop that can never lose content:

    * a non-blank `value` keeps the block (the documented ingest dialect
      carries prose there);
    * a `field`, `role`, `locked`, `blocks` or `children` key keeps the block
      (a field binding, a template slot or a container is structure, not a
      scaffold).

  Only the TOP level is touched: the audit reads only the top level, and a
  nested empty paragraph is its container's business.

  ## Where it runs

    * `drop_for_publish/2`: a whole-version publish (Studio Publish through
      `Lifecycle.publish_document/4`, and every `BlockOps.upsert_blocks_doc/3`
      writer: Bulldocs publish and ingest, BPML ingest and first push, chat).
      Runs AFTER the publish wall, so the wall's refusals and advisories judge
      exactly what the author sent.
    * `drop_new/2`: the BPML working-copy push to an existing Paper, which
      writes through ops. It drops only an empty paragraph the push would ADD;
      one already in the stored Paper stays, so a push never rewrites content
      it did not touch.

  The canvas and the raw `/ops` door are editor sessions and keep every
  empty paragraph. A repair of existing published Papers is a separate,
  owner-run step.
  """

  @structure_keys ~w(field role locked blocks children)

  @doc "Is `block` an empty top-level paragraph scaffold?"
  @spec scaffold?(term()) :: boolean()
  def scaffold?(%{"type" => "paragraph"} = block) do
    Map.get(block, "content") in [nil, []] and blank?(Map.get(block, "text")) and
      blank?(Map.get(block, "value")) and
      not Enum.any?(@structure_keys, &Map.has_key?(block, &1))
  end

  def scaffold?(_block), do: false

  @doc """
  Drop every empty top-level paragraph from a Paper's `content["blocks"]`.
  Any other type, or content without a block list, passes through unchanged.
  """
  @spec drop_for_publish(term(), String.t()) :: term()
  def drop_for_publish(%{"blocks" => blocks} = content, "paper") when is_list(blocks),
    do: Map.put(content, "blocks", Enum.reject(blocks, &scaffold?/1))

  def drop_for_publish(content, _type), do: content

  @doc """
  Drop the empty top-level paragraphs in `target` that `stored` does not
  already hold at its top level (matched by block id; an id-less one is new).
  """
  @spec drop_new(list(), term()) :: list()
  def drop_new(target, stored) when is_list(target) do
    kept = MapSet.new(for %{"id" => id} = block <- List.wrap(stored), scaffold?(block), do: id)

    Enum.reject(target, fn block ->
      scaffold?(block) and not MapSet.member?(kept, Map.get(block, "id"))
    end)
  end

  defp blank?(nil), do: true
  defp blank?(text) when is_binary(text), do: String.trim(text) == ""
  defp blank?(_other), do: false
end
