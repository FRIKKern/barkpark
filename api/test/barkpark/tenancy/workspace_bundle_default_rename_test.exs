defmodule Barkpark.Tenancy.WorkspaceBundleDefaultRenameTest do
  @moduledoc """
  task-1a0d6d7a160df016 (review of #31233, probes S2 and S7): a merge bundle
  whose root row has the seated Default's id but another slug renamed the
  instance Default through the raw `COPY`, which no changeset path allows,
  and the seat stayed on the renamed row. Such a bundle is now refused before
  anything lands. The Default keeps its slug and its seat, and a shell at the
  bundle's slug is not evicted. A manifest that names the Default's slug while
  its row carries another is caught by the row it landed.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.Tenancy.{DefaultScopeCache, Workspace, WorkspaceBundle}
  alias Barkpark.Tenancy.WorkspaceBundle.{Archive, InvalidBundleError}

  setup do
    on_exit(fn -> DefaultScopeCache.invalidate() end)
    {d, _project} = ensure_default_scope!()
    {:ok, bundle} = WorkspaceBundle.export(d.id)
    %{d: d, bundle: bundle, renamed: "renamed-#{System.unique_integer([:positive])}"}
  end

  defp seated, do: Repo.all(from(w in Workspace, where: w.is_default == true, select: w.id))
  defp slug_of(id), do: Repo.one(from(w in Workspace, where: w.id == ^id, select: w.slug))

  # The bundle with its root row's slug set to `row_slug`, and its manifest's
  # declared `workspace_slug` set to `declared`.
  defp renamed(bundle, row_slug, declared) do
    {manifest, dumps} = Archive.unpack(bundle)
    entry = Enum.find(manifest["tables"], &(&1["name"] == "workspaces"))
    idx = Enum.find_index(entry["columns"], &(&1 == "slug"))

    body =
      dumps
      |> Map.fetch!("workspaces")
      |> String.split("\n", trim: true)
      |> Enum.map_join("\n", fn line ->
        line |> String.split("\t") |> List.replace_at(idx, row_slug) |> Enum.join("\t")
      end)

    repack(
      Map.put(manifest, "workspace_slug", declared),
      Map.put(dumps, "workspaces", body <> "\n")
    )
  end

  defp repack(manifest, dumps) do
    dir = Archive.spill_dir()

    files =
      Map.new(dumps, fn {table, body} ->
        spill = Archive.spill_path(dir, table)
        File.write!(spill, body)
        {table, spill}
      end)

    path = Archive.pack(manifest, files, dir: dir)

    try do
      File.read!(path)
    after
      File.rm(path)
    end
  end

  defp assert_default_kept(d) do
    assert seated() == [d.id]
    assert slug_of(d.id) == d.slug
  end

  test "a merge with the Default's id and another root slug is refused", c do
    bundle = renamed(c.bundle, c.renamed, c.renamed)

    e =
      assert_raise InvalidBundleError, fn ->
        WorkspaceBundle.import_bundle(bundle, mode: :merge)
      end

    assert e.code == "invalid_bundle"
    assert e.message =~ c.renamed
    assert_default_kept(c.d)
  end

  test "the same bundle at an empty shell's slug is refused and the shell stays", c do
    shell = create_workspace!(c.renamed)
    bundle = renamed(c.bundle, shell.slug, shell.slug)

    assert_raise InvalidBundleError, fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end

    assert slug_of(shell.id) == shell.slug
    assert_default_kept(c.d)
  end

  test "a manifest naming the Default's slug over a row with another slug is refused", c do
    bundle = renamed(c.bundle, c.renamed, c.d.slug)

    assert_raise InvalidBundleError, fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end

    assert_default_kept(c.d)
  end

  test "the Default's own export still merges and keeps its slug and seat", c do
    assert {:ok, _} = WorkspaceBundle.import_bundle(c.bundle, mode: :merge)
    assert_default_kept(c.d)
  end
end
