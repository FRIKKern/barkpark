defmodule BarkparkWeb.Studio.ChatHostGate do
  @moduledoc """
  The Studio chat tab's door to `BarkparkWeb.HostExecutionGate`
  (task-6ca882967fd95dda, task-ec484ce3ff311a3a).

  A tab gets a live Session pid two ways: it spawns one (`spawn_session/3`), or
  it co-views one whose runtime is already running (`load_stored_session/2`).
  A co-viewer never spawns, so the gate has to sit on the ACTS that drive the
  runtime, not on how the pid was obtained: every turn and every allow, the
  same checks `POST /v1/chat/sessions/:id/messages` and `/approval` make, and
  every change of the session's permission mode or model
  (task-14e61a60450c4678), live or saved: the next spawn starts from the row's
  mode and model, so writing them while the runtime is offline is a host act
  too (task-242dea9cceb7dd7e). The check keys on the session, never on whether
  this tab holds a pid: a tab that opened offline never learns the pid of a
  runtime that came up elsewhere.

  A deny always passes (the HTTP door lets a deny through too): it stops a host
  turn, it never lets one act. A steer to a stricter mode does NOT pass: a deny
  only answers an ask the runtime raised, a steer is an act of its own, and
  modes have no order across providers (a model switch has no direction).
  """

  alias Barkpark.Accounts
  alias Barkpark.Accounts.User
  alias Barkpark.Auth.ApiToken
  alias Barkpark.ChatHosts.SenderAccess
  alias Barkpark.Sharing.PreviewLinks
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Runtime
  alias BarkparkWeb.HostExecutionGate
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  @doc """
  `:ok`, or `{:error, :host_execution_not_permitted}` when the tab's principal
  may not take `act` on its session. `act` is `:turn`, `:steer` (a mode or model
  change, steered live or saved to the row; a brand-new tab with no row and no
  pid passes: it holds the choice in its assigns, and the row that would carry
  it is created only past `create_session/3`) or a permission decision
  (`:allow | {:allow, input} | {:deny, message}`).

  The session is the stored row when there is one (its provider, target and
  owner are what the runtime was started from), else the tab's own assigns.
  """
  @spec authorize(map(), term()) ::
          :ok | {:error, :host_execution_not_permitted | :host_admin_required}
  def authorize(_assigns, {:deny, _message}), do: :ok

  def authorize(assigns, act) do
    if act == :steer and is_nil(assigns[:session]) and is_nil(assigns[:store_session_id]),
      do: :ok,
      else: HostExecutionGate.authorize_turn(principal(assigns), subject(assigns))
  end

  @doc """
  Create the row a brand-new tab's first send needs, in `scope`, only when the
  spawn that follows may run (task-7321bf17168e60ff). The row takes the tab's
  mode, and every later spawn on it starts from that mode, whoever takes the
  turn: a principal the spawn would refuse must leave no row for the
  operator's next turn to spawn from.
  """
  @spec create_session(map(), Ecto.UUID.t(), {:workspace, binary()} | :global) ::
          {:ok, StudioChat.Session.t()} | {:error, term()}
  def create_session(assigns, id, scope) do
    owner =
      case scope do
        {:workspace, ws_id} -> ws_id
        :global -> nil
      end

    with :ok <- authorize_spawn(assigns, %{owner_workspace_id: owner}) do
      StudioChat.create_session(
        %{
          id: id,
          provider: assigns.provider,
          execution_target: assigns.execution_target,
          execution_host_id: assigns.execution_host_id,
          cwd: Runtime.cwd(assigns.provider),
          mode: assigns.mode,
          created_by: PreviewLinks.actor_ref(principal(assigns))
        },
        scope
      )
    end
  end

  @doc """
  The spawn-time check: `store_session` is the row the spawn is for (or nil
  for a row the tab could not load), the provider and target are the tab's.
  """
  @spec authorize_spawn(map(), map() | nil) ::
          :ok | {:error, :host_execution_not_permitted | :host_admin_required}
  def authorize_spawn(assigns, store_session) do
    HostExecutionGate.authorize_turn(principal(assigns), %{
      provider: assigns[:provider],
      execution_target: assigns[:execution_target],
      owner_workspace_id: store_session && store_session.owner_workspace_id
    })
  end

  @doc """
  The tab's read door (task-f44bbb6363d28e37): true when the tab's principal
  may see `session` (`HostExecutionGate.may_see_session?/2`). ChatLive's
  `load_permits?/2` asks it, so a host chat the tab may not see is the same
  "no longer available" a missing row reads as, and it may not write one either.
  """
  @spec visible?(map(), map()) :: boolean()
  def visible?(assigns, session),
    do: HostExecutionGate.may_see_session?(principal(assigns), session)

  @doc "The sidebar rows the tab's principal may see (`HostExecutionGate.visible_sessions/2`)."
  @spec visible_sessions(map(), [map()]) :: [map()]
  def visible_sessions(assigns, rows),
    do: HostExecutionGate.visible_sessions(principal(assigns), rows)

  @doc """
  Sends the tab's message, as sent by the tab's principal through the page it is on:
  a workspace's own, or the one that names no workspace. `:idp_mfa?` is `idp_mfa?/1`.
  """
  @spec send_turn(map(), term(), [map()]) :: :ok | {:error, term()}
  def send_turn(assigns, runtime, blocks) do
    door = if assigns[:scoped_mount?], do: "studio", else: "studio_flat"
    sender = SenderAccess.sender(principal(assigns), door, assigns[:idp_mfa?] == true)
    Runtime.send_turn(assigns.provider, runtime, blocks, sender: sender)
  end

  @doc """
  Whether the tab's person signed in by their identity provider's second factor, from
  the browser session the page was opened with. `LiveAuth`'s `:require_org_mfa` lets
  such a sign-in through, and a message that waits is asked about without the session.
  """
  @spec idp_mfa?(map()) :: boolean()
  def idp_mfa?(%{"user_session" => raw}) when is_binary(raw),
    do: match?({_user, %{idp_mfa: true}}, Accounts.verify_user_session(String.trim(raw)))

  def idp_mfa?(_session), do: false

  @doc "Whose the tab is."
  @spec principal(map()) :: term()
  def principal(assigns), do: assigns[:api_token] || assigns[:current_user]

  @doc """
  The page that names no workspace: whether `principal` may have a chat of the
  workspace `owner` on it. A token bound to a workspace, and a signed-in person (by
  the Default workspace), have that workspace's own. The unbound token has them all.
  A chat without an owner is from before workspaces: it is the operator's
  (`RequirePlatformOperator.permits?/1`, the rule of the plugin admin views, Q4).
  """
  @spec permits_owner?(term(), Ecto.UUID.t() | nil) :: boolean()
  def permits_owner?(principal, owner) do
    case acting_workspace_id(principal) do
      nil -> true
      ws_id -> owner == ws_id or (is_nil(owner) and RequirePlatformOperator.permits?(principal))
    end
  end

  @doc "The workspace `principal` acts in there, or nil for the unbound token."
  @spec acting_workspace_id(term()) :: Ecto.UUID.t() | nil
  def acting_workspace_id(%ApiToken{workspace_id: ws_id}), do: ws_id
  def acting_workspace_id(%User{}), do: HostExecutionGate.default_workspace_id()
  def acting_workspace_id(_nobody), do: nil

  defp subject(assigns) do
    case assigns[:store_session_id] && StudioChat.get_session(assigns[:store_session_id], :global) do
      %StudioChat.Session{} = row ->
        row

      _ ->
        %{
          provider: assigns[:provider],
          execution_target: assigns[:execution_target],
          owner_workspace_id: nil
        }
    end
  end
end
