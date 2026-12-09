defmodule Barkpark.DocumentFixtures do
  @moduledoc false

  alias Barkpark.Content.{DraftId, Writer}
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
end
