defmodule Barkpark.Plugins.Barkifact.Files do
  @moduledoc """
  A page's files: path rules, content types, size caps and blob storage.

  ## Paths

  A file path is validated at publish and looked up (never joined) at serve.
  `valid_path?/1` accepts a relative POSIX path of 1 to 8 segments and at most
  255 bytes, each segment `[A-Za-z0-9._-]+`, with no `.` or `..` segment, no
  empty segment (`a//b`), no leading `/`, no `\\`, no `%`, no control
  character, and nothing under the reserved `_bark/`. Two paths that differ
  only by case are refused (`Index.html` beside `index.html`), so a
  case-insensitive filesystem or CDN can never serve the wrong one. The entry
  is `index.html`.

  ## Content types

  Decided by the SERVER from the extension, from a fixed allowlist
  (`content_type/1`). A client's claimed type is ignored, and an extension
  outside the list is refused. There is no type that makes a browser treat a
  file as a download or a plugin.

  ## Caps

  16 MiB per file, 255 files and 64 MiB per publish, 256 MiB per version (the
  sum over every file the version keeps). They are checked before any blob is
  written.

  ## Blobs

  Bytes are stored once per workspace under their SHA-256, computed by the
  server: `barkifact/<workspace_id>/<sha256>` in `Barkpark.Media.Blobstore`.
  The path is built from the hash only, so no client input reaches it. A
  version's manifest names its files by hash; versions share blobs.
  """

  alias Barkpark.Media.Blobstore

  @max_file_bytes 16 * 1024 * 1024
  @max_files_per_publish 255
  @max_publish_bytes 64 * 1024 * 1024
  @max_version_bytes 256 * 1024 * 1024
  @max_path_bytes 255
  @max_depth 8

  @segment ~r/\A[A-Za-z0-9._-]+\z/

  @types %{
    "html" => "text/html; charset=utf-8",
    "htm" => "text/html; charset=utf-8",
    "css" => "text/css; charset=utf-8",
    "js" => "text/javascript; charset=utf-8",
    "mjs" => "text/javascript; charset=utf-8",
    "json" => "application/json",
    "txt" => "text/plain; charset=utf-8",
    "md" => "text/markdown; charset=utf-8",
    "csv" => "text/csv; charset=utf-8",
    "svg" => "image/svg+xml",
    "png" => "image/png",
    "jpg" => "image/jpeg",
    "jpeg" => "image/jpeg",
    "gif" => "image/gif",
    "webp" => "image/webp",
    "avif" => "image/avif",
    "ico" => "image/x-icon",
    "woff" => "font/woff",
    "woff2" => "font/woff2",
    "ttf" => "font/ttf",
    "otf" => "font/otf",
    "mp3" => "audio/mpeg",
    "wav" => "audio/wav",
    "ogg" => "audio/ogg",
    "mp4" => "video/mp4",
    "webm" => "video/webm",
    "wasm" => "application/wasm"
  }

  @text_exts ~w(html htm css js mjs json txt md csv svg)

  def max_file_bytes, do: @max_file_bytes
  def max_files_per_publish, do: @max_files_per_publish
  def max_publish_bytes, do: @max_publish_bytes
  def max_version_bytes, do: @max_version_bytes

  @doc "The entry file's path."
  def entry_path, do: "index.html"

  @doc "The content type for a path, from its extension, or nil when not allowed."
  @spec content_type(String.t()) :: String.t() | nil
  def content_type(path) when is_binary(path) do
    ext = path |> Path.extname() |> String.trim_leading(".") |> String.downcase()
    Map.get(@types, ext)
  end

  @doc "True for a type whose bytes are text (sent as `text` rather than `base64`)."
  def text_path?(path), do: path |> Path.extname() |> String.trim_leading(".") |> String.downcase() |> then(&(&1 in @text_exts))

  @doc "True for a path a page may hold (see the moduledoc)."
  @spec valid_path?(term()) :: boolean()
  def valid_path?(path) when is_binary(path) do
    segments = String.split(path, "/")

    byte_size(path) in 1..@max_path_bytes and String.valid?(path) and
      not String.contains?(path, ["\\", "%"]) and
      not Regex.match?(~r/[\x00-\x1f\x7f]/, path) and
      length(segments) <= @max_depth and
      Enum.all?(segments, &valid_segment?/1) and
      hd(segments) != "_bark"
  end

  def valid_path?(_), do: false

  defp valid_segment?(seg), do: seg not in ["", ".", ".."] and Regex.match?(@segment, seg)

  @doc """
  Turn a publish body's `entry` and `files` into a list of incoming files
  `%{path, bytes | :delete}`, refusing anything outside the rules.

  `files` is a map of path to `%{"text" => string}`, `%{"base64" => string}`
  or `nil` (remove that path on an update). `entry` is the HTML of
  `index.html`, and may not be given twice.
  """
  @spec decode(map()) :: {:ok, [map()]} | {:error, atom(), String.t()}
  def decode(params) when is_map(params) do
    entry = Map.get(params, "entry")
    files = Map.get(params, "files") || %{}

    with :ok <- check_shape(entry, files),
         {:ok, list} <- decode_files(files),
         {:ok, list} <- add_entry(list, entry),
         :ok <- check_count(list),
         :ok <- check_case_clash(list),
         :ok <- check_publish_bytes(list) do
      {:ok, list}
    end
  end

  defp check_shape(entry, files) do
    cond do
      not (is_nil(entry) or is_binary(entry)) -> {:error, :invalid, "entry must be a string of HTML"}
      not is_map(files) -> {:error, :invalid, "files must be an object of path → {text|base64} or null"}
      true -> :ok
    end
  end

  defp decode_files(files) do
    Enum.reduce_while(files, {:ok, []}, fn {path, spec}, {:ok, acc} ->
      case decode_one(path, spec) do
        {:ok, file} -> {:cont, {:ok, [file | acc]}}
        {:error, _, _} = err -> {:halt, err}
      end
    end)
  end

  defp decode_one(path, spec) do
    cond do
      not valid_path?(path) ->
        {:error, :invalid_path, "#{inspect(path)} is not an allowed file path"}

      is_nil(content_type(path)) ->
        {:error, :unsupported_type, "#{path}: this file type is not allowed"}

      is_nil(spec) ->
        {:ok, %{path: path, bytes: :delete}}

      is_map(spec) and is_binary(spec["text"]) ->
        sized(path, spec["text"])

      is_map(spec) and is_binary(spec["base64"]) ->
        case Base.decode64(spec["base64"], ignore: :whitespace) do
          {:ok, bytes} -> sized(path, bytes)
          :error -> {:error, :invalid, "#{path}: base64 does not decode"}
        end

      true ->
        {:error, :invalid, "#{path}: give {\"text\": …}, {\"base64\": …} or null"}
    end
  end

  defp sized(path, bytes) when byte_size(bytes) > @max_file_bytes,
    do: {:error, :too_large, "#{path} is #{byte_size(bytes)} bytes; the cap is #{@max_file_bytes} per file"}

  defp sized(path, bytes), do: {:ok, %{path: path, bytes: bytes}}

  defp add_entry(list, nil), do: {:ok, list}

  defp add_entry(list, entry) do
    cond do
      Enum.any?(list, &(&1.path == "index.html")) ->
        {:error, :invalid, "give the page as entry or as files[\"index.html\"], not both"}

      byte_size(entry) > @max_file_bytes ->
        {:error, :too_large, "entry is over #{@max_file_bytes} bytes"}

      true ->
        {:ok, [%{path: "index.html", bytes: entry} | list]}
    end
  end

  defp check_count(list) when length(list) > @max_files_per_publish,
    do: {:error, :too_many_files, "#{length(list)} files; the cap is #{@max_files_per_publish} per publish"}

  defp check_count(_), do: :ok

  defp check_case_clash(list) do
    dupes =
      list
      |> Enum.group_by(&String.downcase(&1.path))
      |> Enum.filter(fn {_, group} -> length(group) > 1 end)

    if dupes == [],
      do: :ok,
      else: {:error, :invalid_path, "paths that differ only by case: #{inspect(Enum.map(dupes, &elem(&1, 0)))}"}
  end

  defp check_publish_bytes(list) do
    total = list |> Enum.map(&bytes_of/1) |> Enum.sum()

    if total > @max_publish_bytes,
      do: {:error, :too_large, "#{total} bytes in one publish; the cap is #{@max_publish_bytes}"},
      else: :ok
  end

  defp bytes_of(%{bytes: :delete}), do: 0
  defp bytes_of(%{bytes: b}), do: byte_size(b)

  @doc """
  Merge incoming files over the previous manifest (a file left out is kept,
  `:delete` removes it), store the new bytes, and return the new manifest.
  Refuses a version over the cap, or one with no `index.html`.
  """
  @spec apply(String.t(), [map()], [map()]) :: {:ok, [map()]} | {:error, atom(), String.t()}
  def apply(workspace_id, previous, incoming) when is_binary(workspace_id) do
    kept = Map.new(previous, &{String.downcase(&1["path"]), &1})

    merged =
      Enum.reduce(incoming, kept, fn
        %{path: p, bytes: :delete}, acc -> Map.delete(acc, String.downcase(p))
        %{path: p, bytes: b}, acc -> Map.put(acc, String.downcase(p), entry_for(p, b))
      end)

    files = merged |> Map.values() |> Enum.sort_by(& &1["path"])
    total = files |> Enum.map(& &1["size"]) |> Enum.sum()

    cond do
      not Enum.any?(files, &(&1["path"] == "index.html")) ->
        {:error, :invalid, "a page needs index.html (give it as entry)"}

      total > @max_version_bytes ->
        {:error, :too_large, "this version would hold #{total} bytes; the cap is #{@max_version_bytes}"}

      true ->
        with :ok <- store_all(workspace_id, incoming) do
          {:ok, files}
        end
    end
  end

  defp entry_for(path, bytes) do
    %{
      "path" => path,
      "contentType" => content_type(path),
      "size" => byte_size(bytes),
      "sha256" => sha256(bytes)
    }
  end

  defp store_all(workspace_id, incoming) do
    Enum.reduce_while(incoming, :ok, fn
      %{bytes: :delete}, :ok ->
        {:cont, :ok}

      %{bytes: bytes}, :ok ->
        case put_blob(workspace_id, bytes) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, :storage, "could not store a file: #{inspect(reason)}"}}
        end
    end)
  end

  @doc """
  Re-check a stored manifest before it is published again (a rollback copies
  an old version's manifest): only valid paths, the type always re-derived
  from the path, a well-formed sha256 and a size. Anything else is dropped.
  """
  @spec sanitize_manifest(term()) :: [map()]
  def sanitize_manifest(files) when is_list(files) do
    for %{"path" => path, "sha256" => sha, "size" => size} <- files,
        valid_path?(path),
        type = content_type(path),
        is_binary(type),
        is_binary(sha) and Regex.match?(~r/\A[0-9a-f]{64}\z/, sha),
        is_integer(size) and size >= 0,
        do: %{"path" => path, "contentType" => type, "size" => size, "sha256" => sha}
  end

  def sanitize_manifest(_), do: []

  @doc "The SHA-256 of some bytes, lower-case hex."
  def sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  @doc "The blob path for a workspace and a hash. Built from the hash only."
  def blob_path(workspace_id, sha) when is_binary(workspace_id) and is_binary(sha) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, sha) and Regex.match?(~r/\A[0-9a-fA-F-]{1,64}\z/, workspace_id),
      do: "barkifact/#{workspace_id}/#{sha}",
      else: raise(ArgumentError, "bad blob key")
  end

  defp put_blob(workspace_id, bytes) do
    path = blob_path(workspace_id, sha256(bytes))

    case Blobstore.stat_blob(path) do
      {:ok, %{size: size}} when size == byte_size(bytes) ->
        :ok

      _ ->
        case Blobstore.put_bytes(path, bytes) do
          {:ok, _receipt} -> :ok
          :ok -> :ok
          {:error, _} = err -> err
          other -> {:error, other}
        end
    end
  end

  @doc "Read a stored file's bytes by its manifest entry."
  @spec read(String.t(), map()) :: {:ok, binary()} | {:error, term()}
  def read(workspace_id, %{"sha256" => sha}) do
    with {:ok, local} <- Blobstore.ensure_local(blob_path(workspace_id, sha)) do
      File.read(local)
    end
  end
end
