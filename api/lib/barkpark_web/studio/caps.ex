defmodule BarkparkWeb.Studio.Caps do
  @moduledoc """
  Capability map + server-side event deny-gate for the Studio LiveView
  (airdrop-grants `ag-studio-capability-hide`).

  ## The `@caps` map

  `derive/1` computes read, propose, write, publish and admin for the mounted
  desk scope, from TWO arms unioned:

    * **membership** — `Tenancy.Auth`'s own decision for each principal the
      socket carries (`api_token` and/or `current_user`), MADE by
      `Tenancy.Auth.seat_capabilities/3` off ONE membership row loaded per
      principal and reused for `:read`/`:write`/`:admin` (pds-w43 — three
      byte-identical `Repo.one`s collapsed to one); nil-safe (no principal ⇒
      that arm is false). This module composes no authorization decision of its
      own: it unions the chokepoint's answer with the grant arm, nothing more
      (arpss-w10-bl-collapse-the-caps-fork-into-tenancy-auth).
    * **grants** — each ACTIVE access-grant admitting the desk via
      `Access.admits_desk?(grant, action, desk)`. Grants are RELOADED FRESH
      (`Access.list_active_grants_for_grantee/1`, active-filtered in-query) on
      every `derive/1`, so a grant that expired mid-session drops its cap the
      next time the gate reads it — no stale mount-time assign.

  ## `admin` — WORKSPACE-SCOPED SEAT AUTHORITY (arpss-w10, charter D22)

  `admin` is deliberately NEVER grant-conferred. NOT because `Access` cannot
  mint it — it CAN: `Barkpark.Access.Grant`'s `@capabilities` is
  `~w(read write admin)` and `POST /v1/access` passes client `capabilities`
  straight through (`@mint_fields` in `AccessController`); only the Studio
  airdrop PICKER restricts itself to read/write. The rule is a DELIBERATE
  refusal at this gate: a grant confers working access, not tenant control, so
  `derive/1` never unions a grant into the `admin` arm. (Corrected 2026-08-19:
  the previous sentence, "`Access` only ever mints read/write", was FALSE.)

  Both admin answers — `derive/1`'s `admin` key and `admin?/1` — spell the same
  predicate: **`role_permits?(membership_role, ws_id, :admin)`**, i.e. the seat
  the principal holds IN THIS WORKSPACE, for BOTH principal kinds. For a USER
  that is what it always was. For an API TOKEN it is new: an `admin`-permissioned
  token must ALSO hold an admin-conferring membership ROLE here. That closes the
  barkpark-23yi/fsko shape at the Studio surface — a global-admin token added to
  workspace B as a plain `member` is NOT a Studio admin of B — and it is the
  reason a NIL / unresolved workspace now DENIES admin (the seat rule has no
  workspace to read there). That last point OVERTURNS this module's former
  claim that the token arm "still answers on a socket whose workspace is
  unresolved"; it costs nothing reachable, because `:scoped_studio` always
  mounts a resolved `%Workspace{}` and the flat `/studio/*` chrome routes never
  derive caps at all. It does NOT close `task-46e7d44068e7185e`, which is about
  a nil `workspace_id` COLUMN, not a nil argument.

  The predicate is NEITHER canonical verbatim, and that is the ruling, not an
  accident — and since the collapse it is spelled ONCE, inside
  `Tenancy.Auth.seat_capabilities/3`, rather than twice here.
  `Tenancy.Auth.authorize/3`'s token arm is `member? AND permits?`,
  which leaves the barkpark-23yi cell ADMITTING. `Tenancy.Auth.workspace_admin?/2`
  is a literal `~w(owner admin)` NAME list, which DENIES a legitimate custom role
  carrying `action: "admin"`. The declared, enforced divergences from each are
  the parity table's job:
  `test/barkpark_web/live/studio/caps_authorization_parity_test.exs`.

  This arm is NOT "exactly `StudioChrome.admin?/2`" — that claim was FALSE
  twice over (the function is `defp`, and its user arm authorizes against
  `Tenancy.get_default_workspace()`, not the mounted workspace). The chrome
  divergence is filed as
  `arpss-w10-bl-studiochrome-admin-default-workspace-scoping`.

  ## The deny-gate (`attach/1`) — hidden ≠ denied

  Hiding an affordance is cosmetic; the SERVER gate is the enforcement. The gate
  attaches on EVERY StudioLive socket (in `StudioLive.mount`), classifies each
  event, and HALTs a forged event whose required cap the caller lacks —
  **default-DENY**: an unclassified event requires `admin` (fails closed),
  never passes. Caps are RE-DERIVED server-side inside the gate so mid-session
  grant expiry denies immediately.

  Tiers (`classify/1`):

    * `:none` — safe nav / read / local-UI events (explicit allowlist).
    * `:read` — held-cap-gated share flows (the airdrop sheet; the handler +
      `Access.mint/2` re-check no-escalation).
    * `:write` — draft edits and other mutations that do not require publish or
      admin authority, including
      `access-revoke` (the Access panel's one-click revoke; `Access.revoke/2`
      re-authorizes grantor-or-admin server-side regardless of this gate).
    * `:publish` — publish, unpublish, schedule and Desk comment writes. A
      read seat can use the schema's `readerWrites` exceptions.
    * `:admin` — share / item-share (tenant-control) events, plus STRUCTURAL
      mutation: `schema_action` + its two confirm-modal steps, and
      `bulk-publish` / `bulk-unpublish` (RULED admin-tier,
      `arpss-schema-action-write-tier-ruling`).
    * `:deny` — the DEFAULT for any event not in a set above → require `admin`.

  Enforcement per tier:

    * `:admin` / `:deny` — enforced on ALL sockets: `caps.admin` required.
    * `:write` — a write-capable socket passes. Otherwise a RESTRICTED socket
      (share-read / grant grade) is denied AND a socket carrying a read-only
      PRINCIPAL (api_token and/or current_user) is denied — closing the hole
      where a read-only API-token member rode the `not restricted?`
      short-circuit. Only a principal-less socket falls through, i.e. the
      intentionally-open anonymous public-demo posture. Grant expiry truth
      still comes from the fresh `derive/1`.
    * `:none` / `:read` — pass.

  The per-handler `caps.admin` re-check in `Handlers.Shares`/`Handlers.ItemShare`
  stays as defense-in-depth (`admin?/1`).
  """

  import Phoenix.LiveView, only: [attach_hook: 4, put_flash: 3]
  import Ecto.Query, only: [from: 2]

  use Gettext, backend: BarkparkWeb.Gettext

  require Logger

  alias Barkpark.Access
  alias Barkpark.Accounts.User
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.ReaderWrites
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.CommentsPanel
  alias BarkparkWeb.Studio.Desk.DocStatus
  alias BarkparkWeb.Studio.Desk.FieldComments
  alias BarkparkWeb.Studio.DeskLive
  alias BarkparkWeb.Studio.StudioLive.LeftPost

  # ── event classification (default-DENY: unclassified ⇒ :deny) ───────────────

  # Safe: navigation, read, and purely-local UI toggles. No capability required.
  #
  # `airdrop-suggest` IS DISPOSITIONED HERE, NOT OVERLOOKED
  # (`arpss-w10-bl-member-only-predicate-drift-pairs`). It drives the airdrop
  # recipient typeahead, and its companions `airdrop-open` / `airdrop-create`
  # sit one set below on `:read` — so classifying it `:none` looks like a gap.
  # It stays, for two reasons and with the residual exposure stated:
  #
  #   * MOVING IT TO `:read` WOULD CHANGE NOTHING. `gate/3` answers `{:cont, _}`
  #     for `:none` and `:read` with the SAME clause; only `:write` (which a
  #     principal-LESS socket still passes) and `:admin`/`:deny` deny. A
  #     tier bump to `:read` here would be a no-op that reads like a fix.
  #   * WHAT IT ACTUALLY EXPOSES IS NARROWER THAN "account enumeration".
  #     `Handlers.Airdrop.airdrop_suggest/2` calls
  #     `Accounts.search_by_email_prefix/3` joined on MEMBERSHIP of the socket's
  #     `current_workspace` — it can never reach an account outside that one
  #     workspace's roster. An empty prefix returns `[]` (no roster dump), LIKE
  #     metacharacters are escaped, and the result is capped at 8.
  #
  # ACCEPTED RESIDUAL: an anonymous public-demo socket, whose
  # `current_workspace` is the seeded Default, can prefix-probe the member
  # emails OF THAT WORKSPACE, 8 per probe. Accepted because the public-demo
  # posture is intentionally open and the seeded Default roster is not secret.
  # The remedy IF that posture ever changes is NOT a tier bump but a
  # capability check in the handler itself (`Caps.derive(socket).read`), which
  # is the only place in this path that can tell an anonymous socket apart.
  # `select-view` (Gyldendal parity E10) is the same shape as `search` and
  # `backlinks-refresh` above it: a UI event whose only effect
  # is a SCOPED read through `Content.list_documents/3`, filtered to the open
  # document's own id. It reads no capability the socket does not already hold
  # to see the document it is standing on, and it writes nothing. `view-more`
  # reads the next page of that same list.
  #
  # `select-sort` (task-fa57815041bead3d) picks a named sort for one desk
  # list: socket state only, then the same scoped list read the pane already
  # makes. It writes nothing.
  #
  # `desk-search` / `desk-search-clear` (Gyldendal parity E8) sit beside
  # `search` below for the same reason: the only effect is a
  # SCOPED read, through `Query.search_documents_across_types/4`, which carries
  # the tenant, owner, grant and schema-visibility guards of the typeless batch
  # read and refuses a caller with no workspace outright. Clearing writes
  # nothing at all.
  #
  # `desk-scope-load` / `desk-scope-go` are the desk
  # navbar's switcher (`Desk.ScopeSwitch`), the `scope-menu-*` / `scope-open`
  # pair's twins: they list the principal's own membership places and go to
  # one after the same reachability gate, and they write nothing.
  @desk_comment_reads ~w(desk-comments-status desk-comments-focus desk-comment-delete-cancel)
  @safe_events ~w(
    select select-group select-desk select-pane expand-pane desk-leave-stay desk-leave-go studio-leave
    switch-workspace switch-project switch-dataset toggle-create
    scope-menu-toggle scope-menu-close scope-menu-ws scope-menu-proj scope-open
    desk-scope-load desk-scope-go
    jump-to-user show-profile preview-profile close-profile
    toggle-content-preview toggle-diff toggle-category editor-set-mode
    width-bucket
    search reload-remote-doc
    select-view view-more
    desk-search desk-search-clear desk-list-more select-sort
    warm desk-focus desk-search-more desk-search-open desk-inspect desk-edit-retry desk-leave
    bulk-unpublish-close desk-tasks-toggle vision-listen-start vision-listen-stop
    vision-saved-current vision-saved-search vision-saved-load vision-saved-loaded
    vision-saved-load-unavailable vision-saved-rename vision-saved-rename-cancel
    show-history close-history cancel-restore-revision close-delete close-discard
    close-publish-review close-unpublish-guard close-confirm-modal object-dialog-close
    open-secondary-picker close-secondary-picker secondary-search
    select-secondary close-secondary view-graph node-clicked
    sidebar-toggle-panel sidebar-toggle-section
    backlinks-refresh open-backlink paper-wikilink-search paper-tag-search
    task-preview-refresh paper-valueref-inspect valueref-writeback-close
    paper-toggle-edit bulk-clear shares-close item-share-close
    airdrop-close airdrop-suggest
    access-open access-close desk-schedule-close
  ) ++ @desk_comment_reads

  # Held-capability share flows — the handler + Access.mint/2 re-check
  # no-escalation, so the gate only requires the caller be able to read here.
  # `paper-selection` (task-c522237b9f37de21) writes nothing persisted: it puts
  # the caret of someone who can read the open paper into this socket's own
  # presence meta, for the other sessions on that paper to draw.
  # `desk-item-copy` writes nothing either: it answers the browser with an
  # item of the open document's array, read from this socket's own editor
  # buffer (`Handlers.ArrayItems.copy/2`), for the clipboard. So do
  # `desk-doc-copy` (`Desk.DocClip`) and `desk-field-copy` (`Desk.FieldActions`);
  # each rechecks the live viewer in its own handler and catches store outages
  # cleanly without crashing the LiveView.
  # `desk-presence-field` is the desk's `paper-selection` for a form: the
  # path of the field this socket's user has focused, put into its own
  # presence meta (`LiveRefresh.put_field/2`), for the others' who-is-here.
  @read_events ~w(airdrop-open airdrop-create paper-selection desk-item-copy desk-doc-copy
                  desk-field-copy desk-presence-field)

  # Admin (tenant-control): the network-shares panel + per-item share popover,
  # plus STRUCTURAL mutation — schema-declared doc actions and bulk
  # publish/unpublish (arpss-schema-action-write-tier-ruling, RULED admin-tier
  # 2026-09-02). `schema_action` only OPENS the confirm modal, but the two
  # confirm steps are the SAME operation continued: `confirm-modal-dryrun`
  # dispatches the action with `:dryrun` and `confirm-modal-real` with `:real`,
  # so classifying the opener :admin and the steps :write would gate the
  # mutation one tier too low at the step that performs it.
  # Publish-side writes (task-348a4fbe24feede6): they change what readers see,
  # so on top of `:write` the seat must not be draft-only (`contributor`).
  # Same gate, one more question; see `gate/3`.
  # `paper-save-master` publishes the new master on save (task-a6307f0d04cf513d).
  # The desk's Schedule publish (`Desk.SchedulePublish`): its dialog and the
  # schedule are publish-side, as Publish; cancelling one is a write.
  # A comment's reply, edit, delete and reaction (`Desk.CommentActions`) are
  # comment writes as a post is: the same seat and `readerWrites` questions,
  # per comment, and the handler checks the author under the row lock.
  # Its delete question (`desk-comment-delete-ask`) is gated as the delete it
  # asks about; closing it (`desk-comment-delete-cancel`) writes nothing.
  @desk_comment_mutations ~w(desk-comment-post desk-comment-state desk-comment-reply
                             desk-comment-edit desk-comment-delete desk-comment-delete-ask
                             desk-comment-react)
  @document_publish_events ~w(publish unpublish confirm-unpublish paper-publish paper-save-master
                             desk-schedule-open desk-schedule-publish discard-draft confirm-discard)
  @publish_events @document_publish_events ++ @desk_comment_mutations
  @document_delete_events ~w(delete-doc confirm-delete)

  @admin_events ~w(
    shares-open shares-add shares-remove
    item-share-open item-share-create item-share-revoke
    schema_action confirm-modal-dryrun confirm-modal-real
    bulk-select bulk-publish bulk-unpublish
  )

  # Mutations — every event that writes persisted state. Everything NOT listed
  # in a set above ALSO falls here-or-stricter via the :deny default, so a new
  # unclassified event fails closed (require admin) until explicitly classified.
  @write_events ~w(
    create-workspace create-project new-document save slug-generate autosave
    array_op
    restore-revision ask-restore-revision confirm-restore-revision save-profile
    duplicate-doc toggle-doc-checkbox desk-doc-paste desk-undo
    paper-edit-block paper-block-autosave sidebar-slug-change
    paper-op paper-ops paper-history-step field-block-ops valueref-accept-baseline paper-add-block
    paper-materialize-slot paper-slash-insert paper-add-property
    paper-unbind-property paper-delete-block paper-move-block
    paper-move-block-to paper-callout-fold valueref-writeback-confirm
    access-revoke desk-schedule-cancel
    pt-block-open pt-block-insert object-dialog-change object-dialog-array-op object-dialog-save
    pt-def-open pt-def-insert pt-inline-open pt-inline-insert object-dialog-remove
    sidebar-description-change sidebar-label-add
    paper-insert-master paper-detach-master paper-pin-master
    desk-field-paste desk-field-revert desk-discard-seen
    vision-saved-save vision-saved-title vision-saved-update vision-saved-delete
  ) ++ @document_delete_events

  @doc """
  Classify a Studio `phx` event into its required-capability tier. DEFAULT-DENY:
  any event not in an explicit set returns `:deny` (⇒ require admin). The
  comprehensiveness test asserts every live `handle_event` head classifies to a
  known tier (never `:deny`), so a new ungated privileged event trips CI.
  """
  @spec classify(String.t()) :: :none | :read | :write | :publish | :admin | :deny
  def classify(event) when is_binary(event) do
    cond do
      event in @safe_events -> :none
      event in @read_events -> :read
      event in @publish_events -> :publish
      event in @admin_events -> :admin
      event in @write_events -> :write
      true -> :deny
    end
  end

  def classify(_), do: :deny

  @doc "Classifies an event on the mounted surface."
  def classify(event, %{view: DeskLive}), do: classify(event)

  def classify(event, _socket)
      when event in @desk_comment_reads or event in @desk_comment_mutations,
      do: :deny

  def classify(event, _socket), do: classify(event)

  # ── capability derivation ───────────────────────────────────────────────────

  @doc """
  Compute `%{read, write, admin}` for the socket's mounted desk. Grants are
  reloaded fresh (expiry-truth). Safe when the workspace/desk is unresolved.

  ## ONE membership load, ONE role resolution, three actions (pds-w43, PDS-D634)

  This function used to ask `Tenancy.Auth.authorize/3` three times per
  principal — `:read`, `:write`, and `admin?/1`'s `:admin` — and each of those
  issues its own BYTE-IDENTICAL `Tenancy.Auth.membership/2` `Repo.one`. On the
  autosave path `derive/1` runs TWICE per event (the socket gate, then
  `Shared.Paper.write_denied?/1`), so a debounced keystroke cost 8 round-trips.
  The membership row is now loaded ONCE per principal and the three decisions
  are read off it — by `Tenancy.Auth.seat_capabilities/3`, which is the module
  that OWNS the decision (arpss-w10-bl-collapse-the-caps-fork-into-tenancy-auth;
  this function used to recompose it here from `permits?/2` and
  `role_permits?/3`).

  BUILT-IN ROLE ONLY (relabelled arpss-w10). The collapse figures are true for
  owner/admin/member and for nothing else: a USER-principal derive is 2 queries
  (was 4), an API-TOKEN one is 2 (was 2), and the EVENT path 4. On a CUSTOM
  role the same USER derive costs 3 — 1 membership `Repo.one` + 1 `db_actions`
  `Repo.all` + 1 grant `Repo.all` — and the EVENT path 6, not 4. Those two
  custom-role figures were 5 and 10 until the collapse: pds-w43 collapsed the
  MEMBERSHIP load and never touched the ROLE resolution, which `derive/1` then
  performed THREE times per user principal (`:read`, `:write`, and `admin_from`
  → `account_admin_from`), each one a separate `role_permits?/3`. The role
  action set is now resolved ONCE per user principal inside
  `seat_capabilities/3` and all three columns are read off it.
  `Tenancy.Auth.role_permits?/3`'s resolver costs ZERO queries for a built-in
  name (`granted_actions/2` answers from the compiled-in `@builtin_role_actions`
  map before `db_actions/2` runs) and ONE `Repo.all` for a custom one — so the
  built-in rows are unmoved and only the custom rows fall.

  THE API-TOKEN ROW READS "2 (was 2)" ON PURPOSE, 2026-09-07
  (task-02925b8af783e517). pds-w43 took it 2 -> 1 by collapsing the membership
  loads; principal freshness has now taken it back 1 -> 2 by adding the
  per-derive `%ApiToken{}` reload (`fresh_api_token/1`), so the figure has
  returned to where it started by a DIFFERENT route. The "(was 2)" is the
  pre-pds-w43 history and is left standing rather than rewritten, because the
  cost test rebuilds this sentence from `@builtin_token_q` and the honest reading
  is "one membership + one principal reload". The extra query buys the property
  that a token revoked, expired or downgraded in the DB denies within ONE EVENT
  instead of one MOUNT; it is the token-principal twin of the grant `Repo.all`
  named below. No USER row and neither EVENT row moved — they carry no token.

  Every number above is ASSERTED row-by-row in
  `test/barkpark_web/live/studio/pds_w43_caps_derive_cost_test.exs`, and that
  file re-reads THIS @doc via `Code.fetch_docs/1` so the prose and the
  assertions cannot drift apart again.

  What did NOT change: the grant `Repo.all` (`active_grants/1`) is still
  UNCONDITIONAL and still per-`derive/1` — it is the load that buys mid-session
  expiry truth, and there is deliberately NO TTL memo across ops. The decision
  logic is `Tenancy.Auth`'s own — and since the collapse it is not merely
  BORROWED from that module but MADE there, by `seat_capabilities/3`, off the
  same row `authorize/3` would have loaded.

  ## WHAT PDS-D634 ACTUALLY AUTHORISED (corrected 2026-08-19, arpss-w10)

  This docstring used to end "…so the answer is byte-identical — only the
  round-trips are gone", citing pds-w43 / PDS-D634. D634 authorises the
  PERFORMANCE claim ONLY: three byte-identical membership `Repo.one`s collapsed
  to one. It never asserted DECISION equivalence with `authorize/3`, and until
  arpss-w10 nothing verified it — a phantom warrant on an authorization path.

  The `:read` and `:write` columns ARE equivalent to `authorize/3`, by shared
  code (`permits?/2` and the one role resolver) over the same row. The `:admin`
  column is NOT, deliberately (see the module doc's seat-authority section). Both
  statements are now ENFORCED cell-by-cell, with a DECLARED verdict per cell, by
  `test/barkpark_web/live/studio/caps_authorization_parity_test.exs` — not
  asserted in prose.
  """
  @type capabilities :: %{
          read: boolean,
          propose: boolean,
          write: boolean,
          publish: boolean,
          admin: boolean
        }
  @spec derive(Phoenix.LiveView.Socket.t()) :: capabilities()
  def derive(socket), do: derive_from_assigns(socket.assigns)

  @doc """
  `derive/1` over a bare ASSIGNS MAP — pds-w42.

  `derive/1` never read anything off the socket but `socket.assigns`, so this is
  the same oracle with the same queries; splitting it out is what lets a caller
  that holds ASSIGNS and no socket ask it. Two such callers exist and both are
  authorization sites the socket-level `gate/3` cannot reach:

    * the `SheetGrid` capability PROP at its `StudioLive` callsite, which used
      to read the `:caps` ASSIGN — a MOUNT-TIME SNAPSHOT that
      `StudioLive.refresh_caps/1` only ever re-stamps on GRANT events, so a
      membership deleted or a role downgraded mid-session left it `true`;
    * the component's own write seam, which re-asks this at the instant it
      authorizes (`grep -n 'refresh_write_capable' lib/barkpark_web/live/studio/sheet_grid.ex`).

  WHAT IS FRESH HERE — ALL THREE INPUTS, SINCE 2026-09-07. The MEMBERSHIP row
  and the GRANT set are re-read from the DB on every call, so a revoked
  membership, a downgraded ROLE and an expired grant all deny on the next call.
  The API-TOKEN PRINCIPAL is now re-read too (`fresh_api_token/1`,
  task-02925b8af783e517): the `%ApiToken{}` the session plug captured at mount is
  used only as an ID, and the row behind it is reloaded through
  `Auth.verify_token/1`'s own liveness predicate (`kind == "api"`, not revoked,
  not expired) before any seat is computed from it. So a token downgraded to
  `["read"]`, revoked, disabled or expired in the DB denies on the NEXT EVENT,
  not on the next mount.

  This paragraph used to end "That is a SECOND staleness this function does not
  close and must not be read as closing — see the pds-w42 PR body." It was true
  when written and is not any more; the follow-up it named is the change that
  closed it. The pds-w42 arm that asserted the gap OPEN was rewritten in place
  to assert the denial (`pds_w42_caps_live_derive_test.exs`), and the
  anonymous-escalation hazard the fix had to dodge — a revoked token must not
  fall through to the principal-LESS public-demo posture — is written up at
  `fresh_api_token/1` and asserted in `caps_principal_freshness_test.exs`.
  """
  @spec derive_from_assigns(map()) :: capabilities()
  def derive_from_assigns(assigns) when is_map(assigns) do
    assigns |> authorization_snapshot() |> elem(0)
  end

  @doc """
  Like `derive_from_assigns/1`, also returning the `{principal, membership}`
  snapshot loaded for this decision so callers such as `ViewerClamp.viewer/1`
  can build a consistent `CallerContext` from the same seat read without a
  second membership query (avoiding a TOCTOU mismatch during live seat
  promotion/demotion).
  """
  @spec derive_with_memberships(map()) :: {map(), [{term(), map() | nil}]}
  def derive_with_memberships(assigns) when is_map(assigns) do
    {caps, seats, _grants} = authorization_snapshot(assigns)
    {caps, Enum.map(seats, &elem(&1, 0))}
  end

  @doc "The Desk viewer's memberships and publish affordance from one seat read."
  def desk_viewer_seats(assigns) do
    {caps, seats, _grants} = authorization_snapshot(assigns)
    actor = Map.take(assigns[:api_token] || assigns[:current_user] || %{}, [:__struct__, :id])

    publish? =
      write_capable?(assigns, caps) and
        Enum.any?(seats, fn {{principal, _}, seat} ->
          seat.publish and Map.take(principal, [:__struct__, :id]) == actor
        end)

    {caps, Enum.map(seats, &elem(&1, 0)), publish?}
  end

  defp authorization_snapshot(assigns) do
    ws = Map.get(assigns, :current_workspace)
    ws_id = ws && Map.get(ws, :id)

    # GATED ON A RESOLVED WORKSPACE, and that is not an optimisation — it is
    # the "an unresolved workspace costs NOTHING" guarantee both cost
    # instruments assert (`caps_authorization_parity_test.exs`'s nil-workspace
    # GUARD caught the ungated first draft at 1.0 q/op). The gate is the SAME
    # `is_binary(ws_id)` shape guard `load_memberships/2` carries, and it loses
    # no denial: with a non-binary ws_id that function returns `[]`, so every
    # seat is empty and the caps map is all-false whatever this list holds.
    principals =
      if is_binary(ws_id) do
        Enum.reject(
          [fresh_api_token(Map.get(assigns, :api_token)), Map.get(assigns, :current_user)],
          &is_nil/1
        )
      else
        []
      end

    # Desk admits workspace seats. Classic Studio has its own grant gates.
    desk = unless assigns[:desk_seat_only?], do: desk_scope(assigns)
    grants = if is_map(desk), do: active_grants(assigns), else: []

    # ONE load per principal, ONE decision per principal, made by the chokepoint
    # that owns it. `seat_capabilities/3` reads :read/:write/:admin off the row
    # this module already holds — no recomposition here, and no second query.
    #
    # THIS IS THE PAIRING THAT MUST NOT SLIP, and it is why
    # `seat_capabilities/3` binds `principal_type`/`principal_id` in its clause
    # heads. `principals` is a LIST — a token AND a user on a dual-principal
    # socket — and `load_memberships/2` returns `{principal, membership}` already
    # zipped. Nothing here can currently hand it a crossed pair, and that is the
    # point: if a future edit to this loop (a `Enum.zip/2` over two separately
    # built lists, a reorder, a filter applied to one side only) ever paired MY
    # row with YOUR principal, the function would answer off the WRONG SEAT —
    # silently. No raise, no red, no log, because both halves are individually
    # well-formed. The binding in the callee turns that slip into an all-false
    # catch-all instead of an escalation.
    #
    # So the guard on the other end is deliberate and is NOT dead code, even
    # though nothing reaches it today (`grep -rn seat_capabilities api/lib` on
    # the pre-#16586 tree: zero callers; this loop is the first). Deleting it
    # because "nothing produces a crossed pair" removes the only thing that
    # makes that still true. Added on lead-studio-10's review.
    seats =
      for {principal, membership} = pair <- load_memberships(principals, ws_id),
          do: {pair, Tenancy.Auth.seat_capabilities(principal, membership, ws_id)}

    member = fn action -> Enum.any?(seats, fn {_, seat} -> seat[action] end) end

    granted = fn action ->
      is_map(desk) and Enum.any?(grants, &(Access.admits_desk?(&1, action, desk) == true))
    end

    caps = %{
      read: member.(:read) or granted.(:read),
      propose: member.(:propose),
      write: member.(:write) or granted.(:write),
      publish: member.(:publish),
      # NEVER unioned with `granted` — a grant confers working access, not
      # tenant control (see the module doc's seat-authority section).
      admin: member.(:admin)
    }

    {caps, seats, grants}
  end

  @doc """
  THE `:write` TIER, DERIVED FRESH — `write_capable?(assigns, derive_from_assigns(assigns))`
  in one call, so a caller cannot accidentally pair the one owner of the rule
  with a stale caps map. Same predicate, same order (`write_capable?/2`'s
  docstring is the contract); only the caps map's provenance differs.
  """
  @spec write_capable_now?(map()) :: boolean
  def write_capable_now?(assigns) when is_map(assigns),
    do: write_capable?(assigns, derive_from_assigns(assigns))

  @doc """
  Resolve the credential and caller context for a write from the same
  snapshot used to authorize it. Prefer the requested principal type when
  both seats can write. A grant-backed write acts as the account holding it.
  """
  @spec resolve_write_actor(map(), module()) :: {:ok, map()} | :error
  def resolve_write_actor(assigns, preferred) do
    {caps, seats, grants} = authorization_snapshot(assigns)

    if write_capable?(assigns, caps) do
      writers = Enum.filter(seats, fn {_, seat} -> seat.write end)

      writer =
        Enum.find(writers, fn {{principal, _}, _} -> is_struct(principal, preferred) end) ||
          List.first(writers)

      {:ok, write_actor(writer, assigns[:current_user], grants)}
    else
      :error
    end
  end

  defp write_actor({{%ApiToken{} = token, _}, seat}, _user, _grants) do
    ctx = %{CallerContext.from_token(token) | is_admin: seat.admin}
    %{api_token: token, caller_context: ctx}
  end

  defp write_actor({{%User{} = user, membership}, seat}, _user, grants) do
    ctx =
      CallerContext.from_user(user.id,
        roles: [membership.role],
        is_admin: seat.admin,
        grants: grants
      )

    %{current_user: user, caller_context: ctx}
  end

  defp write_actor(nil, %User{} = user, grants),
    do: %{current_user: user, caller_context: CallerContext.from_user(user.id, grants: grants)}

  defp write_actor(nil, _user, _grants), do: %{}

  # ── principal freshness (task-02925b8af783e517, 2026-09-07) ─────────────────
  #
  # THE STALENESS THIS CLOSES. `socket.assigns.api_token` is the `%ApiToken{}`
  # the session plug captured AT MOUNT (`BarkparkWeb.LiveAuth.on_mount
  # (:fetch_api_token)` — an `on_mount` hook and nothing else; there is NO
  # `handle_event` hook re-verifying the bearer, VERIFIED 2026-09-07 by reading
  # live_auth.ex, so `Auth.verify_token/1`'s revoked/expired WHERE clause runs
  # exactly ONCE per socket lifetime). Every capability decision then read
  # `permissions` off THAT struct, so a token downgraded to `["read"]`, revoked,
  # disabled or EXPIRED in the database kept writing through an already-mounted
  # Studio socket until it reconnected. Measured and asserted OPEN in
  # `pds_w42_caps_live_derive_test.exs` before this change.
  #
  # THE MECHANISM: re-read the row, per derive, through the SAME predicate
  # `Auth.verify_token/1` uses — `kind == "api"`, `revoked_at IS NULL`,
  # `expires_at IS NULL OR expires_at > now`. `nil` means "no longer a valid
  # bearer", by identity with the door that let it in. It is spelled here by id
  # rather than by hash because the socket holds the loaded struct, not the raw
  # bearer; the WHERE clause is otherwise the same one, and the `kind` filter is
  # kept so a token flipped to a low-trust `"ticket"` mid-session stops
  # authorizing here too.
  #
  # EXPIRY IS THEREFORE COVERED, and it was NOT before: the row said "may or may
  # not be covered — verify, do not assume". It was not.
  #
  # ── THE ANONYMOUS-ESCALATION TRAP, AND WHY THIS SHAPE AVOIDS IT ─────────────
  #
  # `write_capable?/2` ends `… has_principal?(assigns) -> false; true -> true`.
  # A principal-LESS socket is the intentionally-open anonymous public-demo
  # posture and PASSES. So the naive revoke handling — nil the `:api_token`
  # ASSIGN, or drop the principal where `has_principal?/1` can see it — would
  # turn a REVOKED token into the OPEN posture: an ESCALATION, dressed as a
  # denial, and criterion 2's wording ("denied the same way") would not catch it.
  #
  # This function is therefore deliberately NOT a socket/assigns rewrite. It is
  # a read-only lens applied INSIDE `derive_from_assigns/1`'s local `principals`
  # list. `assigns[:api_token]` is never touched, so `has_principal?/1` and
  # `restricted?/1` — which both read the ASSIGNS map, not this list — still see
  # a principal-BEARING socket. A revoked token thus contributes NO seat (caps
  # `write: false`) and still trips the `has_principal?` arm, landing on `false`
  # rather than on the fall-through `true`. Asserted directly, both halves, by
  # `caps_principal_freshness_test.exs`.
  #
  # NIL-SAFE BY THE SAME CONSTRUCTION: `Enum.reject(…, &is_nil/1)` already
  # removed a nil `:api_token` before this change; a revoked token now takes the
  # identical path, so no clause anywhere downstream ever sees a nil principal
  # and there is no new `FunctionClauseError` surface (criterion 2's crash arm).
  #
  # COST: +1 `Repo.one` per derive on a socket that carries an api_token AND a
  # resolved workspace, and ZERO otherwise — no token principal (the `_other`
  # clause never touches the Repo) and no workspace (the caller gates on
  # `is_binary(ws_id)`). `@builtin_token_q` 1 -> 2 in the pds-w43 instrument. The USER rows,
  # both EVENT rows and both `role_permits?/3` rows are UNMOVED — they carry no
  # token principal. Deliberately no TTL memo: a bounded-staleness cache is the
  # same defect with a shorter fuse, and the grant `Repo.all` two lines up
  # already established that per-derive freshness is the price this module pays.
  @doc """
  The mount-time `%ApiToken{}` read again: the row as it is now, or `nil` when
  it is revoked, expired or gone. The same read `derive_from_assigns/1` makes,
  for a gate outside this module that must not decide on the mount-time bytes.
  """
  @spec fresh_api_token(term()) :: ApiToken.t() | nil
  def fresh_api_token(%ApiToken{id: id}) when is_binary(id) do
    case Repo.uuid_or_nil(id) do
      nil ->
        nil

      uuid ->
        Repo.one(from(t in ApiToken.active_query(), where: t.id == ^uuid))
    end
  end

  def fresh_api_token(_other), do: nil

  # ONE `Repo.one` per principal, handed to `Tenancy.Auth.seat_capabilities/3`
  # for the whole :read/:write/:admin decision. (The ROLE resolution behind it
  # used to run three times per user principal; it now runs once, inside that
  # arity — see `derive/1`'s @doc.) Returns `[{principal, membership_or_nil}]`.
  #
  # WHAT THE GUARD ON THIS CLAUSE ACTUALLY IS: `is_binary(ws_id)`, a SHAPE
  # guard. This comment used to read "Mirrors `authorize/3`'s own totality",
  # which asserted a property inherited rather than proved — `authorize/3`'s
  # catch-all is itself a SHAPE catch-all, so mirroring it buys shape, not
  # totality. Corrected arpss-w10 / task-cd491bf64265ba6b.
  #
  # WHAT IS TRUE. A nil or otherwise non-binary `ws_id` falls to the `[]`
  # clause below and never reaches the DB; so does any principal
  # `loadable_principal?/1` rejects. A non-UUID BINARY ws_id ("", "not-a-uuid")
  # DOES pass `is_binary/1` and DOES reach `Tenancy.Auth.membership/2` — and it
  # DENIES rather than raising, but that guarantee belongs to the CHOKEPOINT,
  # not to this clause: `Tenancy.Auth.membership/3` runs both the principal id
  # and the workspace id through `Barkpark.Repo.uuid_or_nil/1` (the
  # uuid-guarded-fetch canonical) and answers `nil` on a cast failure, so no
  # malformed id is ever bound to a `:binary_id` column and no
  # `Ecto.Query.CastError` is ever raised on this path. A nil membership then
  # denies at `Tenancy.Auth.seat_capabilities/3`'s catch-all. If that chokepoint
  # guard is ever removed, THIS clause offers no second line of defence.
  # Pinned end-to-end by
  # `test/barkpark_web/live/studio/caps_non_uuid_workspace_denies_test.exs`.
  defp load_memberships(principals, ws_id) when is_binary(ws_id) do
    for principal <- principals, loadable_principal?(principal) do
      {principal, Tenancy.Auth.membership(principal, ws_id)}
    end
  end

  defp load_memberships(_principals, _ws_id), do: []

  defp loadable_principal?(%Barkpark.Auth.ApiToken{id: id}) when is_binary(id), do: true
  defp loadable_principal?(%Barkpark.Accounts.User{id: id}) when is_binary(id), do: true
  defp loadable_principal?(_other), do: false

  @doc """
  Fresh admin predicate — WORKSPACE-SCOPED SEAT AUTHORITY on the mounted
  workspace, for both principal kinds (see the module doc, arpss-w10 / D22):
  an `admin`-permissioned api_token whose MEMBERSHIP ROLE here confers `:admin`,
  OR an account whose membership role confers `:admin`. Grants never confer
  admin. The shares/item-share handlers re-check with this — note that is a
  second call to THIS oracle, not an independent one, so this function and
  `derive/1`'s `admin` key are a FORKED PAIR and must move together. Since the
  collapse they can only move together: both spell the seat through the SAME
  `Tenancy.Auth.seat_capabilities/3`, and the only difference left is WHERE the
  membership row comes from — `derive/1` already holds one, this function loads
  one. The `forked_pair` axis of the parity table still asserts they agree,
  cell by cell; it is now a shared-code agreement rather than a coincidence.

  COST (restated 2026-09-07, task-02925b8af783e517): the token arm holds no
  pre-loaded row, so it loads one — and since principal freshness it loads TWO,
  the `%ApiToken{}` reload plus the membership. 0 → 2 queries on an
  `admin`-permissioned token socket with a BUILT-IN role, 0 → 3 with a CUSTOM
  role (the resolver reads `role_permissions` for a non-built-in name). A
  read-only token stays at 0.0: `Tenancy.Auth.permits?(token, :admin)` on the
  MOUNT-TIME struct is still the FIRST conjunct and short-circuits before any
  load — kept deliberately, and sound because that conjunct can only deny more
  than the fresh answer (see the clause comment below). `derive/1`'s token row
  moved 1.0 → 2.0 q/op for the same reload; its USER and EVENT rows are unmoved
  (pds-w43 cost instrument, plus the token rows in
  `caps_authorization_parity_test.exs`).
  """
  @spec admin?(Phoenix.LiveView.Socket.t()) :: boolean
  def admin?(socket), do: admin_seat?(socket.assigns)

  @doc """
  `admin?/1` for an assigns map that is not on a socket: a conn's assigns
  with `:current_workspace` set to the workspace in question. The landing
  redirects use it to ask "would the desk admit this caller?" with the same
  answer the desk's mount gate gives (`BarkparkWeb.Studio.DeskDefault`).
  """
  @spec admin_seat?(map()) :: boolean
  def admin_seat?(assigns) when is_map(assigns) do
    ws = assigns[:current_workspace]
    ws_id = ws && Map.get(ws, :id)

    token_admin_seat?(assigns[:api_token], ws_id) or
      account_admin_seat?(assigns[:current_user], ws_id)
  end

  # The token arm of `admin?/1`. Unlike `derive/1` this one holds no loaded row,
  # so it must ask for one — but only AFTER `permits?(token, :admin)` has said
  # the token could possibly be admin, so a read-only token still costs ZERO
  # queries. That pre-filter is not a second decision: it is the SAME conjunct
  # `seat_capabilities/3` evaluates first, asked early so the load can be
  # skipped, and it can only ever DENY more. A token with a non-binary id, or an
  # unresolved workspace, denies WITHOUT touching the Repo.
  # PRINCIPAL FRESHNESS HERE TOO (task-02925b8af783e517, 2026-09-07). This
  # module's own docs call `derive/1`'s `admin` key and this function a FORKED
  # PAIR that "must move together", and the parity table asserts they agree cell
  # by cell — so making `derive/1` fresh and leaving this one on mount-time bytes
  # would fork them on exactly the axis the fix is about. Both arms of the
  # conjunction below now read the RELOADED row.
  #
  # THE PRE-FILTER STAYS ON THE MOUNT-TIME STRUCT, AND THAT IS SOUND. The
  # `permits?/2` conjunct runs first, against the stale struct, purely so a
  # read-only token still costs ZERO queries (the parity table's 0.0 row). It can
  # only ever DENY MORE than the fresh answer would: if the stale struct lacks
  # `admin`, the token either never had it (deny is correct) or was UPGRADED
  # mid-session, which this module has never honoured without a remount and which
  # is the safe direction. If the stale struct HAS `admin`, nothing is concluded
  # from it — the reload below is what decides, and a revoked or downgraded token
  # dies there. So the cheap arm is a deny-only filter, never a grant.
  defp token_admin_seat?(%ApiToken{id: id} = token, ws_id)
       when is_binary(id) and is_binary(ws_id) do
    with true <- Tenancy.Auth.permits?(token, :admin),
         %ApiToken{} = fresh <- fresh_api_token(token) do
      Tenancy.Auth.permits?(fresh, :admin) and
        Tenancy.Auth.seat_capabilities(fresh, Tenancy.Auth.membership(fresh, ws_id), ws_id).admin
    else
      _ -> false
    end
  end

  defp token_admin_seat?(_token, _ws_id), do: false

  # The account arm. Was `Tenancy.Auth.authorize(user, ws_id, :admin) == :ok`,
  # which is the SAME answer by shared code (a user's grant IS the membership
  # role) at the SAME cost of one `Repo.one`; it is spelled through
  # `seat_capabilities/3` so that both admin answers in this module, and both
  # arms of this one, read the seat through ONE arity. A nil / non-binary id or
  # an unresolved workspace denies without touching the Repo.
  defp account_admin_seat?(%Barkpark.Accounts.User{id: id} = user, ws_id)
       when is_binary(id) and is_binary(ws_id) do
    membership = Tenancy.Auth.membership(user, ws_id)
    Tenancy.Auth.seat_capabilities(user, membership, ws_id).admin
  end

  defp account_admin_seat?(_user, _ws_id), do: false

  # Grants are bound to a grantee USER; only a current_user can hold any. Fresh,
  # active-filtered load — the source of mid-session expiry truth.
  defp active_grants(assigns) do
    case Map.get(assigns, :current_user) do
      %{id: uid} when is_binary(uid) -> Access.list_active_grants_for_grantee(uid)
      _ -> []
    end
  end

  # (workspace, project, dataset) granularity — the desk a grant is validated
  # against by `Access.admits_desk?/3`. nil when the workspace is unresolved.
  defp desk_scope(assigns) do
    ws = Map.get(assigns, :current_workspace)
    ws_id = ws && Map.get(ws, :id)

    if is_binary(ws_id) do
      proj = Map.get(assigns, :current_project)
      dataset = Map.get(assigns, :dataset)
      base = %{workspace_id: ws_id, project_id: proj && Map.get(proj, :id)}
      if is_binary(dataset), do: Map.put(base, :dataset, dataset), else: base
    end
  end

  # ── the deny-gate ───────────────────────────────────────────────────────────

  @doc """
  Attach the capability deny-gate to a Studio socket. Idempotent (a live patch
  re-mount would raise on a duplicate hook name — guarded). Attach once in
  `StudioLive.mount` so it covers every grade.
  """
  def attach(socket) do
    if socket.assigns[:caps_gate?] do
      socket
    else
      socket
      |> Phoenix.Component.assign(:caps_gate?, true)
      |> attach_hook(:studio_caps_gate, :handle_event, &gate/3)
    end
  end

  defp gate(event, params, socket) do
    case classify(event, socket) do
      tier when tier in [:none, :read] ->
        {:cont, socket}

      # :write enforcement. A write-capable socket always passes. Otherwise:
      #   * a RESTRICTED socket (share-read / grant / caller_context grade) is
      #     denied — unchanged from before;
      #   * a socket that carries a PRINCIPAL (api_token and/or current_user)
      #     but lacks write is now ALSO denied — this closes the hole where a
      #     read-only API-token MEMBER (or read-only user member) rode the
      #     non-restricted short-circuit;
      #   * only a principal-LESS socket falls through to pass, i.e. the
      #     intentionally-open anonymous public-demo posture (an anonymous
      #     non-demo socket never reaches a write event un-restricted).
      :write ->
        caps = derive(socket)

        cond do
          write_capable?(socket.assigns, caps) ->
            if published_delete_refused?(event, socket.assigns),
              do:
                {:halt, deny_publish(event, socket)} |> clear_refused_publish(:published_delete),
              else: {:cont, socket}

          reader_write_allowed?(event, params, socket.assigns, caps) ->
            {:cont, socket}

          true ->
            {:halt, deny(event, socket)} |> clear_refused_publish(event)
        end

      :publish ->
        event
        |> gate_publish(params, socket, derive(socket))
        |> clear_refused_publish(event)

      # :admin and :deny (default) both require admin, enforced on ALL sockets.
      _admin_or_deny ->
        if derive(socket).admin do
          {:cont, socket}
        else
          {:halt, deny(event, socket)}
        end
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning(
        "studio caps gate: #{event} refused, the store failed: #{Exception.message(error)}"
      )

      {:halt, deny_store_unavailable(event, socket)} |> clear_refused_publish(event)

    error in [Ecto.QueryError] ->
      if event in ["bulk-publish", "bulk-unpublish"] or
           (socket.view == DeskLive and event in @publish_events) do
        Logger.warning(
          "studio caps gate: #{event} refused, the store failed: #{Exception.message(error)}"
        )

        {:halt, deny_store_unavailable(event, socket)} |> clear_refused_publish(event)
      else
        reraise error, __STACKTRACE__
      end
  end

  defp clear_refused_publish({:halt, %{view: DeskLive} = socket}, event)
       when event in @document_publish_events or event == :published_delete,
       do: {:halt, DeskLive.set_publish_access(socket, false)}

  defp clear_refused_publish({:halt, %{view: DeskLive, assigns: assigns}} = result, event)
       when event in @document_delete_events do
    if DocStatus.state(assigns).published?,
      do: clear_refused_publish(result, :published_delete),
      else: result
  end

  defp clear_refused_publish(result, _event), do: result

  defp gate_publish(event, params, socket, caps) when event in @desk_comment_mutations do
    access = desk_comment_access(socket.assigns, caps)
    action = desk_comment_action(event, params)

    cond do
      access == :draft_only ->
        {:halt, deny_publish(event, socket)}

      desk_comment_allowed?(access, action) ->
        socket =
          if event == "desk-comment-state",
            do:
              Phoenix.Component.assign(
                socket,
                :desk_comment_state_mode,
                comment_state_mode(access)
              ),
            else: socket

        {:cont, socket}

      true ->
        {:halt, deny(event, socket)}
    end
  end

  defp gate_publish(event, params, socket, caps) do
    assigns = socket.assigns

    cond do
      not write_capable?(assigns, caps) and
          not reader_write_allowed?(event, params, assigns, caps) ->
        {:halt, deny(event, socket)}

      publish_refused?(assigns) ->
        {:halt, deny_publish(event, socket)}

      true ->
        {:cont, socket}
    end
  end

  defp comment_state_mode(:write), do: :write
  defp comment_state_mode({:reader, _, _, _}), do: :reader

  defp desk_comment_action("desk-comment-post", _params), do: :post
  defp desk_comment_action("desk-comment-reply", _params), do: :post
  defp desk_comment_action("desk-comment-state", %{"id" => id}), do: {:state, id}
  defp desk_comment_action("desk-comment-edit", %{"comment" => id}), do: {:edit, id}
  defp desk_comment_action("desk-comment-delete", %{"id" => id}), do: {:delete, id}
  defp desk_comment_action("desk-comment-delete-ask", %{"id" => id}), do: {:delete, id}
  defp desk_comment_action("desk-comment-react", %{"id" => id}), do: {:react, id}
  defp desk_comment_action(_event, _params), do: nil

  defp published_delete_refused?(
         event,
         %{editor_doc: %{doc_id: id, type: type}, dataset: dataset} = assigns
       )
       when event in @document_delete_events do
    publish_refused?(assigns) and
      match?(
        {:ok, _},
        Content.get_document(
          Content.published_id(id),
          type,
          dataset,
          ScopeHelpers.scope_opts_from_assigns(assigns)
        )
      )
  end

  defp published_delete_refused?(_event, _assigns), do: false

  @doc "The mounted Desk seat's authority over the comment type."
  def desk_comment_access(%{editing: {dataset, _, _}} = assigns, caps) do
    write? = write_capable?(assigns, caps)
    reader? = caps[:read] == true and has_principal?(assigns) and not restricted?(assigns)

    cond do
      tasks_token?(assigns) -> :none
      not write? and not reader? -> :none
      publish_refused?(assigns) -> :draft_only
      write? -> :write
      true -> desk_reader_comment_access(assigns, dataset)
    end
  end

  def desk_comment_access(_assigns, _caps), do: :none

  defp desk_reader_comment_access(assigns, dataset) do
    opts = ScopeHelpers.scope_opts_from_assigns(assigns)
    type = FieldComments.type_name()

    case ReaderWrites.reader_writes(type, dataset, opts) do
      {:ok, policy} -> {:reader, policy, dataset, opts}
      {:error, _} -> :none
    end
  end

  @doc """
  Whether the Desk seat may post, change a thread's state, edit a comment or
  react to it. A read seat edits what `readerWrites` lets it patch (its own
  comments, by the server's record) and deletes nothing, as the mutate API.
  Who the author is, the handler asks (`Desk.CommentActions`).
  """
  def desk_comment_allowed?(:write, _action), do: true
  def desk_comment_allowed?({:reader, policy, _, _}, :post), do: policy["create"] == true

  def desk_comment_allowed?({:reader, policy, dataset, opts}, {:state, id}) when is_binary(id) do
    "state" in (policy["patchFields"] || []) or
      ReaderWrites.studio_patch_allowed?(
        opts[:caller_context],
        FieldComments.type_name(),
        id,
        ["state"],
        dataset,
        opts
      )
  end

  def desk_comment_allowed?({:reader, _policy, dataset, opts}, {:edit, id}) when is_binary(id),
    do: reader_patch?(opts, id, ~w(message mentions editedAt), dataset)

  def desk_comment_allowed?({:reader, _policy, dataset, opts}, {:react, id}) when is_binary(id),
    do: reader_patch?(opts, id, ["reactions"], dataset)

  def desk_comment_allowed?(_access, _action), do: false

  defp reader_patch?(opts, id, fields, dataset),
    do:
      ReaderWrites.studio_patch_allowed?(
        opts[:caller_context],
        FieldComments.type_name(),
        id,
        fields,
        dataset,
        opts
      )

  defp deny_store_unavailable(event, socket)
       when event in ["bulk-publish", "bulk-unpublish"] do
    if Map.has_key?(socket.assigns, :desk_bulk) do
      BarkparkWeb.Studio.Desk.Bulk.store_unavailable(socket, event)
    else
      deny_unavailable(event, socket)
    end
  end

  defp deny_store_unavailable(event, socket), do: deny_unavailable(event, socket)

  defp deny(event, %{view: DeskLive} = socket),
    do: refusal_notice(event, socket, gettext("You don't have access to do that."))

  defp deny(_event, socket), do: put_flash(socket, :error, "You don't have access to do that.")

  defp deny_unavailable(event, %{view: DeskLive} = socket),
    do:
      refusal_notice(
        event,
        socket,
        pgettext("desk access", "Could not verify access right now. Retry in a moment.")
      )

  defp deny_unavailable(_event, socket),
    do:
      put_flash(
        socket,
        :error,
        Gettext.gettext(
          BarkparkWeb.Gettext,
          "Could not verify access right now. Retry in a moment."
        )
      )

  defp deny_publish(event, socket),
    do:
      refusal_notice(
        event,
        socket,
        gettext(
          "Your role can edit drafts but cannot publish, unpublish or delete published documents. Ask a workspace admin."
        )
      )

  @doc "Shows the reason a Studio event was refused."
  def refusal_notice(event, %{view: DeskLive} = socket, message)
      when event in @desk_comment_mutations,
      do: CommentsPanel.warning(socket, message)

  def refusal_notice(_event, socket, message), do: put_flash(socket, :error, message)

  @doc """
  True when the socket acts through a draft-only seat (`contributor`) in its
  mounted workspace: the publish-side events are refused for it. The same
  predicate `Content.Lifecycle` asks on the server
  (`Tenancy.Auth.publish_refused?/2`), over the socket's caller context.
  """
  @spec publish_refused?(map()) :: boolean
  def publish_refused?(assigns) when is_map(assigns) do
    ws_id =
      case Map.get(assigns, :current_workspace) do
        %{id: id} when is_binary(id) -> id
        _ -> nil
      end

    is_binary(ws_id) and
      Tenancy.Auth.publish_refused?(
        Barkpark.Content.CallerContext.from_conn(%{assigns: assigns}),
        ws_id
      )
  end

  @doc "Whether the render should withhold publish actions."
  def publish_affordance_refused?(%{desk_seat_only?: true} = assigns),
    do: assigns[:desk_publish?] != true or assigns[:viewer_recheck_pending] == true

  def publish_affordance_refused?(assigns), do: publish_refused?(assigns)

  @doc """
  The READ-seat exception to the `:write` tier (task-97702b326b8bfd6d): a
  seat that may read but not write may still make the writes a schema opens
  to readers (`readerWrites`), decided by `Barkpark.Content.ReaderWrites`, the
  same rules the mutate API applies. Only for a member socket carrying a
  principal; a share, grant or principal-less socket never gets it.

  `autosave` and `save` are edits of the open document (the fields that
  change), `publish` publishes its draft. Every other write event stays
  refused for a read seat.
  """
  @spec reader_write_allowed?(String.t(), map(), map()) :: boolean
  def reader_write_allowed?(event, params, assigns),
    do: reader_write_allowed?(event, params, assigns, nil)

  defp reader_write_allowed?(event, params, assigns, caps)
       when event in ~w(autosave save publish) and is_map(assigns) do
    with false <- assigns[:desk_seat_only?] == true,
         false <- tasks_token?(assigns),
         false <- readonly_posture?(assigns),
         false <- restricted?(assigns),
         true <- has_principal?(assigns),
         %{read: true} <- caps || derive_from_assigns(assigns),
         type when is_binary(type) <- Map.get(assigns, :editor_type),
         %{doc_id: doc_id} when is_binary(doc_id) <- Map.get(assigns, :editor_doc),
         dataset when is_binary(dataset) <- Map.get(assigns, :dataset),
         %{id: ws_id} when is_binary(ws_id) <- Map.get(assigns, :current_workspace) do
      ctx = Barkpark.Content.CallerContext.from_conn(%{assigns: assigns})

      opts = [
        workspace_id: ws_id,
        project_id: assigns |> Map.get(:current_project) |> project_id()
      ]

      case event do
        "publish" ->
          Barkpark.Content.ReaderWrites.studio_publish_allowed?(ctx, type, doc_id, dataset, opts)

        _edit ->
          Barkpark.Content.ReaderWrites.studio_patch_allowed?(
            ctx,
            type,
            doc_id,
            edited_fields(event, LeftPost.params(params), assigns),
            dataset,
            opts
          )
      end
    else
      _ -> false
    end
  end

  defp reader_write_allowed?(_event, _params, _assigns, _caps), do: false

  defp project_id(%{id: id}) when is_binary(id), do: id
  defp project_id(_), do: nil

  # The top-level fields an edit event changes against the open form. A
  # value the form already holds is not a change; anything not a plain map
  # counts every key it names.
  defp edited_fields(event, %{"doc" => doc}, assigns)
       when event in ~w(autosave save) and is_map(doc),
       do: changed_keys(doc, Map.get(assigns, :editor_form) || %{})

  defp edited_fields("save", _params, assigns) do
    form = Map.get(assigns, :editor_form) || %{}
    stored = stored_form(Map.get(assigns, :editor_doc))
    changed_keys(form, stored)
  end

  defp edited_fields(_event, _params, _assigns), do: ["*"]

  defp stored_form(%{content: content, title: title}) when is_map(content),
    do: Map.put(content, "title", title)

  defp stored_form(_doc), do: %{}

  defp changed_keys(new, old) do
    for {k, v} <- new, Map.get(old, k) != v, do: k
  end

  @doc """
  THE `:admin` AFFORDANCE PREDICATE — the ONE function a render site asks
  "may this seat see an admin-tier door?".

  It takes the ALREADY-DERIVED caps map (the `:caps` assign, stamped by
  `StudioLive.refresh_caps/1` from `derive/1`) and reads its `:admin` key. It
  derives NOTHING: there is exactly one place in the system that decides
  workspace-scoped seat authority (`derive/1` / `admin?/1`, both spelling the
  seat through `Tenancy.Auth.seat_capabilities/3`), and this function's whole
  job is to keep render sites from growing a SECOND one.

  WHY IT EXISTS RATHER THAN `@caps.admin` INLINE. `schema_action` and
  `bulk-publish` / `bulk-unpublish` are `:admin`-tier in `classify/1`, so the
  gate refuses them for a write-tier member — but the editor rendered their
  buttons to everyone, advertising a door already decided against
  (task-ea341f86571c5981). The fix threads THIS answer to the two components as
  an `admin?` attr. A role or tier comparison written at the button would
  re-derive authorization at the render site, which is how duplicate predicates
  accumulate.

  HIDDEN IS NOT DENIED. This is cosmetic honesty layered ON TOP of the
  server-side halt in `gate/3`, never a replacement for it: a forged
  `schema_action` from a write-tier member is still halted by the gate whatever
  this returns.

  Fails CLOSED: a missing/false/non-boolean `:admin`, or a non-map, is `false`.
  """
  @spec admin_affordance?(any()) :: boolean
  def admin_affordance?(caps) when is_map(caps), do: Map.get(caps, :admin) == true
  def admin_affordance?(_), do: false

  @doc """
  THE `:write` TIER, AND THE ONLY COPY OF IT. Takes an assigns MAP plus an
  already-derived caps map, so both enforcement points read one rule:

    * the socket-level `gate/3` above, which passes `derive(socket)` — fresh,
      so mid-session grant expiry denies immediately;
    * a LiveComponent CALLSITE, which passes the render-time `@caps`. A
      `phx-target`ed event carries a component cid and LiveView runs the
      COMPONENT socket's lifecycle for it, so `gate/3` is structurally
      unreachable there and the capability must travel in as a prop
      (`grep -n 'read_only=' lib/barkpark_web/live/studio/studio_live/components.ex`).

  Order is load-bearing, TOP DOWN: a READ-ONLY POSTURE (`share_access: :read`
  or `readonly_gate?: true`) is denied FIRST — before `caps.write` gets a vote
  — because `derive/1` never reads posture, so a share-read socket holding a
  write GRANT otherwise short-circuited past its own restriction (pds-w43,
  PDS-D635). Then: write-capable passes; a RESTRICTED socket (grant grade /
  caller_context) does not; a socket carrying a PRINCIPAL that lacks write does
  not — that is the read-only api_token / read-only member hole; only a
  principal-LESS socket falls through, i.e. the intentionally-open anonymous
  public-demo posture. Forking this predicate is how the two points drift.
  """
  @spec write_capable?(map(), map()) :: boolean
  def write_capable?(assigns, caps) when is_map(assigns) and is_map(caps) do
    cond do
      readonly_posture?(assigns) -> false
      Map.get(caps, :write) == true -> true
      assigns[:desk_seat_only?] -> false
      restricted?(assigns) -> false
      has_principal?(assigns) -> false
      true -> true
    end
  end

  @doc """
  THE PER-TARGET NARROWING, AND THE ONLY COPY OF IT — is this write of
  `type`/`doc_id`, on this desk, outside EVERY grant in `grants`?

  The TARGET-aware companion to `write_capable?/2`: that predicate answers the
  TIER ("may this socket write at all"), this one answers the LEAF ("may it
  write THIS doc"). Every hook-invisible write seam must ask both.

  Two surfaces ask it, and they ask THIS copy:

    * `Shared.Paper.grant_target_denied?/3` — the paper pane's `handle_info`
      doors (`paper_pane_op/2`, `do_autosave/2`, the lifecycle save arm);
    * `Shared.sheet_grant_target_denied?/1` — the SheetGrid component route,
      which a `phx-target`ed event reaches without ever passing `gate/3`.

  Previously each surface RESTATED the ladder over `Access.validate/3` (pds-w41
  bolted a second copy on because the first was `defp` here-not-there). Two
  copies of an authorization ladder is exactly the drift this moduledoc warns
  about everywhere else, so the ladder was hoisted here whole:
  `grant_graded?/1`, the containment walk, and the broad→narrow target
  derivation.

  ## IT TAKES THE GRANT LIST; IT NEVER LOADS ONE

  That is the ONE deliberate difference between the two surfaces, and it is
  preserved by being pushed OUT of this function into its argument:

    * the PAPER path runs in `handle_info` and passes a FRESH,
      active-filtered load (`Access.list_active_grants_for_grantee/1`), so a
      grant REVOKED mid-session stops admitting on the very next op;
    * the SHEET path runs in RENDER, where a `Repo` round trip per parent
      render is prohibited, and passes the grants CAPTURED in
      `caller_context`. Expiry truth reaches that surface through
      `write_capable_now?/1` instead; a revocation leaves its captured set
      stale-WIDE for the render-time affordance, which costs a denied write at
      the seam and never a persisted one.

  A unified owner that CHOSE a load strategy would either put a query in render
  or make the paper door stale. It chooses neither.

  Inert (`false`, no walk) unless `grant_graded?/1`. FAIL-CLOSED on an
  unresolvable target (no workspace / project / dataset / type / doc_id) for a
  socket that IS grant-graded, matching `LiveScope.write_target/3`'s
  `:error -> halt`.
  """
  # @canonical capability:studio-grant-write-target-gate aka:grant_target_denied?,sheet_grant_target_denied?,grant_admits_target?,grant_admits_sheet?,write_target_scope,sheet_write_target
  @spec grant_target_denied?(map(), list(), term(), term()) :: boolean
  def grant_target_denied?(assigns, grants, type, doc_id)
      when is_map(assigns) and is_list(grants) do
    grant_graded?(assigns) and not grant_admits_target?(assigns, grants, type, doc_id)
  end

  @doc """
  The two assigns that mean "this socket's write descends from a GRANT":
  `LiveScope.assign_grant_scope/2` sets `caller_context`, and
  `attach_write_gate/2` sets `write_gate?`. The same pair `restricted?/1` reads,
  named separately because the per-target arm must be INERT — not merely
  false-by-luck — for a membership-derived socket.
  """
  @spec grant_graded?(map()) :: boolean
  def grant_graded?(assigns) when is_map(assigns) do
    not is_nil(Map.get(assigns, :caller_context)) or Map.get(assigns, :write_gate?) == true
  end

  @doc """
  A doc's `{type, doc_id}` leaf, read TOTALLY.

  A pane doc is a `%Content.Document{}` on the live path but a bare map in the
  unit fixtures, so `doc.type` would raise a `KeyError` on a shape that has
  always been legal at these callsites. A missing key yields `nil`, which
  `grant_target_denied?/4` treats as an unresolvable target — fail-closed for a
  grant-graded socket, inert for every other one.
  """
  @spec doc_leaf(term()) :: {term(), term()}
  def doc_leaf(doc) when is_map(doc), do: {Map.get(doc, :type), Map.get(doc, :doc_id)}
  def doc_leaf(_doc), do: {nil, nil}

  # `Access.validate/3` — the SAME containment ladder `attach_write_gate/2`'s
  # `write_target_permitted?/4` walks, so every route answers a target
  # identically. Deliberately NOT `Access.admits_desk?/3`: that helper is
  # desk-granular, and doc-granular escalation is the mechanism this closes.
  defp grant_admits_target?(assigns, grants, type, doc_id) do
    case write_target_scope(assigns, type, doc_id) do
      %{} = target -> Enum.any?(grants, &(Access.validate(&1, :write, target) == :ok))
      nil -> false
    end
  end

  # The desk levels come from the MOUNT and the leaf levels from the DOC being
  # written — the same broad→narrow ladder `LiveScope.write_target/3` feeds
  # `Access.validate/3`, including its `Content.published_id/1` normalisation so
  # a draft id is matched against the grant by its published identity.
  defp write_target_scope(assigns, type, doc_id) do
    ws = Map.get(assigns, :current_workspace)
    proj = Map.get(assigns, :current_project)
    dataset = Map.get(assigns, :dataset)

    if is_map(ws) and is_binary(Map.get(ws, :id)) and is_map(proj) and
         is_binary(Map.get(proj, :id)) and is_binary(dataset) and is_binary(type) and
         is_binary(doc_id) do
      %{
        workspace_id: ws.id,
        project_id: proj.id,
        dataset: dataset,
        type: type,
        doc_id: Content.published_id(doc_id)
      }
    end
  end

  # pds-w43 (PDS-D635) — THE READ-ONLY SHARE POSTURE, ABOVE `caps.write`.
  #
  # `derive/1` computes `write` from membership+grants ONLY; it never reads the
  # socket's POSTURE. So a socket that is BOTH read-only-posture AND carries a
  # write source used to short-circuit on the `caps.write` arm and pass —
  # making this predicate's own docstring ("a RESTRICTED socket does not
  # [pass]") false. Reachable without any admin step: `LiveScope.authorize_read/4`
  # offers the public-share arm BEFORE the grant arm (deliberately — grants only
  # ADD access), so a signed-in NON-MEMBER holding an ACTIVE WRITE GRANT who
  # mounts a `:docs`-shared desk lands on grade `:share_read` (`share_access:
  # :read`, `readonly_gate?: true`, NO `caller_context`, NO `write_gate?`) —
  # neither `Content.Scope.scope_to_grants/3`'s read-narrowing nor the per-event
  # `Access.validate/3` write-narrowing is armed, and the grant even escalated
  # doc-scoped: a grant naming ONE doc wrote a DIFFERENT paper on the same desk.
  #
  # DELIBERATELY NARROWER THAN `restricted?/1`. Hoisting `restricted?/1` whole
  # would also deny GRANT-graded sockets (`write_gate?` / `caller_context`),
  # whose narrowing IS armed — a real regression for legitimate grantees. This
  # arm names ONLY the two assigns that mean "this mount is read-only by
  # posture", and the `restricted?/1` arm below stays exactly where it was.
  defp readonly_posture?(assigns) do
    Map.get(assigns, :share_access) == :read or
      Map.get(assigns, :readonly_gate?) == true
  end

  # A capability-RESTRICTED socket is one LiveScope decided to gate (a share
  # read grade or a grant grade). These were ALWAYS write-gated by this hook;
  # kept unchanged so share-read/grant sockets keep their fresh expiry-truth.
  defp restricted?(assigns) do
    Map.get(assigns, :readonly_gate?) == true or
      Map.get(assigns, :write_gate?) == true or
      not is_nil(Map.get(assigns, :caller_context)) or
      Map.get(assigns, :share_access) == :read
  end

  # A `["read","tasks"]` builder token (gh-36514) makes no Studio write, the
  # reader arm included. LiveAuth refuses it at mount; this is the second layer.
  defp tasks_token?(assigns),
    do: BarkparkWeb.Plugs.TasksScope.scoped?(Map.get(assigns, :api_token))

  # Does the socket carry an authenticated principal? A read-only such principal
  # must be write-denied (the hole this fix closes). A principal-LESS socket is
  # the anonymous public-demo posture, which stays intentionally open for write.
  defp has_principal?(assigns) do
    not is_nil(Map.get(assigns, :api_token)) or not is_nil(Map.get(assigns, :current_user))
  end
end
