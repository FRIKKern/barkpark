defmodule BarkparkWeb.Plugs.TasksScope do
  @moduledoc """
  The `tasks` permission: a token that may move tasks and write nothing else
  (gh-36514).

  ## Why

  Fleet builders claim, pulse, renew, stamp and close tasks. Before this they
  held `["read", "write"]`, and `write` is the whole content surface: the same
  token could cancel or reopen any task row through `/v1/data/mutate` with
  `ifRevisionID`, and write any document in its workspace.

  A builder token is now minted `["read", "tasks"]`. It is a read token that
  may also call the task verbs in `@verbs`, and nothing more. The manifest shows
  it those verbs (`manifest_routes/0`, the `+tasks` tier suffix), so `bp` can
  call them.

  ## The two halves

    * **Admit.** `RequireWritePermission` grants the write when the token holds
      `tasks` and the matched route is one of `@verbs` (`admits_write?/2`).
    * **Clamp.** Every HTTP door that resolves a bearer or session token calls
      `clamp/1` right after it assigns `:api_token`. A `tasks` token that sends
      any non-safe method to any other route gets 403 there, before a
      controller runs. That covers the writes a plain `read` token can still
      make (the reader arm's comment writes on `/v1/data/mutate`, media upload),
      which `RequireWritePermission` alone would not refuse.

  A token that also holds `write` or `admin` is not clamped (`scoped?/1` is
  false): it is a write token, and `tasks` adds nothing to it.

  ## How a route is identified

  By the plugin route key, never by the path. `BarkparkWeb.Router.Plugins`
  stamps every plugin route's `PluginRouteGuard.route_key/1` into the route's
  `private` at compile time, and Phoenix merges it into `conn.private` before
  the pipeline runs. A request cannot set it, and two routes cannot share it.

  ## Renew, release and beat belong to the caller

  `claim`, `release` and `fleet beat` are on the list, but a `tasks` token may
  only touch its own: the controller passes `holder_token/1` down.

    * **Renew** (a claim naming the worker that already holds the row) goes
      through only when this token took the claim: the newest `task.claimed`
      event on the row names this token (`Barkpark.Tasks.Claim`). Naming
      another builder's worker id is 403, so it cannot restamp that claim as
      its own.
    * **Release** frees a claim only when this token took it: the same check
      (`Barkpark.Tasks.Release`). Releasing another builder's claim is 403.
    * **Beat** writes only the caller's `listener` row: a new one (stamped
      with this token), one this token stamped, or one nobody holds (unstamped
      and offline, or stamped by a revoked or expired token). Another token's
      live row is 403 (`Barkpark.Tasks.Fleet`). A beat writes nothing else: no
      task row, no event.

  ADDING A VERB: add its route key to `@verbs`. `tasks_scope_token_test.exs`
  reads `verbs/0` and fails until the test's own list says the same, so the
  change is a reviewed act. Overrides on these verbs (`holder_override`,
  `merge_gated`, …) need `admin` once gh-36513 (#36519) lands, which a `tasks`
  token never holds.

  ## Close is `done` only

  A builder finishes its own work. It does not abandon or park other work, so
  `close` with any `lifecycle_status` but `done` (or none, which means `done`)
  is refused: `cancelled` and `blocked` need `write`. Without this, claim by id
  and then a `cancelled` close would cancel any claimable open task.

  ## No Studio

  A builder token has no use in Studio. `/login` refuses it, `LiveAuth` and
  `PaperViewer` refuse a session or dev token that is one, and
  `BarkparkWeb.Studio.Caps` gives it no reader write if one still got through.
  """

  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Plugs.{PluginRouteGuard, RequireToken, RequireWriteForMutation}

  @permission "tasks"

  @ctrl BarkparkWeb.TasksController

  # The plugin route keys a `tasks` token may write through. Each is
  # `{verb, path, controller, action, auth_bucket}`, exactly as
  # `PluginRouteGuard.route_key/1` derives it from the spec in
  # `Barkpark.Plugins.Tasks.register_routes/1`.
  @verbs [
    {:post, "/tasks/claim", @ctrl, :claim, :token_root},
    {:post, "/tasks/:doc_id/claim", @ctrl, :claim_by_id, :token_root},
    {:post, "/tasks/:doc_id/pulse", @ctrl, :pulse, :token_root},
    {:post, "/tasks/:doc_id/renew", @ctrl, :renew, :token_root},
    {:post, "/tasks/:doc_id/stamp", @ctrl, :stamp, :token_root},
    {:post, "/tasks/:doc_id/close", @ctrl, :close, :token_root},
    {:post, "/tasks/:doc_id/release", @ctrl, :release, :token_root},
    {:post, "/fleet/beat", @ctrl, :fleet_beat, :token_root}
  ]

  @close {:post, "/tasks/:doc_id/close", @ctrl, :close, :token_root}

  @close_message "a tasks token may close a task as done only; cancelled and blocked need write"

  # What `refuse_not_own/2` says when a `tasks` token touches a claim or a
  # listener row that another token holds.
  @not_own %{
    renew: "a tasks token may renew only a claim it took; this claim was taken by another token",
    release:
      "a tasks token may release only a claim it took; this claim was taken by another token",
    beat:
      "a tasks token may beat only its own listener row; another token's live listener holds this worker name"
  }

  # The one other write a `tasks` token keeps: revoking itself. Possession is
  # the authorization, and a leaked builder token must be able to retire.
  @self_service [{"DELETE", ["v1", "auth", "app-tokens", "current"]}]

  @doc "The permission string."
  @spec permission() :: String.t()
  def permission, do: @permission

  @doc "The plugin route keys a `tasks` token may write through."
  @spec verbs() :: [PluginRouteGuard.route_key()]
  def verbs, do: @verbs

  @doc """
  The manifest commands a `tasks` token may call, as `{method, path_template}`
  the way `Barkpark.Plugins.Capabilities` declares them: `verbs/0` under `/v1`.
  The capabilities controller hands this to the manifest, so `bp` lists exactly
  the verbs this module admits.
  """
  @spec manifest_routes() :: [{String.t(), String.t()}]
  def manifest_routes do
    for {verb, path, _ctrl, _action, :token_root} <- @verbs,
        do: {verb |> Atom.to_string() |> String.upcase(), "/v1" <> path}
  end

  @doc """
  The id of a `tasks` token on this request, or `nil` for any other caller.

  Claim, release and beat pass it down as the owner the write must belong to: a
  `tasks` token renews and releases only a claim it took, and beats only a
  listener row it owns. `nil` leaves all three verbs exactly as they were for
  read, write and admin tokens.
  """
  @spec holder_token(Plug.Conn.t()) :: String.t() | nil
  def holder_token(%Plug.Conn{assigns: assigns}) do
    case assigns[:api_token] do
      %ApiToken{id: id} = token when is_binary(id) -> if scoped?(token), do: id
      _ -> nil
    end
  end

  @doc "The non-task writes a `tasks` token keeps, as `{method, path_info}`."
  @spec self_service() :: [{String.t(), [String.t()]}]
  def self_service, do: @self_service

  @doc """
  True for a token that holds `tasks` and neither `write` nor `admin`: the
  token this module clamps.
  """
  @spec scoped?(term()) :: boolean()
  def scoped?(%ApiToken{permissions: perms} = token) when is_list(perms),
    do: @permission in perms and not TenancyAuth.permits?(token, :write)

  def scoped?(_), do: false

  @doc "True when the matched route is one of `verbs/0`."
  @spec verb?(Plug.Conn.t()) :: boolean()
  def verb?(%Plug.Conn{private: private}),
    do: Map.get(private, PluginRouteGuard.private_key()) in @verbs

  @doc """
  The write gate's `tasks` arm: the token holds `tasks` and the route is a
  task verb.
  """
  @spec admits_write?(Plug.Conn.t(), term()) :: boolean()
  def admits_write?(conn, %ApiToken{permissions: perms}) when is_list(perms),
    do: @permission in perms and verb?(conn)

  def admits_write?(_conn, _token), do: false

  @doc """
  True when `token` is a `tasks` token and this request is a write it may not
  make: a non-safe method on a route that is neither a task verb nor
  self-service.
  """
  @spec off_surface?(Plug.Conn.t(), term()) :: boolean()
  def off_surface?(%Plug.Conn{method: method, path_info: path_info} = conn, token) do
    scoped?(token) and method not in RequireWriteForMutation.safe_methods() and
      not verb?(conn) and {method, path_info} not in @self_service
  end

  @doc """
  True when a `tasks` token closes a task as anything but `done`. Only the
  close route counts, by route key. Params that were never parsed count as a
  refusal: the clamp fails closed.
  """
  @spec closes_not_done?(Plug.Conn.t(), term()) :: boolean()
  def closes_not_done?(%Plug.Conn{} = conn, token) do
    scoped?(token) and Map.get(conn.private, PluginRouteGuard.private_key()) == @close and
      not done_close?(conn.params)
  end

  defp done_close?(%Plug.Conn.Unfetched{}), do: false
  defp done_close?(%{} = params), do: Map.get(params, "lifecycle_status") in [nil, "done"]

  @doc """
  Refuse an off-surface `tasks` token with 403. Every token door calls this
  right after it assigns `:api_token`; a halted conn passes through.
  """
  @spec clamp(Plug.Conn.t()) :: Plug.Conn.t()
  def clamp(%Plug.Conn{halted: true} = conn), do: conn

  def clamp(%Plug.Conn{} = conn) do
    token = conn.assigns[:api_token]

    cond do
      off_surface?(conn, token) -> RequireToken.deny(conn, {:error, :forbidden})
      closes_not_done?(conn, token) -> refuse(conn, @close_message)
      true -> conn
    end
  end

  @doc "The plain-words refusal Studio shows a `tasks` token."
  @spec studio_refusal() :: String.t()
  def studio_refusal,
    do:
      gettext(
        "This is a builder token. It can move tasks through the API, but it cannot sign in to Studio."
      )

  @doc """
  `opts` with this request's `tasks` token as the listener row's owner, for
  `Fleet.beat/3`, and the check that says whether another stamping token is
  still live. A beat from any other caller gets `nil` and is unchanged.
  """
  @spec put_owner_token(keyword(), Plug.Conn.t()) :: keyword()
  def put_owner_token(opts, conn) do
    opts
    |> Keyword.put(:owner_token, holder_token(conn))
    |> Keyword.put(:owner_token_live?, &token_live?/1)
  end

  # Not revoked and not expired. A token that is gone, or an id that is not a
  # UUID, is not live, so its listener row is free to take over.
  defp token_live?(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %ApiToken{revoked_at: nil, expires_at: expires_at} <- Barkpark.Repo.get(ApiToken, uuid) do
      is_nil(expires_at) or DateTime.compare(expires_at, DateTime.utc_now()) == :gt
    else
      _ -> false
    end
  end

  @doc """
  The `tasks_scope` 403 `TasksController` sends when a `tasks` token renews or
  releases a claim it did not take, or beats a listener row it does not own.
  """
  @spec refuse_not_own(Plug.Conn.t(), :renew | :release | :beat) :: Plug.Conn.t()
  def refuse_not_own(conn, verb), do: refuse(conn, Map.fetch!(@not_own, verb))

  @doc """
  The `tasks_scope` 403: the shared forbidden envelope with a plain message.
  The clamp uses it for a close that is not `done`; `refuse_not_own/2` uses it
  when a `tasks` token touches a claim or listener row that is not its own.
  """
  @spec refuse(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def refuse(conn, message) do
    env =
      {:error, :forbidden}
      |> Barkpark.Content.Errors.to_envelope(conn)
      |> Map.merge(%{message: message, reason: "tasks_scope"})

    conn
    |> Plug.Conn.put_status(env.status)
    |> Phoenix.Controller.json(%{error: Map.delete(env, :status)})
    |> Plug.Conn.halt()
  end
end
