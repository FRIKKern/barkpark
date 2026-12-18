defmodule Barkpark.Content.PublishBatch do
  @moduledoc false
  alias Barkpark.Content.DraftId

  # Only a two-operation batch can use the exclusive insert as consent.
  # In particular, deleting a prior version first must never qualify.
  def start([%{"create" => _} = create, %{"publish" => _} = publish])
      when map_size(create) == 1 and map_size(publish) == 1,
      do: %{atomic_create: true}

  def start(_), do: %{}

  # Signed previews of multiple first versions can share one transaction.
  # Track each successful insert separately. A patch changes its revision.
  def track(op, "create", doc, cache)
      when is_map_key(op, "create") or is_map_key(op, "createIfNotExists") do
    Map.update(cache, :batch_creates, %{doc.doc_id => {doc.id, doc.rev}}, fn creates ->
      Map.put(creates, doc.doc_id, {doc.id, doc.rev})
    end)
  end

  # task-a093bebe46ea3dbb: `createIfNotExists` + `publish` in one request on a
  # document that is already published with no draft. The create is a no-op, so
  # the publish finds no draft; Sanity answers the pair as a no-op, and so do we.
  # Scoped to the batch: a publish with no draft on its own is still a 404.
  # The ids ride in the echo-schema cache under a key no type name can take.
  @noop_creates_key :create_if_not_exists_noops

  def track(%{"createIfNotExists" => _}, "noop", doc, cache) do
    if DraftId.draft?(doc.doc_id),
      do: cache,
      else:
        Map.update(
          cache,
          @noop_creates_key,
          MapSet.new([doc.doc_id]),
          &MapSet.put(&1, doc.doc_id)
        )
  end

  def track(_, _, _, cache), do: cache

  def options(%{"publish" => %{"id" => id}}, opts, cache) when is_binary(id) do
    created = get_in(cache, [:batch_creates, DraftId.draft_id(id)])
    opts = [batch_create: created, atomic_create: cache[:atomic_create]] ++ opts

    if MapSet.member?(Map.get(cache, @noop_creates_key, MapSet.new()), DraftId.published_id(id)),
      do: Keyword.put(opts, :after_create_if_not_exists_noop, true),
      else: opts
  end

  def options(_, opts, _), do: opts
end
