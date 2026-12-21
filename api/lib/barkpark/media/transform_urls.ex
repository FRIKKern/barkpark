defmodule Barkpark.Media.TransformUrls do
  @moduledoc """
  Every public transform URL the origin answered for an asset, so a visibility
  or focal-point change can purge each one from the CDN
  (`Barkpark.Media.Delivery.Cdn.invalidation_paths/1`, #23095).

  A shared cache can only hold a URL some node answered, so the lists of all
  nodes together cover every edge copy:

    * one file per asset, `{upload_dir}/_transform_urls/<asset id>`, one URL
      (path and query, as a cache keys it) per line. It lives outside
      `_renditions/`, so a rendition-cache wipe or `Renditions.delete_for_file/1`
      keeps it, and an edge copy made before the wipe is still purged. It is
      kept after an asset delete too, for the purge that follows it;
    * `cluster_urls/1` reads the list of every connected node.

  At most `max_urls/0` URLs per asset and node. `record/2` answers `:full` past
  that, and the caller serves the URL `public, no-cache`, so an edge
  revalidates it on every use. Appends go through this GenServer one at a time,
  so concurrent first requests cannot write past the cap. A URL already on the
  list is found without the GenServer.

  A signed URL (`_` or `exp` in the query, `Barkpark.Media.Storage.SignedUrl`)
  is never recorded: the signature is a credential, and the purge would send it
  to the CDN adapter.
  """

  use GenServer
  require Logger

  alias Barkpark.Media
  alias Barkpark.Media.Storage.MediaFile

  @max_urls 1_000
  @dir "_transform_urls"
  @cluster_timeout_ms 5_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Record `url` (request path plus query string) for `file`.

  `:ok` when the URL is on the list (already or now); `:full` when it is not:
  the list holds `max_urls/0` URLs, the URL is signed or spans lines, or the
  file could not be written.
  """
  @spec record(%MediaFile{}, String.t()) :: :ok | :full
  def record(%MediaFile{id: id}, url) when is_binary(id) and is_binary(url) do
    cond do
      not recordable?(url) -> :full
      listed?(read(id), url) -> :ok
      true -> GenServer.call(__MODULE__, {:record, id, url})
    end
  catch
    :exit, reason ->
      Logger.warning("transform URL list unavailable (#{inspect(reason)}); not recorded")
      :full
  end

  @doc "The URLs this node recorded for a blob id."
  @spec urls(String.t()) :: [String.t()]
  def urls(media_file_id) when is_binary(media_file_id) do
    media_file_id
    |> read()
    |> String.split("\n", trim: true)
    |> Enum.filter(&recordable?/1)
    |> Enum.uniq()
  end

  @doc """
  The URLs every connected node recorded for a blob id, this node's first. A
  node that does not answer within #{@cluster_timeout_ms} ms adds none.
  """
  @spec cluster_urls(String.t()) :: [String.t()]
  def cluster_urls(media_file_id) when is_binary(media_file_id) do
    remote =
      case Node.list() do
        [] ->
          []

        nodes ->
          nodes
          |> :erpc.multicall(__MODULE__, :urls, [media_file_id], @cluster_timeout_ms)
          |> Enum.flat_map(fn
            {:ok, urls} when is_list(urls) -> urls
            _ -> []
          end)
      end

    Enum.uniq(urls(media_file_id) ++ remote)
  end

  @doc "Drop a blob id's list (tests)."
  @spec forget(String.t()) :: :ok
  def forget(media_file_id) when is_binary(media_file_id) do
    remove(media_file_id)
  end

  @doc "How many URLs one asset records per node before `record/2` answers `:full`."
  @spec max_urls() :: pos_integer()
  def max_urls, do: @max_urls

  @doc "Whether `url` may go on a list: one line, and no signed-URL parameter."
  @spec recordable?(String.t()) :: boolean()
  def recordable?(url) when is_binary(url) do
    not String.contains?(url, ["\n", "\r"]) and not signed?(url)
  end

  defp signed?(url) do
    case String.split(url, "?", parts: 2) do
      [_path, query] -> query |> URI.query_decoder() |> Enum.any?(&(elem(&1, 0) in ["_", "exp"]))
      [_path] -> false
    end
  rescue
    # A query `URI.query_decoder/1` cannot read is not recorded.
    ArgumentError -> true
  end

  # ── server ───────────────────────────────────────────────────────────────

  @impl true
  def init(:ok), do: {:ok, nil}

  @impl true
  def handle_call({:record, id, url}, _from, state) do
    body = read(id)

    reply =
      cond do
        listed?(body, url) -> :ok
        line_count(body) >= @max_urls -> :full
        true -> append(id, url)
      end

    {:reply, reply, state}
  end

  defp listed?(body, url),
    do: String.starts_with?(body, url <> "\n") or String.contains?(body, "\n" <> url <> "\n")

  defp line_count(body), do: body |> :binary.matches("\n") |> length()

  defp path(media_file_id), do: Path.join([Media.upload_dir(), @dir, media_file_id])

  # Reachability: `path/1` is `Media.upload_dir/0`, the literal
  # "_transform_urls" and a blob id. The id is a loaded row's `:binary_id`
  # UUID, or (`Plugins.Media.DeliveryPurge`) a document value that passed
  # `Ecto.UUID.cast/1`, so it holds no `/` or `..`. No request data reaches the
  # path; the request URL is only the line written.
  # sobelow_skip ["Traversal.FileModule"]
  defp read(media_file_id) do
    case File.read(path(media_file_id)) do
      {:ok, body} -> body
      {:error, _} -> ""
    end
  end

  # Reachability: as `read/1`; the path is server-built.
  # sobelow_skip ["Traversal.FileModule"]
  defp append(media_file_id, url) do
    file = path(media_file_id)

    with :ok <- File.mkdir_p(Path.dirname(file)),
         :ok <- File.write(file, url <> "\n", [:append]) do
      :ok
    else
      _ -> :full
    end
  end

  # Reachability: as `read/1`; the path is server-built.
  # sobelow_skip ["Traversal.FileModule"]
  defp remove(media_file_id) do
    _ = File.rm(path(media_file_id))
    :ok
  end
end
