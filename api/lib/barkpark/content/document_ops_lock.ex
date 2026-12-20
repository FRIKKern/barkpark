defmodule Barkpark.Content.DocumentOpsLock do
  @moduledoc "Transaction lock shared by block operations, draft removal and save receipts."

  alias Barkpark.Content.DraftId
  alias Barkpark.Repo

  # Keep the original document ops key during a rolling upgrade. The lock
  # can serialize unrelated tenants. It never determines access or identity.
  @class 0x626F

  def key(doc_id, type, dataset) do
    :erlang.crc32("#{dataset}:#{type}:#{DraftId.published_id(doc_id)}") - 2_147_483_648
  end

  def lock!(doc_id, type, dataset), do: lock!(key(doc_id, type, dataset))

  def lock!(key) do
    Repo.query!("SELECT pg_advisory_xact_lock($1::int, $2::int)", [@class, key])
    :ok
  end

  # Acquire the whole set before any destination or row locks. Sort actual
  # lock keys so even aliases and hash collisions agree on the order.
  def lock_batch!(mutations, dataset, opts) do
    if Enum.any?(mutations, &removes_draft?/1) do
      keys =
        for mutation when is_map(mutation) <- mutations,
            {_, attrs} when is_map(attrs) <- mutation,
            id = attrs["id"] || attrs["_id"] || attrs["doc_id"],
            is_binary(id),
            type = attrs["type"] || attrs["_type"] || stored_type(id, dataset, opts),
            is_binary(type),
            do: key(id, type, dataset)

      keys |> Enum.uniq() |> Enum.sort() |> Enum.each(&lock!/1)
    end

    :ok
  end

  defp removes_draft?(op) when is_map(op),
    do: Enum.any?(~w(discardDraft deleteExactDraft delete), &Map.has_key?(op, &1))

  defp removes_draft?(_), do: false

  # Sanity deletes can omit the type. The mutation still resolves the row
  # again after locking and applies its usual access and revision checks.
  defp stored_type(id, dataset, opts) do
    case Barkpark.Content.Query.document_type(id, dataset, opts) do
      {:ok, type} -> type
      :error -> nil
    end
  end
end
