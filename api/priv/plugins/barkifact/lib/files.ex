defmodule Barkpark.Plugins.Barkifact.Files do
  @moduledoc false

  # File entries and their storage. UTF-8 text up to 64 KB stays inline as
  # `text` while the version's inline budget lasts. Larger text, text past the
  # budget and every binary file go to the media blobstore and the entry keeps
  # its `assetRef`. index.html is stored the same way, as the first entry. The
  # blobs have no `media_files` row, so the public media routes never serve
  # them; reads go through this plugin's scope.

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.Revision
  alias Barkpark.Media
  alias Barkpark.Media.Blobstore
  alias Barkpark.Repo

  @mb 1_048_576
  @inline_bytes 65_536
  @text_bytes 16 * @mb
  @binary_bytes 15 * @mb
  @publish_files 255
  @version_files 511
  @version_bytes 256 * @mb
  # Inline text of one version, measured as encoded JSON, so that a document
  # stays well under the 10 MB document cap however its text escapes.
  @inline_budget 4 * @mb
  # base64 grows by 4/3. Allow about 3 % whitespace on top, which covers
  # line breaks every 76 characters.
  @base64_bytes div(@binary_bytes + 2, 3) * 4
  @base64_slack div(@base64_bytes, 32)

  @doc "Refuses a request that names more files than one publish may carry."
  def check_publish_count(files) when is_map(files), do: check_publish_count(Map.keys(files))

  def check_publish_count(files) when length(files) > @publish_files,
    do: limit(422, "too_many_files", "a publish may name at most #{@publish_files} files")

  def check_publish_count(_files), do: :ok

  @doc """
  Turns validated text or decoded bytes into an entry. Small text is inline;
  anything else carries its bytes under the atom key `:bytes` until `store/2`.
  """
  def text_entry(path, text, type) do
    cond do
      byte_size(text) > @text_bytes ->
        too_large(path, "text files", @text_bytes)

      byte_size(text) > @inline_bytes ->
        {:ok, pending(path, type, text)}

      true ->
        {:ok, %{"path" => path, "contentType" => type, "size" => byte_size(text), "text" => text}}
    end
  end

  def binary_entry(path, bytes, type) do
    cond do
      byte_size(bytes) > @binary_bytes -> too_large(path, "binary files", @binary_bytes)
      bytes == "" -> text_entry(path, "", type)
      true -> {:ok, pending(path, type, bytes)}
    end
  end

  @doc """
  Refuses base64 before it is decoded when its declared size or its own length
  shows the bytes cannot fit the binary cap.
  """
  def check_base64(path, size, data) do
    if size > @binary_bytes or byte_size(data) > @base64_bytes + @base64_slack,
      do: too_large(path, "binary files", @binary_bytes),
      else: :ok
  end

  @doc """
  Moves inline text to pending assets once the version's inline budget is
  spent. Entries keep their order; earlier ones stay inline first.
  """
  def apply_inline_budget(files) do
    {files, _left} =
      Enum.map_reduce(files, @inline_budget, fn
        %{"text" => text} = entry, left ->
          cost = text |> Jason.encode_to_iodata!() |> IO.iodata_length()

          if cost <= left,
            do: {entry, left - cost},
            else: {pending(entry["path"], entry["contentType"], text), left}

        entry, left ->
          {entry, left}
      end)

    files
  end

  @doc "Checks the caps of one whole version, index.html included."
  def check_version(files) do
    total = Enum.reduce(files, 0, &(&1["size"] + &2))

    cond do
      length(files) > @version_files ->
        limit(422, "version_too_many_files", "a version may hold at most #{@version_files} files")

      total > @version_bytes ->
        limit(413, "version_too_large", "a version may hold at most 256 MB of files")

      true ->
        :ok
    end
  end

  @doc """
  Writes every pending entry of `content["files"]` to the blobstore. Answers the
  content with `assetRef` entries and the new keys, or deletes what it wrote.
  """
  def store(content, scope) do
    content["files"]
    |> Enum.reduce_while({:ok, [], []}, fn
      %{bytes: bytes} = entry, {:ok, files, refs} ->
        key =
          "barkifact/#{scope.dataset.id}/" <>
            Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

        case Media.put_blob(key, bytes, workspace_id: scope.workspace_id) do
          {:ok, ^key, _receipt} ->
            entry = entry |> Map.delete(:bytes) |> Map.put("assetRef", key)
            {:cont, {:ok, [entry | files], [key | refs]}}

          _error ->
            {:halt, {:error, refs}}
        end

      entry, {:ok, files, refs} ->
        {:cont, {:ok, [entry | files], refs}}
    end)
    |> case do
      {:ok, files, refs} ->
        {:ok, Map.put(content, "files", Enum.reverse(files)), refs}

      {:error, refs} ->
        delete(refs, scope)
        {:error, :storage_unavailable}
    end
  end

  @doc "Deletes the keys a write stored when that write did not commit."
  def keep_or_discard({:ok, _doc} = ok, _refs, _scope), do: ok

  def keep_or_discard(error, refs, scope) do
    delete(refs, scope)
    error
  end

  @doc "Joins stored file references to a query over Barkifact revisions."
  def revision_refs(revisions) do
    from(r in revisions,
      cross_lateral_join:
        file in fragment(
          """
          SELECT entry->>'assetRef' AS ref
          FROM jsonb_array_elements(
            CASE WHEN jsonb_typeof(?->'files') = 'array' THEN ?->'files' ELSE '[]'::jsonb END
          ) AS entry
          WHERE jsonb_typeof(entry->'assetRef') = 'string'
          """,
          r.content,
          r.content
        ),
      where: r.type == "barkifact" and not is_nil(r.dataset_id),
      distinct: true,
      select: {r.dataset_id, file.ref}
    )
  end

  @doc """
  Deletes the blobs of a document erased by a Studio-confirmed delete: those
  its last version names and those of every revision it kept. Blob keys are
  random per write and only a document's own later versions carry them, so no
  other document can still need one.
  """
  def delete_document(doc, scope) do
    history =
      from(r in Revision,
        where: r.doc_id == ^doc.doc_id and r.dataset_id == ^doc.dataset_id and r.type == ^doc.type
      )
      |> revision_refs()
      |> Repo.all()
      |> Enum.map(&elem(&1, 1))

    current = for %{"assetRef" => ref} <- (doc.content || %{})["files"] || [], do: ref
    delete(Enum.uniq(current ++ history), scope)
  end

  @doc """
  Reads one stored entry. Asset bytes that are UTF-8 text without null bytes
  come back as `text`, like inline text; other bytes come back as `base64`.
  """
  def read(%{"text" => _} = entry, _scope), do: {:ok, Map.delete(entry, "assetRef")}

  def read(%{"assetRef" => ref} = entry, scope) do
    with {:ok, path} <- asset_path(ref, scope),
         {:ok, bytes} <- File.read(path) do
      entry = Map.delete(entry, "assetRef")

      if String.valid?(bytes) and not String.contains?(bytes, <<0>>) do
        {:ok, Map.put(entry, "text", bytes)}
      else
        {:ok, Map.put(entry, "base64", Base.encode64(bytes))}
      end
    else
      {:error, reason} -> asset_error(reason)
    end
  end

  def read(_entry, _scope), do: {:error, :not_found}

  def asset_path(ref, scope) do
    if owned?(ref, scope.dataset.id), do: Blobstore.ensure_local(ref), else: {:error, :not_found}
  end

  def asset_error(reason) when reason in [:enoent, :not_found], do: {:error, :not_found}
  def asset_error(_reason), do: {:error, :storage_unavailable}

  defp delete(refs, scope) do
    for ref <- refs, owned?(ref, scope.dataset.id), do: Blobstore.delete(ref)
    :ok
  end

  @doc "Whether a key names a blob this dataset's Barkifacts wrote."
  def owned?(ref, dataset_id) when is_binary(ref) do
    prefix = "barkifact/#{dataset_id}/"
    String.starts_with?(ref, prefix) and Media.valid_blob_path?(ref)
  end

  def owned?(_ref, _dataset_id), do: false

  defp pending(path, type, bytes),
    do: %{"path" => path, "contentType" => type, "size" => byte_size(bytes), bytes: bytes}

  defp too_large(path, kind, bytes),
    do:
      limit(
        413,
        "file_too_large",
        "#{path} is too large: #{kind} may hold at most #{div(bytes, @mb)} MB"
      )

  defp limit(status, code, message), do: {:error, {:limit, status, code, message}}
end
