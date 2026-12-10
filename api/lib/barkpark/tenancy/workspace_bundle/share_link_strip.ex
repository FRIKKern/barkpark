defmodule Barkpark.Tenancy.WorkspaceBundle.ShareLinkStrip do
  @moduledoc """
  A bundle import never writes a media folder's share link from the bundle
  (#36444).

  A media folder (`mediaCollection`) keeps its public link inside its own
  content, as `content.shareLink` with the `token` that `Media.Storage.Share`
  minted. The import writes document rows by raw `COPY`, past the Writer's
  `CollectionShare.preserve/3`, so before this a copy carried the token
  verbatim. One token then named a folder in two workspaces. `Share.resolve/3`
  refuses such a token (#36425), so the copy also broke the source's link, and
  an admin who knew a token could plant it to take that link down.

  ## What happens

    * `strip/2`, before anything is written, for every import path (the
      restore in `:clean` and `:merge` mode, confined or not, and the remap
      into a new dataset): every `mediaCollection` row of the `documents`
      member, published and draft alike, loses its `shareLink` key. The
      folder has no public link until its owner here creates one.
    * In `:merge` mode the target can already hold the same folder, with a
      link it minted itself. `keep/2` reads those links before the members
      land and `put_back!/1` writes them back after, onto the same row id,
      so a merge never takes a link from the bundle and never removes one
      the target had.

  Dropped, not re-minted: a fresh token would be a new public link nobody
  asked for. `revisions` and `mutation_events` snapshots keep theirs: no
  resolver reads them, and a revision restore goes through the Writer, which
  keeps the stored link instead.
  """

  require Logger

  alias Barkpark.Repo
  alias Barkpark.Tenancy.WorkspaceBundle.CopyText

  @chunk_bytes 64 * 1024
  @type_name "mediaCollection"

  @doc """
  The members with `shareLink` dropped from every folder row of `documents`,
  and how many rows lost one. A member with nothing to drop is returned as it
  was.
  """
  @spec strip(map(), map()) :: {map(), non_neg_integer()}
  def strip(manifest, dumps) do
    with %{"columns" => cols} <-
           Enum.find(manifest["tables"] || [], &(&1["name"] == "documents")),
         type_at when is_integer(type_at) <- Enum.find_index(cols, &(&1 == "type")),
         content_at when is_integer(content_at) <- Enum.find_index(cols, &(&1 == "content")),
         dump when not is_nil(dump) <- dumps["documents"],
         n when n > 0 <- dump |> rows() |> Enum.count(&linked?(&1, type_at, content_at)) do
      Logger.info("workspace bundle import: dropped the share link of #{n} media folder row(s)")
      {Map.put(dumps, "documents", rewrite(dump, type_at, content_at)), n}
    else
      _ -> {dumps, 0}
    end
  end

  @doc """
  In `:merge` mode, the links the target's own folders hold in the bundle's
  workspace, read before the members land. `nil` otherwise.
  """
  @spec keep(map(), :clean | :merge) :: [[term()]] | nil
  def keep(%{"workspace_id" => ws_id}, :merge) when is_binary(ws_id) do
    Repo.query!(
      "SELECT id, content->'shareLink' FROM documents " <>
        "WHERE workspace_id = $1::text::uuid AND type = $2 " <>
        "AND jsonb_typeof(content) = 'object' AND content ? 'shareLink'",
      [ws_id, @type_name]
    ).rows
  end

  def keep(_manifest, _mode), do: nil

  @doc """
  Write the links `keep/2` read back onto the same rows, when they are still
  folders and the merge left them without one.
  """
  @spec put_back!([[term()]] | nil) :: :ok
  def put_back!(nil), do: :ok
  def put_back!([]), do: :ok

  def put_back!(kept) do
    {ids, links} = kept |> Enum.map(&List.to_tuple/1) |> Enum.unzip()

    Repo.query!(
      "UPDATE documents d SET content = d.content || jsonb_build_object('shareLink', k.link) " <>
        "FROM unnest($1::uuid[], $2::jsonb[]) AS k(id, link) " <>
        "WHERE d.id = k.id AND d.type = $3 AND jsonb_typeof(d.content) = 'object' " <>
        "AND NOT d.content ? 'shareLink'",
      [ids, links, @type_name]
    )

    :ok
  end

  defp linked?(fields, type_at, content_at) do
    CopyText.value(fields, type_at) == @type_name and
      match?({:ok, _}, stripped(CopyText.value(fields, content_at)))
  end

  # The content without its share link, or :keep. A value is decoded when,
  # after its COPY escapes, it holds `shareLink` or a JSON `\\u` escape that
  # could spell it. One Postgres cannot read as JSON is left for COPY to refuse.
  defp stripped(value) when is_binary(value) do
    with true <- String.contains?(value, "shareLink") or String.contains?(value, "\\u"),
         {:ok, %{"shareLink" => _} = content} <- Jason.decode(value, floats: :decimals) do
      {:ok, Map.delete(content, "shareLink")}
    else
      _ -> :keep
    end
  end

  defp stripped(_value), do: :keep

  defp rewrite(dump, type_at, content_at) do
    lines =
      dump
      |> rows()
      |> Stream.map(fn fields ->
        fields =
          with @type_name <- CopyText.value(fields, type_at),
               {:ok, content} <- stripped(CopyText.value(fields, content_at)) do
            List.replace_at(fields, content_at, CopyText.escape(encode!(content)))
          else
            _ -> fields
          end

        [Enum.join(fields, "\t"), "\n"]
      end)

    case dump do
      {:file, path} -> {:file, write!(path, lines)}
      _bytes -> lines |> Enum.to_list() |> IO.iodata_to_binary()
    end
  end

  # A decimal is written as its digits, as `LinkHrefCheck` writes it.
  defp encode!(value), do: value |> exact() |> Jason.encode!()

  defp exact(%Decimal{} = d), do: Jason.Fragment.new(Decimal.to_string(d, :scientific))
  defp exact(%{} = map), do: Map.new(map, fn {k, v} -> {k, exact(v)} end)
  defp exact(list) when is_list(list), do: Enum.map(list, &exact/1)
  defp exact(value), do: value

  # Next to the extracted member, which it replaces, as `LinkHrefCheck` does.
  # `path` is the import's own extracted member, never request input.
  # sobelow_skip ["Traversal.FileModule"]
  defp write!(path, lines) do
    stripped = path <> ".share"
    lines |> Stream.into(File.stream!(stripped)) |> Stream.run()
    File.rm!(path)
    stripped
  end

  defp rows(dump), do: dump |> source() |> CopyText.rows()

  # As `WorkspaceBundle`'s `copy_source/1`: the import's own extracted member.
  # sobelow_skip ["Traversal.FileModule"]
  defp source({:file, path}), do: File.stream!(path, @chunk_bytes)
  defp source(dump) when is_binary(dump), do: [dump]
end
