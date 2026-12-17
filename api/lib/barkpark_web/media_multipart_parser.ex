defmodule BarkparkWeb.MediaMultipartParser do
  @moduledoc """
  The multipart parser of the media upload routes, with two caps where
  `Plug.Parsers.MULTIPART` has one (task-19d58b8926a7e8eb).

    * `:file_length` bounds the file parts together. Each is written to a
      `Plug.Upload` temp file one read at a time, so this cap bounds disk,
      not memory: 500 MB (`Barkpark.Media.upload_ceiling_bytes/0`).
    * `:field_length` bounds everything held in memory: every part's headers,
      the text fields, and skipped parts. It stays small.

  Plug's parser charges both kinds to one budget, so raising it for a 300 MB
  TIFF would also let a signed-out client park hundreds of MB of text fields
  in RAM before any token is checked. Here a body past either cap stops at the
  first read that crosses it and is refused with `{:error, :too_large, conn}`
  (an enveloped 413 from `BarkparkWeb.Endpoint`).

  Part typing (`filename`, `filename*`, an empty name skipped) and UTF-8
  validation match `Plug.Parsers.MULTIPART`.
  """

  @behaviour Plug.Parsers

  @impl true
  def init(opts) do
    {file_length, opts} = Keyword.pop!(opts, :file_length)
    {field_length, opts} = Keyword.pop!(opts, :field_length)
    {read_length, opts} = Keyword.pop(opts, :read_length, 1_000_000)
    opts = Keyword.drop(opts, [:length])
    {%{file: file_length, field: field_length}, [length: read_length] ++ opts}
  end

  @impl true
  def parse(conn, "multipart", subtype, _headers, {budget, opts})
      when subtype in ["form-data", "mixed"] do
    parts(read_headers(conn, budget, opts), budget, opts, [])
  rescue
    e in [Plug.UploadError, Plug.Parsers.BadEncodingError, Plug.Parsers.RequestTooLargeError] ->
      reraise e, __STACKTRACE__

    e ->
      reraise Plug.Parsers.ParseError.exception(exception: e), __STACKTRACE__
  end

  def parse(conn, _type, _subtype, _headers, _opts), do: {:next, conn}

  defp parts({:ok, headers, conn}, budget, opts, acc) do
    budget = %{budget | field: budget.field - headers_size(headers)}

    with true <- budget.field >= 0,
         {:ok, budget, acc, conn} <- part(part_type(headers), headers, conn, budget, opts, acc) do
      parts(read_headers(conn, budget, opts), budget, opts, acc)
    else
      false -> {:error, :too_large, conn}
      {:error, :too_large, conn} -> {:error, :too_large, conn}
    end
  end

  defp parts({:done, conn}, _budget, _opts, acc), do: {:ok, to_params(acc), conn}
  defp parts({:error, :too_large, conn}, _budget, _opts, _acc), do: {:error, :too_large, conn}

  defp part({:binary, name}, headers, conn, budget, opts, acc) do
    case read_field(Plug.Conn.read_part_body(conn, opts), budget.field, opts, []) do
      {:ok, left, body, conn} ->
        validate_utf8(body, opts)
        {:ok, %{budget | field: left}, [{name, headers, body} | acc], conn}

      too_large ->
        too_large
    end
  end

  defp part({:file, name, upload}, headers, conn, budget, opts, acc) do
    case write_upload(upload.path, Plug.Conn.read_part_body(conn, opts), budget.file, opts) do
      {:ok, left, conn} -> {:ok, %{budget | file: left}, [{name, headers, upload} | acc], conn}
      too_large -> too_large
    end
  end

  defp part(:skip, _headers, conn, budget, opts, acc) do
    case read_skip(Plug.Conn.read_part_body(conn, opts), budget.field, opts) do
      {:ok, left, conn} -> {:ok, %{budget | field: left}, acc, conn}
      too_large -> too_large
    end
  end

  # `path` is `Plug.Upload.random_file!/1`'s fresh temp file (see `file/3`):
  # no request data reaches it. Inline rather than a `.sobelow-skips` row.
  # sobelow_skip ["Traversal.FileModule"]
  defp write_upload(path, first_read, left, opts) do
    {:ok, file} = File.open(path, [:write, :binary, :delayed_write, :raw])

    try do
      read_file(first_read, left, opts, file)
    after
      :ok = File.close(file)
    end
  end

  # Each reader stops at the first piece that crosses its cap: nothing past
  # the cap is buffered or written.
  defp read_field({tag, tail, conn}, left, opts, body) when tag in [:more, :ok] do
    left = left - byte_size(tail)

    cond do
      left < 0 -> {:error, :too_large, conn}
      tag == :ok -> {:ok, left, IO.iodata_to_binary([body, tail]), conn}
      true -> read_field(Plug.Conn.read_part_body(conn, opts), left, opts, [body, tail])
    end
  end

  defp read_field(other, _left, _opts, _body), do: other

  defp read_file({tag, tail, conn}, left, opts, file) when tag in [:more, :ok] do
    left = left - byte_size(tail)

    cond do
      left < 0 ->
        {:error, :too_large, conn}

      tag == :ok ->
        IO.binwrite(file, tail)
        {:ok, left, conn}

      true ->
        IO.binwrite(file, tail)
        read_file(Plug.Conn.read_part_body(conn, opts), left, opts, file)
    end
  end

  defp read_file(other, _left, _opts, _file), do: other

  defp read_skip({tag, tail, conn}, left, opts) when tag in [:more, :ok] do
    left = left - byte_size(tail)

    cond do
      left < 0 -> {:error, :too_large, conn}
      tag == :ok -> {:ok, left, conn}
      true -> read_skip(Plug.Conn.read_part_body(conn, opts), left, opts)
    end
  end

  defp read_skip(other, _left, _opts), do: other

  # Headers are read from the field budget too: a part may not bring more
  # header bytes than the in-memory cap has left.
  defp read_headers(conn, %{field: left}, opts) when left > 0 do
    length = min(left, Keyword.fetch!(opts, :length))
    Plug.Conn.read_part_headers(conn, Keyword.put(opts, :length, length))
  end

  defp read_headers(conn, _budget, _opts), do: {:error, :too_large, conn}

  defp validate_utf8(body, opts) do
    case Keyword.get(opts, :validate_utf8, true) do
      true ->
        Plug.Conn.Utils.validate_utf8!(body, Plug.Parsers.BadEncodingError, "multipart body")

      false ->
        :ok

      module ->
        Plug.Conn.Utils.validate_utf8!(body, module, "multipart body")
    end
  end

  defp to_params(acc) do
    acc
    |> List.foldr(Plug.Conn.Query.decode_init(), fn
      {nil, _headers, _body}, acc -> acc
      {name, _headers, body}, acc -> Plug.Conn.Query.decode_each({name, body}, acc)
    end)
    |> Plug.Conn.Query.decode_done()
  end

  defp part_type(headers) do
    with {_, disposition} <- List.keyfind(headers, "content-disposition", 0),
         [_, params] <- :binary.split(disposition, ";"),
         %{"name" => name} = params <- Plug.Conn.Utils.params(params) do
      disposition(params, name, headers)
    else
      _ -> {:binary, nil}
    end
  end

  defp disposition(%{"filename" => ""}, _name, _headers), do: :skip
  defp disposition(%{"filename" => filename}, name, headers), do: file(name, filename, headers)
  defp disposition(%{"filename*" => ""}, _name, _headers), do: :skip

  defp disposition(%{"filename*" => "utf-8''" <> encoded}, name, headers) do
    filename = URI.decode(encoded)
    Plug.Conn.Utils.validate_utf8!(filename, Plug.Parsers.BadEncodingError, "multipart filename")
    file(name, filename, headers)
  end

  defp disposition(_params, name, _headers), do: {:binary, name}

  defp file(name, filename, headers) do
    content_type =
      case List.keyfind(headers, "content-type", 0) do
        {_, value} -> value
        nil -> nil
      end

    path = Plug.Upload.random_file!("multipart")
    {:file, name, %Plug.Upload{filename: filename, path: path, content_type: content_type}}
  end

  # Plug's framing charge: 6 bytes plus a ~30-byte boundary per part, and 56
  # bytes per header beyond its name and value.
  defp headers_size(headers) do
    Enum.reduce(headers, 36, fn {key, value}, acc ->
      acc + byte_size(key) + byte_size(value) + 56
    end)
  end
end
