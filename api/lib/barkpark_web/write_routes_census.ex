defmodule BarkparkWeb.WriteRoutesCensus do
  @moduledoc """
  Inventory of mutating HTTP methods, plugin document actions and scheduled publishing.

  `writes` includes external effects and session changes. It describes what a
  successful request can do, even when a dry run or a no-op is possible.
  `revision_required` means every write through that entry requires a current
  revision. Optional guards (including restore, schedule pins and per-mutation
  conditions) are false. The role names the caller allowed at that entry point.

  Review new handlers here, then run `mix barkpark.gen.write_routes`.
  """

  alias BarkparkWeb.WriteRoutesInventory
  alias Barkpark.Plugins.Registry.Discovery
  alias BarkparkWeb, as: Web
  alias BarkparkWeb.Plugs.PluginRouteGuard
  alias BarkparkWeb.Router

  @verbs [:post, :put, :patch, :delete]
  @project "/w/:workspace_slug/p/:project_slug"

  # Handler, operations, effect, caller, mode. Every entry needs an explicit rule.
  @rules [
    {Web.MutateController, [:review], :review_publication, :writer, :read},
    {Web.MutateController, [:mutate], :document_mutation_batch, :writer, :write},
    {Web.SanityActionsController, [:create], :document_action_batch, :writer, :write},
    {Web.DocumentSaveController, [:open, :settle, :close], :document_save_request, :writer,
     :write},
    {Web.DocumentOpsController, [:apply_op], :document_block_batch, :writer, :revision},
    {Web.DocumentOpsController, [:apply_field_ops], :field_block_batch, :writer, :revision},
    {Web.ProposalController, [:propose], :create_proposal, :proposer, :revision},
    {Web.ProposalController, [:approve], :apply_proposal, :browser_writer, :revision},
    {Web.ProposalController, [:reject], :reject_proposal, :browser_writer, :write},
    {Web.ProposalController, [:undo], :undo_proposal, :browser_writer, :revision},
    {Web.ProposalController, [:publish], :publish_proposal, :browser_publisher, :revision},
    {Web.DisconnectController, [:create], :disconnect_references, :full_member_writer, :write},
    {Web.HistoryController, [:restore], :restore_revision, :writer, :write},
    {Web.ScheduleController, [:create], :schedule_publish, :writer, :write},
    {Web.ScheduleController, [:delete], :cancel_publish, :writer, :write},
    {Web.ScheduleController, [:pause], :pause_publish, :writer, :write},
    {Web.ScheduleController, [:resume], :resume_publish, :writer, :write},
    {Web.DocumentActionsController, [:dispatch], :plugin_action, :workspace_admin, :write},
    {Web.GroqController, [:read_post], :query_documents, :reader_or_share, :read},
    {Web.LegacyController, [:create, :delete], :legacy_document, :writer, :write},
    {Web.PaperMastersController, [:create], :save_paper_master, :writer, :write},
    {Web.PaperMastersController, [:insert, :pin, :detach], :edit_paper_master, :writer, :write},
    {Web.PaperOpsController, [:apply_op], :paper_block_batch, :writer, :revision},

    # Plugin specs use their declared path and verb. The registry supplies the
    # controller and auth bucket for each mount, including the scoped aliases.
    {"/barkifacts", [:post], :publish_barkifact, :writer, :write},
    {"/barkifacts/:id", [:delete], :deletion_preview, :owner_or_admin, :read},
    {"/barkifacts/:id", [:put], :update_barkifact, :writer, :revision},
    {"/barkifacts/:id/delete", [:post], :delete_barkifact, :owner_or_admin, :revision},
    {"/barkifacts/:id/rollback", [:post], :rollback_barkifact, :unbound_writer, :revision},
    {"/bulldocs/intents/:id/processed", [:post], :process_intent, :ingest_or_admin, :write},
    {"/bulldocs/papers", [:post], :upsert_paper, :ingest_or_admin, :write},
    {"/bulldocs/papers/:slug/create", [:post], :create_paper, :ingest_or_admin, :write},
    {"/bulldocs/papers/:slug/form-responses", [:post], :paper_form_response, :public, :write},
    {"/bulldocs/papers/:slug/ops", [:post], :paper_block_batch, :ingest_or_admin, :write},
    {"/bulldocs/papers/:slug/proposals", [:post], :propose_paper_batch, :ingest_or_admin, :write},
    {"/bulldocs/papers/:slug/sync", [:post], :sync_paper_batch, :ingest_or_admin, :revision},
    {"/bulldocs/papers/validate", [:post], :validate_paper, :ingest_or_admin, :read},
    {"/bulldocs/render", [:post], :render_document, :ingest_or_admin, :read},
    {"/bulldocs/sessions", [:post], :paper_session, :ingest_or_admin, :write},
    {"/bulldocs/sessions/:slug/conversations", [:post], :paper_session, :ingest_or_admin, :write},
    {"/bulldocs/sessions/:slug/events", [:post], :paper_session, :ingest_or_admin, :write},
    {"/bulldocs/sessions/:slug/ops", [:post], :paper_session, :ingest_or_admin, :write},
    {"/ecosystem-panel/snapshot", [:post], :upload_snapshot, :admin, :write},
    {"/fleet/beat", [:post], :fleet_heartbeat, :writer, :write},
    {"/forms/w/:workspace/p/:project/d/:dataset/sites/:site/submissions", [:post],
     :form_submission, :public, :write},
    {"/github/adopt/:id", [:post], :adopt_issue, :writer, :write},
    {"/github/webhook", [:post], :import_issue, :github_webhook, :write},
    {"/paperflow/intents/:id/processed", [:post], :process_intent, :ingest_or_admin, :write},
    {"/paperflow/papers", [:post], :upsert_paper, :ingest_or_admin, :write},
    {"/paperflow/papers/:slug/ops", [:post], :paper_block_batch, :ingest_or_admin, :write},
    {"/pulse/:channel/events", [:post], :record_event, :public, :write},
    {"/sheets/:slug/ops", [:post], :sheet_batch, :ingest_or_admin, :write},
    {"/sheets/import", [:post], :import_sheet, :ingest_or_admin, :write},
    {"/tasks/:doc_id/claim", [:post], :task_claim, :writer, :write},
    {"/tasks/:doc_id/close", [:post], :task_state, :writer, :write},
    {"/tasks/:doc_id/discharges", [:post], :task_state, :writer, :write},
    {"/tasks/:doc_id/labels", [:post], :task_state, :writer, :write},
    {"/tasks/:doc_id/landed", [:post], :task_state, :writer, :write},
    {"/tasks/:doc_id/move", [:post], :task_state, :writer, :write},
    {"/tasks/:doc_id/papers", [:post], :task_links, :writer, :write},
    {"/tasks/:doc_id/pulse", [:post], :task_claim, :writer, :write},
    {"/tasks/:doc_id/release", [:post], :task_claim, :writer, :write},
    {"/tasks/:doc_id/renew", [:post], :task_claim, :writer, :write},
    {"/tasks/:doc_id/sessions", [:post], :task_links, :writer, :write},
    {"/tasks/:doc_id/stage", [:post], :task_state, :writer, :write},
    {"/tasks/:doc_id/stamp", [:post], :task_state, :writer, :write},
    {"/tasks/claim", [:post], :task_claim, :writer, :write},
    {"/tasks/edges", [:delete, :post], :task_links, :writer, :write},
    {"/tickets", [:post], :ticket_message, :ticket_key, :write},
    {"/tickets/:id/answer", [:post], :resolve_ticket, :writer, :write},
    {"/tickets/:id/attachments", [:post], :ticket_attachment, :ticket_key, :write},
    {"/tickets/:id/close", [:post], :resolve_ticket, :writer, :write},
    {"/tickets/:id/messages", [:post], :ticket_message, :ticket_key, :write},
    {"/tickets/keys", [:post], :ticket_key, :admin, :write},
    {"/tickets/keys/:id", [:delete], :ticket_key, :admin, :write},
    {"/tickets/keys/:id/pause", [:post], :ticket_key, :admin, :write},
    {"/tickets/keys/:id/rotate", [:post], :ticket_key, :admin, :write},
    {"/tickets/keys/:id/unpause", [:post], :ticket_key, :admin, :write},

    # Accounts, sessions and credentials.
    {Web.InvitationPageController, [:accept, :decline], :invitation, :invitee, :write},
    {Web.InvitationController, [:accept, :decline], :invitation, :user, :write},
    {Web.SessionController, ~w(create delete account mfa magic_submit)a, :browser_session,
     :browser, :write},
    {Web.SessionController, ~w(reset_submit confirm_submit reset_request magic_request)a,
     :account_recovery, :browser, :write},
    {Web.StudioTokenController, [:create], :studio_token, :workspace_admin, :write},
    {Web.LoginTicketController, [:create], :login_ticket, :bearer, :write},
    {Web.LoginTicketController, [:exchange], :login_session, :ticket_holder, :write},
    {Web.LoginLinkController, [:create], :login_link, :platform_operator, :write},
    {Web.CloudUserController, [:deprovision], :deprovision_user, :platform_operator, :write},
    {Web.AppTokenController, ~w(create create_member delete delete_by_id)a, :app_token, :admin,
     :write},
    {Web.AppTokenController, [:delete_current], :revoke_self, :bearer, :write},
    {Web.AuthController, ~w(register verify_email request_reset reset request_magic_link)a,
     :account_registration_or_recovery, :public, :write},
    {Web.AuthController, [:login, :magic_login], :login_session, :public, :write},
    {Web.AuthController, ~w(logout create_token revoke_session)a, :user_credentials, :user,
     :write},
    {Web.AuthController, ~w(erase change_password update_display_name)a, :account, :user, :write},
    {Web.AuthController, ~w(mfa_enroll mfa_verify mfa_step_up mfa_disable)a, :mfa, :user, :write},
    {Web.SsoRoutingController, [:route], :lookup_identity_provider, :public, :read},
    {Web.OidcController, [:exchange], :login_session, :oidc, :write},
    {Web.SamlController, [:acs, :slo], :saml_session, :saml, :write},
    {Web.AppPairingController, [:start, :collect], :app_pairing, :public, :write},
    {Web.WebauthnController, [:login_challenge, :login], :passkey_login, :public, :write},
    {Web.WebauthnController, ~w(register_challenge register step_up_challenge step_up delete)a,
     :passkey, :user, :write},
    {Web.ScimUsersController, ~w(create replace update delete)a, :provision_user, :scim, :write},
    {Web.ScimGroupsController, ~w(create replace update delete)a, :provision_group, :scim,
     :write},
    {Web.AccessRequestController, [:create, :withdraw], :access_request, :principal, :write},
    {Web.AccessController, [:claim], :claim_grant, :principal, :write},
    {Web.AccessController, [:mint], :issue_grant, :grantor, :write},
    {Web.AccessController, [:revoke], :revoke_grant, :grantor_or_admin, :write},
    {Web.ShareController, ~w(create delete publish_media mint_token revoke_token)a, :share,
     :admin_and_target_workspace_admin, :write},
    {Web.ShareLinkController, [:mint, :revoke], :share_link, :admin, :write},
    {Web.PreviewLinkController, [:mint, :revoke], :preview_link, :writer, :write},
    {Web.PreviewTokenController, [:mint, :revoke], :preview_token, :admin, :write},
    {Web.TokenController, [:create], :issue_token, :workspace_admin, :write},
    {Web.ElevatedTokenController, [:create], :elevate_token, :workspace_admin, :write},

    # Workspaces, settings and operations.
    {Web.WorkspaceController, [:create, :create_project], :provision_tenant, :writer, :write},
    {Web.WorkspaceController, [:delete, :archive, :restore], :workspace_lifecycle,
     :workspace_admin, :write},
    {Web.WorkspaceController, [:import], :workspace_import, :platform_operator, :write},
    {Web.WorkspaceAccessRequestController, [:approve, :deny_request], :membership_request,
     :workspace_admin, :write},
    {Web.WorkspaceLocaleController, [:update, :update_time_zone], :locale, :workspace_admin,
     :write},
    {Web.MemberController, ~w(create update delete cancel_invitation revoke_token rotate_token)a,
     :membership, :workspace_admin, :write},
    {Web.DatasetController, [:delete, :empty], :dataset_removal, :workspace_admin, :write},
    {Web.SchemaController, [:upsert, :delete], :schema, :admin, :write},
    {Web.DerivedController, [:recompute], :derived_recompute, :admin, :write},
    {Web.WebhookController, ~w(create rotate reenable update delete)a, :webhook, :admin, :write},
    {Web.WebhookController, [:replay, :test_send], :webhook_delivery, :admin, :write},
    {Web.PluginSettingsController, [:update, :delete], :plugin_settings, :platform_operator,
     :write},
    {Web.SecretController, [:update, :delete], :secret, :admin, :write},
    {Web.FleetSupportTokenController, [:create, :delete], :support_token, :admin, :write},
    {Web.UserPrefController, [:update, :patch, :delete], :preference, :member, :write},
    {Web.PlaygroundController, [:provision], :playground, :platform_operator, :write},
    {Web.StatusController, [:create_incident, :resolve_incident], :incident, :platform_operator,
     :write},
    {Web.SelfUpdateController, [:trigger, :rollback], :deployment, :platform_operator, :write},
    {Web.SiteDeployController, [:trigger], :site_deployment, :platform_operator, :write},
    {Web.DeployController, [:retire_sse], :retire_streams, :local, :write},
    {Web.WorkspaceReinstateController, [:create], :reinstate_workspace, :platform_operator,
     :write},
    {Web.TokenSeatRestoreController, [:create], :restore_seat, :platform_operator, :write},
    {Web.MediaSha1BackfillController, [:create], :media_backfill, :platform_operator, :write},
    {Web.OrgSsoController, ~w(create attach_workspace set_auth_methods create_oidc update_oidc
      rotate_secret delete_oidc add_domain verify_domain)a, :organization_sso, :platform_operator,
     :write},
    {Web.WriteAdmissionController, [:hold, :reopen, :recover], :write_admission,
     :platform_operator, :write},
    {Web.CycleFleetController,
     ~w(open seal create_assignment create_result quarantine promote rollback)a, :cycle_ledger,
     :writer, :write},
    {Web.CycleFleetController,
     ~w(admit_open_release_gate stage_release_paper activate_release_gate)a, :release_gate,
     :writer, :write},

    # Search, media, presence and chat.
    {Web.SearchController, [:search_interaction, :correction], :search_feedback, :reader, :write},
    {Web.SearchController, [:reindex], :reindex, :bearer, :write},
    {Web.SearchController,
     ~w(update_search_settings create_search_synonym promote_search_synonym delete_search_synonym)a,
     :search_configuration, :admin, :write},
    {Web.V1.MediaController,
     ~w(update_search_settings create_search_synonym promote_search_synonym delete_search_synonym)a,
     :media_search_configuration, :admin, :write},
    {Web.V1.MediaController, [:search_interaction], :media_feedback, :reader, :write},
    {Web.MediaController, [:put_blob], :store_blob, :workspace_admin, :write},
    {Web.MediaController, [:upload, :delete], :media_asset, :writer, :write},
    {Web.V1.MediaController, ~w(upload update delete checkout undo_checkout)a, :media_asset,
     :writer, :write},
    {Web.V1.MediaController, [:delete_many], :delete_media_batch, :writer, :write},
    {Web.V1.MediaProcessingController, [:callback], :media_processing, :processor, :write},
    {Web.V1.MediaCollectionsController, ~w(create share revoke_share add_member remove_member)a,
     :media_collection, :writer, :write},
    {Web.ViewsController, [:record], :view_counter, :reader_or_share, :write},
    {Web.PresenceController, [:focus, :leave], :presence, :member, :write},
    {Web.ChatController,
     ~w(create update create_message interrupt approval answer archive unarchive)a, :chat_session,
     :chat_user, :write},
    {Web.ChatAttachmentController, [:create], :chat_attachment, :chat_user, :write},
    {Web.ChatTokenController, [:create], :chat_token, :workspace_admin, :write},
    {Web.ChatHostController, [:create_enrollment, :replace_enrollment, :revoke], :host_enrollment,
     :chat_host_admin, :write},
    {Web.ChatHostController, [:enroll], :register_host, :enrollment_holder, :write},
    {Web.ChatHostController, ~w(heartbeat rotate event status report_state)a, :host_state,
     :registered_host, :write}
  ]

  @policies for {handler, operations, effect, role, mode} <- @rules,
                operation <- operations,
                into: %{},
                do: {{handler, operation}, {effect, role, mode}}

  def path, do: Path.expand("../../priv/security/write_routes.json", __DIR__)

  def generate do
    plugins = Discovery.manifest_index()
    mounts = plugin_mounts(plugins)

    classified =
      for %{verb: verb} = route <- Phoenix.Router.routes(Router), verb in @verbs do
        classify(route, mounts)
      end

    {keys, routes} = Enum.unzip(classified)
    stale = Map.keys(@policies) -- keys
    if stale != [], do: raise("unused write route policies: #{inspect(stale)}")

    # Phoenix already expands plugin_routes/1. A stale compiled router must
    # not conceal a new or changed registration.
    compiled =
      for row <- routes,
          inspect(PluginRouteGuard) in row.pipelines,
          do: {row.method, row.path, row.controller, row.action}

    registered = Map.keys(mounts)

    if Enum.sort(compiled) != Enum.sort(registered) do
      raise "plugin routes differ from router: unmounted #{inspect(registered -- compiled)}, " <>
              "unregistered #{inspect(compiled -- registered)}"
    end

    routes = Enum.sort_by(routes, &{&1.path, &1.method})
    {actions, worker} = WriteRoutesInventory.discover!(plugins)
    %{routes: routes, actions: plugin_actions(actions), workers: [worker(worker)]}
  end

  defp classify(%{verb: verb, path: path, plug: controller, plug_opts: action}, mounts) do
    method = method(verb)

    # __routes__/0 omits the pipeline. Match the template itself and verify
    # the selected handler so a shadowed route cannot borrow another's role.
    %{route: ^path, plug: ^controller, plug_opts: ^action, pipe_through: pipes} =
      Phoenix.Router.route_info(Router, method, path, "localhost")

    plugin = Map.get(mounts, {method, path, inspect(controller), action}, %{})
    key = if plugin == %{}, do: {controller, action}, else: {plugin.plugin_route, verb}

    {effect, role, mode} = lookup!(key, method, path)

    role =
      cond do
        :require_platform_operator in pipes -> :platform_operator
        :scoped_mutate in pipes and role == :writer -> :writer_or_docs_share_edit
        :scoped_save in pipes and role == :writer -> :writer_or_docs_share_edit
        :scoped_media_mutate in pipes -> :writer_or_media_share_edit
        :require_write in pipes and controller == Web.PreviewTokenController -> :writer
        :scoped_admin in pipes or :scoped_seat_admin in pipes -> :workspace_admin
        true -> role
      end

    row =
      %{
        method: method,
        path: path,
        controller: inspect(controller),
        action: action,
        pipelines: Enum.map(pipes, &inspect_pipeline/1)
      }
      |> Map.merge(plugin)
      |> Map.merge(policy(effect, role, mode))

    {key, row}
  end

  @doc false
  def lookup!(key, method, path) do
    Map.get_lazy(@policies, key, fn ->
      raise "unclassified #{method} #{path} (#{inspect(key)})"
    end)
  end

  defp inspect_pipeline(pipe), do: String.trim_leading(to_string(pipe), "Elixir.")
  defp method(verb), do: verb |> to_string() |> String.upcase()

  # Walk the same manifests as the router at compile time. A runtime plugin
  # whitelist must never remove a mounted route from this inventory.
  defp plugin_mounts(plugins) do
    for %{name: name, module: mod} <- plugins,
        scope <- PluginRouteGuard.scopes(),
        spec <- mod.register_routes(%{phase: :compile, scope: scope}),
        {verb, path, plug, action, auth} = PluginRouteGuard.route_key(spec),
        verb in @verbs,
        scope == auth or (scope == :public and auth == :none),
        prefix <- prefixes(scope),
        into: %{} do
      {{method(verb), prefix <> path, inspect(plug), action},
       %{plugin: name, auth: auth, plugin_route: path}}
    end
  end

  defp prefixes(scope) when scope in [:admin, :public], do: ["/studio", @project <> "/studio"]
  defp prefixes(:ops), do: ["/admin", @project <> "/admin"]

  defp prefixes(scope) when scope in [:api, :token],
    do: ["/v1/plugins", @project <> "/v1/plugins"]

  defp prefixes(scope) when scope in [:public_api, :github_webhook, :ingest], do: ["/v1/plugins"]

  defp prefixes(scope)
       when scope in [:token_root, :session_token_root, :ticket_key, :ingest_root],
       do: ["/v1"]

  defp prefixes(:scoped_api_root), do: [@project <> "/v1"]
  defp prefixes(:shared_root), do: [@project]
  defp prefixes(scope) when scope in [:public_root, :browser_root], do: [""]

  # POST .../actions/:name dispatches these extra effects through one route.
  defp plugin_actions(actions) do
    for {name, action, effect} <- actions do
      Map.merge(%{plugin: name, action: action}, policy(effect, :workspace_admin, :write))
    end
    |> Enum.sort_by(&{&1.plugin, &1.action})
  end

  defp worker(mod) do
    Map.merge(
      %{worker: inspect(mod), action: :perform},
      policy(:publish_scheduled_draft, :scheduling_principal, :write)
    )
  end

  defp policy(effect, role, mode) when mode in [:read, :write, :revision] do
    %{writes: mode != :read, effect: effect, role: role, revision_required: mode == :revision}
  end

  # Keep each entry on one line so an alias or permission change has a local diff.
  def encode(manifest) do
    sections =
      for key <- [:routes, :actions, :workers] do
        rows =
          Enum.map_join(Map.fetch!(manifest, key), ",\n", fn row ->
            ordered = row |> Enum.sort() |> Jason.OrderedObject.new()
            "    " <> Jason.encode!(ordered)
          end)

        ~s(  "#{key}": [\n#{rows}\n  ])
      end

    "{\n" <> Enum.join(sections, ",\n") <> "\n}\n"
  end
end
