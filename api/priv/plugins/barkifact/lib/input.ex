defmodule Barkpark.Plugins.Barkifact.Input do
  @moduledoc false

  alias Barkpark.Plugins.Barkifact

  @title_scan_bytes 8192
  @inline_file_bytes 65_536
  @metadata ~w(description icon capabilities contract typeRef visibility)
  @default_contract %{"version" => "1.0.0"}
  @html_markup ~r{<!--.*?(?:-->|\z)|<(/?)([a-z][a-z0-9:-]*)(?=[\s/>])(?:"[^"]*"|'[^']*'|[^"'>])*>}is

  def document(params, previous) do
    content = Map.merge(previous.content, Map.take(params, @metadata))
    content = Map.put_new(content, "visibility", "private")

    content =
      Map.update(content, "contract", @default_contract, fn
        nil -> @default_contract
        contract -> contract
      end)

    entry = Map.get(params, "entry", previous.content["entry"])

    validate_capabilities? = is_nil(previous.id) or Map.has_key?(params, "capabilities")

    with :ok <- validate_entry(entry),
         :ok <- validate_text([content, params["title"], params["files"]]),
         {:ok, title} <- title(params, previous.title),
         :ok <- validate_metadata(content, validate_capabilities?),
         {:ok, files} <-
           merge_files(params, additional_files(previous.content), previous.id != nil) do
      files = if files == [], do: [entry_file(entry)], else: files
      {:ok, title, Map.merge(content, %{"entry" => entry, "files" => files})}
    end
  end

  def additional_files(content) do
    Enum.reject(content["files"] || [], &(&1["path"] == "index.html"))
  end

  def file_metadata(file), do: Map.drop(file, ["text"])

  def entry_file(entry), do: Map.put(entry_metadata(byte_size(entry)), "text", entry)

  def entry_metadata(size),
    do: %{"path" => "index.html", "contentType" => "text/html", "size" => size}

  def valid_path?(path) when is_binary(path) do
    not Regex.match?(~r/[\\\x00-\x1F\x7F]|\A[A-Za-z]:/, path) and
      Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."]))
  end

  def valid_path?(_path), do: false

  defp validate_entry(entry) when is_binary(entry) and byte_size(entry) > 0,
    do: validate_text(entry)

  defp validate_entry(_entry), do: invalid("entry must contain HTML text")

  defp validate_text(value) do
    if contains_null?(value), do: invalid("text cannot contain null bytes"), else: :ok
  end

  defp contains_null?(value) when is_binary(value), do: String.contains?(value, <<0>>)
  defp contains_null?(value) when is_list(value), do: Enum.any?(value, &contains_null?/1)

  defp contains_null?(value) when is_map(value),
    do: Enum.any?(value, fn {key, item} -> contains_null?(key) or contains_null?(item) end)

  defp contains_null?(_value), do: false

  defp title(params, previous) do
    title = entry_title(params["entry"]) || Map.get(params, "title", previous)

    case nonblank(title) do
      nil -> invalid("title is required")
      title -> {:ok, title}
    end
  end

  defp entry_title(nil), do: nil

  defp entry_title(entry) do
    prefix = binary_part(entry, 0, min(byte_size(entry), @title_scan_bytes))
    scan_title(prefix, 0)
  end

  defp scan_title(html, template_depth) do
    case Regex.run(@html_markup, html, return: :index) do
      [{start, length}, {_, slash_length}, {tag_start, tag_length}] ->
        tag = html |> binary_part(tag_start, tag_length) |> String.downcase()
        scan_tag(tag, slash_length == 1, after_match(html, start + length), template_depth)

      [{start, length}] ->
        scan_title(after_match(html, start + length), template_depth)

      nil ->
        nil
    end
  end

  defp scan_tag("title", false, html, 0) do
    case Regex.run(~r/\A(.*?)<\/title\s*>/is, html, capture: :all_but_first) do
      [title] -> nonblank(title)
      nil -> nil
    end
  end

  defp scan_tag("title", false, html, depth), do: skip_raw_text(html, ~r{</title\s*>}i, depth)

  defp scan_tag("template", false, html, depth), do: scan_title(html, depth + 1)
  defp scan_tag("template", true, html, depth), do: scan_title(html, max(depth - 1, 0))
  defp scan_tag("script", false, html, depth), do: skip_raw_text(html, ~r{</script\s*>}i, depth)
  defp scan_tag("style", false, html, depth), do: skip_raw_text(html, ~r{</style\s*>}i, depth)
  defp scan_tag(_tag, _closing?, html, depth), do: scan_title(html, depth)

  defp skip_raw_text(html, closing_tag, depth) do
    case Regex.run(closing_tag, html, return: :index) do
      [{start, length}] -> scan_title(after_match(html, start + length), depth)
      nil -> nil
    end
  end

  defp after_match(html, offset), do: binary_part(html, offset, byte_size(html) - offset)

  defp nonblank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      title -> title
    end
  end

  defp nonblank(_value), do: nil

  defp validate_metadata(content, validate_capabilities?) do
    cond do
      content["visibility"] not in ["private", "workspace"] ->
        invalid("visibility must be private or workspace")

      not Enum.all?(
        ~w(description icon typeRef),
        &(is_nil(content[&1]) or is_binary(content[&1]))
      ) ->
        invalid("description, icon, and typeRef must be strings")

      validate_capabilities? and not valid_capabilities?(content["capabilities"]) ->
        invalid("capabilities must be an object or a list of declared names")

      not (is_nil(content["contract"]) or is_map(content["contract"])) ->
        invalid("contract must be an object")

      true ->
        :ok
    end
  end

  defp valid_capabilities?(nil), do: true

  defp valid_capabilities?(value),
    do: ExJsonSchema.Validator.validate(Barkifact.capabilities_schema(), value) == :ok

  defp merge_files(%{"files" => files}, previous, true) when is_map(files) do
    changes =
      Enum.map(files, fn
        {path, nil} -> %{"path" => path, "text" => nil}
        {path, %{"path" => other}} when path != other -> nil
        {path, %{} = file} -> Map.put(file, "path", path)
        {_path, _file} -> nil
      end)

    merge_files(%{"files" => changes}, previous, true)
  end

  defp merge_files(%{"files" => files}, previous, editing?) when is_list(files) do
    with {:ok, changes} <- file_changes(files, editing?) do
      kept = Enum.reject(previous, &Map.has_key?(changes, &1["path"]))
      added = for %{"path" => path} <- files, file = changes[path], do: file
      {:ok, kept ++ added}
    end
  end

  defp merge_files(%{"files" => _}, _previous, _editing?), do: invalid("files must be a list")
  defp merge_files(_params, previous, _editing?), do: {:ok, previous}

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

  defp validate_file(%{"size" => size, "text" => text, "contentType" => type} = file, _editing?)
       when is_binary(text) and is_integer(size) and size == byte_size(text) and
              size <= @inline_file_bytes and is_binary(type) do
    if nonblank(type) do
      {:ok, Map.take(file, ~w(path contentType size text))}
    else
      invalid("each file needs a content type")
    end
  end

  defp validate_file(_file, _editing?),
    do: invalid("each file needs a content type, text of up to 64 KB, and its byte size")

  defp invalid(message), do: {:error, {:invalid, message}}
end
