defmodule Barkpark.Tenancy.WorkspaceBundleDefaultRestoreSeatTest do
  @moduledoc """
  task-bbb670b769b4d676: a merge import of the Default workspace's own export
  left the instance with no Default. The export writes `is_default` as `false`
  (`select_expr/3`), the merge writes that row over the seated one, and
  `settle_default_seat!/2` gave the seat back only to an adopted shell. So
  `Tenancy.get_default_workspace/0` read nil after an operator restored the
  Default from its own backup.

  A merge of the seated workspace's own row now keeps the seat on that row. The
  seat stays where it was; no import can move it to a row of its choosing.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.{DefaultScopeCache, Workspace, WorkspaceBundle}

  setup do
    on_exit(fn -> DefaultScopeCache.invalidate() end)
    :ok
  end

  defp seated do
    Repo.all(from(w in Workspace, where: w.is_default == true, select: w.id))
  end

  test "a merge of the seated Default's own export keeps its seat" do
    {ws, _project} = ensure_default_scope!()
    assert seated() == [ws.id]
    {:ok, bundle} = WorkspaceBundle.export(ws.id)

    assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)

    assert seated() == [ws.id]
    DefaultScopeCache.invalidate()
    assert %Workspace{id: id} = Tenancy.get_default_workspace()
    assert id == ws.id
  end

  test "a merge of another workspace's own export leaves the seat on the Default" do
    {default, _project} = ensure_default_scope!()
    other = create_workspace!("seat-other-#{System.unique_integer([:positive])}")
    _ = create_project!(other)
    {:ok, bundle} = WorkspaceBundle.export(other.id)

    assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)

    assert seated() == [default.id]
  end
end
