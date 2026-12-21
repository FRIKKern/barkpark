defmodule Barkpark.Content.Papers.BlockOps.RevisionFence do
  @moduledoc """
  Protect the Paper version a write was prepared against. An upsert that
  derives a new title must leave a recoverable snapshot of the prior row.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.{Broadcast, Document, DraftId, Envelope, Papers, Revision}
  alias Barkpark.Repo

  def blank_title?(title), do: not is_binary(title) or String.trim(title) == ""

  # Use the caller's title before template derivation for both decisions.
  defp derived_title?(%Document{type: "paper"}, attrs), do: blank_title?(attrs["title"])
  defp derived_title?(_row, _attrs), do: false

  def base_content(row, attrs) do
    if derived_title?(row, attrs),
      do: Envelope.revision_source(row, :upsert).content || %{},
      else: (row && row.content) || %{}
  end

  # Content was prepared before the transaction. Fence the source even when
  # there is no BPML view, so a concurrent rename cannot slip past preservation.
  def prepare_upsert(row, content, title, attrs, opts) do
    if derived_title?(row, attrs) do
      with :ok <- fence_view(row, :lock),
           :ok <- check_paper_view(row, content, opts, :locked, attrs) do
        preserve_title(row, title, opts)
      end
    else
      check_paper_view(row, content, opts, :lock, attrs)
    end
  end

  defp preserve_title(row, title, opts) do
    if is_binary(row.title) and row.title != "" and row.title != title and
         not Papers.ReaderTitle.saved_title?(row) and not prior_revision?(row) do
      # The binding trigger requires a snapshot of the still-current row.
      save_upsert_revision(row, row.type, row.dataset, "preserve", opts)
    else
      :ok
    end
  end

  # A column edit can leave the rev unchanged. Compare the whole snapshot
  # against the locked row, as barkpark_bind_document_revision does.
  defp prior_revision?(row) do
    published_id = DraftId.published_id(row.doc_id)

    Repo.exists?(
      from r in Revision,
        join: d in Document,
        on: r.document_id == d.id,
        where:
          d.id == ^row.id and r.doc_id == ^published_id and r.type == d.type and
            fragment(
              "ROW(?, ?, ?, ?, ?) IS NOT DISTINCT FROM ROW(?, ?, ?, ?, ?)",
              r.rev,
              r.dataset,
              r.dataset_id,
              r.workspace_id,
              r.project_id,
              d.rev,
              d.dataset,
              d.dataset_id,
              d.workspace_id,
              d.project_id
            ) and
            fragment(
              "ROW(?, ?, ?, ?) IS NOT DISTINCT FROM ROW(?, ?, ?, ?)",
              r.plugin_managed,
              r.title,
              r.status,
              r.content,
              d.plugin_managed,
              d.title,
              d.status,
              d.content
            )
    )
  end

  # [paper-upsert-unlogged-clobber] Ingest bypasses tap_broadcast, so it
  # records both creates and updates here. A Paper must never commit without
  # its history. Other blocks types retain Broadcast's best-effort policy.
  def save_upsert_revision(%Document{} = doc, type, dataset, action, opts) do
    case Broadcast.save_revision(doc, type, dataset, action, Keyword.get(opts, :user_id)) do
      {:ok, _row} ->
        :ok

      {:error, changeset} ->
        if Broadcast.revision_required?(type), do: Repo.rollback(changeset), else: :ok
    end
  end

  # The HTTP routes pass :bpml_view even when the client sent no fingerprint.
  # Sync already checked its copy, and internal writers omit the option.
  def check_paper_view(row, content, opts, fence, attrs \\ %{}) do
    attrs = Map.put(attrs, "ifRev", opts[:if_rev])
    reader = opts[:view_reader] || opts[:caller_context]

    with {:ok, view} <- Keyword.fetch(opts, :bpml_view),
         :ok <- fence_view(row, fence),
         :ok <- Papers.BpmlView.check_target(row, content["blocks"] || [], view, attrs, reader) do
      :ok
    else
      :error -> :ok
      {:refused, body} -> {:error, {:view_refused, body}}
      {:error, _} = error -> error
    end
  end

  # Ingest and plain op updates prepared their content outside the transaction.
  # Hold the same row through the write. A compare-and-set already fences it.
  defp fence_view(nil, _fence), do: :ok
  defp fence_view(_row, fence) when fence in [:cas, :locked], do: :ok

  defp fence_view(row, :lock) do
    case Repo.one(
           from d in Document,
             where: d.id == ^row.id,
             select: {d.rev, d.title},
             lock: "FOR UPDATE"
         ) do
      {rev, title} when rev == row.rev and title == row.title -> :ok
      _ -> {:error, :precondition_failed}
    end
  end
end
