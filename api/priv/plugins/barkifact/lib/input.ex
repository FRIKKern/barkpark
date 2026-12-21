defmodule Barkpark.Plugins.Barkifact.Input do
  @moduledoc false

  alias Barkpark.Plugins.Barkifact
  alias Barkpark.Plugins.Barkifact.Files

  @title_scan_bytes 8192
  @metadata ~w(description icon capabilities contract typeRef visibility)
  @default_contract %{"version" => "1.0.0"}
  @title_boundary "barkifact-title-scan-boundary"
  @unfinished_title_end ~r{</title(?=[\t\n\f\r />])(?!(?:[^>"']++|"[^"]*"|'[^']*+')*+>)}i

  def document(params, previous) do
    content = Map.merge(previous.content, Map.take(params, @metadata))
    content = Map.put_new(content, "visibility", "private")

    content =
      Map.update(content, "contract", @default_contract, fn
        nil -> @default_contract
        contract -> contract
      end)

    # index.html is the first file and is stored like the others, inline or
    # as an asset. Older versions kept the HTML in `entry`; new ones do not.
    with {:ok, index} <- index_file(params, previous.content),
         :ok <- validate_text([content, params["title"], params["files"]]),
         {:ok, title} <- title(params, previous.title),
         :ok <- validate_metadata(content, params, is_nil(previous.id)),
         {:ok, files} <- merge_files(params, kept_files(params, previous), previous.id != nil),
         files = Files.apply_inline_budget([index | files]),
         :ok <- Files.check_version(files) do
      {:ok, title, content |> Map.delete("entry") |> Map.put("files", files)}
    end
  end

  def restore(snapshot, current) do
    content = Map.put(snapshot.content, "visibility", current.content["visibility"] || "private")
    previous = %{current | title: snapshot.title, content: content}

    document(Map.take(content, ~w(capabilities contract)), previous)
  end

  @doc "The stored index.html entry, or one built from a legacy `entry`."
  def index_file(content) do
    case Enum.find(content["files"] || [], &(&1["path"] == "index.html")) do
      nil -> if is_binary(content["entry"]), do: entry_file(content["entry"])
      index -> index
    end
  end

  def additional_files(content) do
    Enum.reject(content["files"] || [], &(&1["path"] == "index.html"))
  end

  # `replaceFiles: true` makes the version hold exactly the files sent, as
  # `bp barkifact publish --dir` does so the page mirrors the folder.
  defp kept_files(%{"replaceFiles" => true}, _previous), do: []
  defp kept_files(_params, previous), do: additional_files(previous.content)

  def file_metadata(file), do: Map.drop(file, ["text", "assetRef"])

  def entry_file(entry), do: Map.put(entry_metadata(byte_size(entry)), "text", entry)

  def entry_metadata(size),
    do: %{"path" => "index.html", "contentType" => "text/html", "size" => size}

  def valid_path?(path) when is_binary(path) do
    not Regex.match?(~r/[\\\x00-\x1F\x7F]|\A[A-Za-z]:/, path) and
      Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."]))
  end

  def valid_path?(_path), do: false

  defp index_file(%{"entry" => entry}, _previous) when is_binary(entry) and entry != "" do
    with :ok <- validate_text(entry), do: Files.text_entry("index.html", entry, "text/html")
  end

  defp index_file(params, previous) do
    case !Map.has_key?(params, "entry") && index_file(previous) do
      %{} = index -> {:ok, index}
      _ -> invalid("entry must contain HTML text")
    end
  end

  defp validate_text(value) do
    if contains_null?(value), do: invalid("text cannot contain null bytes"), else: :ok
  end

  defp contains_null?(value) when is_binary(value), do: String.contains?(value, <<0>>)
  defp contains_null?(value) when is_list(value), do: Enum.any?(value, &contains_null?/1)

  defp contains_null?(value) when is_map(value),
    do: Enum.any?(value, fn {key, item} -> contains_null?(key) or contains_null?(item) end)

  defp contains_null?(_value), do: false

  defp title(params, previous) do
    case nonblank(params["title"]) || entry_title(params["entry"]) || nonblank(previous) do
      nil -> invalid("title is required")
      title -> {:ok, title}
    end
  end

  defp entry_title(nil), do: nil

  defp entry_title(entry) do
    prefix = binary_part(entry, 0, min(byte_size(entry), @title_scan_bytes))

    # Lexbor closes open titles at EOF. Insert a marker before unfinished end
    # tags as well as at EOF so a quoted attribute cannot swallow the probe.
    marked = String.replace(prefix, @unfinished_title_end, &(@title_boundary <> &1))
    title = first_nonblank_title(marked <> @title_boundary)

    if is_binary(title) and String.ends_with?(title, @title_boundary) do
      if first_nonblank_title(prefix) == title, do: title
    else
      title
    end
  end

  defp first_nonblank_title(html) do
    # Lexbor's document selector does not visit template contents.
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("title")
    |> Enum.find_value(fn node -> node |> LazyHTML.text() |> nonblank() end)
  end

  defp nonblank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      title -> title
    end
  end

  defp nonblank(_value), do: nil

  defp validate_metadata(content, supplied, creating?) do
    validate_capabilities? = creating? or Map.has_key?(supplied, "capabilities")

    cond do
      content["visibility"] not in ["private", "workspace"] ->
        invalid("visibility must be private or workspace")

      not Enum.all?(
        ~w(description icon typeRef),
        &(is_nil(content[&1]) or is_binary(content[&1]))
      ) ->
        invalid("description, icon, and typeRef must be strings")

      not is_boolean(Map.get(supplied, "replaceFiles", false)) ->
        invalid("replaceFiles must be true or false")

      validate_capabilities? and not valid_capabilities?(content["capabilities"]) ->
        invalid("capabilities must be an object or a list of declared names")

      Map.has_key?(supplied, "contract") and
          ExJsonSchema.Validator.validate(Barkifact.contract_schema(), content["contract"]) != :ok ->
        invalid("contract must be an object with a dotted numeric version string such as 1.0.0")

      true ->
        :ok
    end
  end

  defp valid_capabilities?(nil), do: true

  defp valid_capabilities?(value),
    do: ExJsonSchema.Validator.validate(Barkifact.capabilities_schema(), value) == :ok

  defp merge_files(%{"files" => files}, previous, true) when is_map(files) do
    with :ok <- Files.check_publish_count(files) do
      merge_files(%{"files" => map_changes(files)}, previous, true)
    end
  end

  defp merge_files(%{"files" => files}, previous, editing?) when is_list(files) do
    with :ok <- Files.check_publish_count(files),
         {:ok, changes} <- file_changes(files, editing?) do
      kept = Enum.reject(previous, &Map.has_key?(changes, &1["path"]))
      added = for %{"path" => path} <- files, file = changes[path], do: file
      {:ok, kept ++ added}
    end
  end

  defp merge_files(%{"files" => _}, _previous, _editing?), do: invalid("files must be a list")
  defp merge_files(_params, previous, _editing?), do: {:ok, previous}

  defp map_changes(files) do
    Enum.map(files, fn
      {path, nil} -> %{"path" => path, "text" => nil}
      {path, %{"path" => other}} when path != other -> nil
      {path, %{} = file} -> Map.put(file, "path", path)
      {_path, _file} -> nil
    end)
  end

  defp file_changes(files, editing?) do
    Enum.reduce_while(files, {:ok, %{}}, fn
      %{"path" => path} = file, {:ok, changes} ->
        with true <-
               valid_path?(path) and path != "index.html" and not Map.has_key?(changes, path),
             {:ok, file} <- validate_file(file, editing?) do
          {:cont, {:ok, Map.put(changes, path, file)}}
        else
          false ->
            {:halt, invalid("file paths must be relative, unique, and different from index.html")}

          {:error, _} = error ->
            {:halt, error}
        end

      _, _ ->
        {:halt, invalid("each file must include a path")}
    end)
  end

  defp validate_file(%{"text" => nil}, true), do: {:ok, nil}

  defp validate_file(%{"path" => path, "size" => size, "contentType" => type} = file, _editing?)
       when is_integer(size) and is_binary(type) and not is_map_key(file, "assetRef") do
    bare_type = type |> String.split(";", parts: 2) |> hd() |> String.trim()

    with true <-
           Barkifact.valid_content_type?(bare_type) ||
             invalid("each file needs a valid MIME type"),
         :ok <- check_encoded(file),
         {:ok, kind, bytes} <- file_bytes(file),
         true <-
           size == byte_size(bytes) || invalid("#{path} does not have the byte size it declares") do
      case kind do
        :text -> Files.text_entry(path, bytes, bare_type)
        :binary -> Files.binary_entry(path, bytes, bare_type)
      end
    end
  end

  defp validate_file(_file, _editing?),
    do: invalid("each file needs a content type, its byte size, and either text or base64")

  defp check_encoded(%{"path" => path, "size" => size, "base64" => data}) when is_binary(data),
    do: Files.check_base64(path, size, data)

  defp check_encoded(_file), do: :ok

  defp file_bytes(%{"text" => text} = file)
       when is_binary(text) and not is_map_key(file, "base64"),
       do: {:ok, :text, text}

  defp file_bytes(%{"base64" => data} = file)
       when is_binary(data) and not is_map_key(file, "text") do
    case Base.decode64(data, ignore: :whitespace) do
      {:ok, bytes} -> {:ok, :binary, bytes}
      :error -> invalid("base64 must be standard padded base64")
    end
  end

  defp file_bytes(_file), do: invalid("each file needs either text or base64")

  defp invalid(message), do: {:error, {:invalid, message}}
end
