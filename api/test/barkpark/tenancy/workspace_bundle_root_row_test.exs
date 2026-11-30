defmodule Barkpark.Tenancy.WorkspaceBundleRootRowTest do
  @moduledoc """
  task-b642dffa1c3b313f (review of #31240, probes S9 and S10): an unconfined
  import trusted the bundle's `workspaces` member as a whole. A second row in
  it, the Default's, renamed, was upserted by the merge and renamed the
  instance Default (S10). A root row whose slug differs from the manifest's
  `workspace_slug` moved the seat on the support flow to a row under another
  slug (S9). Confined imports already refused the first.

  Now every import refuses a `workspaces` member that is not exactly one row
  with the manifest's `workspace_id` and `workspace_slug`, before anything is
  written.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.{DefaultScopeCache, Workspace, WorkspaceBundle}
  alias Barkpark.Tenancy.WorkspaceBundle.{Archive, InvalidBundleError}

  setup do
    on_exit(fn -> DefaultScopeCache.invalidate() end)
    {d, _project} = ensure_default_scope!()
    %{d: d, evil: uniq("evil")}
  end

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp seated, do: Repo.all(from(w in Workspace, where: w.is_default == true, select: w.id))
  defp slug_of(id), do: Repo.one(from(w in Workspace, where: w.id == ^id, select: w.slug))

  defp assert_default_kept(d) do
    assert seated() == [d.id]
    assert slug_of(d.id) == d.slug
  end

  # A workspace with one document, and its export.
  defp source!(slug) do
    ws = create_workspace!(slug || uniq("src"))
    project = create_project!(ws, uniq("proj"))
    {:ok, _} = create_document_in!(ws, project, "post", %{"doc_id" => uniq("doc")}, "test")
    {:ok, bundle} = WorkspaceBundle.export(ws.id)
    {ws, bundle}
  end

  defp column(manifest, col) do
    entry = Enum.find(manifest["tables"], &(&1["name"] == "workspaces"))
    Enum.find_index(entry["columns"], &(&1 == col))
  end

  # The bundle's only `workspaces` row, with the given columns replaced.
  defp root_line(bundle, sets) do
    {manifest, dumps} = Archive.unpack(bundle)
    [line] = dumps |> Map.fetch!("workspaces") |> String.split("\n", trim: true)

    Enum.reduce(sets, String.split(line, "\t"), fn {col, value}, fields ->
      List.replace_at(fields, column(manifest, col), value)
    end)
    |> Enum.join("\t")
  end

  # `bundle` with `line` appended to its `workspaces` member.
  defp with_extra_row(bundle, line) do
    {manifest, dumps} = Archive.unpack(bundle)

    tables =
      Enum.map(manifest["tables"], fn
        %{"name" => "workspaces"} = e -> Map.put(e, "row_count", e["row_count"] + 1)
        e -> e
      end)

    repack(
      Map.put(manifest, "tables", tables),
      Map.update!(dumps, "workspaces", &(&1 <> line <> "\n"))
    )
  end

  defp without_member(bundle, table) do
    {manifest, dumps} = Archive.unpack(bundle)

    tables =
      Enum.map(manifest["tables"], fn
        %{"name" => ^table} = e -> Map.put(e, "row_count", 0)
        e -> e
      end)

    repack(Map.put(manifest, "tables", tables), Map.put(dumps, table, ""))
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

  defp refused(bundle, opts) do
    e = assert_raise InvalidBundleError, fn -> WorkspaceBundle.import_bundle(bundle, opts) end
    assert e.code == "invalid_bundle"
    e
  end

  test "S10: a merge whose workspaces member also carries the Default, renamed, is refused", c do
    {:ok, default_bundle} = WorkspaceBundle.export(c.d.id)
    evil = root_line(default_bundle, [{"slug", c.evil}, {"is_default", "t"}])
    {ws, bundle} = source!(nil)

    e = refused(with_extra_row(bundle, evil), mode: :merge)

    assert e.message =~ "2 rows"
    assert_default_kept(c.d)
    assert slug_of(ws.id) == ws.slug
  end

  test "a clean import whose workspaces member carries a second workspace is refused", c do
    other = Ecto.UUID.generate()
    {ws, bundle} = source!(nil)
    extra = root_line(bundle, [{"id", other}, {"slug", c.evil}])
    {:ok, _} = Tenancy.delete_workspace(ws)

    # The deleted workspace's audit rows stay (append-only), so a clean
    # re-import would collide on them; this bundle carries none.
    refused(with_extra_row(without_member(bundle, "audit_events"), extra), [])

    assert slug_of(ws.id) == nil
    assert slug_of(other) == nil
    assert_default_kept(c.d)
  end

  test "a merge whose one row is not the manifest's workspace is refused" do
    {ws, bundle} = source!(nil)
    {manifest, dumps} = Archive.unpack(bundle)
    other = Ecto.UUID.generate()
    line = root_line(bundle, [{"id", other}])

    e = refused(repack(manifest, Map.put(dumps, "workspaces", line <> "\n")), mode: :merge)

    assert e.message =~ other
    assert slug_of(other) == nil
    assert slug_of(ws.id) == ws.slug
  end

  test "S9: the support flow with a root row under another slug is refused; the seat stays", c do
    {f, bundle} = source!(uniq("default-tmp"))
    {:ok, _} = Tenancy.delete_workspace(f)

    # The Default, an empty seated shell: `bp cloud support add --ws default`.
    Repo.query!("SET session_replication_role = replica", [])
    Repo.query!("DELETE FROM documents WHERE workspace_id = $1::text::uuid", [c.d.id])
    Repo.query!("SET session_replication_role = DEFAULT", [])

    {manifest, dumps} = Archive.unpack(bundle)
    line = root_line(bundle, [{"slug", c.evil}])

    lying =
      repack(
        Map.put(manifest, "workspace_slug", c.d.slug),
        Map.put(dumps, "workspaces", line <> "\n")
      )

    e = refused(lying, mode: :merge)

    assert e.message =~ c.evil
    assert_default_kept(c.d)
    assert slug_of(f.id) == nil
  end

  test "control: another workspace's own export still merges", c do
    {ws, bundle} = source!(nil)

    assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)

    assert slug_of(ws.id) == ws.slug
    assert_default_kept(c.d)
  end
end
