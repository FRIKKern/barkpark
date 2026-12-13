defmodule Barkpark.Plugins.Barkifact.Sweep do
  @moduledoc """
  Removes Barkifact blobs that no row names (#36382 item 1).

  A blob is orphaned when its write never commits and the cleanup after it
  does not happen: a crash between `Files.store/2` and the commit, or a failed
  write whose delete in `Files.keep_or_discard/3` failed too. So is a blob of a
  workspace or dataset teardown whose purge job gave up. Nothing else ever
  removes those. A Studio-confirmed delete leaves no orphans: its revision rows
  stay and still name the keys, so a blob that delete failed to remove is kept.

  The store must belong to this instance alone. Two instances that share one
  bucket and key prefix see each other's Barkifact blobs as orphans.

  The sweep lists every key under `barkifact/` in the blobstore and keeps a
  key when any document or revision names it, in any dataset. A key nothing
  names is an orphan once it is older than `:min_age_hours` (default 24, at
  least 1): a publish writes its blobs before its transaction, so a fresh
  unnamed blob may belong to a publish that has not committed yet.

  A dry run is the default and deletes nothing. `apply: true` deletes, and
  checks each orphan's references again right before removing it, so a key a
  row started naming after the scan is kept.

  Core runs it through `blob_sweeper/0` on the plugin module:

      bin/barkpark eval 'Barkpark.Release.sweep_plugin_blobs()'
      bin/barkpark eval 'Barkpark.Release.sweep_plugin_blobs(apply: true)'
  """

  import Ecto.Query

  alias Barkpark.Content.{Document, Revision}
  alias Barkpark.Media
  alias Barkpark.Media.Blobstore
  alias Barkpark.Plugins.Barkifact.Files
  alias Barkpark.Repo

  @prefix "barkifact/"
  @default_age_hours 24
  @min_age_hours 1
  @batch 500
  @sample 20

  @type report :: %{
          mode: :dry_run | :applied,
          scanned: non_neg_integer(),
          referenced: non_neg_integer(),
          too_young: non_neg_integer(),
          orphans: non_neg_integer(),
          orphan_bytes: non_neg_integer(),
          deleted: non_neg_integer(),
          failed: non_neg_integer(),
          sample: [String.t()]
        }

  @doc """
  Options: `apply: true` deletes (default: a dry run), `min_age_hours:`
  (default 24, raised to 1 if lower), `now:` (a test seam).
  """
  @spec run(keyword()) :: {:ok, report()} | {:error, term()}
  def run(opts \\ []) do
    apply? = Keyword.get(opts, :apply, false) == true
    age = max(Keyword.get(opts, :min_age_hours, @default_age_hours), @min_age_hours)
    cutoff = DateTime.add(Keyword.get(opts, :now, DateTime.utc_now()), -age * 3600, :second)

    with {:ok, objects} <- Blobstore.list_prefix(@prefix) do
      objects = Enum.filter(objects, &Media.valid_blob_path?(&1.key))
      named = named()

      {young, old} =
        objects
        |> Enum.reject(&MapSet.member?(named, &1.key))
        |> Enum.split_with(&(DateTime.compare(&1.modified_at, cutoff) == :gt))

      {deleted, failed} = if apply?, do: delete(old), else: {0, 0}

      {:ok,
       %{
         mode: if(apply?, do: :applied, else: :dry_run),
         scanned: length(objects),
         referenced: Enum.count(objects, &MapSet.member?(named, &1.key)),
         too_young: length(young),
         orphans: length(old),
         orphan_bytes: Enum.sum(Enum.map(old, & &1.size)),
         deleted: deleted,
         failed: failed,
         sample: old |> Enum.map(& &1.key) |> Enum.take(@sample)
       }}
    end
  end

  # Deletes each orphan whose key no row names at the moment of the check.
  defp delete(orphans) do
    orphans
    |> Enum.map(& &1.key)
    |> Enum.chunk_every(@batch)
    |> Enum.reduce({0, 0}, fn keys, acc ->
      still_named = named(keys)

      for key <- keys, not MapSet.member?(still_named, key), reduce: acc do
        {ok, bad} -> if Blobstore.delete(key) == :ok, do: {ok + 1, bad}, else: {ok, bad + 1}
      end
    end)
  end

  # Every key any Barkifact document or revision names, in any dataset, or
  # only those among `keys`.
  defp named(keys \\ nil) do
    [from(r in Revision), from(d in Document)]
    |> Enum.flat_map(fn rows ->
      rows
      |> Files.revision_refs()
      |> among(keys)
      |> Repo.all()
      |> Enum.map(&elem(&1, 1))
    end)
    |> MapSet.new()
  end

  defp among(query, nil), do: query

  defp among(query, keys),
    do: where(query, [_r, file], file.ref in type(^keys, {:array, :string}))

  @doc "The report as the lines an operator reads."
  @spec describe({:ok, report()} | {:error, term()}) :: String.t()
  def describe({:error, reason}), do: "barkifact blob sweep FAILED: #{inspect(reason)}"

  def describe({:ok, r}) do
    head =
      "barkifact blob sweep (#{if r.mode == :applied, do: "APPLIED", else: "dry run, nothing deleted"}): " <>
        "scanned=#{r.scanned} referenced=#{r.referenced} too_young=#{r.too_young} " <>
        "orphans=#{r.orphans} orphan_bytes=#{r.orphan_bytes} deleted=#{r.deleted} failed=#{r.failed}"

    Enum.join([head | Enum.map(r.sample, &("  orphan: " <> &1))], "\n")
  end
end
