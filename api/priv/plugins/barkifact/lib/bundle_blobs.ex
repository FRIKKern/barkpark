defmodule Barkpark.Plugins.Barkifact.BundleBlobs do
  @moduledoc """
  The Barkifact files a workspace or dataset bundle carries by reference
  (#36382).

  Barkifact keeps file bytes in the media blobstore under
  `barkifact/<dataset_id>/<random>` and writes no `media_files` row, so the
  bundle's media sidecar, which reads `media_files`, never saw them: a page
  moved between instances lost its files. Export now lists every key that the
  bundle's own `documents` and `revisions` rows name, in the manifest's
  `blobs` key, and the CLI's `--with-blobs` carries those bytes next to the
  media files.

  The list is read from the member spills the bundle is about to pack, not
  from a fresh query, so it names exactly the rows the bundle carries,
  whatever the profile, dataset grain and plugin filter left in. A key is
  listed only when it belongs to the dataset of the row that names it.
  """

  alias Barkpark.Plugins.Barkifact.Files
  alias Barkpark.Tenancy.WorkspaceBundle.CopyText

  @tables ~w(documents revisions)

  @doc """
  `[%{"key" => key, "size" => bytes}]`, sorted by key, for the Barkifact
  rows among `members` (manifest member maps) whose spill files are in
  `files` (`table => path`).
  """
  @spec list(%{String.t() => Path.t()}, [map()]) :: [map()]
  def list(files, members) do
    members
    |> Enum.filter(&(&1["name"] in @tables and is_map_key(files, &1["name"])))
    |> Enum.flat_map(&refs(Map.fetch!(files, &1["name"]), &1["columns"]))
    |> Enum.uniq_by(& &1["key"])
    |> Enum.sort_by(& &1["key"])
  end

  defp refs(spill, columns) do
    at =
      Map.new(~w(type dataset_id content), &{&1, Enum.find_index(columns, fn c -> c == &1 end)})

    if Enum.any?(Map.values(at), &is_nil/1) do
      []
    else
      spill
      |> File.stream!(:line)
      # A stored key holds this text verbatim, so a row without it has no
      # asset file and is not decoded.
      |> Stream.filter(&String.contains?(&1, "barkifact/"))
      |> Stream.map(&(&1 |> String.trim_trailing("\n") |> String.split("\t")))
      |> Stream.filter(&(CopyText.value(&1, at["type"]) == "barkifact"))
      |> Enum.flat_map(&row_refs(&1, at))
    end
  end

  defp row_refs(fields, at) do
    dataset_id = CopyText.value(fields, at["dataset_id"])

    with content when is_binary(content) <- CopyText.value(fields, at["content"]),
         {:ok, %{"files" => entries}} when is_list(entries) <- Jason.decode(content) do
      for %{"assetRef" => key} = entry <- entries,
          Files.owned?(key, dataset_id),
          do: %{"key" => key, "size" => size(entry["size"])}
    else
      _ -> []
    end
  end

  defp size(n) when is_integer(n) and n >= 0, do: n
  defp size(_n), do: nil
end
