defmodule Barkpark.Tenancy.WorkspaceBundle.PaperSlugCheck do
  @moduledoc """
  A bundle import never makes a second project publish a paper at a public
  `/papers/<slug>` another project of the Default workspace owns
  (task-86282a1c190bd937, the rule of `Content.Papers.SlugOwner`,
  task-cac83d1d04df31c4).

  The import writes document rows with a raw `COPY`, past the publish door
  that checks the rule, so both import doors check it here, inside their
  transaction and before their documents land:

    * `remap!/3`, a dataset remap (`DatasetRemap`). Every row is new and lands
      in one project, so each published paper the bundle carries is checked
      as the publish door checks it (`SlugOwner.check/5`). A refusal raises
      `DatasetRemapError` `paper_slug_taken`.
    * `restore!/2`, a restore or merge of the Default workspace itself, with
      the door's own rule for each project the bundle publishes the slug for:
      a project that already holds a resident published row at the slug may
      publish it again. It is refused only when another resident holder,
      which is not a row the bundle carries, has the slug and the project
      holds none. That raises `InvalidBundleError` `paper_slug_taken`. So a
      bundle that carries both rows of an old same-slug pair (written before
      the rule) still restores, and so does a backup older than such a pair.
      `WorkspaceBundle` calls it before changing triggers. When a publisher
      holds the audit chain, restore retries so the publisher can still
      access both `workspaces` and `documents`.

  Nothing stored is read differently or rewritten: a refused bundle writes
  nothing, and an accepted one lands as before.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.{DedupWall, Document, DraftId}
  alias Barkpark.Content.Papers.SlugOwner
  alias Barkpark.{Audit, Repo, Tenancy}
  alias Barkpark.Tenancy.WorkspaceBundle.{CopyText, DatasetRemapError, InvalidBundleError}

  @paper "paper"
  @chunk_bytes 64 * 1024

  @doc """
  For a dataset remap: refuse when a published paper of the `documents`
  member (`%{cols, source}`, or nil) would publish, under `project` and the
  new dataset `slug`, a `/papers/<slug>` another project owns.
  """
  @spec remap!(map() | nil, map(), String.t()) :: :ok
  def remap!(nil, _project, _dataset), do: :ok

  def remap!(%{cols: cols, source: source}, project, dataset) do
    for %{doc_id: slug} <- published_papers(cols, source) do
      case SlugOwner.check(@paper, slug, dataset, project.workspace_id, project.id) do
        :ok ->
          :ok

        {:error, {:slug_taken, %{message: message}}} ->
          raise DatasetRemapError,
            code: "paper_slug_taken",
            table: "documents",
            message: message,
            details: %{slug: slug}
      end
    end

    :ok
  end

  @doc """
  For a restore or merge of the Default workspace: refuse when the bundle
  would give a project its first published paper at a `/papers/<slug>`
  another resident project owns (`SlugOwner.check/5`'s rule). A resident row
  the bundle carries is its own, so it does not count as another owner.
  Any other workspace's bundle is not checked: the rule is the Default's.
  """
  @spec restore!(map(), map()) :: :ok | :busy
  def restore!(manifest, dumps) do
    with %{"columns" => cols} <-
           Enum.find(manifest["tables"] || [], &(&1["name"] == "documents")),
         dump when dump != nil <- Map.get(dumps, "documents"),
         %{id: default_id} <- Tenancy.get_default_workspace(),
         true <- same_id?(manifest["workspace_id"], default_id),
         [_ | _] = rows <- published_papers(cols, source(dump)),
         :ok <- if(Audit.try_lock_chain(default_id), do: :ok, else: :busy) do
      ids = all_ids(cols, source(dump))

      for {{slug, dataset}, mine} <- Enum.group_by(rows, &{&1.doc_id, &1.dataset}) do
        :ok = DedupWall.lock_publish_scope!(@paper, dataset, workspace_id: default_id)
        holders = resident_holders(slug, dataset, default_id)
        held = MapSet.new(holders, fn {_id, project} -> project end)

        others? =
          Enum.any?(holders, fn {id, _} -> not MapSet.member?(ids, String.downcase(id)) end)

        if others? and Enum.any?(mine, &(not MapSet.member?(held, &1.project_id))) do
          raise InvalidBundleError,
            code: "paper_slug_taken",
            message:
              "the bundle publishes /papers/#{slug}, which another project of the " <>
                "Default workspace now owns. Nothing was imported. Unpublish one of " <>
                "them, or move it to another slug, then import again."
        end
      end

      :ok
    else
      :busy -> :busy
      _ -> :ok
    end
  end

  # The public reader's pool (`SlugOwner`): the Default workspace's published
  # papers, and rows with no workspace. `{id, project_id}` for each.
  defp resident_holders(slug, dataset, default_id) do
    Repo.all(
      from(d in Document,
        where:
          d.type == @paper and d.status == "published" and d.doc_id == ^slug and
            d.dataset == ^dataset and (d.workspace_id == ^default_id or is_nil(d.workspace_id)),
        select: {d.id, d.project_id}
      )
    )
  end

  defp published_papers(cols, source) do
    at = fn col -> Enum.find_index(cols, &(&1 == col)) end

    [type, status, doc_id, dataset, project] =
      Enum.map(~w(type status doc_id dataset project_id), at)

    if Enum.any?([type, status, doc_id, dataset], &is_nil/1) do
      []
    else
      source
      |> CopyText.rows()
      |> Stream.map(fn fields ->
        %{
          type: CopyText.value(fields, type),
          status: CopyText.value(fields, status),
          doc_id: CopyText.value(fields, doc_id),
          dataset: CopyText.value(fields, dataset),
          project_id: project && CopyText.value(fields, project)
        }
      end)
      |> Enum.filter(
        &(&1.type == @paper and &1.status == "published" and published_id?(&1.doc_id))
      )
    end
  end

  defp all_ids(cols, source) do
    case Enum.find_index(cols, &(&1 == "id")) do
      nil -> MapSet.new()
      i -> source |> CopyText.rows() |> MapSet.new(&String.downcase(CopyText.value(&1, i) || ""))
    end
  end

  defp published_id?(slug), do: is_binary(slug) and not DraftId.draft?(slug)

  defp same_id?(a, b) when is_binary(a) and is_binary(b),
    do: String.downcase(a) == String.downcase(b)

  defp same_id?(_a, _b), do: false

  # A file-backed member is a path `Archive.unpack_to_dir/2` returned after its
  # separator and type gate, as in `WorkspaceBundle.copy_source/1`; no caller
  # can hand an arbitrary path here.
  # sobelow_skip ["Traversal.FileModule"]
  defp source({:file, path}), do: File.stream!(path, @chunk_bytes)
  defp source(dump) when is_binary(dump), do: [dump]
  defp source(other), do: other
end
