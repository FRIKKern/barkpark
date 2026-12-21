defmodule Barkpark.DocumentFixtures do
  @moduledoc false

  alias Barkpark.Content.{Document, DraftId, Writer}
  alias Barkpark.Repo

  @doc """
  Seed an already-published row for tests of content that predates publish validation.
  The writer builds its normal tenancy, owner and revision fields.
  """
  def insert_legacy_published!(type, attrs, dataset, opts \\ []) do
    {:ok, draft} =
      Writer.build_document(type, attrs, dataset, Keyword.put(opts, :insert_only, true))

    Repo.insert!(%{draft | doc_id: DraftId.published_id(draft.doc_id), status: "published"})
  end

  @doc """
  Insert a document in the shared layer: `workspace_id`, `project_id` and
  `dataset_id` all NULL, the rows a request that resolves no workspace reads
  with `workspace_id: :shared_only`.

  Every write door stamps a workspace, so the row goes straight to the table.
  `status: "published"` writes the published row (`id`); the default is a
  draft (`drafts.id`).
  """
  def insert_shared!(type, id, content, dataset, opts \\ []) when is_map(content) do
    status = Keyword.get(opts, :status, "draft")
    pub_id = DraftId.published_id(id)

    Repo.insert!(%Document{
      doc_id: if(status == "published", do: pub_id, else: DraftId.draft_id(pub_id)),
      type: type,
      dataset: dataset,
      status: status,
      title: Map.get(content, "title", pub_id),
      content: content,
      rev: "shared-#{System.unique_integer([:positive])}",
      workspace_id: nil,
      project_id: nil,
      dataset_id: nil
    })
  end
end
