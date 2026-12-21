defmodule Barkpark.Media.DatasetKeyedBlob do
  @moduledoc """
  Blobs keyed by their dataset, with no `media_files` row: today Barkifact's
  files at `barkifact/<dataset_id>/<random>` (#36382).

  `Media.put_blob/3` decides who may write a key by the `media_files` rows
  that claim it. No row claims these keys, so before this module any
  workspace admin could push bytes to one, another tenant's included. Such a
  key is owned by the workspace that owns its dataset, and by no other. A
  bundle import pushes them after its rows, the dataset among them, have
  landed, so the owner is always resolvable by then.

  The same rule gates the read twin, `read/2`, which the bundle export's blob
  sidecar fetches them through.
  """

  import Ecto.Query

  alias Barkpark.Media
  alias Barkpark.Media.Blobstore
  alias Barkpark.Repo
  alias Barkpark.Tenancy.{Dataset, Project}

  @doc """
  `{:ok, dataset_id}` for a dataset-keyed blob, `:media` for any other key.

  Every key whose first segment reads `barkifact`, in any letter case, is
  dataset-keyed and never takes the media rule. Only the exact shape
  Barkifact writes, `barkifact/<lowercase uuid>/<rest>`, names a dataset;
  any other shape is `{:ok, nil}`, which no workspace owns.
  """
  @spec dataset(String.t()) :: {:ok, Ecto.UUID.t() | nil} | :media
  def dataset(relative_path) do
    case String.split(relative_path, "/", parts: 3) do
      ["barkifact", dataset_id, _rest] -> {:ok, canonical(dataset_id)}
      [first | _] -> if String.downcase(first) == "barkifact", do: {:ok, nil}, else: :media
    end
  end

  defp canonical(id) do
    case Ecto.UUID.cast(id) do
      {:ok, ^id} -> id
      _ -> nil
    end
  end

  @doc "The write decision `Media.put_blob/3` takes for a dataset-keyed blob."
  @spec authorize(String.t(), String.t()) :: {:ok, String.t()} | {:error, :blob_key_not_owned}
  def authorize(relative_path, workspace_id) do
    if owned?(relative_path, workspace_id),
      do: {:ok, relative_path},
      else: {:error, :blob_key_not_owned}
  end

  @doc """
  The local path of a dataset-keyed blob the workspace owns. Any other key,
  a key whose dataset another workspace owns, or bytes that are gone answer
  `{:error, :not_found}`; a store fault answers `:storage_unavailable`.
  """
  @spec read(String.t(), String.t()) ::
          {:ok, Path.t()} | {:error, :not_found | :storage_unavailable}
  def read(relative_path, workspace_id) do
    with true <- Media.valid_blob_path?(relative_path),
         true <- owned?(relative_path, workspace_id),
         {:ok, path} <- Blobstore.ensure_local(relative_path) do
      {:ok, path}
    else
      {:error, reason} when reason not in [:enoent, :not_found] -> {:error, :storage_unavailable}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The dataset-keyed blobs a workspace bundle carries (its manifest's
  `blobs`), named by the plugins that own the rows: `files` is the bundle's
  `table => spill path` map and `members` its manifest member maps. `[]` with
  no such plugin. The export asks here, not the plugin `Registry`, so
  tenancy keeps to its media dependency (`ci-boundary.mjs`).
  """
  @spec in_bundle(%{String.t() => Path.t()}, [map()]) :: [map()]
  def in_bundle(files, members),
    do: Barkpark.Plugins.Registry.collect_bundle_blobs(files, members)

  defp owned?(relative_path, workspace_id) do
    case dataset(relative_path) do
      {:ok, dataset_id} when is_binary(dataset_id) and is_binary(workspace_id) ->
        Repo.exists?(
          from d in Dataset,
            join: p in Project,
            on: p.id == d.project_id,
            where: d.id == ^dataset_id and p.workspace_id == ^workspace_id
        )

      _ ->
        false
    end
  end
end
