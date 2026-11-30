defmodule BarkparkWeb.Studio.StudioLive.Shared.BulkTally do
  @moduledoc """
  A Studio list's bulk publish or unpublish, counted (`Shared.bulk_action/2`):
  each document's result folded in with `add/2`, and the flash that says what
  the batch did with `flash/3`. Moved out of `StudioLive.Shared`, which is
  over its size budget.

  `walled` counts label-spine rejections apart from plugin halts and generic
  failures (authoring-excellence D14): a wall rejection carries a fix and must
  say so ("cancelled by plugin rules" would misattribute it, "failed" would
  hide it). The first rejection's detail rides the flash, so the author sees
  a concrete field, rule and fix, not just a count. `taken` holds each paper
  whose public `/papers/<slug>` another project owns (`Papers.SlugOwner`):
  the flash names them, as the single publish does (task-68f4d06aaf347ded).
  """

  alias BarkparkWeb.Studio.StudioLive.Shared

  defstruct ok: 0, halted: 0, err: 0, walled: 0, wall_detail: nil, unchanged: 0, taken: []

  @type t :: %__MODULE__{}

  @doc "Fold one document's publish or unpublish result into the tally."
  @spec add(t(), term()) :: t()
  def add(t, {:ok, _}), do: %{t | ok: t.ok + 1}
  def add(t, {:error, {:halted, _}}), do: %{t | halted: t.halted + 1}
  def add(t, {:error, {:label_spine, details}}), do: wall(t, details)

  # The E3/E4 wall shapes (authoring-excellence D80): an unknown-tag or
  # near-duplicate rejection is a WALL block, not a generic failure.
  def add(t, {:error, {:unknown_tag, payload}}), do: wall(t, payload)
  def add(t, {:error, {:duplicate_of, payload}}), do: wall(t, payload)

  def add(t, {:error, {:slug_taken, %{slug: slug}}}) when is_binary(slug),
    do: %{t | taken: [slug | t.taken]}

  # Nothing to do is not a failure: publishing a document with no draft
  # (already published, no pending changes) or unpublishing one that is not
  # published. It used to be counted "failed".
  def add(t, {:error, :not_found}), do: %{t | unchanged: t.unchanged + 1}
  def add(t, _result), do: %{t | err: t.err + 1}

  defp wall(t, details),
    do: %{
      t
      | walled: t.walled + 1,
        wall_detail: t.wall_detail || Shared.format_wall_details(details)
    }

  @doc """
  The flash for `total` documents asked for, `verb` being "Published" or
  "Unpublished". The documents left alone (`unchanged`) are the caller's note.
  """
  @spec flash(t(), String.t(), non_neg_integer()) :: String.t()
  def flash(%__MODULE__{} = t, verb, total) do
    %{ok: ok, halted: halted, err: err, walled: walled} = t

    base =
      cond do
        walled > 0 ->
          "#{verb} #{ok} of #{total}. #{walled} blocked by the publish wall — " <>
            "#{t.wall_detail}" <>
            if(halted > 0, do: " (#{halted} cancelled by plugin rules)", else: "") <>
            if(err > 0, do: " (#{err} failed)", else: "")

        halted > 0 and err == 0 ->
          "#{verb} #{ok} of #{total}. #{halted} cancelled by plugin rules."

        halted > 0 and err > 0 ->
          "#{verb} #{ok} of #{total}. #{halted} cancelled by plugin rules (#{err} failed)."

        err == 0 ->
          "#{verb} #{ok} of #{total}"

        true ->
          "#{verb} #{ok} of #{total} (#{err} failed)"
      end

    taken_note(base, Enum.reverse(t.taken))
  end

  defp taken_note(base, []), do: base

  defp taken_note(base, slugs) do
    String.trim_trailing(base, ".") <>
      ". #{length(slugs)} not published: #{owned(Enum.map_join(slugs, ", ", &"/papers/#{&1}"))}."
  end

  @doc """
  Why the paper at `slug` was not published: another project owns its public
  URL. The desk's bulk summary says it (`Desk.BulkRun`).
  """
  @spec taken_reason(String.t()) :: String.t()
  def taken_reason(slug), do: owned("/papers/#{slug}") <> ", so it was not published"

  defp owned(urls), do: "another project in this workspace already publishes #{urls}"
end
