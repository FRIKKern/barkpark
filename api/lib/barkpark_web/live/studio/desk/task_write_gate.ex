defmodule BarkparkWeb.Studio.Desk.TaskWriteGate do
  @moduledoc """
  The gate before every write the desk Tasks sidebar (`Desk.TasksPanel`)
  makes: Change status (`Desk.TaskStatus`) and the create form.

  The panel is a LiveComponent, and a component's event (`phx-target`) never
  passes the LiveView's `handle_event` hooks. `DeskLive` (the `:scoped_studio`
  live_session) runs these hooks before an event of its own, in this order,
  and `check/2` runs every one that bears on a write, in the same order, at
  the press:

    0. `StudioLive`'s `:read_memo_reset_event`: the per-callback read memo
       (`Content.WriteScope.request_memo/4`) is dropped, so the checks and the
       write after them read fresh, not what the last callback memoized.
    1. `LiveScope` (on_mount `:resolve`): a share-read or read-only-grant
       socket refuses every write; a write-grant socket refuses a write whose
       target is outside its live write grants (`LiveScope.write_check/2`).
    2. `StudioLive.LeaveScope`: no write while the leave question is open
       over a patch into another project or workspace.
    3. `Studio.Caps`: the principal may write now (a fresh derive: a token cut
       to read, revoked or expired, a membership removed, all deny).
    4. `Studio.QuotaGate`: the workspace is not suspended, and has room for
       a new document.

  The LiveScope and leave states are this socket's own, so `authz/1` carries
  them as of the render, which is current at the press. `Caps` and
  `QuotaGate` read the database, so they are asked at the press itself, from
  the plain map `authz/1` hands the panel (as `SheetGrid` does with
  `Shared.sheet_authz_ctx/1`).

  The rest of `DeskLive`'s hooks do not bear on these writes: the chrome's
  navigation events, the schema watch (a read), the paper canvas halt
  (`paper-*` events only). `desk_task_write_gate_test.exs` lists every hook a
  mounted desk carries and fails on one this module has not placed, so a new
  gate on `DeskLive` cannot be missed here.
  """

  alias Barkpark.Content.DraftId
  alias Barkpark.Content.Errors
  alias Barkpark.Content.WriteScope
  alias BarkparkWeb.LiveScope
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.QuotaGate
  alias BarkparkWeb.Studio.StudioLive.LeaveScope

  @keys [
    # Caps and QuotaGate, and the write's target
    :api_token,
    :current_user,
    :current_workspace,
    :current_project,
    :dataset,
    :desk_seat_only?,
    # LiveScope's gates (`LiveScope.write_check/2`)
    :readonly_gate?,
    :readonly_gate_message,
    :write_gate?,
    :write_gate_ctx,
    :caller_context
  ]

  @typedoc "What the panel writes: a status change on task `id`, or a new task."
  @type write :: {:change, String.t()} | :create

  @doc """
  The slice of `DeskLive`'s assigns the gate decides from, for the panel's
  `write_authz` attr: a plain map, the same terms every render unless one of
  them moved (a closure would re-render the panel on every parent render).
  `:leave_held?` is this socket's leave state as of this render.
  """
  @spec authz(map()) :: map()
  def authz(assigns) when is_map(assigns) do
    assigns
    |> Map.take(@keys)
    |> Map.put(:leave_held?, LeaveScope.moved?(assigns))
  end

  @doc """
  `:ok`, or `{:error, words}` with the refusal `DeskLive`'s own gate would
  show. A missing `authz` is refused.
  """
  @spec check(map() | nil, write()) :: :ok | {:error, String.t()}
  def check(authz, write) when is_map(authz) do
    WriteScope.reset_request_memo()

    with :ok <- LiveScope.write_check(authz, target(authz, write)) do
      cond do
        authz[:leave_held?] == true -> {:error, LeaveScope.notice()}
        not Caps.write_capable_now?(authz) -> {:error, forbidden()}
        true -> QuotaGate.check(workspace_id(authz), needed(write))
      end
    end
  end

  def check(_authz, _write), do: {:error, forbidden()}

  # The scope the write lands in, as `LiveScope`'s hook resolves an event's
  # target: a change acts on one task, a create on the type (`new-document`).
  defp target(authz, write) do
    base = %{
      workspace_id: workspace_id(authz),
      project_id: project_id(authz),
      dataset: authz[:dataset],
      type: "task"
    }

    case write do
      {:change, id} when is_binary(id) -> Map.put(base, :doc_id, DraftId.published_id(id))
      _create -> base
    end
  end

  defp needed(:create), do: 1
  defp needed(_change), do: 0

  defp forbidden, do: Errors.to_envelope({:error, :forbidden}).message

  defp workspace_id(%{current_workspace: %{id: id}}), do: id
  defp workspace_id(_authz), do: nil

  defp project_id(%{current_project: %{id: id}}), do: id
  defp project_id(_authz), do: nil
end
