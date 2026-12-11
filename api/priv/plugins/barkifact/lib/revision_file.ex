defmodule Barkpark.Plugins.Barkifact.RevisionFile do
  @moduledoc false

  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn, only: [chunk: 2, put_resp_content_type: 2, send_chunked: 2]

  alias Barkpark.Plugins.Barkifact.{Controller, Files}

  # A multiple of three lets consecutive base64 chunks form one JSON string.
  @chunk_bytes 3 * 16_384

  def send(conn, %{"text" => text} = file, _scope) when is_binary(text) do
    {:ok,
     json(conn, file |> Map.take(~w(path contentType size text)) |> Controller.untrusted_body())}
  end

  def send(conn, %{"assetRef" => ref} = file, scope) do
    with {:ok, path} <- Files.asset_path(ref, scope),
         {:ok, io} <- :file.open(path, [:read, :raw, :binary]) do
      try do
        with {:ok, encoding} <- encoding(io, ""),
             {:ok, 0} <- :file.position(io, :bof) do
          {:ok, stream(conn, file, io, encoding)}
        end
      after
        :file.close(io)
      end
    end
    |> case do
      {:error, reason} -> Files.asset_error(reason)
      {:ok, _conn} = ok -> ok
    end
  end

  def send(_conn, _file, _scope), do: {:error, :not_found}

  # Use the existing file response's text/base64 rule. Check the file before
  # committing the headers, holding at most one chunk and a partial codepoint.
  defp encoding(io, carry) do
    case :file.read(io, @chunk_bytes) do
      {:ok, bytes} ->
        with :nomatch <- :binary.match(bytes, <<0>>),
             {:ok, _text, rest} <- utf8(carry <> bytes) do
          encoding(io, rest)
        else
          _ -> {:ok, "base64"}
        end

      :eof ->
        {:ok, if(carry == "", do: "text", else: "base64")}

      {:error, _reason} = error ->
        error
    end
  end

  defp stream(conn, file, io, encoding) do
    # The label comes first, as in every other Barkifact response; the file
    # bytes are streamed last, inside the object's final string.
    metadata =
      file
      |> Map.take(~w(path contentType size))
      |> Controller.untrusted_body()
      |> Jason.encode!()

    prefix = [binary_part(metadata, 0, byte_size(metadata) - 1), ~s(,"#{encoding}":")]
    conn = conn |> put_resp_content_type("application/json") |> send_chunked(200)
    send_chunks(chunk(conn, prefix), conn, io, encoding, "")
  end

  defp send_chunks({:ok, conn}, _prev, io, encoding, carry) do
    case :file.read(io, @chunk_bytes) do
      {:ok, bytes} ->
        case encode(bytes, encoding, carry) do
          {:ok, bytes, rest} -> send_chunks(chunk(conn, bytes), conn, io, encoding, rest)
          :error -> conn
        end

      :eof when carry == "" ->
        case chunk(conn, ~s("})) do
          {:ok, conn} -> conn
          {:error, _reason} -> conn
        end

      _ ->
        conn
    end
  end

  defp send_chunks({:error, _reason}, conn, _io, _encoding, _carry), do: conn

  defp encode(bytes, "base64", ""), do: {:ok, Base.encode64(bytes), ""}

  defp encode(bytes, "text", carry) do
    with {:ok, text, rest} <- utf8(carry <> bytes) do
      quoted = Jason.encode!(text)
      {:ok, binary_part(quoted, 1, byte_size(quoted) - 2), rest}
    end
  end

  defp utf8(bytes) do
    case :unicode.characters_to_binary(bytes) do
      text when is_binary(text) -> {:ok, text, ""}
      {:incomplete, text, rest} -> {:ok, text, rest}
      {:error, _text, _rest} -> :error
    end
  end
end
