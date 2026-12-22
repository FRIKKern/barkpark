defmodule BarkparkWeb.Studio.StudioLive do
  @moduledoc """
  Multi-pane studio — mirrors the TUI's pane drill-down.
  Structure → Type → Documents → Editor

  ## Structure (post god-module decomposition)

  This module is the LiveView SHELL: `mount/3`, `handle_params/3`, `render/1`,
  and the THIN `handle_event/3` + `handle_info/2` routing heads (Phoenix
  dispatch). Each clause delegates its body to a per-domain handler under
  `StudioLive.Handlers.*`; the state-coupled helpers those handlers share live
  in `StudioLive.Shared`. The pure path/parse helpers stay here as public,
  test-facing delegations to `StudioLive.Path`.

  Handler domains (`StudioLive.Handlers.*`):

  - `Lifecycle` — handle_info/2 + `finish_handle_params/6`
  - `Scope` — pane nav, workspace/project/dataset switch, switcher create
  - `Fields` — new/save/autosave, editor toggles, ArrayField ops
  - `History` — revision panel + restore + profile · `Delete` · `Discard`
  - `Doc` — publish/unpublish (blast-radius) + duplicate
  - `Shares` — network shares panel · `ItemShare` — per-doc share popover
  - `Schema` — schema-declared modal actions · `Secondary` — read-only 2nd pane
  - `Bulk` — list-pane multi-select publish · `Paper` — in-Studio block editor
  """
  use BarkparkWeb, :live_view

  require Logger

  alias Barkpark.Access
  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias BarkparkWeb.Studio.PaneBuilder
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.StudioLive.{DocActions, Mount, Path, PostIdentity, Shared}

  alias BarkparkWeb.Studio.StudioLive.LeaveAsk
  alias BarkparkWeb.Studio.StudioLive.LeftPost

  alias BarkparkWeb.Studio.StudioLive.Handlers.{
    AccessPanel,
    Airdrop,
    ArrayItems,
    Bulk,
    Delete,
    DeskSearch,
    Discard,
    Doc,
    FieldBlocks,
    Fields,
    History,
    ItemShare,
    Lifecycle,
    ObjectBlocks,
    Paper,
    Schema,
    Scope,
    Secondary,
    Shares,
    TextConfirmed,
    Views
  }

  # The in-Studio paper view + Studio shell function components live in
  # StudioLive.Components; importing it makes the `<.studio_paper_view ...>` /
  # `<.studio_live_shell ...>` call sites in render/1 resolve verbatim. The Beta
  # paper-editor cluster (paper_block_editor, editor_mode_toggle,
  # properties_panel, paper_block_fields) lives in Components.PaperEditor, which
  # Components itself imports — those components are rendered only from inside
  # Components' templates, so StudioLive does not import PaperEditor directly.
  import BarkparkWeb.Studio.StudioLive.Components

  @impl true
  def mount(_params, session, socket) do
    # Airdrop live toast: subscribe the mounted account to its OWN user topic so
    # a grant minted for it while online lands as a flash (see the
    # {:airdrop_granted} handle_info). Only an authenticated User has a stable
    # id to key the topic; anonymous / token-only sessions skip it.
    if connected?(socket) do
      case socket.assigns[:current_user] do
        %{id: uid} when is_binary(uid) ->
          Phoenix.PubSub.subscribe(Barkpark.PubSub, "user:#{uid}")

        _ ->
          :ok
      end

      # PERF ONLY (task-c8a87043cb286a2f): this socket's renders resolve plugin
      # enablement several times each, and presence re-renders every open
      # socket. Read the workspace's overrides once, keep them until a workspace
      # write announces a change (handle_info below). Same answer, fewer reads.
      case socket.assigns[:current_workspace] do
        %{id: ws_id} when is_binary(ws_id) -> Barkpark.Plugins.Enablement.memoize!(ws_id)
        _ -> :ok
      end
    end

    # ag-studio-capability-hide: the LOAD-BEARING server-side deny-gate. Attach
    # on EVERY Studio socket (member/anonymous/share/grant) so a forged event
    # for a hidden affordance is server-DENIED (hidden ≠ denied). The gate
    # re-derives caps per event → mid-session grant expiry denies at once.
    # PERF ONLY (task-dbfa7f69abb3b2ed): one mount resolved the same dataset,
    # project and schema rows ~7x each. The CONNECTED socket memoizes those
    # reads; its memo is reset before every handle_params / handle_event /
    # handle_info, so it never outlives one callback and its render — the
    # barkpark-sknf guarantee that a long-lived socket never pins a changed row.
    # Writes in this process reset it too. The dead render does NOT opt in: it
    # runs in the request process, which goes on to other work after this
    # mount (the next keep-alive request; in tests, the test itself), and a
    # mount that redirects never reaches a hook that could switch it off.
    if connected?(socket), do: Barkpark.Content.WriteScope.enable_process_memo()

    socket =
      socket
      |> BarkparkWeb.Studio.OldPage.watch()
      # A desk-default admin's old-shape document URL opens on the desk; a page
      # that is of a former version is not sent away from what is written in it.
      |> then(
        &if(BarkparkWeb.Studio.OldPage.here?(),
          do: &1,
          else: BarkparkWeb.Studio.DeskDefault.attach_doc_redirect(&1, session)
        )
      )
      |> reset_read_memo_per_callback()
      # The schema table's version, read at mount and moved by a schema
      # write's broadcast, not once per callback (task-5ebd32518e2aaae4).
      |> BarkparkWeb.Studio.SchemaWatch.attach()
      |> attach_hook(:studio_leave_follow, :after_render, &leave_follow/1)
      |> BarkparkWeb.Studio.StudioLive.OthersSaved.watch()
      |> Mount.init()
      |> LeaveAsk.init()
      # Before Caps: no write while the question is open over a patch into
      # another project (task-bc40f41b69eb4d9a).
      |> BarkparkWeb.Studio.StudioLive.LeaveScope.attach()
      |> BarkparkWeb.PaperCanvasLease.prepare_socket()
      |> Caps.attach()
      # After Caps: an event Caps refuses never reaches the quota gate.
      |> BarkparkWeb.Studio.QuotaGate.attach()
      |> load_access_grants()
      |> schedule_access_expiry()

    {:ok, socket}
  end

  # The read memo's lifetime is ONE callback (task-dbfa7f69abb3b2ed): each hook
  # empties it before its callback runs. Only connected sockets memoize at all
  # (see mount); on the dead render this is a cheap no-op.
  defp reset_read_memo_per_callback(socket) do
    if connected?(socket) do
      socket
      |> attach_hook(:read_memo_reset_params, :handle_params, fn _params, _uri, socket ->
        Barkpark.Content.WriteScope.reset_request_memo()
        {:cont, socket}
      end)
      |> attach_hook(:read_memo_reset_event, :handle_event, fn _event, _params, socket ->
        Barkpark.Content.WriteScope.reset_request_memo()
        {:cont, socket}
      end)
      |> attach_hook(:read_memo_reset_info, :handle_info, fn _msg, socket ->
        Barkpark.Content.WriteScope.reset_request_memo()
        {:cont, socket}
      end)
    else
      socket
    end
  end

  # ── Access grants + live expiry (airdrop-grants slice 3) ────────────────────

  # The active grants bound to the signed-in account, for the Access panel +
  # the expiry-tick refresh. Empty for token-only / anonymous sockets.
  defp load_access_grants(socket) do
    grants =
      case socket.assigns[:current_user] do
        %{id: uid} when is_binary(uid) -> Access.list_active_grants_for_grantee(uid)
        _ -> []
      end

    Phoenix.Component.assign(socket, :access_grants, grants)
  end

  # Schedule a single server tick at the NEAREST grant expiry so access DROPS at
  # expiry with no reload: the tick reloads grants + re-derives `caps`, so the
  # hidden affordances update and the deny-gate reads live caps. Only when
  # connected and a soonest expiry exists.
  defp schedule_access_expiry(socket) do
    with true <- connected?(socket),
         %DateTime{} = soonest <- soonest_expiry(socket.assigns[:access_grants]) do
      ms = max(DateTime.diff(soonest, DateTime.utc_now(), :millisecond) + 500, 250)
      Process.send_after(self(), :access_expiry_tick, ms)
    end

    socket
  end

  defp soonest_expiry(grants) when is_list(grants) do
    grants
    |> Enum.map(& &1.expires_at)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      list -> Enum.min_by(list, &DateTime.to_unix(&1))
    end
  end

  defp soonest_expiry(_), do: nil

  # A local capture: the LiveView hook census resolves a hook to its clauses.
  defp leave_follow(socket), do: LeaveAsk.follow(socket)

  defp asks("studio-leave", params, socket) do
    {_, socket} = LeaveAsk.link(params, socket)
    {:noreply, socket}
  end

  defp asks(event, params, socket) do
    case LeaveAsk.ask(event, params, socket) do
      {:stay, socket} -> {:noreply, socket}
      {:go, socket} -> leave(event, params, socket)
    end
  end

  # Leave: the patch or the press asked about goes on, past the guard once.
  # A press passed every handle_event hook when it was made (LiveScope's
  # grant gates, Caps, the quota gate, …); it passes the same list again here, through the reducer LiveView ran it through, as a grant
  # may have gone while the question was open (#28937 review, B1). A hook
  # added later is in that list too.
  defp leave_go(socket) do
    case LeaveAsk.go(socket) do
      {{:patch, params, uri}, socket} ->
        handle_params(params, uri, socket)

      {{:event, event, params}, socket} ->
        with {:cont, socket} <- LeaveAsk.hooks(event, params, socket),
             {:noreply, socket} <- leave(event, params, socket) do
          {:noreply, LeaveAsk.passed(socket)}
        else
          {:halt, socket} -> {:noreply, LeaveAsk.passed(socket)}
        end

      {nil, socket} ->
        {:noreply, LeaveAsk.passed(socket)}
    end
  end

  defp leave("studio-leave", params, socket) do
    {_, socket} = LeaveAsk.link(params, socket)
    {:noreply, socket}
  end

  defp leave("select", params, socket), do: Scope.select(params, socket)
  defp leave("expand-pane", params, socket), do: Scope.expand_pane(params, socket)
  defp leave("new-document", params, socket), do: Fields.new_document(params, socket)

  defp refresh_caps(socket), do: Phoenix.Component.assign(socket, :caps, Caps.derive(socket))

  # Rebuild the grant-derived access state after a grant-set change — the expiry
  # tick OR a revoke broadcast (ag-liveview-read-liveness). WRITES were already
  # closed (the Caps gate re-derives per mutating event), but READS leaked: the
  # row-narrowing `Content.Scope.scope_to_grants` reads `caller_context.grants`,
  # which `ScopeHelpers.scope_opts(socket)` pulls verbatim from the MOUNT-TIME
  # `:caller_context` assign — so an expired/revoked grant kept serving its rows
  # until reconnect. This rebuilds that snapshot from the DB, so the very next
  # read narrows to the caller's CURRENT active grants.
  #
  #   * `load_access_grants` — the `:access_grants` panel list (active-filtered).
  #   * `refresh_caller_context` — the grant-bearing ctx the READ path consumes.
  #   * `refresh_caps` — the affordance map + the deny-gate's cached caps.
  defp refresh_grant_access(socket) do
    socket
    |> load_access_grants()
    |> refresh_caller_context()
    |> refresh_caps()
  end

  # Rebuild the grant-bearing `:caller_context` from the DB so the LIVE read path
  # (scope_opts → CallerContext.from_conn reads `:caller_context` verbatim →
  # scope_to_grants) narrows to CURRENT active grants, not the mount-time
  # snapshot. `from_user/2` re-loads active grants in-query (expired / revoked
  # ones already dropped), so an invalidated grant's rows vanish on the next
  # read. ONLY a grant-scoped socket carries this ctx; a member / anonymous /
  # share socket never routes through scope_to_grants, so it is left untouched.
  defp refresh_caller_context(socket) do
    case {socket.assigns[:grant_scoped_read], socket.assigns[:current_user]} do
      {true, %{id: uid}} when is_binary(uid) ->
        Phoenix.Component.assign(socket, :caller_context, CallerContext.from_user(uid))

      _ ->
        socket
    end
  end

  # Re-run mount-level admission after a grant-set refresh. A grant-SCOPED socket
  # was admitted at mount ONLY because some active grant admitted the mounted
  # desk for :read (LiveScope.grant_read_ctx). If, after the refresh, NO active
  # grant still admits it, the grant that opened this desk is gone (expired or
  # revoked) — and an invalid grant is a DEAD desk, indistinguishable from no
  # grant. So we kill it exactly as `LiveScope.deny/1` would have at mount
  # (redirect to /login). Member / anonymous / share sockets never carry
  # `:grant_scoped_read`, so this is a no-op for them (never an over-deny).
  defp enforce_admission(%{assigns: %{grant_scoped_read: true}} = socket) do
    if grant_admission_holds?(socket) do
      socket
    else
      socket
      |> put_flash(:error, gettext("Your access grant is no longer valid."))
      |> redirect(to: "/login")
    end
  end

  defp enforce_admission(socket), do: socket

  defp grant_admission_holds?(socket) do
    ctx = socket.assigns[:caller_context]
    desk = admission_desk_scope(socket)

    match?(%CallerContext{}, ctx) and is_map(desk) and
      Enum.any?(ctx.grants, &(Access.admits_desk?(&1, :read, desk) == true))
  end

  # The mounted desk (workspace/project/dataset granularity) — mirrors
  # `LiveScope.desk_scope/3`, fed to `Access.admits_desk?/3`. Nil workspace ⇒ nil
  # (no desk to admit ⇒ admission fails closed).
  defp admission_desk_scope(socket) do
    ws = socket.assigns[:current_workspace]
    proj = socket.assigns[:current_project]
    dataset = socket.assigns[:dataset]

    if is_map(ws) and is_binary(Map.get(ws, :id)) do
      %{workspace_id: ws.id}
      |> put_scope_level(:project_id, is_map(proj) && Map.get(proj, :id))
      |> put_scope_level(:dataset, dataset)
    end
  end

  defp put_scope_level(scope, key, value) when is_binary(value), do: Map.put(scope, key, value)
  defp put_scope_level(scope, _key, _value), do: scope

  @impl true
  def handle_params(params, uri, socket) do
    # The dead render reads through the same per-callback memo the connected
    # socket uses, for exactly this callback (task-cca3c6d48e57097e). Without it
    # one document URL on the gyldendal-no copy built the inlined schema
    # catalog about 20 times: once per desk filter that names a reference
    # count, plus the desk tree, the pane and the editor.
    # `with_process_memo/1` switches the memo off again when the callback
    # returns or raises, so the request process carries nothing onward.
    # A held field asks before a patch puts the document away, Back above
    # all (`LeaveAsk`): the document stays, the URL already moved.
    place = {params["dataset"] || default_dataset(), Map.get(params, "path", []), params["desk"]}

    case LeaveAsk.params(socket, params, uri, place) do
      {:stop, socket} -> {:noreply, socket}
      {:route, socket} -> read_params(params, uri, socket)
    end
  end

  defp read_params(params, uri, socket) do
    if connected?(socket),
      do: do_handle_params(params, uri, socket),
      else:
        Barkpark.Content.WriteScope.with_process_memo(fn ->
          do_handle_params(params, uri, socket)
        end)
  end

  defp do_handle_params(params, uri, socket) do
    dataset = params["dataset"] || default_dataset()
    path = Map.get(params, "path", [])
    desk = params["desk"]

    socket = Shared.ensure_tenancy_scope(socket)

    # Studio chrome locale (Gyldendal parity E7): process-local, so it rides
    # every handle_params — the workspace is resolved just above, and a
    # mid-session scope switch re-stamps it exactly like the log metadata.
    BarkparkWeb.StudioLocale.put(socket.assigns[:current_workspace])
    socket = assign_type_labels(socket, dataset)

    # The zone a list preview's |date day is read in (task-ecaaa898e346dc73),
    # stamped on the shell for `BarkparkWeb.PreviewDay`.
    socket =
      assign(socket,
        time_zone: Barkpark.Tenancy.workspace_time_zone(socket.assigns[:current_workspace])
      )

    # Tenant log attribution (both-surfaces parity with the HTTP TenantLogMetadata
    # plug). Logger.metadata is per-process; the connected Studio runs on this
    # long-lived LiveView process, and handle_params re-runs on every navigation /
    # scope switch (push_patch), so a mid-session workspace switch re-stamps.
    BarkparkWeb.Plugs.TenantLogMetadata.stamp(
      socket.assigns[:current_workspace],
      socket.assigns[:current_project],
      dataset
    )

    case Shared.redirect_dataset_leaf(socket, dataset) do
      {:redirect, slug} ->
        # SAY SO (stranger walk, 2026-09-30): the redirect used to be silent, so a
        # typo'd or foreign dataset in the URL landed the human in `slug` —
        # usually production — with nothing but a badge to tell them they are
        # not editing the dataset they asked for.
        socket =
          put_flash(
            socket,
            :info,
            gettext("This project has no dataset named “%{asked}”, so Studio opened “%{opened}”.",
              asked: dataset,
              opened: slug
            )
          )

        {:noreply, push_patch(socket, to: Shared.studio_path(socket, path, slug, desk: desk))}

      :ok ->
        # A desk search hit is a live navigation (a fresh mount, no socket
        # state carried over), so it asks for the document header's focus in
        # the URL: `?focus=doc` (task-4e10550394f87112). See focus_doc_header/5.
        focus_doc? = params["focus"] == "doc"

        # spd-w18-bl-select-detects-dead-destination: the transition runs
        # INSIDE the navigation receipt `Scope.select/2` wrote, so a
        # destination that raises settles that receipt as a named failure
        # instead of killing the process silently. With no receipt open
        # (mount, back/forward, scope switch) this is a bare call.
        socket
        |> Scope.settle_pending_select(fn socket ->
          Lifecycle.finish_handle_params(socket, dataset, path, desk, uri, params)
        end)
        |> focus_doc_header(focus_doc?, path, dataset, desk)
    end
  end

  # ── handle_info/2 routing heads ─────────────────────────────────────────────

  @impl true
  # Airdrop live toast (airdrop-grants): a grantee with an account who is online
  # when a grant is minted for them gets a minimal "you've been granted access"
  # toast on their OWN user topic. The payload carries NO grant details — the
  # authenticated LV fetches them itself; this only nudges them to look.
  def handle_info({:airdrop_granted}, socket) do
    # Reload grants + re-derive caps so a newly-granted affordance UNLOCKS live
    # (hidden → shown) and the deny-gate reads the new caps — then re-arm the
    # expiry tick against the (possibly sooner) new grant.
    socket =
      socket
      |> load_access_grants()
      |> refresh_caps()
      |> schedule_access_expiry()

    {:noreply,
     put_flash(
       socket,
       :info,
       gettext("You've been granted access — check your email to claim it.")
     )}
  end

  # Expiry tick (airdrop-grants / ag-liveview-read-liveness): a grant crossed its
  # expiry. Rebuild the grant-derived access state — grants + the read-path
  # `caller_context` + caps — so both WRITES (caps gate) and READS
  # (scope_to_grants) drop the expired grant with NO reload; re-arm for the
  # next-soonest expiry; then re-run admission so a desk that no longer has ANY
  # covering grant is killed (dead desk = zero rows), not merely narrowed.
  def handle_info(:access_expiry_tick, socket) do
    socket =
      socket
      |> refresh_grant_access()
      |> schedule_access_expiry()
      |> enforce_admission()

    {:noreply, socket}
  end

  # Live revoke (ag-liveview-read-liveness): `Access.revoke/2` broadcast
  # `{:airdrop_revoked}` on this grantee's user topic. Rebuild the grant-derived
  # access state (the revoked grant drops in-query) so the next read narrows,
  # then re-run admission — a revoke that removes the desk's only covering grant
  # kills the socket, exactly like an expiry. There is no re-arm: revoke is
  # event-driven, not time-driven.
  def handle_info({:airdrop_revoked}, socket) do
    {:noreply, socket |> refresh_grant_access() |> enforce_admission()}
  end

  def handle_info(:editor_swap_done, socket),
    do: {:noreply, BarkparkWeb.Studio.StudioLive.DocSwap.done(socket)}

  def handle_info({:doc_updated, msg}, socket), do: Lifecycle.doc_updated(msg, socket)
  def handle_info({:paper_block, frame}, socket), do: Lifecycle.paper_block(frame, socket)
  def handle_info({:paper_updated, msg}, socket), do: Lifecycle.paper_updated(msg, socket)
  def handle_info({:sheets_op, payload}, socket), do: Lifecycle.sheets_op(payload, socket)

  def handle_info({:sheets_persisted, payload}, socket),
    do: Lifecycle.sheets_persisted(payload, socket)

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff", topic: topic}, socket),
    do: Lifecycle.presence_diff(topic, socket)

  def handle_info({:document_changed, msg}, socket), do: Lifecycle.document_changed(msg, socket)

  # A nested PaperFieldBlock flush carries the browser request id so the
  # component bridge can keep an unsaved draft mounted until THIS exact op has
  # passed the canonical, guarded persistence path. Never infer success from a
  # prior save_status: Shared.paper_op/2 stamps a fresh per-attempt result on
  # every accepted, refused, failed, and non-writing branch.
  def handle_info({:paper_op, %{"op" => _} = op, request_id}, socket)
      when is_binary(request_id) do
    {:noreply, socket} = Lifecycle.paper_op(Map.put(op, "request_id", request_id), socket)

    result = socket.assigns[:last_paper_save_result] || %{saved: false, request_id: request_id}

    {:noreply,
     push_event(
       socket,
       "bp:paper-field-save-result",
       Map.put_new(result, :request_id, request_id)
     )}
  end

  def handle_info({:paper_op, %{"op" => _} = op}, socket), do: Lifecycle.paper_op(op, socket)

  def handle_info({:tree_codelist_change, msg}, socket),
    do: Lifecycle.tree_codelist_change(msg, socket)

  def handle_info({:tree_codelist_pick, msg}, socket), do: Fields.tree_codelist_pick(msg, socket)

  # Fall-through: a stray PubSub message must not FunctionClauseError-crash the
  # session (mirrors bulldocs_live.ex). Keep LAST among handle_info/2 clauses.
  # A workspace write (plugin toggle, rename, archive, delete): forget the
  # memoized enablement so the next render reads the row, exactly as an
  # unmemoized socket would. Nothing is re-rendered here — the same as before
  # the memo, when a settings change surfaced on the socket's next render.
  def handle_info({:plugin_enablement_changed, ws_id}, socket) do
    Barkpark.Plugins.Enablement.forget(ws_id)
    {:noreply, socket}
  end

  # The URL loses `?focus=doc` once the header has it (see handle_params/3).
  def handle_info({:drop_focus_query, to}, socket),
    do: {:noreply, push_patch(socket, to: to, replace: true)}

  # The hold ended while the question was open: it closes, as Stay.
  def handle_info(:studio_leave_cleared, socket) do
    if LeaveAsk.cleared?(socket),
      do: {:noreply, LeaveAsk.stay(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # ── handle_event/3 routing heads ────────────────────────────────────────────

  @impl true
  # A press that leaves a held field asks first (`LeaveAsk`).
  def handle_event("select", params, socket), do: asks("select", params, socket)
  def handle_event("expand-pane", params, socket), do: asks("expand-pane", params, socket)
  def handle_event("new-document", params, socket), do: asks("new-document", params, socket)
  # The leave dialog's Stay and Leave (`LeaveGuard.dialog/1`, the desk's).
  def handle_event("desk-leave-stay", _params, socket), do: {:noreply, LeaveAsk.stay(socket)}
  def handle_event("desk-leave-go", _params, socket), do: leave_go(socket)
  # A link bp-studio-leave.js held back while a field is held.
  def handle_event("studio-leave", params, socket), do: asks("studio-leave", params, socket)

  def handle_event("select-group", params, socket), do: Scope.select_group(params, socket)
  def handle_event("select-view", params, socket), do: Views.select(params, socket)
  def handle_event("view-more", _params, socket), do: Views.more(socket)
  def handle_event("select-desk", params, socket), do: Scope.select_desk(params, socket)
  def handle_event("switch-workspace", params, socket), do: Scope.switch_workspace(params, socket)
  def handle_event("switch-project", params, socket), do: Scope.switch_project(params, socket)
  def handle_event("switch-dataset", params, socket), do: Scope.switch_dataset(params, socket)
  def handle_event("toggle-create", params, socket), do: Scope.toggle_create(params, socket)
  def handle_event("create-workspace", params, socket), do: Scope.create_workspace(params, socket)
  def handle_event("create-project", params, socket), do: Scope.create_project(params, socket)

  def handle_event("desk-search", params, socket), do: DeskSearch.search(params, socket)
  def handle_event("desk-search-clear", _params, socket), do: DeskSearch.clear(socket)

  # "Show more" on a truncated desk list: grow THAT type's page by one desk
  # page, up to the query layer's 1000-row cap, and rebuild the panes.
  def handle_event("desk-list-more", %{"type" => type}, socket) when is_binary(type) do
    page = BarkparkWeb.Studio.PaneBuilder.desk_page()
    limits = socket.assigns[:desk_list_limits] || %{}
    next = min(Map.get(limits, type, page) + page, 1000)

    {:noreply,
     socket
     |> assign(:desk_list_limits, Map.put(limits, type, next))
     |> Shared.rebuild_panes()
     |> TextConfirmed.redrawn(socket)}
  end

  # The desk list's sort menu (task-fa57815041bead3d): remember the named sort
  # picked for THAT type on this socket, as Sanity keeps a list's sort per
  # pane, and rebuild the panes. An empty or unknown name is the default
  # order; PaneBuilder ignores a name the schema does not declare.
  def handle_event("select-sort", %{"type" => type} = params, socket) when is_binary(type) do
    sorts = socket.assigns[:desk_list_sorts] || %{}

    sorts =
      case params["sort"] do
        name when is_binary(name) and name != "" -> Map.put(sorts, type, name)
        _ -> Map.delete(sorts, type)
      end

    {:noreply,
     socket
     |> assign(:desk_list_sorts, sorts)
     |> Shared.rebuild_panes()
     |> TextConfirmed.redrawn(socket)}
  end

  def handle_event("save", params, socket),
    do: params |> Fields.save(socket) |> Scope.settle_group()

  def handle_event("reload-remote-doc", _params, socket), do: Fields.reload_remote_doc(socket)

  def handle_event("others-saved-reload", params, socket),
    do: {:noreply, BarkparkWeb.Studio.StudioLive.OthersSaved.reload(params, socket)}

  # The presses that write the open document without posting its form name
  # the document they were pressed in (`PostIdentity.pressed/3`): this one,
  # `array_op`, and the old pickers' select, clear and upload.
  def handle_event("slug-generate", params, socket),
    do: PostIdentity.pressed(params, socket, &Fields.slug_generate/2)

  # A reading of the page before a patch took a row's rich text editor off
  # it comes decoded (`LeftPost`).
  def handle_event("autosave", params, socket),
    do: params |> LeftPost.params() |> Fields.autosave(socket) |> Scope.settle_group()

  def handle_event("toggle-content-preview", _params, socket),
    do: Fields.toggle_content_preview(socket)

  def handle_event("toggle-diff", _params, socket), do: Fields.toggle_diff(socket)
  def handle_event("editor-set-mode", params, socket), do: Fields.editor_set_mode(params, socket)

  # ── Responsive width bucket (studio-space-priority-desk spd-s2) ──────────────
  # A client-side hook (attached in spd-s4) reports which responsive width band
  # the viewport is in so the space-priority desk knows which pane to collapse
  # first. Pure layout telemetry — no persisted state — classified `:none` in
  # `BarkparkWeb.Studio.Caps` so anonymous / share / grant sockets may report it
  # (an unclassified event would fall to the default-DENY tier and never reach a
  # non-admin socket's handler). INERT this round: no call site passes the hook
  # yet. The guard drops any bucket outside the known set; the fallback head
  # ignores a malformed payload without crashing the session.
  def handle_event("width-bucket", %{"bucket" => bucket}, socket)
      when bucket in ~w(wide standard narrow phone),
      do:
        {:noreply,
         Phoenix.Component.assign(socket,
           width_bucket: bucket,
           focus_pane_idx: nil,
           focus_doc_on_open: false
         )}

  def handle_event("width-bucket", _params, socket), do: {:noreply, socket}

  def handle_event("array_op", params, socket),
    do: PostIdentity.pressed(params, socket, &ArrayItems.array_op/2)

  # The Classic rich-text editor's block dialog (task-19392d1e6fc661e6). Its
  # hook's pushes, and the dialog's own events, name the document they were
  # pressed in (`PostIdentity.pressed/3`); the dialog closes on a switch.
  def handle_event("pt-block-open", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.open/2)

  def handle_event("pt-block-insert", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.insert/2)

  def handle_event("pt-def-open", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.open_def/2)

  def handle_event("pt-def-insert", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.insert_def/2)

  def handle_event("pt-inline-open", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.open_inline/2)

  def handle_event("pt-inline-insert", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.insert_inline/2)

  def handle_event("object-dialog-remove", params, socket),
    do: PostIdentity.pressed_in(params, socket, &ObjectBlocks.remove/1)

  def handle_event("object-dialog-change", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.change/2)

  def handle_event("object-dialog-array-op", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.array_op/2)

  def handle_event("object-dialog-save", params, socket),
    do: PostIdentity.pressed(params, socket, &ObjectBlocks.save/2)

  def handle_event("object-dialog-close", _params, socket), do: ObjectBlocks.close(socket)

  def handle_event("show-history", _params, socket), do: History.show_history(socket)
  def handle_event("close-history", _params, socket), do: History.close_history(socket)

  # A document action is run for the document it was pressed in
  # (`PostIdentity.pressed/3`), and so is the confirm of its dialog: the
  # ones below, down to `duplicate-doc`, and `paper-publish`.
  def handle_event("restore-revision", params, socket),
    do: PostIdentity.pressed(params, socket, &History.restore_revision/2)

  # The History dialog's Restore asks first; only its confirm restores.
  def handle_event("ask-restore-revision", params, socket),
    do: PostIdentity.pressed(params, socket, &History.ask_restore/2)

  def handle_event("confirm-restore-revision", params, socket),
    do: PostIdentity.pressed(params, socket, &History.confirm_restore/2)

  def handle_event("cancel-restore-revision", _params, socket),
    do: {:noreply, assign(socket, history_confirm: nil)}

  def handle_event("show-profile", _params, socket), do: History.show_profile(socket)
  def handle_event("close-profile", _params, socket), do: History.close_profile(socket)
  def handle_event("preview-profile", params, socket), do: History.preview_profile(params, socket)
  def handle_event("save-profile", params, socket), do: History.save_profile(params, socket)

  def handle_event("delete-doc", params, socket),
    do: PostIdentity.pressed_in(params, socket, offered("delete-doc", &Delete.delete_doc/1))

  def handle_event("close-delete", _params, socket), do: Delete.close_delete(socket)

  def handle_event("confirm-delete", params, socket) do
    PostIdentity.pressed(params, socket, fn params, socket ->
      offered("delete-doc", &Delete.confirm_delete(params, &1)).(socket)
    end)
  end

  def handle_event("discard-draft", params, socket),
    do: PostIdentity.pressed_in(params, socket, &Discard.discard_draft/1)

  def handle_event("close-discard", _params, socket), do: Discard.close_discard(socket)

  def handle_event("confirm-discard", params, socket),
    do: PostIdentity.pressed_in(params, socket, &Discard.confirm_discard/1)

  def handle_event("close-publish-review", _, socket),
    do: {:noreply, BarkparkWeb.Studio.PublishReview.close(socket)}

  def handle_event("publish", params, socket),
    do:
      PostIdentity.pressed_in(
        params,
        socket,
        &BarkparkWeb.Studio.PublishReview.press(params, &1, "publish", fn socket ->
          Doc.publish(socket)
        end)
      )

  def handle_event("unpublish", params, socket) do
    run = offered("unpublish", fn socket -> Doc.unpublish(socket) end)
    PostIdentity.pressed_in(params, socket, run)
  end

  def handle_event("close-unpublish-guard", _params, socket),
    do: Doc.close_unpublish_guard(socket)

  def handle_event("confirm-unpublish", params, socket) do
    PostIdentity.pressed(params, socket, fn params, socket ->
      offered("unpublish", &Doc.confirm_unpublish(params, &1)).(socket)
    end)
  end

  def handle_event("duplicate-doc", params, socket) do
    PostIdentity.pressed_in(params, socket, offered("duplicate-doc", &Doc.duplicate_doc/1))
  end

  def handle_event("shares-open", params, socket), do: Shares.shares_open(params, socket)
  def handle_event("shares-close", _params, socket), do: Shares.shares_close(socket)
  def handle_event("shares-add", params, socket), do: Shares.shares_add(params, socket)
  def handle_event("shares-remove", params, socket), do: Shares.shares_remove(params, socket)

  def handle_event("item-share-open", params, socket),
    do: ItemShare.item_share_open(params, socket)

  def handle_event("item-share-close", _params, socket), do: ItemShare.item_share_close(socket)

  def handle_event("item-share-create", params, socket),
    do: ItemShare.item_share_create(params, socket)

  def handle_event("item-share-revoke", params, socket),
    do: ItemShare.item_share_revoke(params, socket)

  def handle_event("jump-to-user", params, socket), do: ItemShare.jump_to_user(params, socket)

  def handle_event("airdrop-open", params, socket), do: Airdrop.airdrop_open(params, socket)
  def handle_event("airdrop-close", _params, socket), do: Airdrop.airdrop_close(socket)
  def handle_event("airdrop-create", params, socket), do: Airdrop.airdrop_create(params, socket)
  def handle_event("airdrop-suggest", params, socket), do: Airdrop.airdrop_suggest(params, socket)

  # Access panel (airdrop-grants slice 3 UI) — read/revoke sibling of airdrop.
  def handle_event("access-open", _params, socket), do: AccessPanel.access_open(socket)
  def handle_event("access-close", _params, socket), do: AccessPanel.access_close(socket)
  def handle_event("access-revoke", params, socket), do: AccessPanel.access_revoke(params, socket)

  def handle_event("open-secondary-picker", _params, socket),
    do: Secondary.open_secondary_picker(socket)

  def handle_event("view-graph", _params, socket), do: Secondary.view_graph(socket)

  # The graph hook pushes `node-clicked` on EVERY node click, unconditionally,
  # and GraphView mounts it with no phx-target — so it lands here. Without this
  # head the missing clause was a FunctionClauseError that killed the view on
  # the first click (rationale + the fail-closed id resolution: Secondary.node_clicked/2).
  def handle_event("node-clicked", params, socket), do: Secondary.node_clicked(params, socket)

  def handle_event("close-secondary-picker", _params, socket),
    do: Secondary.close_secondary_picker(socket)

  def handle_event("secondary-search", params, socket),
    do: Secondary.secondary_search(params, socket)

  def handle_event("select-secondary", params, socket),
    do: Secondary.select_secondary(params, socket)

  def handle_event("close-secondary", _params, socket), do: Secondary.close_secondary(socket)

  def handle_event("toggle-doc-checkbox", params, socket),
    do: Bulk.toggle_doc_checkbox(params, socket)

  def handle_event("bulk-clear", _params, socket), do: Bulk.bulk_clear(socket)

  def handle_event("bulk-publish", params, socket),
    do:
      BarkparkWeb.Studio.PublishReview.press(params, socket, "bulk-publish", &Bulk.bulk_publish/1)

  def handle_event("bulk-unpublish", _params, socket), do: Bulk.bulk_unpublish(socket)

  # A schema's own action, and the steps of the dialog it opens, are run for
  # the document they were pressed in; the dialog closes on a switch.
  def handle_event("schema_action", params, socket),
    do: PostIdentity.pressed(params, socket, &Schema.schema_action/2)

  def handle_event("close-confirm-modal", _params, socket), do: Schema.close_confirm_modal(socket)

  def handle_event("confirm-modal-dryrun", params, socket),
    do: PostIdentity.pressed_in(params, socket, &Schema.confirm_modal_dryrun/1)

  def handle_event("confirm-modal-real", params, socket),
    do: PostIdentity.pressed_in(params, socket, &Schema.confirm_modal_real/1)

  def handle_event("paper-toggle-edit", _params, socket), do: Paper.paper_toggle_edit(socket)
  def handle_event("paper-edit-block", params, socket), do: Paper.paper_edit_block(params, socket)

  def handle_event("paper-block-autosave", params, socket),
    do: Paper.paper_block_autosave(params, socket)

  # t6 — WordPress-style metadata sidebar (doctrine Rule 4/5). Pure assign flips;
  # none touch body blocks.
  def handle_event("sidebar-toggle-panel", _params, socket),
    do: Paper.sidebar_toggle_panel(socket)

  def handle_event("sidebar-toggle-section", params, socket),
    do: Paper.sidebar_toggle_section(params, socket)

  def handle_event("sidebar-slug-change", params, socket),
    do: Paper.sidebar_slug_change(params, socket)

  # spd-bl-publish-affordance-triple — the hand path's publish affordances:
  # the sidebar description input, the label-add form, and the pane header's
  # Publish control. All three ride the Shared.Paper meta-write guard ladder.
  def handle_event("sidebar-description-change", params, socket),
    do: Paper.sidebar_description_change(params, socket)

  def handle_event("sidebar-label-add", params, socket),
    do: Paper.sidebar_label_add(params, socket)

  def handle_event("paper-publish", params, socket),
    do:
      PostIdentity.pressed_in(
        params,
        socket,
        &BarkparkWeb.Studio.PublishReview.press(params, &1, "paper-publish", fn socket ->
          Paper.paper_publish(socket)
        end)
      )

  def handle_event("backlinks-refresh", _params, socket), do: Paper.backlinks_refresh(socket)
  def handle_event("open-backlink", params, socket), do: Paper.open_backlink(params, socket)

  def handle_event("paper-op", %{"op" => _} = op, socket), do: Paper.paper_op(op, socket)
  def handle_event("paper-op", params, socket), do: Paper.paper_op(params, socket)
  def handle_event("paper-ops", params, socket), do: Paper.paper_ops(params, socket)

  def handle_event("paper-selection", params, socket),
    do: {:noreply, Shared.put_paper_selection(socket, Map.get(params, "selection"))}

  # Paper masters (task-3b6e562e916c8ce4): save a block as a master, insert a
  # detached copy from the slash picker. Both ride this socket (no HTTP route).
  def handle_event("paper-save-master", params, socket),
    do: Paper.paper_save_master(params, socket)

  def handle_event("paper-insert-master", params, socket),
    do: Paper.paper_insert_master(params, socket)

  # Linked master instances (task-59f078a2fd248698): Detach and Pin.
  def handle_event("paper-detach-master", params, socket),
    do: Paper.paper_detach_master(params, socket)

  def handle_event("paper-pin-master", params, socket),
    do: Paper.paper_pin_master(params, socket)

  def handle_event("paper-history-step", params, socket),
    do: Paper.paper_history_step(params, socket)

  # Gyldendal parity E1 — a block-configured richText FIELD's canvas ops.
  # Its ops name the document the canvas was drawn for; a refused batch is
  # answered as not saved, with no other document's revision.
  def handle_event("field-block-ops", params, socket) do
    case PostIdentity.pressed(params, socket, &FieldBlocks.field_block_ops/2) do
      {:noreply, socket} -> FieldBlocks.refused(params, socket)
      reply -> reply
    end
  end

  # t9: live task-block preview — the canvas hook requests fresh resolved rows on
  # mount and ~500ms-debounced after a query edit; we push them on the parallel
  # bp:task-preview channel (display only, never the save baseline — D5).
  def handle_event("task-preview-refresh", _params, socket),
    do: Paper.task_preview_refresh(socket)

  # lvw-t2 (D4): accept-baseline control on a drifted valueref in the paper
  # view — an ifRev-guarded, fallback-only patch on the HOSTING paper.
  def handle_event("valueref-accept-baseline", params, socket),
    do: Paper.valueref_accept_baseline(params, socket)

  def handle_event("paper-add-block", params, socket), do: Paper.paper_add_block(params, socket)

  def handle_event("paper-materialize-slot", params, socket),
    do: Paper.paper_materialize_slot(params, socket)

  def handle_event("paper-slash-insert", params, socket),
    do: Paper.paper_slash_insert(params, socket)

  def handle_event("paper-wikilink-search", %{"query" => q}, socket),
    do: Paper.paper_wikilink_search(q, socket)

  def handle_event("paper-tag-search", %{"query" => q}, socket),
    do: Paper.paper_tag_search(q, socket)

  def handle_event("paper-add-property", params, socket),
    do: Paper.paper_add_property(params, socket)

  def handle_event("paper-unbind-property", params, socket),
    do: Paper.paper_unbind_property(params, socket)

  def handle_event("paper-delete-block", params, socket),
    do: Paper.paper_delete_block(params, socket)

  def handle_event("paper-move-block", params, socket), do: Paper.paper_move_block(params, socket)

  def handle_event("paper-move-block-to", params, socket),
    do: Paper.paper_move_block_to(params, socket)

  def handle_event("paper-callout-fold", params, socket),
    do: Paper.paper_callout_fold(params, socket)

  # ── valueref edit-through (lvw-t10) — inspect / confirm / close ────────────
  def handle_event("paper-valueref-inspect", params, socket),
    do: Paper.valueref_inspect(params, socket)

  def handle_event("valueref-writeback-confirm", params, socket),
    do: Paper.valueref_writeback(params, socket)

  def handle_event("valueref-writeback-close", _params, socket),
    do: Paper.valueref_close(socket)

  # Fall-through: a stale/unknown phx event must not FunctionClauseError-crash
  # the session (user would lose unsaved editor state). Keep LAST among
  # handle_event/3 clauses.
  def handle_event(event, _params, socket) do
    Logger.warning("studio: unhandled event #{inspect(event)}")
    {:noreply, socket}
  end

  # ── Public, test-facing path/parse delegations (StudioLive.Path) ────────────

  @doc false
  defdelegate parse_path(path), to: Path

  @doc false
  def find_field_by_path(socket, path) do
    fields =
      case socket.assigns[:editor_schema] do
        %{fields: list} when is_list(list) -> list
        _ -> []
      end

    Path.field_at(fields, path)
  end

  @doc false
  defdelegate list_value_at(form, path), to: Path

  @doc false
  defdelegate put_value_at(form, path, value), to: Path

  @doc false
  defdelegate empty_for_of(field), to: Path

  # The default dataset for a bare `/studio` mount. Resolved through Content so
  # the literal isn't hardcoded at call sites.
  def default_dataset, do: Barkpark.Content.default_dataset()

  # ── Render ─────────────────────────────────────────────────────────────────
  # The full Studio shell template lives in StudioLive.Components.studio_shell/1
  # (imported above); render/1 stays here as the LiveView callback and hands the
  # assigns straight through.
  @impl true
  def render(assigns), do: studio_live_shell(assigns)

  # `fun`, run only for an action the Studio offers on the open document.
  defp offered(action, fun) do
    fn socket ->
      if DocActions.action_offered?(socket, action), do: fun.(socket), else: {:noreply, socket}
    end
  end

  # The word each type in scope reads as in Studio copy — its plugin word or
  # schema title (task-a3bedc86f8a6a517, the task-7b0c9b8ae4ac6f79 ruling).
  # Stamped once on the shell for the client pickers; recomputed only when
  # the scope or dataset (and so the language) changes, or a schema is saved
  # or deleted (the schema table's version the desk's tree key reads too:
  # task-eb3f076a4940da65, `SchemaWatch`), not per navigation.
  defp assign_type_labels(socket, dataset) do
    key = {
      socket.assigns[:current_workspace] && socket.assigns.current_workspace.id,
      socket.assigns[:current_project] && socket.assigns.current_project.id,
      dataset,
      BarkparkWeb.Studio.Desk.EditorBuild.schema_version(
        socket.assigns,
        BarkparkWeb.ScopeHelpers.scope_opts(socket)
      )
    }

    if socket.assigns[:type_labels_key] == key do
      socket
    else
      # Plugin words first: the listed catalog leaves out a plugin's SHARED
      # schema row outside the Default workspace, so `paper` read "paper" in
      # every picker there (task-f1b5f9e279951791). Only for types a
      # registered plugin owns: with no plugins the shell names none of them
      # (plugin_free_boot_test).
      owned = registered_plugin_types()

      plugin_words =
        for type <- PaneBuilder.plugin_type_word_types(),
            MapSet.member?(owned, type),
            into: %{},
            do: {type, PaneBuilder.type_word(type)}

      schemas = Content.list_schemas(dataset, BarkparkWeb.ScopeHelpers.scope_opts(socket))

      labels =
        schemas
        |> Map.new(fn schema ->
          {schema.name, PaneBuilder.type_word(schema.name, schema.title)}
        end)
        |> then(&Map.merge(plugin_words, &1))

      # Each type's icon as SVG, for the reference picker's hits
      # (task-835fe5219585ca80). A type without a drawable icon is left out
      # and draws the "*" entry, the document icon.
      icons =
        for schema <- schemas,
            svg = BarkparkWeb.Icons.type_icon_svg(schema.icon),
            into: %{"*" => BarkparkWeb.Icons.type_icon_svg("document")},
            do: {schema.name, svg}

      assign(socket,
        type_labels: Jason.encode!(labels),
        type_icons: Jason.encode!(icons),
        type_labels_key: key
      )
    end
  rescue
    _ -> socket
  end

  # Every document type a registered plugin owns (`owned_schema_types/0`).
  defp registered_plugin_types do
    for %{module: module} <- Barkpark.Plugins.Registry.all(),
        Code.ensure_loaded?(module),
        function_exported?(module, :owned_schema_types, 0),
        type <- List.wrap(module.owned_schema_types()),
        is_binary(type),
        into: MapSet.new(),
        do: type
  end

  # The connected mount asks the client to focus the opened document's header
  # (the root layout's `bp:focus-doc-header` listener, which holds it through
  # the join's re-renders), and to drop `?focus=doc` from the URL once it is up:
  # a patch from inside the mount's own handle_params becomes a redirect. Only
  # when the transition did not already send the browser somewhere else.
  defp focus_doc_header({:noreply, %{redirected: nil} = socket}, true, path, dataset, desk) do
    if connected?(socket) do
      send(self(), {:drop_focus_query, Shared.studio_path(socket, path, dataset, desk: desk)})
      {:noreply, push_event(socket, "bp:focus-doc-header", %{})}
    else
      {:noreply, socket}
    end
  end

  defp focus_doc_header(result, _focus_doc?, _path, _dataset, _desk), do: result
end
