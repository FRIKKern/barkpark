defmodule Barkpark.Content.DocumentOpsLock do
  @moduledoc "Transaction lock shared by block operations, draft removal and save receipts."

  alias Barkpark.Content.{DraftId, SessionPublish}
  alias Barkpark.Content.Writer.CreateDestination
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
  # The locks of the batch's sessions come next, for the same reason.
  def lock_batch!(mutations, dataset, opts) do
    targets =
      for mutation when is_map(mutation) <- mutations,
          {verb, attrs} when is_map(attrs) <- mutation,
          {id, declared} = target(verb, attrs),
          is_binary(id),
          type = declared || stored_type(id, dataset, opts),
          is_binary(type),
          do: {id, type}

    if Enum.any?(mutations, &removes_draft?/1) do
      targets
      |> Enum.map(fn {id, type} -> key(id, type, dataset) end)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.each(&lock!/1)
    end

    SessionPublish.lock_batch!(targets)
  end

  # A later untyped delete cannot look up a new row yet. Include the
  # create's destination in the same sorted set, even when the content
  # itself has fields called "id" or "type".
  defp target(verb, attrs) when verb in ~w(create createOrReplace createIfNotExists replace),
    do: {CreateDestination.requested_id(attrs), attrs["_type"] || attrs["type"]}

  defp target(_, attrs), do: {attrs["id"], attrs["type"]}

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
