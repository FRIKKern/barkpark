defmodule Barkpark.Tenancy.WorkspaceBundle.DefaultSeat do
  @moduledoc """
  The instance-default seat across a bundle import (task-566dc5be4871353b).
  Moved out of `WorkspaceBundle`, which is over its size budget.

  `Tenancy.get_default_workspace/0` reads `workspaces.is_default`, a column no
  changeset casts, kept to one row by `workspaces_single_default_index`. Import
  is the ONE path that must move it and must never let a caller move it.

  **CLEAR, unconditionally and first** (`settle!/2`). The root `workspaces`
  member is a raw `COPY` off a caller-supplied tar, past `Workspace.changeset/2`
  and `Tenancy`'s seat guard. The export writes `false` (`select_expr/3`), but a
  crafted bundle can claim the seat. With the seat vacant (the adopt branch's
  delete makes it so) it would CAPTURE the instance default. Clearing first also
  keeps the SET from colliding with the row it replaces.

  **SET only on `:seat_evicted` or `:seat_kept`.**
    * `:seat_evicted`: the adopt branch deleted an empty shell that held the
      seat. This is the supported flow `bp cloud support add --ws default`
      drives: SupportResetDefaultWorkspaceStep, then SupportAdminTokenStep
      re-mints an empty default, then a merge-import replaces the shell.
    * `:seat_kept` (`own!/1`): the bundle's own row held the seat before the
      import, which is the Default restored from its own backup
      (task-bbb670b769b4d676). The seat stays on that row.

  Any other import leaves the seat where it was.

  **The seated row keeps its slug** (task-1a0d6d7a160df016). A merge whose root
  row is the seated Default but carries another slug would rename the instance
  Default through the `COPY`, which no changeset path allows. `own!/1` refuses
  the slug the manifest declares, before the adopt branch deletes anything.
  `settle!/2` refuses the slug the row actually landed with, on the support
  flow too (`:seat_evicted`; `RootRow` holds the row to the manifest before
  any write, this re-reads what landed). Either refusal
  raises `InvalidBundleError` `invalid_bundle`, and the transaction writes
  nothing.

  **DEGRADES TO VACANCY, NEVER TO CAPTURE.** A skipped transfer leaves no
  default (nil; unscoped writes stamp NULL), never a default the importer
  chose.
  """

  alias Barkpark.Repo
  alias Barkpark.Tenancy.WorkspaceBundle.InvalidBundleError

  @event [:barkpark, :workspace_bundle, :import, :seat_settled]

  @doc "Whether the workspace `ws_id` holds the instance-default seat."
  @spec held?(String.t()) :: boolean()
  def held?(ws_id) do
    Repo.query!("SELECT is_default FROM workspaces WHERE id = $1::text::uuid", [ws_id]).rows ==
      [[true]]
  end

  @doc """
  Before the merge lands anything: `:seat_kept` when the bundle's root row is
  the seated workspace and declares its slug, else `:ok`. A declared slug that
  differs from the seated row's is refused.
  """
  @spec own!(map()) :: :seat_kept | :ok
  def own!(manifest) do
    declared = manifest["workspace_slug"]

    case seated_slug(manifest["workspace_id"]) do
      nil -> :ok
      ^declared -> :seat_kept
      slug -> refuse!(slug, declared)
    end
  end

  @doc """
  After the members land: clear the root row's seat, and seat it again on
  `:seat_evicted` or `:seat_kept`. Either way the landed row must carry the
  slug the manifest declared: the seat's slug (task-b642dffa1c3b313f).
  """
  @spec settle!(map(), atom()) :: :ok
  def settle!(manifest, adopted) do
    ws_id = manifest["workspace_id"]

    Repo.query!(
      "UPDATE workspaces SET is_default = false WHERE id = $1::text::uuid AND is_default",
      [ws_id]
    )

    if adopted in [:seat_evicted, :seat_kept] do
      declared = manifest["workspace_slug"]

      case Repo.query!("SELECT slug FROM workspaces WHERE id = $1::text::uuid", [ws_id]).rows do
        [[^declared]] -> :ok
        [[landed]] -> refuse!(declared, landed)
      end

      Repo.query!("UPDATE workspaces SET is_default = true WHERE id = $1::text::uuid", [ws_id])
    end

    # Seat moved, old one still COMMITTED: `run_import_once/4` busts after COMMIT.
    :telemetry.execute(@event, %{}, %{workspace_id: ws_id, adopted: adopted})
  end

  defp seated_slug(ws_id) do
    case Repo.query!(
           "SELECT slug FROM workspaces WHERE id = $1::text::uuid AND is_default",
           [ws_id]
         ).rows do
      [[slug]] -> slug
      [] -> nil
    end
  end

  defp refuse!(seated, carried) do
    raise InvalidBundleError,
      code: "invalid_bundle",
      message:
        "this bundle carries the instance Default workspace #{inspect(seated)} under the " <>
          "slug #{inspect(carried)}. A restore of the Default keeps its slug, so nothing " <>
          "was imported. Export it again, or restore it under #{inspect(seated)}."
  end
end
