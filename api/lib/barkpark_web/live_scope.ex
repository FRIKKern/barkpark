defmodule BarkparkWeb.LiveScope do
  @moduledoc """
  URL-scope resolution + re-authorization for the scoped Studio
  (`/w/:workspace_slug/p/:project_slug/d/:dataset/studio/...` — P1 of the
  Scoped-by-URL arc, design: `/papers/studio-url-architecture`).

  ## Why params, not the session

  The `:scoped_browser` conn pipeline (ResolveWorkspace/ResolveProject)
  gates the DEAD render only — plugs never run for live navigation, and a
  `live_session`'s session MFA is computed once at dead-render time
  (see `BarkparkWeb.PluginScopeSession`), so it goes stale the moment a
  `push_patch` moves the socket to another `/w/:ws`. URL params are the
  only truth that travels with live navigation. This hook therefore:

    * `on_mount(:resolve)` — resolves the workspace/project structs from
      the mount params, authorizes the socket's token (`:read`,
      membership-gated; anonymous fails closed), assigns
      `current_workspace` / `current_project` (full structs — StudioLive
      reads `.slug` and feeds `Tenancy.list_projects/1`) plus
      `scope_prefix` (`"/w/<ws>/p/<proj>"`, consumed by `studio_path`).

    * attaches a `handle_params` hook that RE-resolves and
      RE-authorizes whenever a patch lands with different scope slugs —
      the cross-tenant seam the conn pipeline cannot see. The hook runs
      before the LiveView's own `handle_params`, so StudioLive's
      `ensure_tenancy_scope` (leave-if-set) always finds the
      URL-resolved scope already in place.

  Fail-closed: unknown slugs, project not under the workspace, no token,
  or a token without membership+read all redirect to `/login` (full HTTP
  navigation — never a silent in-socket fallback to another tenant).
  The anonymous-Default allowance (public demo / dev no-login) arrives
  with the P3 cutover; the share-grant arm (read-only shared Studio)
  with P4.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]

  import Phoenix.LiveView,
    only: [attach_hook: 4, redirect: 2, put_flash: 3, get_connect_info: 2]

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Barkpark.Access
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.{DeskLive, ReturnTo}

  # The {workspace_slug, project_slug, dataset} triple `resolve_and_authorize/2`
  # last admitted. Written ONLY there; `reauthorize/3` compares the URL with it.
  @authorized_scope :live_scope_authorized_scope

  # How `resolve_and_authorize/2` admitted that scope (`authorize_read/4`'s
  # grade). Written with `@authorized_scope`, only there.
  @authorized_grade :live_scope_authorized_grade

  # Set by `on_mount/4`, taken by the first `reauthorize/3`: the mount's own
  # handle_params needs no second seat check, the admission just ran.
  @admitted_at_mount :live_scope_admitted_at_mount

  def on_mount(:resolve, params, _session, socket) do
    if socket.view == DeskLive, do: DeskLive.validate_dataset!(params["dataset"])

    case resolve_and_authorize(socket, params) do
      {:ok, socket} ->
        {:cont,
         socket
         |> assign(@admitted_at_mount, true)
         |> attach_hook(:live_scope_reauth, :handle_params, &reauthorize/3)
         |> arm_seat_watch()}

      {:halt, socket} ->
        {:halt, socket}
    end
  end

  # handle_params hook — only re-resolves when the URL's scope slugs differ
  # from the socket's current scope (same-scope patches are the hot path:
  # pane navigation, desk chips — zero extra queries for them).
  #
  # The DATASET is part of the scope, not just the workspace+project: shares and
  # access grants are dataset-SPECIFIC (`Sharing.shared?/4` matches `s.dataset`
  # exactly; `Access.admits_desk?/3` compares `dataset`), and `switch-dataset`
  # is an allowed `@readonly_event`, so a `:share_read` (or dataset-scoped grant)
  # socket can push_patch to an unshared sibling dataset in the SAME ws+proj.
  # Comparing only ws+proj here let that flip skip re-authorization and read the
  # unshared dataset (arpss-lv-dataset-switch-reauth). Including the dataset forces
  # `resolve_and_authorize/2` to re-derive the grade against the NEW dataset — the
  # unshared sibling is not shared → `deny/1` → /login, fail-closed. The extra
  # comparison is a map lookup, not a query, so the hot path (pane nav within one
  # dataset) still short-circuits; re-authorization fires ONLY on a real dataset
  # change.
  #
  # COMPARED AGAINST THE AUTHORIZED STAMP, NOT THE LIVE ASSIGNS (r4a LiveView
  # authz sweep). This used to compare the URL with `current_workspace` /
  # `current_project` / `dataset` — but StudioLive's `switch-project` and
  # `switch-workspace` handlers WRITE the new project/workspace into those
  # assigns before they push_patch, so the patch compared the new URL with the
  # new assigns, matched, and skipped `authorize_read/4`. Shares are per
  # project and both events are on `@readonly_events`, so an anonymous
  # `:docs`-share viewer could switch into an UNSHARED sibling project (same
  # dataset slug) and read it. `@authorized_scope` is written only by
  # `resolve_and_authorize/2`, so no LiveView handler can make a scope look
  # already-authorized.
  defp reauthorize(params, _uri, socket) do
    same_scope? =
      socket.assigns[@authorized_scope] ==
        {params["workspace_slug"], params["project_slug"], params["dataset"]}

    mounted_now? = socket.assigns[@admitted_at_mount] == true
    socket = if mounted_now?, do: assign(socket, @admitted_at_mount, false), else: socket

    if same_scope? and (mounted_now? or seat_kept?(socket)) do
      {:cont, socket}
    else
      case resolve_and_authorize(socket, params) do
        {:ok, socket} ->
          {:cont,
           if(socket.assigns[:seat_watch?], do: watch_current_workspace(socket), else: socket)}

        {:halt, socket} ->
          {:halt, socket}
      end
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning(
        "live scope: patch reauthorization skipped, the store failed: #{Exception.message(error)}"
      )

      socket =
        if socket.view == DeskLive, do: DeskLive.set_publish_access(socket, false), else: socket

      {:halt, socket}
  end

  # task-37f642733136b783: a same-scope patch re-checks a seat too. The seats
  # topic tells an open socket of a removal (`seat_changed/2`), but a seat that
  # goes without that message (a PubSub message lost between nodes, a repair
  # script or raw SQL that deletes the row) kept reading on every next click
  # until the browser reconnected. A socket admitted on its seat (`:member`)
  # asks the same `Tenancy.Auth.authorize/3` again, for the workspace it was
  # admitted to: one query (workspace_memberships), not the slug lookups of
  # `resolve_and_authorize/2`. A refusal re-runs that in full, so a seat lost
  # under a share or a grant falls to that grade, and anything else to /login.
  # A share, a grant or the Default allowance holds no seat to lose here.
  defp seat_kept?(%{view: DeskLive, assigns: assigns}),
    do: workspace_reader?(assigns[:current_workspace], assigns)

  defp seat_kept?(socket) do
    with :member <- socket.assigns[@authorized_grade],
         %{id: ws_id} <- socket.assigns[:current_workspace] do
      Tenancy.Auth.authorize(seat_principal(socket.assigns), ws_id, :read) == :ok
    else
      _ -> true
    end
  end

  # The principal `authorize_read/4` admitted on its seat: the token when the
  # socket has one, else the signed-in user.
  defp seat_principal(%{api_token: %Barkpark.Auth.ApiToken{} = token}), do: token
  defp seat_principal(assigns), do: assigns[:current_user]

  defp resolve_and_authorize(
         socket,
         %{"workspace_slug" => ws_slug, "project_slug" => proj_slug} = params
       )
       when is_binary(ws_slug) and is_binary(proj_slug) do
    with %{} = ws <- Tenancy.get_workspace_by_slug(ws_slug),
         %{} = proj <- Tenancy.get_project(ws_slug, proj_slug),
         {:ok, grade} <- authorize_read(socket, ws, proj, params["dataset"]),
         :ok <- refuse_off_binding(socket.assigns[:api_token], params["dataset"]),
         :ok <- refuse_if_archived(ws) do
      socket =
        socket
        |> assign(
          current_workspace: ws,
          current_project: proj,
          scope_prefix: "/w/#{ws.slug}/p/#{proj.slug}",
          share_access: if(grade == :share_read, do: :read, else: nil)
        )
        |> assign(@authorized_scope, {ws_slug, proj_slug, params["dataset"]})
        |> assign(@authorized_grade, grade_name(grade))
        |> assign_grant_scope(grade)

      {:ok, maybe_attach_readonly_gate(socket, grade)}
    else
      :archived -> deny_archived(socket)
      # Reached only after admission, so only a seated token learns this; the
      # plug's 403 for the same refusal already names the binding.
      :forbidden_dataset -> deny(socket, "This token is bound to another dataset")
      _ -> deny(socket)
    end
  end

  defp resolve_and_authorize(socket, _params), do: deny(socket)

  # The socket twin of ResolveWorkspace's `refuse_off_binding`
  # (task-37c54570e2e2a278). That plug runs for the page load only, so a live
  # patch, `switch-dataset` or a live navigation to another dataset is refused
  # here: a token minted with an explicit `dataset` stays on it. Same rule as
  # `BarkparkWeb.Plugs.RequireToken.dataset_off_binding?/2`, read from the
  # URL's `:dataset` segment; a URL naming no dataset is not refused. After
  # admission, like the plug.
  defp refuse_off_binding(%Barkpark.Auth.ApiToken{dataset_bound: true, dataset: bound}, dataset)
       when is_binary(dataset) and dataset != bound,
       do: :forbidden_dataset

  defp refuse_off_binding(_token, _dataset), do: :ok

  # The socket twin of ResolveWorkspace's `refuse_if_archived` (task-55474a106554e65a).
  # That plug runs only on the HTTP request, so a push_navigate into an
  # archived workspace (StudioChrome `scope-open`), a websocket reconnect, or a
  # tab left open across the archive kept writing into a frozen workspace
  # (task-cce7b1940bca8241). Checked AFTER admission, like the plug, so only an
  # admitted caller learns the workspace is archived.
  defp refuse_if_archived(ws),
    do: if(Tenancy.Workspace.archived?(ws), do: :archived, else: :ok)

  defp deny_archived(socket) do
    {:halt,
     socket
     |> put_flash(:error, "That workspace is archived")
     |> redirect(to: "/studio")}
  end

  # ── Seat changes reach an OPEN socket (r4a realtime authz sweep) ───────────
  #
  # Read admission ran at mount and on a scope-changing patch only, so a member
  # removed or demoted (roster UI or the `/v1` members API) kept an
  # open Studio tab reading the workspace — panes, navigation, live pushes —
  # until the browser reconnected. `Tenancy.Members.announce_seats_changed/1`
  # now publishes on the workspace's seats topic after every seat change; a
  # connected socket listens for its CURRENT workspace and re-runs the same
  # `resolve_and_authorize/2` against the scope it last admitted. A refusal is
  # the ordinary `deny/1` (full redirect to /login).
  defp arm_seat_watch(socket) do
    if Phoenix.LiveView.connected?(socket) and not Map.get(socket.assigns, :seat_watch?, false) do
      socket
      |> assign(:seat_watch?, true)
      |> watch_current_workspace()
      |> attach_hook(:live_scope_seat_watch, :handle_info, &seat_changed/2)
    else
      socket
    end
  end

  # Subscribe to the seats topic of the workspace the socket is in now; a live
  # patch into another workspace re-subscribes (`reauthorize/3` → here).
  defp watch_current_workspace(socket) do
    case {socket.assigns[:current_workspace], socket.assigns[:seat_watch_ws]} do
      {%{id: ws_id}, ws_id} ->
        socket

      {%{id: ws_id}, previous} when is_binary(ws_id) ->
        if is_binary(previous),
          do: Phoenix.PubSub.unsubscribe(Barkpark.PubSub, Tenancy.Members.seats_topic(previous))

        Phoenix.PubSub.subscribe(Barkpark.PubSub, Tenancy.Members.seats_topic(ws_id))
        assign(socket, :seat_watch_ws, ws_id)

      _ ->
        socket
    end
  end

  defp seat_changed({:workspace_seats_changed, ws_id}, socket) do
    with %{id: ^ws_id} <- socket.assigns[:current_workspace],
         {ws_slug, proj_slug, dataset} <- socket.assigns[@authorized_scope] do
      params = %{"workspace_slug" => ws_slug, "project_slug" => proj_slug, "dataset" => dataset}

      case resolve_and_authorize(socket, params) do
        {:ok, socket} -> {:halt, seats_rechecked(socket)}
        {:halt, socket} -> {:halt, socket}
      end
    else
      _ -> {:halt, socket}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      if socket.view == DeskLive do
        Logger.warning(
          "live scope: Desk seat not rechecked, the store failed: #{Exception.message(error)}"
        )

        {:halt, DeskLive.seat_recheck_failed(socket)}
      else
        reraise error, __STACKTRACE__
      end
  end

  defp seat_changed(_msg, socket), do: {:cont, socket}

  # A seat can change capabilities while keeping read admission.
  defp seats_rechecked(%{view: view} = socket) do
    if function_exported?(view, :seats_rechecked, 1),
      do: view.seats_rechecked(socket),
      else: socket
  end

  @doc "Whether the caller holds a readable workspace seat for Desk."
  def workspace_reader?(%{id: ws_id} = workspace, assigns) do
    case seat_principal(assigns) do
      %ApiToken{} ->
        match?(
          {:ok, _, _},
          workspace_read_seat(Map.put(assigns, :current_workspace, workspace), :admit)
        )

      user ->
        Tenancy.Auth.authorize(user, ws_id, :read) == :ok
    end
  end

  def workspace_reader?(_workspace, _assigns), do: false

  @doc "The current readable seat and its authorization state for a Desk subscription."
  def workspace_read_seat(assigns), do: workspace_read_seat(assigns, :subscribe)

  defp workspace_read_seat(%{current_workspace: %{id: ws_id}} = assigns, mode) do
    with {principal, membership} <- live_seat(assigns, ws_id),
         %{read: true} = caps <- Tenancy.Auth.seat_capabilities(principal, membership, ws_id) do
      token_access =
        case {mode, principal} do
          {:subscribe, %ApiToken{} = token} ->
            holder = Tenancy.Auth.membership(token.owner_user_id, ws_id, :user)
            {token.permissions, Barkpark.Auth.ApiToken.bound_dataset(token), seat_stamp(holder)}

          _ ->
            nil
        end

      {:ok, principal, {ws_id, seat_stamp(membership), caps, token_access}}
    else
      _ -> :error
    end
  end

  defp workspace_read_seat(_assigns, _mode), do: :error

  defp seat_stamp(nil), do: nil
  defp seat_stamp(seat), do: Map.take(seat, [:id, :role, :updated_at])

  defp live_seat(assigns, ws_id) do
    case seat_principal(assigns) do
      %ApiToken{} = token -> live_token_seat(token, ws_id)
      user -> {user, Tenancy.Auth.membership(user, ws_id)}
    end
  end

  defp live_token_seat(%ApiToken{id: id}, workspace_id) do
    with id when is_binary(id) <- Repo.uuid_or_nil(id),
         ws_id when is_binary(ws_id) <- Repo.uuid_or_nil(workspace_id) do
      tokens = ApiToken.active_query()

      Repo.one(
        from(m in Tenancy.Membership,
          join: t in subquery(tokens),
          on: t.id == m.principal_id,
          where: m.workspace_id == ^ws_id and m.principal_id == ^id,
          where: m.principal_type == "api_token",
          select: {t, m}
        )
      )
    end
  end

  @doc """
  Whether `principal` may open a page of `ws` on a seat of its own, as the workspace
  is now. The pages ask both halves (`authorize_read/4`, `refuse_if_archived/1`), and
  so does `BarkparkWeb.ChatSenderAccess`: put a new rule about the seat or the
  workspace in `seated?/2` or `refuse_if_archived/1`, not beside them. What else
  opens a page (a share, a grant, the demo) gives no seat to send a chat message on.
  """
  @spec admits_seat?(term(), Tenancy.Workspace.t()) :: boolean()
  def admits_seat?(principal, ws), do: seated?(principal, ws) and refuse_if_archived(ws) == :ok

  defp seated?(principal, ws), do: Tenancy.Auth.authorize(principal, ws.id, :read) == :ok

  # Desk admits workspace seats. Classic Studio also supports share links,
  # grant-only sessions and the anonymous Default demo.
  defp authorize_read(%{view: DeskLive, assigns: assigns}, ws, _proj, _dataset) do
    if workspace_reader?(ws, assigns), do: {:ok, :member}, else: {:error, :forbidden}
  end

  # Membership + read permission via the canonical gate. Anonymous (nil
  # token) is allowed into: (a) the seeded Default workspace — the
  # socket-side mirror of ResolveWorkspace's :allow_anonymous_default
  # (P3, flat-parity demo/dev posture); or (b) a `:docs`-SHARED scope
  # (P4) — READ-ONLY, enforced by the handle_event gate this grade
  # attaches. Any other anonymous scope fails closed, and this arm is
  # what stops a LIVE patch from an authorized scope into a foreign one.
  defp authorize_read(socket, ws, proj, dataset) do
    case socket.assigns[:api_token] do
      %Barkpark.Auth.ApiToken{} = token ->
        case Tenancy.Auth.authorize(token, ws.id, :read) do
          :ok -> {:ok, :member}
          err -> err
        end

      _ ->
        # Access-grant admission (airdrop-grants ag-enforcement) — the socket
        # twin of ResolveWorkspace's grant path. Computed ONCE here (a DB load
        # of the user's active grants) and offered as the LAST cond clause.
        # Validated against the MOUNTED DESK scope (workspace + project +
        # dataset from the URL), NOT bare workspace — so a project/dataset/type/
        # doc-scoped grantee can mount the desk AT OR UNDER its grant, and
        # `scope_to_grants` narrows the rows to the grant (ag-…-subscope).
        grant_ctx = grant_read_ctx(socket.assigns[:current_user], desk_scope(ws, proj, dataset))

        cond do
          # studio-user-login: an account session (:current_user, set by
          # LiveAuth.:fetch_api_token) is a User principal — same authorize/3
          # chokepoint, the membership role is the grant. A signed-in user
          # WITHOUT a membership falls through to the anonymous allowances
          # below (signed in never grants less than anonymous).
          match?(%Barkpark.Accounts.User{}, socket.assigns[:current_user]) and
              seated?(socket.assigns[:current_user], ws) ->
            {:ok, :member}

          # The Default demo allowance only while the public-demo flag is on
          # (studio-anonymous-default-lockdown — prod requires a sign-in;
          # flag-off falls through to the share arm, then deny → /login).
          Application.get_env(:barkpark, :public_demo_studio, false) and
              match?(%{id: id} when id == ws.id, Tenancy.get_default_workspace()) ->
            {:ok, :anonymous_default}

          Barkpark.Sharing.shared?(ws.slug, proj.slug, dataset || "production", :docs) ->
            {:ok, :share_read}

          # Grant arm, LAST before forbidden. ONLY a non-member signed-in USER
          # with an ACTIVE grant authorizing :read here (fail-closed nil ⇒ skip).
          # Ordered after the member / anonymous-default / share arms so a
          # grantee who ALSO qualifies for broader public access keeps it
          # UNNARROWED — grants only ADD access, never REMOVE it. The
          # grant-bearing ctx rides the grade → `scope_to_grants` narrows reads
          # to the grant ladder (via the :grant_scoped_read flag) and the write
          # gate is decided in `resolve_and_authorize`.
          not is_nil(grant_ctx) ->
            {:ok, {:grant, grant_ctx}}

          true ->
            {:error, :forbidden}
        end
    end
  end

  # Build a grant-bearing CallerContext for `user` and admit it ONLY if some
  # ACTIVE grant admits the MOUNTED DESK scope for :read. Returns the ctx (to
  # ride the grade) or nil. Twin of ResolveWorkspace.grant_read_ctx/2 —
  # `from_user/2` loads active grants in-query; `Access.admits_desk?/3` applies
  # scope+capability+expiry at desk granularity (type/doc narrowed later by
  # `scope_to_grants`). Fail-closed: no admitting grant → nil.
  defp grant_read_ctx(%Barkpark.Accounts.User{id: uid}, desk_scope)
       when is_binary(uid) and is_map(desk_scope) do
    ctx = CallerContext.from_user(uid)

    if Enum.any?(ctx.grants, &(Access.admits_desk?(&1, :read, desk_scope) == true)) do
      ctx
    end
  end

  defp grant_read_ctx(_user, _desk_scope), do: nil

  # The mounted desk scope (workspace/project/dataset granularity) — the URL the
  # grantee is mounting. `proj` is always a resolved struct here (the caller's
  # `with` matched it); `dataset` is the `/d/:dataset` segment. Fed to
  # `Access.admits_desk?/3`, which compares it against each grant.
  defp desk_scope(ws, proj, dataset) do
    scope = %{workspace_id: ws.id, project_id: Map.get(proj, :id)}
    if is_binary(dataset), do: Map.put(scope, :dataset, dataset), else: scope
  end

  # The flashes the write gates below halt with (`write_check/2` answers the same).
  @outside_grant "That action is outside your access grant's scope"
  @read_only "This workspace is read-only"

  # Read-only shared Studio (P4): a `:docs` read share opens the FULL
  # Studio UI to an anonymous viewer, so the write boundary must be the
  # SERVER's event handler, not hidden buttons. Deny-by-default: only
  # navigation/inspection events pass; everything else (autosave, save,
  # publish, delete, create, uploads, array ops, share admin, …) is
  # halted with a flash. The gate attaches once per mount of a
  # share-graded socket; member and anonymous-Default sockets never get it.
  @readonly_events ~w(
    select select-group select-desk select-pane
    switch-workspace switch-project switch-dataset
    scope-menu-toggle scope-menu-close scope-menu-ws scope-menu-proj scope-open
    jump-to-user show-profile preview-profile close-profile
    toggle-content-preview toggle-diff toggle-category
    editor-set-mode search
    desk-leave-stay desk-leave-go studio-leave
    desk-presence-field
  )

  # `desk-presence-field` fires on every focus, with no press: it writes the
  # focused field's path into this socket's own presence meta and nothing
  # else (`LiveRefresh.put_field/2`). Halted, a read-only viewer got the
  # read-only flash for clicking into a field.

  # `desk-leave-stay` only closes the leave question, and `desk-leave-go`
  # only moves the page: a press it replays runs every handle_event hook
  # again, these gates included (`StudioLive.leave_go/1`, #28937 review S1).
  # `studio-leave` is a link bp-studio-leave.js held back: it asks, or
  # moves the page to a path on this site (`LeaveAsk.link/2`).

  defp maybe_attach_readonly_gate(socket, :share_read),
    do: attach_readonly_gate(socket, "This workspace is shared read-only")

  # Grant write-containment (airdrop-grants ag-enforcement). `scope_to_grants`
  # narrows READS only, so a grant socket's writes are narrowed here. Three
  # dispositions for a grant-admitted socket, decided ONCE here per workspace:
  #
  #   * NO write-capable grant in this workspace → read-only: the deny-by-default
  #     `@readonly_events` allowlist halts every mutating event (unchanged).
  #   * SOME write-capable grant (workspace-wide OR sub-scoped) → the per-event
  #     write-narrowing gate: each mutating event's TARGET scope must be ⊆ one of
  #     the ctx's write grants, reusing `Access.validate/3` (the same containment
  #     the read narrowing uses — no parallel ladder). This is the follow-on to
  #     #1353: it both NARROWS a write-capable grantee to its sub-scope (the
  #     reported residual — writing OUTSIDE the grant is now denied) and, for a
  #     PURELY sub-scoped write grant (e.g. project-scoped), lets it write WITHIN
  #     that grant — the completeness case that previously fell to the read-only
  #     gate and could not write anywhere.
  #
  # `has_write_grant?` is deliberately BROADER than `authorize(ctx, ws, :write)`
  # (which only sees workspace-WIDE write): the difference is exactly the
  # sub-scoped-write completeness case. A workspace-WIDE write grant still admits
  # every in-workspace target (its ladder halts at the workspace level) → the
  # narrowing gate is a byte-identical no-op for it.
  defp maybe_attach_readonly_gate(socket, {:grant, ctx}) do
    ws = socket.assigns[:current_workspace]

    if has_write_grant?(ctx, ws.id) do
      attach_write_gate(socket, ctx)
    else
      attach_readonly_gate(socket, "Your access grant is read-only")
    end
  end

  # A `:member` socket is admitted on `:read` alone. Its WRITE tier is not
  # decided here: `BarkparkWeb.Studio.Caps.attach/1` (armed in StudioLive's
  # mount) refuses every `:write`/`:admin` event unless the seat's actions
  # allow it, and the debounced handle_info doors ask the same
  # `Caps.write_capable?/2`. A read-only custom role is refused there
  # (`read_only_seat_write_gate_test.exs`, task-409b3ba56ca96471).
  defp maybe_attach_readonly_gate(socket, _grade), do: socket

  # True when `ctx` holds at least one ACTIVE grant conferring :write SOMEWHERE
  # within `ws_id` — workspace-wide OR any sub-scope. Reuses `Access.validate/3`
  # against each grant's OWN full scope (trivially contained), so revoked /
  # expired / non-write grants are excluded by the same fail-closed logic the
  # per-event gate uses.
  defp has_write_grant?(%{grants: grants}, ws_id) when is_binary(ws_id) and is_list(grants) do
    Enum.any?(grants, fn grant ->
      grant.workspace_id == ws_id and
        Access.validate(grant, :write, grant_scope(grant)) == :ok
    end)
  end

  defp has_write_grant?(_ctx, _ws_id), do: false

  defp grant_scope(grant) do
    %{
      workspace_id: grant.workspace_id,
      project_id: grant.project_id,
      dataset: grant.dataset,
      type: grant.type,
      doc_id: grant.doc_id
    }
  end

  # Deny-by-default write-narrowing gate for a write-conferring grant ctx.
  # Navigation/inspection events (@readonly_events) always pass. Every MUTATING
  # event's TARGET scope must be ⊆ some write grant's ladder via `Access.validate/3`.
  # Fail-closed: an unresolved target halts. Idempotent across re-resolves
  # (a live patch re-runs this; attach_hook raises on a duplicate name). Like the
  # read-only gate, a stale gate that later patches into a broader scope only
  # over-restricts — never under-restricts — so we keep it once attached (the
  # target is read from LIVE socket assigns, so same-user cross-scope patches are
  # re-checked against the current mount; only the captured grant set is stale).
  defp attach_write_gate(socket, ctx) do
    if socket.assigns[:write_gate?] do
      socket
    else
      socket
      |> assign(:write_gate?, true)
      |> assign(:write_gate_ctx, ctx)
      |> attach_hook(:live_scope_write_scope, :handle_event, fn event, params, socket ->
        cond do
          event in @readonly_events ->
            {:cont, socket}

          write_target_permitted?(ctx, event, params, socket) ->
            {:cont, socket}

          true ->
            {:halt, put_flash(socket, :error, @outside_grant)}
        end
      end)
    end
  end

  defp write_target_permitted?(ctx, event, params, socket) do
    case write_target(event, params, socket) do
      {:ok, target} -> grant_admits?(ctx, socket.assigns, target)
      :error -> false
    end
  end

  defp grant_admits?(ctx, assigns, target),
    do: Enum.any?(live_grants(ctx, assigns), &(Access.validate(&1, :write, target) == :ok))

  @doc """
  What the write gates `:resolve` attached to a socket answer for one write to
  `target` (a scope map for `Access.validate/3`: `:workspace_id`, `:project_id`,
  `:dataset`, and `:type` / `:doc_id` where the write has them), for a write
  that never passes the socket's `handle_event` hooks: a LiveComponent's event
  (`phx-target`). `assigns` are the LiveView's. `:ok`, or `{:error, message}`
  with the flash the hook would show: the read-only gate refuses every write,
  the grant write gate a target outside the socket's write grants, and a socket
  with neither gate (a member) passes, as the hooks let it pass.
  """
  @spec write_check(map(), map()) :: :ok | {:error, String.t()}
  def write_check(assigns, target) when is_map(assigns) and is_map(target) do
    cond do
      assigns[:readonly_gate?] == true ->
        {:error, assigns[:readonly_gate_message] || @read_only}

      assigns[:write_gate?] == true ->
        if grant_admits?(assigns[:write_gate_ctx], assigns, target),
          do: :ok,
          else: {:error, @outside_grant}

      true ->
        :ok
    end
  end

  # The grant set the gate checks: the socket's CURRENT `:caller_context`,
  # which StudioLive rebuilds from the DB on a revoke or expiry
  # (`refresh_grant_access`), not the set captured when the gate attached. With
  # the captured set, a revoked broad write grant kept admitting writes while a
  # narrower write grant kept the socket write-capable (task-28649621c8cb03ae).
  defp live_grants(ctx, assigns) do
    case assigns[:caller_context] do
      %CallerContext{grants: grants} when is_list(grants) -> grants
      _ -> (ctx && ctx.grants) || []
    end
  end

  # Resolve the TARGET scope a mutating `event` writes to, from the current mount
  # + event params + the loaded editor doc. Broad→narrow ladder keys, fed straight
  # into `Access.validate/3`. Fail-closed: an unresolvable mount → :error → HALT.
  #
  #   * create-workspace / create-project mint SIBLING tenancy — a workspace-level
  #     target (no project), so any sub-scoped grant is denied here. A
  #     workspace-wide write grant passes this gate and is refused by the
  #     handlers, which ask for a write seat (`StudioLive.Handlers.Scope`).
  #   * new-document creates a doc of `params["type"]` in the current
  #     project/dataset — type from params, doc_id nil (a type/project/dataset
  #     grant admits; a doc-scoped grant can't create).
  #   * every other mutating event acts on the CURRENTLY LOADED doc — its type +
  #     canonical doc_id refine the target so a doc-scoped write grant admits its
  #     own doc. With no doc loaded (bulk / schema / profile ops) the target stays
  #     at project/dataset granularity.
  defp write_target(event, params, socket) do
    ws = socket.assigns[:current_workspace]
    proj = socket.assigns[:current_project]
    dataset = socket.assigns[:dataset]

    cond do
      not (is_map(ws) and is_binary(Map.get(ws, :id))) ->
        :error

      event in ~w(create-workspace create-project) ->
        {:ok, %{workspace_id: ws.id}}

      not (is_map(proj) and is_binary(Map.get(proj, :id)) and is_binary(dataset)) ->
        :error

      true ->
        base = %{workspace_id: ws.id, project_id: proj.id, dataset: dataset}
        {:ok, Map.merge(base, doc_scope(event, params, socket))}
    end
  end

  # type/doc_id refinement of the target scope.
  defp doc_scope("new-document", %{"type" => type}, _socket) when is_binary(type),
    do: %{type: type}

  # `duplicate-doc` CREATES a document (a fresh id from `clone_document/4`), so
  # it targets the TYPE like `new-document`, never the open doc's id — otherwise
  # a grant naming one document admitted the clone of it (r4a LiveView authz
  # sweep). No editor type → desk level, which a doc/type grant does not admit.
  defp doc_scope("duplicate-doc", _params, socket) do
    case socket.assigns[:editor_type] do
      type when is_binary(type) -> %{type: type}
      _ -> %{}
    end
  end

  defp doc_scope(_event, _params, socket) do
    case socket.assigns do
      %{editor_type: type, editor_doc: %{doc_id: doc_id}}
      when is_binary(type) and is_binary(doc_id) ->
        %{type: type, doc_id: Content.published_id(doc_id)}

      _ ->
        %{}
    end
  end

  # Deny-by-default write gate: only @readonly_events pass; every mutating
  # event is halted with a flash. Idempotent across re-resolves (a live patch
  # re-runs this; attach_hook raises on a duplicate name). A stale gate that
  # later patches into a broader scope only over-restricts — never
  # under-restricts — so we keep it once attached.
  defp attach_readonly_gate(socket, message) do
    if socket.assigns[:readonly_gate?] do
      socket
    else
      socket
      |> assign(:readonly_gate?, true)
      |> assign(:readonly_gate_message, message)
      |> attach_hook(:live_scope_readonly, :handle_event, fn event, _params, socket ->
        if event in @readonly_events do
          {:cont, socket}
        else
          {:halt, put_flash(socket, :error, message)}
        end
      end)
    end
  end

  # Assign the grant-bearing ctx + the row-narrowing flag for a grant-admitted
  # socket. `ScopeHelpers.scope_opts/1` reads both → threads `grant_scoped: true`
  # + the ctx into every read → `Content.Scope.scope_to_grants/3` narrows to the
  # grant ladder. Members / anonymous / share sockets are untouched (no flag,
  # no narrowing — byte-identical to today).
  defp assign_grant_scope(socket, {:grant, ctx}) do
    socket
    |> assign(:caller_context, ctx)
    |> assign(:grant_scoped_read, true)
  end

  defp assign_grant_scope(socket, _grade), do: socket

  defp grade_name({:grant, _ctx}), do: :grant
  defp grade_name(grade), do: grade

  defp deny(socket, message \\ "Not authorized for that workspace") do
    {:halt,
     socket
     |> put_flash(:error, message)
     |> redirect(to: login_target(socket))}
  end

  # D69 — carry the requested scoped Studio URL as a validated `return_to` so a
  # dead-render denial round-trips back after sign-in (the same funnel the
  # anonymous ResolveWorkspace plug already builds, extended to the socket gate).
  # A connected re-auth denial has no request URI → bare `/login`, unchanged.
  defp login_target(socket) do
    with %URI{path: path} = uri when is_binary(path) <- requested_uri(socket),
         dest when is_binary(dest) <- ReturnTo.sanitize_dest(path <> query_suffix(uri.query)) do
      ReturnTo.with_return_to("/login", dest)
    else
      _ -> "/login"
    end
  end

  defp requested_uri(socket) do
    get_connect_info(socket, :uri)
  rescue
    _ -> nil
  end

  defp query_suffix(query) when is_binary(query) and query != "", do: "?" <> query
  defp query_suffix(_query), do: ""
end
