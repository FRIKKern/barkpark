defmodule Barkpark.Content.Papers.SlugOwner do
  @moduledoc """
  One project owns a public `/papers/<slug>` at a time (owner ruling
  2026-11-29, task-cac83d1d04df31c4).

  The public reader serves the Default workspace's papers by slug alone, with
  no project in the URL, so two projects of that workspace can each hold a
  paper with one slug. Before this rule, when the owner unpublished and then
  republished, its new published row was younger than a sibling's and the
  sibling took the URL for good (#28998 serves the oldest row).

  **The rule.** A project OWNS the slug while it holds a published paper row
  the public reader can serve: Default workspace, the publish's dataset,
  `type: "paper"`, `doc_id == slug`. A publish that would give a project its
  FIRST such row is refused with `{:slug_taken, _}` (409 `slug_taken`) while
  another project owns the slug. Nothing is published.

    * A draft does not hold the claim. A draft is not public, and letting one
      hold the claim would let any project block a URL without publishing.
    * So the owner's unpublish followed by its republish keeps the URL, unless
      another project publishes the slug in between. Then that project owns it,
      and the old owner's republish is refused.
    * A project that already holds a published row for the slug may always
      republish it. Rows that two projects held before this rule (legacy
      duplicates) stay as they are, and each project can keep publishing its
      own row; the reader keeps serving the oldest one.
    * Other workspaces have no project-free public URL, so they are not
      checked.

  **Concurrency.** `check/5` must run inside the publish transaction. It takes
  the publish-scope advisory lock (`DedupWall.lock_publish_scope!/3`, keyed by
  type, workspace and dataset) before it reads, so two first publishes of one
  slug from two projects serialize, and the second one sees the first one's
  committed row. It is the same lock the dedup re-check takes, in the same
  order (audit chain, then scope), and it is re-entrant, so a publish that
  already holds it does not wait on itself. Both doors call this:
  `Content.Lifecycle`'s publish (Studio, `/v1` mutate, bulk, scheduled,
  `bp doc publish`) and `Papers.BlockOps.upsert_paper` (ingest, `bp paper
  push`, chat plans).
  """

  alias Barkpark.Content
  alias Barkpark.Content.{DedupWall, DraftId}

  @paper_type "paper"

  @doc """
  `:ok`, or `{:error, {:slug_taken, %{slug: slug, message: message}}}` when a
  different project owns the public slug this publish would claim.
  `workspace_id` and `project_id` are the DESTINATION row's scope.
  """
  @spec check(String.t(), String.t(), String.t(), String.t() | nil, String.t() | nil) ::
          :ok | {:error, {:slug_taken, map()}}
  def check(@paper_type, slug, dataset, workspace_id, project_id)
      when is_binary(slug) and is_binary(dataset) do
    with %{id: default_id} when is_binary(default_id) <- public_workspace(workspace_id),
         false <- DraftId.draft?(slug) do
      :ok =
        DedupWall.lock_publish_scope!(@paper_type, dataset,
          workspace_id: default_id,
          audit_workspace_id: workspace_id
        )

      holders = public_holders(slug, dataset, default_id)

      if holders != [] and not Enum.any?(holders, &(&1.project_id == project_id)) do
        {:error, {:slug_taken, %{slug: slug, message: message(slug)}}}
      else
        :ok
      end
    else
      _ -> :ok
    end
  end

  def check(_type, _slug, _dataset, _workspace_id, _project_id), do: :ok

  @doc "`check/5` for the row a write is about to store."
  @spec check_doc(map(), String.t()) :: :ok | {:error, {:slug_taken, map()}}
  def check_doc(%{type: type, doc_id: slug, workspace_id: ws, project_id: proj}, dataset),
    do: check(type, slug, dataset, ws, proj)

  @doc "The refusal's text, shared by the API envelope and Studio's flash."
  @spec message(String.t()) :: String.t()
  def message(slug) do
    "Another project in this workspace already publishes a paper at /papers/#{slug}. " <>
      "Nothing was published. Use a different slug, or ask that project to unpublish its paper."
  end

  # The Default workspace, when this publish lands in it. A row with no
  # workspace is in the reader's pool too (`scope_to_workspace_or_global`).
  defp public_workspace(workspace_id) do
    case Barkpark.Tenancy.get_default_workspace() do
      %{id: id} = ws when workspace_id in [nil, id] -> ws
      _ -> nil
    end
  end

  # Exactly the rows the public reader picks from (`Papers.get_public_document_in/4`).
  defp public_holders(slug, dataset, default_id) do
    [slug]
    |> Content.resolve_docs_by_ids(dataset, workspace_id: default_id, published_only: true)
    |> Enum.filter(&(&1.type == @paper_type))
  end
end
