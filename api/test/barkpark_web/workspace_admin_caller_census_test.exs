defmodule BarkparkWeb.WorkspaceAdminCallerCensusTest do
  @moduledoc """
  Every caller of the workspace admin predicates, classified (#36377).

  `Tenancy.Auth.workspace_admin?/2,/3` deny a workspace admin seat token
  (`seat_scope: "workspace_admin"`). Only `workspace_admin_on_seat_route?/2`
  and `SeatTokens.admin_seat?/3` admit one, so those two may be called only
  from the places in `@seat_admitting`.

  The scan reads `lib/**/*.ex` as Elixir AST: comments, docs and `@spec`s do
  not count, and a call is keyed by file and enclosing function. A new caller
  of `workspace_admin?` (any module's, since the wrappers forward to the
  predicate) fails here until it is added to `@classified` with a class:

    * `:user` — the principal is a user or user id, never a token.
    * `:refused_upstream` — every route to it refuses a seat token first.
    * `:seat_denied` — a seat token can reach it; the predicate refuses it.
    * `:wrapper` — forwards to the predicate; its callers are classified.
  """
  # Reads the whole tree. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  @lib Path.expand("../../lib", __DIR__)

  @seat_admitting MapSet.new([
                    {"barkpark_web/plugs/require_workspace_role.ex", :call,
                     :workspace_admin_on_seat_route?},
                    {"barkpark/tenancy/auth.ex", :workspace_admin_on_seat_route?, :admin_seat?},
                    {"barkpark/tenancy/auth.ex", :token_role_allowed?, :admin_seat?}
                  ])

  @roster "behind RefuseScopedAdminToken (:scoped_roster_admin or a controller plug)"
  @global_admin "behind the global admin permission, which a seat token lacks"
  @scoped_live "Studio: LiveAuth :scoped_admin refuses a seat session"
  @global_live "Studio: LiveAuth :admin needs the global admin permission"
  @chat "chat: RequireChatAccess refuses the API; ChatLive mounts behind LiveAuth admin gates"

  @classified %{
    {"barkpark/auth.ex", :within_ceiling} =>
      {:refused_upstream, "token rotation: roster route, and SeatTokens refuses a seat actor"},
    {"barkpark/auth.ex", :revoke_within_ceiling} => {:refused_upstream, @roster},
    {"barkpark/auth.ex", :administrable_by?} => {:refused_upstream, @roster},
    {"barkpark/auth.ex", :delegate_workspace_admin} =>
      {:refused_upstream, "delegated mint: /v1/tokens/elevated, " <> @roster},
    {"barkpark/auth.ex", :also_seat_admin} =>
      {:refused_upstream, "delegated mint: /v1/tokens/elevated, " <> @roster},
    {"barkpark/auth/seat_tokens.ex", :authorize_mint} => {:user, "the minting user"},
    {"barkpark/auth/seat_tokens.ex", :admin_seat?} => {:user, "the seat token's holder"},
    {"barkpark/auth/token_seat_restore.ex", :plan} =>
      {:seat_denied, "operator restore; a seat-token predecessor restores as member"},
    {"barkpark/content/caller_context.ex", :owner_admin?} => {:user, "the token's owner"},
    {"barkpark/media/storage/access.ex", :admin?} => {:user, "the account arm"},
    {"barkpark/media/storage/access.ex", :token_admin?} =>
      {:seat_denied, "media lock override; the predicate refuses a seat token"},
    {"barkpark/plugins/ecosystem_panel/panel_live.ex", :still_admin?} =>
      {:refused_upstream, "plugin admin LiveView: LiveAuth :admin or :scoped_admin"},
    {"barkpark/sharing/links.ex", :principal_admin?} => {:wrapper, "Links.workspace_admin?/2"},
    {"barkpark/sharing/links.ex", :revoke_scoped} =>
      {:refused_upstream, "HTTP: " <> @global_admin <> "; Studio: Caps.admin? token arm too"},
    {"barkpark/sharing/preview_links.ex", :workspace_admin?} => {:wrapper, "Links"},
    {"barkpark/sharing/preview_links.ex", :authorized_for_row?} =>
      {:refused_upstream, "/v1/shares/preview-links, " <> @roster},
    {"barkpark/tenancy/auth.ex", :workspace_admin_on_seat_route?} =>
      {:wrapper, "non-seat principals fall through to workspace_admin?/2"},
    {"barkpark/tenancy/auth.ex", :admin_holder?} => {:user, "an owned token's holder"},
    {"barkpark_web/controllers/app_token_controller.ex", :may_mint_into} =>
      {:refused_upstream, @roster},
    {"barkpark_web/controllers/app_token_controller.ex", :may_mint_for_user} =>
      {:refused_upstream, @roster},
    {"barkpark_web/controllers/auth_controller.ex", :mint_pat} =>
      {:user, ":require_user login session"},
    {"barkpark_web/controllers/ecosystem_panel_frame_controller.ex", :admin?} =>
      {:seat_denied, "browser frame; the controller and the predicate both refuse"},
    {"barkpark_web/controllers/fleet_support_token_controller.ex", :revocable_target} =>
      {:refused_upstream, ":flat_admin_api, " <> @global_admin},
    {"barkpark_web/controllers/fleet_support_token_controller.ex", :workspace_admin?} =>
      {:wrapper, "TenancyAuth"},
    {"barkpark_web/controllers/media_controller.ex", :put_blob} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/media_controller.ex", :get_blob} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/preview_link_controller.ex", :ensure_can_list} =>
      {:refused_upstream, @roster},
    {"barkpark_web/controllers/preview_link_controller.ex", :ensure_can_mint} =>
      {:refused_upstream, @roster},
    {"barkpark_web/controllers/preview_token_controller.ex", :workspace_admin_caller?} =>
      {:refused_upstream, "flat: " <> @global_admin <> "; scoped: " <> @roster},
    {"barkpark_web/controllers/share_controller.ex", :stored_share_visible?} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_controller.ex", :create} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_controller.ex", :publish_media} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_controller.ex", :delete} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_controller.ex", :mint_token} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_controller.ex", :list_tokens} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_controller.ex", :workspace_admin?} =>
      {:wrapper, "TenancyAuth"},
    {"barkpark_web/controllers/share_controller.ex", :revocable_by?} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/share_link_controller.ex", :workspace_admin?} =>
      {:wrapper, "Links"},
    {"barkpark_web/controllers/share_link_controller.ex", :ensure_workspace_admin} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/studio_token_controller.ex", :may_mint} =>
      {:refused_upstream, @roster},
    {"barkpark_web/controllers/workspace_controller.ex", :delete} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/controllers/workspace_controller.ex", :authorize_workspace_admin} =>
      {:refused_upstream, "archive and restore, " <> @global_admin},
    {"barkpark_web/controllers/workspace_controller.ex", :export} =>
      {:refused_upstream, @global_admin},
    {"barkpark_web/host_execution_gate.ex", :host_seat?} => {:refused_upstream, @chat},
    {"barkpark_web/host_execution_gate.ex", :default_owner?} => {:user, "the User arm"},
    {"barkpark_web/host_execution_gate.ex", :default_seat?} => {:refused_upstream, @chat},
    {"barkpark_web/live/studio/chat_hosts_live.ex", :authorize} =>
      {:refused_upstream, @scoped_live},
    {"barkpark_web/live/studio/connectors_live.ex", :authorize} =>
      {:refused_upstream, @scoped_live},
    {"barkpark_web/live/studio/org_admin_live/audit_scope.ex", :seats} =>
      {:refused_upstream, @global_live},
    {"barkpark_web/live/studio/org_admin_live/org_scope.ex", :seats} =>
      {:refused_upstream, @global_live},
    {"barkpark_web/live/studio/settings_live.ex", :guard_ws_admin} =>
      {:refused_upstream, @scoped_live},
    {"barkpark_web/live/studio/settings_live.ex", :do_toggle_execution_profile} =>
      {:refused_upstream, @scoped_live},
    {"barkpark_web/live/studio/studio_live/handlers/shares.ex", :target_workspace_admits?} =>
      {:refused_upstream,
       "Caps.admin? and the foreign-scope arm need the global admin permission"},
    {"barkpark_web/live_auth.ex", :scoped_admin_grant?} =>
      {:seat_denied, "LiveAuth refuses a seat session, and so does the predicate"},
    {"barkpark_web/live_auth.ex", :scoped_admin_authorize_user} => {:user, "the account"},
    {"barkpark_web/plugs/require_workspace_role.ex", :call} =>
      {:seat_denied, "the scoped admin gate; seats pass only with seat: :admit"}
  }

  @classes [:user, :refused_upstream, :seat_denied, :wrapper]

  test "every workspace_admin? caller is classified, and no classification is stale" do
    found = for {path, fun, :workspace_admin?} <- scan_lib(), into: MapSet.new(), do: {path, fun}
    known = @classified |> Map.keys() |> MapSet.new()

    assert MapSet.difference(found, known) == MapSet.new(),
           "unclassified callers: #{inspect(MapSet.difference(found, known) |> Enum.sort())}"

    assert MapSet.difference(known, found) == MapSet.new(),
           "stale entries: #{inspect(MapSet.difference(known, found) |> Enum.sort())}"

    for {key, {class, reason}} <- @classified do
      assert class in @classes and is_binary(reason) and reason != "", inspect(key)
    end
  end

  test "only the allowlisted places call a predicate that admits a seat token" do
    admitting =
      for {_, _, callee} = call <- scan_lib(),
          callee in [:workspace_admin_on_seat_route?, :admin_seat?],
          into: MapSet.new(),
          do: call

    assert admitting == @seat_admitting
  end

  test "the census reds on a new caller it has not classified" do
    src = """
    defmodule Barkpark.NewAdminSurface do
      alias Barkpark.Auth.SeatTokens, as: ST

      @doc "`workspace_admin?/2` in a doc does not count."
      @spec allowed?(term(), binary()) :: boolean()
      def allowed?(token, ws_id), do: Barkpark.Tenancy.Auth.workspace_admin?(token, ws_id)
      defp sneaky(token, ws_id), do: TenancyAuth.workspace_admin_on_seat_route?(token, ws_id)
      defp held(token), do: Enum.filter([token], &SeatTokens.admin_seat?(&1, "admin", "ws"))
      defp local_capture, do: &workspace_admin?/2
      defp workspace_admin?(_token, _ws_id), do: false
      defp remote_capture, do: &ST.admin_seat?/3
      defp via_apply(args), do: apply(TenancyAuth, :workspace_admin?, args)
      defp seat_via_apply(args), do: apply(ST, :admin_seat?, args)
      defp aliased_seat(token, role, ws_id), do: ST.admin_seat?(token, role, ws_id)
      defp unrelated(conn, token), do: RequireAdmin.admin_seat?(conn, token)
    end
    """

    assert scan_source("barkpark/new_admin_surface.ex", src) == [
             {"barkpark/new_admin_surface.ex", :allowed?, :workspace_admin?},
             {"barkpark/new_admin_surface.ex", :sneaky, :workspace_admin_on_seat_route?},
             {"barkpark/new_admin_surface.ex", :held, :admin_seat?},
             {"barkpark/new_admin_surface.ex", :local_capture, :workspace_admin?},
             {"barkpark/new_admin_surface.ex", :remote_capture, :admin_seat?},
             {"barkpark/new_admin_surface.ex", :via_apply, :workspace_admin?},
             {"barkpark/new_admin_surface.ex", :seat_via_apply, :admin_seat?},
             {"barkpark/new_admin_surface.ex", :aliased_seat, :admin_seat?}
           ]

    refute Map.has_key?(@classified, {"barkpark/new_admin_surface.ex", :allowed?})
  end

  # ── the scan ──────────────────────────────────────────────────────────────

  defp scan_lib do
    for path <- Barkpark.RawPath.wildcard(Path.join(@lib, "**/*.ex")),
        call <- scan_source(Path.relative_to(path, @lib), Barkpark.RawFile.read!(path)),
        do: call
  end

  defp scan_source(path, src) do
    {_, {_, calls}} =
      src
      |> Code.string_to_quoted!(file: path)
      |> Macro.prewalk({nil, []}, &visit(path, &1, &2))

    calls |> Enum.reverse() |> Enum.uniq()
  end

  # Module attributes hold docs and specs, never calls.
  defp visit(_path, {:@, _, _}, acc), do: {:ok, acc}

  # A def head is not a call: walk only the body, under the def's name.
  defp visit(_path, {kind, _, [head | body]}, {_fun, calls})
       when kind in [:def, :defp] and body != [],
       do: {body, {def_name(head), calls}}

  defp visit(path, {:&, _, [{:/, _, [{callee, _, context}, arity]}]} = node, {fun, calls})
       when is_atom(callee) and is_atom(context) and is_integer(arity),
       do: {node, {fun, record(path, fun, callee, arity, calls)}}

  defp visit(
         path,
         {:&, _, [{:/, _, [{{:., _, [_, callee]}, _, []}, arity]}]} = node,
         {fun, calls}
       )
       when is_integer(arity),
       do: {node, {fun, record(path, fun, callee, arity, calls)}}

  defp visit(path, {:apply, _, [_, callee, _]} = node, {fun, calls}) when is_atom(callee),
    do: {node, {fun, record(path, fun, callee, :unknown, calls)}}

  defp visit(path, {{:., _, [_, callee]}, _, args} = node, {fun, calls})
       when is_list(args),
       do: {node, {fun, record(path, fun, callee, length(args), calls)}}

  defp visit(path, {callee, _, args} = node, {fun, calls})
       when is_atom(callee) and is_list(args),
       do: {node, {fun, record(path, fun, callee, length(args), calls)}}

  defp visit(_path, node, acc), do: {node, acc}

  defp record(path, fun, callee, arity, calls) do
    if counted?(callee, arity), do: [{path, fun, callee} | calls], else: calls
  end

  defp counted?(callee, _arity)
       when callee in [:workspace_admin?, :workspace_admin_on_seat_route?],
       do: true

  # SeatTokens uses arity 3. RequireAdmin and Studio.Caps use arities 2 and 1.
  defp counted?(:admin_seat?, arity), do: arity in [3, :unknown]
  defp counted?(_callee, _arity), do: false

  defp def_name({:when, _, [head | _]}), do: def_name(head)
  defp def_name({name, _, _}) when is_atom(name), do: name
end
