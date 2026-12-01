defmodule Barkpark.Tenancy.WorkspaceBundle.RootRow do
  @moduledoc """
  The bundle's `workspaces` member is exactly one row: the manifest's
  workspace, under the manifest's slug (task-b642dffa1c3b313f).

  The member lands by raw `COPY` (a merge upserts every row in it), and the
  import's slug and seat rules (`adopt_or_refuse_root_slug!/1`,
  `DefaultSeat`) read the manifest's `workspace_id` and `workspace_slug`. A
  second row, or a row that differs from the manifest, writes past them: it
  could rename the instance Default, or seat a row under a slug no rule
  checked. The confined path (`ImportConfinement.Rows`) refused a second row
  already; this holds for every import, confined or not, merge or clean.

  Read from the member's text before anything is written. At most two rows are
  read, so a long member costs nothing.
  """

  alias Barkpark.Tenancy.WorkspaceBundle.{CopyText, InvalidBundleError}

  @chunk_bytes 65_536

  @doc "Refuse a bundle whose `workspaces` member is not exactly the manifest's one row."
  @spec check!(map(), map()) :: :ok
  def check!(manifest, dumps) do
    id = manifest["workspace_id"]
    slug = manifest["workspace_slug"]
    cols = columns(manifest)
    at = &Enum.find_index(cols, fn col -> col == &1 end)

    rows =
      case {Map.get(dumps, "workspaces"), at.("id"), at.("slug")} do
        {nil, _, _} ->
          []

        {_, nil, _} ->
          refuse!("names no id column")

        {_, _, nil} ->
          refuse!("names no slug column")

        {dump, i, s} ->
          dump |> source() |> CopyText.rows() |> Stream.map(&row(&1, i, s)) |> Enum.take(2)
      end

    case rows do
      [{row_id, ^slug}] when is_binary(row_id) and is_binary(id) ->
        if String.downcase(row_id) == String.downcase(id),
          do: :ok,
          else: refuse!("is workspace #{inspect(row_id)}, not the manifest's #{inspect(id)}")

      [{row_id, row_slug}] ->
        refuse!(
          "is workspace #{inspect(row_id)} under the slug #{inspect(row_slug)}, " <>
            "but the manifest names #{inspect(id)} under #{inspect(slug)}"
        )

      [] ->
        refuse!("is empty")

      [_, _] ->
        refuse!("carries 2 rows or more")
    end
  end

  defp columns(manifest) do
    case Enum.find(manifest["tables"] || [], &(&1["name"] == "workspaces")) do
      %{"columns" => cols} when is_list(cols) -> cols
      _ -> []
    end
  end

  defp row(fields, i, s), do: {CopyText.value(fields, i), CopyText.value(fields, s)}

  defp refuse!(what) do
    raise InvalidBundleError,
      code: "invalid_bundle",
      message:
        "the bundle's workspaces member #{what}. A bundle carries exactly one workspace row, " <>
          "the one its manifest names, so nothing was imported."
  end

  # A file-backed member is a path `Archive.unpack_to_dir/2` returned after its
  # separator and type gate, as in `WorkspaceBundle.copy_source/1`; no caller
  # can hand an arbitrary path here.
  # sobelow_skip ["Traversal.FileModule"]
  defp source({:file, path}), do: File.stream!(path, @chunk_bytes)
  defp source(dump) when is_binary(dump), do: [dump]
end
