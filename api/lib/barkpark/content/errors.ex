defmodule Barkpark.Content.Errors do
  @moduledoc "Maps internal error tuples to v1 JSON error envelopes."

  require Logger

  # Human-grade, fix-suggesting hints keyed off the STABLE `code` string. Purely
  # additive: merged in `to_envelope/2` only when a hint is registered for the
  # code, so existing `code`/`message`/`status`/`details` stay byte-for-byte
  # stable and every action_fallback controller picks `hint` up for free (no
  # controller edits). Imperative one-liners — tell the caller what to fix.
  @hints %{
    "not_found" =>
      "Check the document _id, type, and dataset in the URL — the resource does not exist in this scope.",
    # CREDENTIAL-AGNOSTIC BY CONSTRUCTION (task-57081836b628df35). This entry is
    # the code-keyed DEFAULT and `put_hint/1` dispatches on the CODE STRING
    # ALONE — no module, no conn, no route — so it is served verbatim at every
    # "unauthorized" emitter: the GitHub webhook HMAC gate, the ingest-token
    # plug, the media-processing callback, the login-session gates, and the
    # OIDC/SAML/social callbacks. It therefore MUST NOT name a credential kind.
    # It used to read "Send a valid token via the Authorization: Bearer header;
    # tokens are dataset-scoped", which named a dataset-scoped API token at
    # eleven call sites that between them want an HMAC signature, an ingest
    # token, a callback token, a login session or an IdP assertion — so the
    # refusal sent the caller to fetch a credential the route would refuse
    # again. A route that CAN name its own credential now passes one through
    # `ErrorResponse.emit_custom/6`, which wins over this default.
    "unauthorized" =>
      "This route refused the credential it was given. The message names what this route accepts — present that and re-send; re-sending the same credential, or one that authenticates on another route, will refuse again.",
    "forbidden" => "Use a token with write/admin permission that is a member of this workspace.",
    "cors_forbidden" =>
      "Add this origin to the dataset's allowed origins, or call from a server-side token instead.",
    "csrf_required" => "Add the x-requested-with header to cookie-authenticated mutations.",
    "rev_mismatch" => "Re-fetch the document, then retry with its current _rev in ifRevisionID.",
    "precondition_failed" =>
      "Re-fetch the document and retry with the current revision — it changed under you.",
    "field_conflict" =>
      "Another editor changed the fields in details.fields after your ifRevisionID. Re-read the document, merge your edit with their value, and resend with its current _rev. Fields you did not touch never refuse a fields-fenced patch.",
    "malformed" =>
      "Send a well-formed JSON body matching the endpoint's expected shape; check Content-Type: application/json.",
    "unsupported_if_match_for_batch" =>
      "A single If-Match header can't fence a multi-op batch — drop the header and put an ifRevisionID (or ifMatch) inside each mutation instead.",
    "conflict" =>
      "The document already exists — use a createOrReplace/patch mutation instead of create.",
    "versions_id_not_supported" =>
      "This server has no release/version-set entity to resolve a versions.<release>.<id> address against — write the document under its plain id instead (drop the versions.<release>. prefix).",
    "slug_taken" =>
      "Another project in this workspace owns this public /papers/<slug>. Nothing was published. Use a different slug, or ask that project to unpublish its paper.",
    "duplicate_of" =>
      "This publish near-duplicates an already-published document; the details.duplicate_of id names it. Extend that document — or, if this publish REPLACES it, declare content.supersedes with that id and republish.",
    "validation_failed" => "Fix the listed validation errors to match the schema, then resubmit.",
    "document_referenced" =>
      "Other documents still reference this one (details.referrers). Remove or repoint those references first, or set \"force\": true on the operation. The override is audited.",
    "schema_has_documents" =>
      "Delete the documents of this type first, or repeat the delete with force to remove the schema and orphan them: `bp schema delete <name> --force`, or ?force=true over HTTP.",
    "invalid_filter" =>
      "Use one of the documented filter operators (eq, neq, in, nin, has, hasStrong, contains, startsWith, endsWith, gt, gte, lt, lte, is, notContains, nhas, countEq, countNeq, countGt, countGte, countLt, countLte, nbetween, neqOrMissing) — check for a typo or wrong case.",
    "forbidden_field" =>
      "Filter/order only on fields your token can read; use an admin/owner token, or query a field that isn't private in this schema.",
    "halted" =>
      "A plugin's lifecycle hook vetoed this write — read the message for the policy that rejected it, then adjust the document to satisfy it (or disable the plugin).",
    "label_spine" =>
      "Give the document a non-trivial description and 1-12 weighted tags — [{tag, strength 1-100 (all distinct), rationale}] — then republish; details lists each field, the rule it broke, and the fix, and you can repair the SAME draft in place rather than re-filing. If a published document appears to break the same rule, it is probably GRANDFATHERED: the wall reads an exemption once at entry and lets an exempt doc past a spine failure unchanged, while a birth is never exempt — so an incumbent is not evidence that your content passes. Learn where the authoring standards live in the doctrine papers /papers/portabledoc-doctrine and /papers/composition-doctrine-plan.",
    "invalid_paper_structure" =>
      "Fix the listed block paths so every list item, table row/cell, and nested block has a reader-supported content shape, then republish.",
    "invalid_epic_paper_quality" =>
      "Repair the canonical Epic Paper's opening, outline, empty spacers, and any declared reader checks; details.failures names every hard gate that failed.",
    "rate_limited" =>
      "Back off and retry after the Retry-After header's value; reduce request rate.",
    "idempotency_key_in_use" =>
      "Another request with this Idempotency-Key is still in flight — wait for it to finish, then retry to replay its result (or use a fresh key for a distinct operation).",
    "idempotency_key_reused" =>
      "This Idempotency-Key was first sent with a different request. Retry with the original request to get its answer, or use a fresh key for a new request.",
    "storage_unavailable" =>
      "Media storage could not be written (disk full, read-only mount, or permissions). Retry shortly; if it persists, check the server's media volume.",
    "payload_too_large" =>
      "Reduce the request body — it exceeds the maximum allowed size (100 MB). Upload a smaller file or split the request.",
    "unsupported_media_type" =>
      "This file's type is not permitted by the server's media allowlist. Upload one of the allowed MIME types / extensions, or ask the operator to widen the allowlist.",
    "internal_error" =>
      "Retry shortly; if it persists, report the request_id to the API operator.",
    # Resource-coded not_found pair for the webhook console routes: consumers
    # (cloud proxy/SPA) must tell a REAL not-found apart from a route-missing
    # capability_unavailable 404, and on replay tell WHICH resource was absent.
    "webhook_not_found" =>
      "Check the webhook id and :dataset in the URL — the endpoint does not exist in this scope.",
    "event_not_found" =>
      "Check the event id — GET /v1/webhooks/:dataset/:id/deliveries lists this endpoint's recent event ids.",
    # `duplicate_task` is BUILT below (find-or-create gate) but had no hint, so
    # it was silently absent from known_codes/0 → the served enum omitted a code
    # every task-create caller can receive. Registering the hint re-enters it.
    "duplicate_task" =>
      "This task duplicates an existing one — claim/extend the task in details.similar, or resend with distinct_from set to that id to confirm it is genuinely different.",
    # Authoring-excellence publish wall, E3 gate (charter D3/D5).
    "unknown_tag" =>
      "Every tags[].tag must be a registered tag — publish a type:tag document whose _id is the tag name, or switch to one of the registered tags in details.suggestions, then publish again.",
    # Per-workspace quota gate at the mutate seam (perfect-plan-build W1, D11).
    "workspace_suspended" =>
      "This workspace is suspended — no writes are accepted until an operator reinstates it. Contact your workspace admin; details.reason names why.",
    # The unscoped-WRITE ruling (task-6fa023cdabdc5f6a, main 2026-09-05).
    "workspace_scope_required" =>
      "This write named no workspace and your credential could mean more than one (or none), so it was refused rather than attributed to a tenant nobody chose. Say where it goes: send the write to /w/:workspace_slug/p/:project_slug/v1/data/mutate/:dataset, or use a token bound to a single workspace. details.workspaces lists the slugs this credential can write to.",
    # THE ONE RULE's refusal (task-49eef068420df918 + task-baf9b74a0ffc83f4) —
    # `Barkpark.Tasks.TwinResolver`: a task doc_id living in more than one
    # dataset of one workspace/project, asked for by a caller who named none.
    "ambiguous_dataset" =>
      "This task id exists in more than one dataset in this workspace/project, so the door refused rather than pick one for you. Name the dataset you mean (?dataset=<name> on the task route), or collapse the twin — details.datasets lists every dataset that holds the id.",
    # The PRODUCER half of the same rule — `Barkpark.Tasks.DatasetTwinFence`.
    "dataset_twin" =>
      "A task with this _id already exists in another dataset of this workspace/project, and a second copy would make the id ambiguous for every by-id reader. Write to the dataset that already holds it (details.datasets), use a different _id, or — if a genuinely separate copy is intended — resend with content.dataset_twin_intended: true.",
    # Postgres' per-tsvector 1 048 575-byte cap, hit by the generated
    # `documents.search_vector` column (task-655f368ae5c72120). Was a bare 500.
    # Owner ruling #39 — `Barkpark.Content.DocumentSize`.
    "document_too_large" =>
      "One document may hold at most details.limit_bytes of JSON (title + content); this one is details.size_bytes. Split it into several documents, move large files to media assets, or ask the operator to raise BARKPARK_MAX_DOCUMENT_BYTES.",
    # task-f4c80d82cc25b19b — `Barkpark.Content.FixedDocuments`.
    "fixed_document" =>
      "This type has a fixed set of documents (its schema's fixedDocuments): no new one may be created and a listed one may not be deleted. Edit the listed documents, or change the schema's list first (fixedDocuments: null removes it).",
    "searchable_text_too_large" =>
      "This document's searchable text (its title plus every string in content) exceeds Postgres' 1048575-byte full-text index limit. Shorten or split the document — details.field names the longest string in your payload, which is the likely culprit. Note the limit is on the derived index, not the request: a long, repetitive body can pass where a shorter, high-entropy one fails.",
    # Reversible workspace archive (task-55474a106554e65a). 409, NOT the 404 a
    # deleted workspace answers and NOT a bare 403: the workspace exists, the
    # caller may well be entitled to it, and the remedy is a restore.
    "workspace_archived" =>
      "This workspace is archived: its content is intact but it accepts no reads or writes until a workspace admin restores it (POST /api/workspaces/:workspace_slug/restore).",
    "default_workspace_not_archivable" =>
      "The instance-Default workspace cannot be archived — every unscoped route resolves to it. Archive a named workspace instead.",
    # Owner ruling #21 (task-9a7298f03aad0c42) — `Content.BoundFieldGuard`.
    "private_field_bound" =>
      "The body is public, so it may not bind a field the schema keeps private (private, owner_only or readable_by). details.fields names them: remove those bound blocks (or unbind them), or make the field public in the schema.",
    # A JSON route refused the request's Accept header (task-701191424b8d15e8).
    "not_acceptable" =>
      "This route answers JSON. Send Accept: application/json or */*, or leave the Accept header out.",
    # quota_exceeded stays the LAST entry: scaffy/commands/add-error-shape.scaffy
    # anchors its hint-append on this exact comma-free tail.
    "quota_exceeded" =>
      "This workspace has reached its write quota (details.quota). Remove documents to free capacity, or raise the workspace's quota."
  }

  # ── Public codes emitted INLINE by other v1 controllers / plugs ──────────────
  # These never pass through build/1 (the controller or plug writes the error
  # envelope directly), yet they DO reach the wire on PUBLIC /v1 endpoints that a
  # spec-generated SDK consumes. Registering them here keeps known_codes/0 — and
  # therefore the OpenAPI `Error.code` enum (openapi.ex) and docs/api-v1.md §9 —
  # a truthful SUPERSET of what public endpoints emit, so a generated client can
  # never meet an undeclared enum variant and throw/drop the response. Each entry
  # names its emitter. The subset invariant (every public-endpoint code ∈
  # known_codes ∪ off-spec exclusions) is guarded by
  # test/barkpark_web/contract/error_code_coverage_test.exs.
  #
  # These have no hint (the hint table is a fix-suggestion index for envelopes
  # THIS module builds; the emitting controllers own their own messages), so they
  # are kept separate from @hints rather than diluting it.
  @public_inline_codes MapSet.new([
                         "invalid_enrollment",
                         # app_pairing_controller.ex collect: the pairing expired,
                         # locked or was already collected (410).
                         "pairing_expired",
                         # chat_host_controller.ex host_limit_reached/2: the
                         # workspace holds its cap of live chat hosts (409).
                         "host_limit_reached",
                         # chat_host_controller.ex name_taken/4: a chat host
                         # in this workspace already holds the name (409).
                         "name_taken",
                         # chat_host_controller.ex replace_enrollment/2: the
                         # host already enrolled, so it takes no new code (409).
                         "already_enrolled",
                         # Owner ruling #7 — member_controller.ex rotate_token:
                         # a user-owned token is rotated only by its owner (403).
                         "owner_only",
                         # Owner ruling #7 — auth_controller.ex create_token: a
                         # user in several workspaces must name the PAT's
                         # workspace (422, with the slugs listed).
                         "workspace_required",
                         # studio_token_controller.ex create: POST
                         # /v1/auth/studio-tokens refuses a caller with no owner
                         # or admin seat in the named workspace, or an unknown
                         # workspace (403). `bp instance studio-token` reads it.
                         "studio_token_forbidden",
                         # tasks_controller/override_gate.ex (gh-36513): a task
                         # override sent by a token without the admin permission (403).
                         "override_requires_admin",
                         # Herd-s6 fenced state report (chat_host_controller.ex
                         # report_state): an off-vocabulary state or a
                         # missing/non-integer lease epoch — refused before the
                         # store is touched.
                         "invalid_state_report",
                         # Site-deploy status by build_id (search-template W6 D34) —
                         # site_deploy_controller.ex: a status probe naming a build
                         # this box is not running answers an honest 404, never a
                         # stale slug-keyed ghost.
                         "build_id_mismatch",
                         # Site-deploy trigger — site_deploy_controller.ex
                         # `runner_unavailable/1`: a 503 (with `retry-after`)
                         # for a deploy runner that did not answer in time. It
                         # is deliberately NOT `feature_not_configured`: the box
                         # is busy or wedged, and an operator sent to "set the
                         # apply flag" is sent to a flag that is already set.
                         # PUBLIC, so it is declared here rather than excluded —
                         # a spec-generated SDK must expect this variant on a
                         # deploy trigger.
                         "deploy_runner_unavailable",
                         # Papers ingest / block-ops / proposals — bulldocs_ingest_controller.ex
                         "invalid_paper",
                         "invalid_text",
                         "malformed_op",
                         "invalid_op",
                         # BPML (masterplan W0–W2) — bulldocs_ingest_controller.ex +
                         # bulldocs_source_controller.ex. `bpml` wraps the parser's
                         # teaching errors (parse failure on publish or an op
                         # fragment); the others are the format=bpml read path and
                         # the validate-all dry-run's violation codes.
                         "bpml",
                         "bpml_unavailable",
                         "bpml_unprintable",
                         # A callout's body on push (Bpml.CalloutBody, task-4c27c15194ae9369).
                         "bpml_stale_copy",
                         "bpml_inline_body",
                         "bpml_kept",
                         # A push that would change what its pull did not show
                         # (Bpml.WriteWall).
                         "bpml_unshown",
                         "unknown_format",
                         "hollow_paper",
                         "structure",
                         "malformed_proposal",
                         "invalid_proposal",
                         "missing_source",
                         "source_not_found",
                         "constraint",
                         # BPML create-on-push (masterplan W3, charter D41) —
                         # bulldocs_ingest_controller.ex sync_create/6. A push to
                         # an ABSENT slug births the paper through the full publish
                         # wall; `slug_mismatch` (422) refuses when the document's
                         # own <paper slug> disagrees with the pushed path, and
                         # `create_wall` (422) carries EVERY wall violation under
                         # `errors` when the birth is refused — both write NOTHING.
                         # PUBLIC on /v1/plugins/bulldocs, so a spec-generated SDK
                         # must expect these variants on the sync route. Each
                         # envelope carries its own controller-owned `hint`, so
                         # (like every code in this set) they take no @hints entry.
                         "slug_mismatch",
                         "create_wall",
                         # BPML working-copy rev anchor — bulldocs_source_controller.ex
                         # (the format=bpml pull) + bulldocs_ingest_controller.ex
                         # (the sync precondition). Both read ONE owner,
                         # `Content.Papers.op_rev/1`: an ABSENT `content.rev`
                         # is the legitimate revless shape and anchors on 0, but a
                         # `content.rev` that is PRESENT and not an integer is a
                         # failed READ, and a failed read must never be spelled as
                         # a rev mismatch. Both routes refuse it with this 422
                         # naming the doc and the field instead of comparing
                         # against a value nobody could derive. PUBLIC on both
                         # /papers/:slug/source and /v1/plugins/bulldocs, so a
                         # spec-generated SDK must expect this variant on either.
                         "paper_rev_unreadable",
                         # Create-only Paper ingest refuses an occupied published
                         # slug or draft twin without replacing either row.
                         "paper_exists",
                         # A push anchored on a rev for a Paper outside what the
                         # token may write (409). Nothing is written; pull with a
                         # token seated in the Paper's workspace, or start a new
                         # Paper from rev 0.
                         "paper_not_in_scope",
                         # Session-handoff (tasks 3-4) — the session legs of the
                         # SAME controller. `missing_slug` (422, an upsert body
                         # with no slug), `invalid_kind` (422, an event kind
                         # outside `Content.Sessions.event_kinds/0` — the
                         # envelope carries the allowed list) and
                         # `conflict_retry` (409, the append-only trail's
                         # CAS-on-rev lost a race; the caller retries the
                         # append, nothing was written). Registered rather than
                         # folded into the canonical `malformed`/`conflict`
                         # because each names a distinct, actionable condition
                         # the neighbours above already set the precedent for.
                         "missing_slug",
                         "invalid_kind",
                         "conflict_retry",
                         # Session-conversations slice: a touch_session_conversation
                         # call with a nil/non-binary/empty conversation id
                         # (`Barkpark.Content.Sessions.touch_conversation/5`).
                         "invalid_conversation",
                         # Sheets ops API — plugins/sheets/web/ops_controller.ex
                         "malformed_ops",
                         "batch_too_large",
                         # SPLIT (was one `session_unavailable` answering two
                         # statuses): 503 when the session is restarting after a
                         # crash loop (retryable, carries retry-after), 422 when
                         # it could not start at all (permanent). One token could
                         # not carry both retryability contracts.
                         "session_restarting",
                         "session_start_failed",
                         "invalid_request_id",
                         # 503 + retry-after: the exactly-once replay ring has no
                         # table to read, so the session refuses the batch
                         # (fail-CLOSED) rather than re-apply a non-idempotent op
                         # it can no longer recognise. Nothing was applied; the
                         # same request_id succeeds once the ring is back. Its own
                         # token rather than `session_restarting` because the
                         # SESSION is fine — only the ring is gone.
                         "replay_unavailable",
                         # Media collection share link expired — v1/media_collections_controller.ex
                         "share_expired",
                         # Access-grant claim + token / ticket-key create (422) —
                         # access_controller.ex, token_controller.ex, ticket_keys_controller.ex
                         "invalid_grant",
                         "unprocessable",
                         # Step-up auth challenges — require_recent_mfa.ex,
                         # require_org_mfa_enrolment.ex (an SDK must branch on these)
                         "mfa_required",
                         "mfa_enrolment_required",
                         # OIDC callback (oidc_controller.ex): the connection has
                         # require_group_match on and the user's groups match no
                         # mapping (403).
                         "no_mapped_group",
                         # Workspace bundle merge-import (PDS W1) —
                         # v1/workspace_controller.ex: import disabled by the
                         # fail-closed guard (403), an unknown import mode (422),
                         # and a workspace-slug collision on adopt (409).
                         "bundle_import_disabled",
                         # SPLIT (was `invalid_mode`, shared with the UNRELATED
                         # site-deploy mode validator at a different status):
                         # this is the bundle-IMPORT mode (422).
                         "invalid_import_mode",
                         # …and this is the site-DEPLOY mode (400,
                         # sites/deploy_request.ex).
                         "invalid_deploy_mode",
                         "workspace_slug_conflict",
                         # A bundle row colliding with resident target content on
                         # a constraint the merge arbiter does not cover (any
                         # non-PK unique index) — 409 naming constraint + table
                         # (task-63a199c0a0ce2a06; used to escape as a blind 500).
                         "import_constraint_violation",
                         # A bundle carrying media blob paths a RESIDENT
                         # workspace (or an unscoped legacy row) already owns
                         # (409, task-918106d49c62563e). The blob keyspace is
                         # flat, so two owners at one path make the loser's own
                         # scoped media read serve the winner's bytes — refused
                         # at row-copy time, never imported silently.
                         "blob_path_conflict",
                         # The import engine returned an {:error, term} no
                         # clause names — a logged, NAMED 500 whose message
                         # carries the term, replacing the silent internal_error
                         # the round-3 live fire died on (task-96d8ab2b582818a4).
                         "import_failed",
                         # Bounded import (PDS W23) — v1/workspace_controller.ex
                         # spills the request body to disk and extracts member by
                         # member instead of materialising the bundle in memory.
                         # Each names a distinct operational failure the caller can
                         # act on, and each replaces what would otherwise be a
                         # blind 500: the socket read failed mid-body (400), the
                         # body exceeded the configured ceiling (413), the spill
                         # file could not be written (500), and the spill target
                         # had no room for it (507).
                         "import_body_read_failed",
                         "import_body_too_large",
                         "import_spill_write_failed",
                         "insufficient_disk_space",
                         # Workspace bundle EXPORT (PDS W3) — v1/workspace_controller.ex:
                         # the export stream failed or timed out before the tar completed.
                         # SPLIT (was one `export_failed` answering two statuses
                         # with opposite retryability): the workspace bundle
                         # export's transport failure is 503 and RETRYABLE…
                         "export_transport_failed",
                         # …while the sheets xlsx build failure is 422 and
                         # PERMANENT (plugins/sheets/web/export_controller.ex).
                         "export_build_failed",
                         # Workspace bundle EXPORT admission control (PDS-D719) —
                         # workspace_controller.ex `export_in_flight_conflict/2`:
                         # 409 + `Retry-After` when the node's single export slot
                         # is already taken. RETRYABLE, and distinct from the 503
                         # above in what the caller should do: nothing failed, the
                         # request was never started. The envelope's `reason`
                         # narrows it further — `workspace_export_in_flight` (the
                         # caller's OWN workspace is exporting; the slug is echoed)
                         # vs `export_capacity_reached` (another workspace holds
                         # the slot; its slug is deliberately withheld, because
                         # this caller proved workspace_admin?/2 on theirs and on
                         # nothing else). Those two are `reason` values, NOT
                         # Error.code values, so they are correctly absent here —
                         # the wire `code` is this one string for both.
                         "export_already_running",
                         # Chat transport send/create failures (chat_controller.ex,
                         # charter D26 reason split — mobile/TUI clients branch on
                         # these: 5xx → transient retry, 4xx → refused/permanent).
                         # 503 + Retry-After: the managed runtime pool is full.
                         "runtime_capacity",
                         # 503: the runtime is not there right now (dead process,
                         # closed port, runtime-gone) — retryable.
                         "runtime_unavailable",
                         # 422: the provider/operation combination can never
                         # succeed as asked — permanent, do not retry.
                         "chat_unsupported",
                         # 422: the turn names attachments and the session's
                         # registered host does not advertise their type
                         # (ChatSendFailure) — permanent until the host binary
                         # is updated; the words alone can still be sent.
                         "host_cannot_receive_attachments",
                         # 503: creating the session row/spawn failed — a store
                         # defect distinct from runtime availability.
                         "chat_create_failed",
                         # 403: a managed turn, instance-global chat scope or the
                         # host terminal would reach the INSTANCE HOST for a
                         # caller who is not the instance owner — permanent; the
                         # way out is the cloud profile or a registered host
                         # (task-6ca882967fd95dda, StudioChat.HostExecution).
                         "host_execution_not_permitted",
                         # 403: a create or a turn on a registered-host session
                         # by a principal without an owner/admin seat in its
                         # workspace (task-7efaf895e8bc88e4, HostExecutionGate).
                         "host_admin_required",
                         # Per-account prefs (task-7d2a48dbf7e4bf34) —
                         # user_pref_controller.ex. `no_user_identity` (403): a
                         # shared/admin-minted token with no owner has no
                         # account to key a per-user pref by (its own
                         # route-specific hint wins over any default here).
                         # `invalid_pref` (422): the changeset's own field
                         # errors, carried verbatim via emit_fields/3 (a map,
                         # not a string — emit_custom's `message` guard
                         # requires one). `bad_request` (422): the PUT body's
                         # `value` key was missing or not an object, or a PATCH
                         # list op was malformed (task-f150278ead8dbfb3).
                         "no_user_identity",
                         "invalid_pref",
                         "bad_request"
                       ])

  def to_envelope(reason), do: to_envelope(reason, nil)

  @doc """
  The set of stable `code` strings the public v1 surface can emit — the
  canonical §9 error vocabulary (docs/api-v1.md). It is the union of the @hints
  keys (codes `build/1` produces, each with a fix-suggesting hint) and
  @public_inline_codes (codes emitted directly by other v1 controllers/plugs).
  `Barkpark.Api.OpenApi` reads this to build the `Error.code` enum, and a test
  pins spec↔runtime parity so a code added here without a spec regen fails CI;
  a second test (error_code_coverage_test.exs) pins the reverse — that every
  code a public endpoint emits is a member here (or an explicit off-spec
  exclusion) — so the vocabulary can never silently under-report reality again.
  """
  @spec known_codes() :: MapSet.t()
  def known_codes do
    @hints |> Map.keys() |> MapSet.new() |> MapSet.union(@public_inline_codes)
  end

  def to_envelope(reason, conn) do
    reason
    |> build()
    |> stamp(conn)
  end

  @doc """
  Stamp the additive `hint` (code-keyed) and `request_id` onto an ALREADY-built
  envelope map (`%{code, message, status, ...}`).

  This is the ONE place `request_id` is resolved — from `Logger.metadata()`
  (populated by `Plug.RequestId` at the endpoint, which runs BEFORE the router)
  with an `x-request-id` response-header fallback. `to_envelope/2` and the
  plug/inline emitters in `BarkparkWeb.ErrorResponse` both funnel through here,
  so no error path (auth plug, parse-body rescue, controller) can silently drop
  the id an operator greps the logs with.
  """
  @spec stamp(map(), Plug.Conn.t() | nil) :: map()
  def stamp(env, conn) when is_map(env) do
    env
    |> put_hint()
    |> put_request_id(conn)
  end

  defp build({:error, :not_found}),
    do: %{code: "not_found", message: "document not found", status: 404}

  # Parameterized not_found — same canonical code/status, but a resource-specific
  # message. Non-document endpoints (secrets, shares, plugin settings) reuse the
  # `not_found` CODE (so clients key on it uniformly) without the misleading
  # "document not found" text.
  defp build({:error, {:not_found, message}}) when is_binary(message),
    do: %{code: "not_found", message: message, status: 404}

  # Parameterized not_found that ALSO names its own fix. The code-keyed
  # `not_found` hint says "Check the document _id…", which is wrong for a
  # resource that is not a document (a schema, task-8d46c1fe49954697); an
  # envelope carrying its own `hint` wins over the code-keyed default in
  # `put_hint/1`. Same code and status, so clients keying on `not_found` are
  # unaffected.
  defp build({:error, {:not_found, message, hint: hint}})
       when is_binary(message) and is_binary(hint),
       do: %{code: "not_found", message: message, status: 404, hint: hint}

  # Resource-CODED not_found — same 404 semantics, but a resource-specific code
  # for the few endpoints whose consumers must discriminate which resource was
  # missing (webhook replay: endpoint vs event) or a real not-found from a
  # route-missing capability_unavailable 404. The code MUST be registered in
  # @hints — that keeps it in known_codes/0 (so the served OpenAPI Error.code
  # enum stays truthful) and gives the envelope a matching hint.
  defp build({:error, {:not_found, code, message}})
       when is_binary(code) and is_binary(message) do
    true = Map.has_key?(@hints, code)
    %{code: code, message: message, status: 404}
  end

  defp build({:error, :unauthorized}),
    do: %{code: "unauthorized", message: "missing or invalid token", status: 401}

  defp build({:error, :replay}),
    do: %{
      code: "unauthorized",
      message: "preview token replay detected",
      status: 401,
      reason: "replay"
    }

  defp build({:error, :forbidden}),
    do: %{code: "forbidden", message: "token lacks required permission", status: 403}

  # A preview JWT that names documents (`doc_ids`) or a workspace reads only
  # what it names (owner ruling #17). `reason` discriminates it from the
  # permission-tier refusal above, as `:replay` does under "unauthorized".
  defp build({:error, :preview_scope}),
    do: %{
      code: "forbidden",
      message: "this preview token does not cover that read",
      status: 403,
      reason: "preview_scope",
      hint:
        "A preview token with doc_ids reads only those documents, through /v1/preview/doc and /v1/preview/query without ?expand. Sign a token for the document you want, or one with an empty doc_ids list for the whole dataset."
    }

  # MEMBERSHIP refusal, deliberately distinct from the permission-tier refusal
  # above (gyldendal field report #15). `ResolveWorkspace` halts here when the
  # caller is simply not a member of the workspace named in the URL — a question
  # about WHO the caller is, not about which permissions their credential
  # carries. The generic arm's copy ("token lacks required permission", hinting
  # "use a token with write/admin permission") names a tier this gate never
  # consulted, and that one sentence is what filed a Studio AUTHENTICATION bug
  # as a permission bug: the reporter went hunting for a token scope while the
  # browser was in fact sending no credential at all.
  #
  # `code` stays "forbidden" (stable machine key, already in the OpenAPI enum —
  # clients keying on it are unchanged) and the STATUS stays 403: a read denial
  # surfaces as 403, never as a 404 not-found. `reason` discriminates for a
  # client that wants it, exactly as the `:replay` arm does under
  # "unauthorized", and the arm carries its OWN hint — `put_hint/1` only fills
  # in the code-keyed default when a `build/1` arm has not spoken for itself.
  defp build({:error, :forbidden_membership}),
    do: %{
      code: "forbidden",
      message: "caller is not a member of this workspace",
      status: 403,
      reason: "not_a_member",
      hint:
        "This is a MEMBERSHIP check, not a permission tier: sign in as — or send a token belonging to — a member of this workspace. A browser session authenticates on any route that reads the session cookie, including the scoped media writes — no data-token is required for those."
    }

  # The same membership refusal when the caller is an API TOKEN
  # (task-7d4d405e0ee4bcbf). The generic copy above sent an operator hunting
  # for a permission tier while the token simply had no `workspace_memberships`
  # row — the guerrilla admin credential sat in exactly that state after a
  # hand-written insert, and every workspace route answered a bare
  # `not_a_member`. This arm names the workspace (the caller already sent its
  # slug in the URL, so nothing is disclosed) and the way to get a seated token.
  # `code`, `status` and `reason` are byte-identical to the arm above.
  defp build({:error, {:token_not_a_member, slug}}) when is_binary(slug),
    do: %{
      code: "forbidden",
      message: ~s(this token has no membership in workspace "#{slug}"),
      status: 403,
      reason: "not_a_member",
      hint:
        "Tokens minted with `bp token create` are seated in their workspace automatically; " <>
          "a token minted another way may have no seat. Ask an admin of \"#{slug}\" to mint " <>
          "you a token there (`bp -w #{slug} token create …`), or check which workspaces " <>
          "this token holds a seat in with `bp whoami -o json` (memberships)."
    }

  # The OTHER arm of the same two-arm predicate, split out by
  # task-d63f91a7f817b4a3. `ResolveWorkspace` used to render EVERY refusal as
  # `:forbidden_membership`, so a caller that holds a seat in the workspace but
  # whose token permissions / membership role do not satisfy `:read` was told
  # it was not a member. That is false in the direction that misleads hardest —
  # the two arms have OPPOSITE remedies (invite the principal vs. re-mint the
  # credential with the right permissions), and "not a member" points the
  # operator at WIDENING workspace membership, the more dangerous fix.
  #
  # `code` stays "forbidden" and the status stays 403 — byte-identical to the
  # membership arm for any client keying on those. `reason` is the only
  # discriminator, exactly as `:forbidden_membership` intends it to be.
  # The same refusal when the route needs the `admin` capability
  # (task-23ed7ba485104620: the scoped secrets tier). The generic hint above
  # names `read`, which such a caller usually already holds.
  defp build({:error, {:forbidden_capability, :admin}}),
    do: %{
      code: "forbidden",
      message: "caller is a member of this workspace but lacks the required capability",
      status: 403,
      reason: "missing_capability",
      hint:
        "The principal DOES hold a seat in this workspace — do NOT add a membership it already has. This route needs the `admin` capability: an API token needs `admin` in its permissions as well as an owner or admin seat. Call with a token that carries `admin`."
    }

  defp build({:error, :forbidden_capability}),
    do: %{
      code: "forbidden",
      message: "caller is a member of this workspace but lacks the required capability",
      status: 403,
      reason: "missing_capability",
      hint:
        "The principal DOES hold a seat in this workspace — do NOT add a membership it already has. What is missing is the capability: an API token needs `read` (or `admin`) in its permissions, and a user account needs a membership role that grants read. Re-mint the token with the right permissions, or raise the role."
    }

  # The `scoped_admin` gate (`RequireWorkspaceRole`) refused: the caller's
  # MEMBERSHIP ROLE in the URL's workspace is not owner or admin
  # (task-18861daee04d1328). The generic `forbidden` hint ("use a token with
  # write/admin permission that is a member of this workspace") is already
  # true of a write member, so it sent that caller to re-mint a credential the
  # route refuses again. The remedy is the role, never a token permission.
  defp build({:error, :forbidden_workspace_role}),
    do: %{
      code: "forbidden",
      message: "this route needs the owner or admin role in this workspace",
      status: 403,
      reason: "workspace_role_required",
      hint:
        "This route needs the owner or admin role in this workspace, a membership role, not a token permission: a token's write or admin permission does not grant it. Ask a workspace owner to raise this principal's role, or call with a credential belonging to an owner or admin of this workspace."
    }

  # The same gate admitted the ROLE but the request writes, and the token's own
  # permissions do not permit `:write` (task-2617573f7e9fea79): a read-only
  # token on an admin seat. The seat is not the problem, the token is.
  defp build({:error, :forbidden_token_write}),
    do: %{
      code: "forbidden",
      message: "this token's permissions do not allow writes",
      status: 403,
      reason: "token_write_permission_required",
      hint:
        "The principal holds the owner or admin role here, so do NOT change its seat. What is missing is the token's `write` permission: this token is read-only, and a read-only token can read admin routes but never write through them. Call with a token that carries `write` (or `admin`)."
    }

  # A draft-only caller asked to change the published row: publish, unpublish,
  # or delete a published document. Draft-only is a `contributor` seat
  # (task-348a4fbe24feede6) or a token with `write` but not `publish`
  # (gh-36046). `Tenancy.Auth.publish_refused?/2` decides it in
  # `Content.Lifecycle`.
  defp build({:error, :publish_not_permitted}),
    do: %{
      code: "forbidden",
      message: "this token or seat can write drafts but cannot publish",
      status: 403,
      reason: "publish_not_permitted",
      hint:
        "Publishing, unpublishing and deleting a published document need two things: a member, admin or owner seat (a contributor seat edits drafts only), and a token that holds `publish` or `admin` (a token with `write` alone edits drafts only). Ask a workspace admin to publish the draft, to change your role, or to mint you a token with `bp token create <label> --permissions read,write,publish`. `GET /v1/auth/token` shows both (`permissions`, `seat.can.publish`)."
    }

  # A READ seat sent a mutation its schemas do not open to readers
  # (`Content.ReaderWrites`, task-97702b326b8bfd6d). The message names the
  # mutation and the rule it broke.
  defp build({:error, {:reader_write_refused, message}}) when is_binary(message),
    do: %{
      code: "forbidden",
      message: message,
      status: 403,
      reason: "reader_write_not_permitted",
      hint:
        "This seat can read but not write. It may write only types whose schema declares readerWrites: create them, change the listed patchFields, and publish in the same batch. Anything else needs a write seat."
    }

  # A dataset-BOUND token (minted with an explicit `dataset`) presented on a
  # request for another dataset (task-4418b517649a58ce). `code` and status match
  # the two arms above; `reason` names the remedy, which is neither a seat nor
  # a permission: use the bound dataset, or mint a token for this one.
  defp build({:error, :forbidden_dataset}),
    do: %{
      code: "forbidden",
      message: "this token is bound to another dataset",
      status: 403,
      reason: "dataset_not_bound",
      hint:
        "The token was minted with an explicit `dataset` and only works on that dataset. `GET /v1/auth/token` shows it (`dataset`, `dataset_bound`). Call the bound dataset, or mint a token for this one."
    }

  # A mint by a dataset-bound token that names another dataset. The minted
  # token inherits the minter's binding, so only the bound dataset can be named.
  defp build({:error, :dataset_binding}),
    do: %{
      code: "forbidden",
      message: "a token bound to a dataset can only mint tokens bound to that dataset",
      status: 403,
      reason: "dataset_binding",
      hint:
        "Name the dataset this token is bound to, or leave `dataset` out and the new token inherits the binding. `GET /v1/auth/token` shows the binding."
    }

  # Per-workspace quota gate (perfect-plan-build W1, D11). Suspended = a hard
  # 403 write-block; over-quota = 402 Payment Required (the honest "you hit your
  # plan's write cap" semantic, distinct from a 429 rate limit that clears on
  # backoff). `reason`/`quota` ride details so a client can surface the wall.
  # Reversible workspace archive (task-55474a106554e65a). One status for the
  # read AND the write refusal, because the state is the workspace's, not the
  # verb's. `details.workspace` names the slug so a caller holding several
  # workspaces knows WHICH one to restore.
  defp build({:error, :workspace_archived}),
    do: %{code: "workspace_archived", message: "workspace is archived", status: 409}

  defp build({:error, {:workspace_archived, slug}}),
    do: %{
      code: "workspace_archived",
      message: "workspace is archived",
      status: 409,
      details: %{workspace: slug}
    }

  defp build({:error, :default_workspace_not_archivable}),
    do: %{
      code: "default_workspace_not_archivable",
      message: "the instance-Default workspace cannot be archived",
      status: 409
    }

  defp build({:error, :workspace_suspended}),
    do: %{code: "workspace_suspended", message: "workspace is suspended", status: 403}

  defp build({:error, {:workspace_suspended, reason}}),
    do: %{
      code: "workspace_suspended",
      message: "workspace is suspended",
      status: 403,
      details: %{reason: reason}
    }

  # ── The unscoped-WRITE refusal (task-6fa023cdabdc5f6a) ──────────────────────
  #
  # A write arrived with NO workspace scope and its principal could have meant
  # zero workspaces (a platform / global-admin token) or several. The ruling is
  # infer-when-unambiguous, REFUSE-when-ambiguous: nothing is written and the
  # caller is told which door to send it through.
  #
  # 422, not 400/409/403 — read off this module's own vocabulary:
  #
  #   * `malformed` (400) is a BODY-SHAPE failure ("send a well-formed JSON body
  #     matching the endpoint's expected shape"). This body is perfectly well
  #     formed; the request is unprocessable for a reason the parser cannot see.
  #   * `conflict` (409) is a resource-STATE collision ("the document already
  #     exists"). Nothing collided; no state is involved.
  #   * `forbidden` (403) would be a lie: the caller is very likely ENTITLED to
  #     write — to one of several workspaces. It must choose, not be denied.
  #
  # 422 is the slot this codebase already uses for "well-formed, but I cannot
  # act on it as sent" — `slug_mismatch`, `create_wall`, `invalid_grant`,
  # `batch_too_large`. This is that.
  #
  # `details.workspaces` carries the slugs the caller CAN write to (empty for a
  # platform token), so the refusal is actionable in one hop instead of a
  # round-trip to GET /v1/workspaces.
  defp build({:error, :workspace_scope_required}),
    do: %{
      code: "workspace_scope_required",
      message: "this write named no workspace and the caller's scope is ambiguous",
      status: 422
    }

  defp build({:error, {:workspace_scope_required, workspaces}}) when is_list(workspaces),
    do: %{
      code: "workspace_scope_required",
      message: "this write named no workspace and the caller's scope is ambiguous",
      status: 422,
      details: %{workspaces: workspaces}
    }

  # The generated `documents.search_vector` column overflowed Postgres' single
  # tsvector cap (SQLSTATE 54000, `:program_limit_exceeded`), translated by
  # `Content.Mutations.classify_search_vector_overflow/2`. 422 — the request is
  # well-formed and the cap is on the DERIVED index, not on the body, so
  # `payload_too_large` (413) would tell the caller to shrink the wrong thing:
  # a 2 MB low-entropy body indexes fine while an 800 KB high-entropy one does
  # not. `details.limit_bytes` names the limit; `details.field` names the
  # longest string in the submitted payload (with its document id and byte
  # size) so the caller knows WHERE to cut.
  defp build({:error, {:searchable_text_too_large, limit_bytes, %{} = field}})
       when is_integer(limit_bytes) do
    %{document: doc_id, field: path, bytes: bytes} = field

    %{
      code: "searchable_text_too_large",
      message:
        "the document's searchable text exceeds the #{limit_bytes}-byte full-text index limit; " <>
          "the largest field in this write is #{path} (#{bytes} bytes)",
      status: 422,
      details: %{limit_bytes: limit_bytes, document: doc_id, field: path, field_bytes: bytes}
    }
  end

  # The batch carried no string worth naming (a delete/publish op, or a payload
  # whose text all lives somewhere the locator does not walk). The limit is still
  # named; only the WHERE is absent — and it is absent rather than guessed.
  defp build({:error, {:searchable_text_too_large, limit_bytes, _field}})
       when is_integer(limit_bytes) do
    %{
      code: "searchable_text_too_large",
      message:
        "the document's searchable text exceeds the #{limit_bytes}-byte full-text index limit",
      status: 422,
      details: %{limit_bytes: limit_bytes}
    }
  end

  defp build({:error, :quota_exceeded}),
    do: %{code: "quota_exceeded", message: "workspace write quota exceeded", status: 402}

  defp build({:error, {:quota_exceeded, quota}}),
    do: %{
      code: "quota_exceeded",
      message: "workspace write quota exceeded",
      status: 402,
      details: %{quota: quota}
    }

  # Oversize mutate batch — BarkparkWeb.Plugs.RequireWithinQuota. Deliberately
  # REUSES the sheets ops door's already-registered `batch_too_large` (422): the
  # meaning ("your batch exceeds this endpoint's cap — split and resend") and the
  # status are identical, and a second token for it would have grown the public
  # Error.code enum and docs/api-v1.md §9 for no client-visible gain. The hint is
  # set here rather than in @hints because the code lives in
  # @public_inline_codes, whose entries are owned by their inline emitters.
  defp build({:error, {:batch_too_large, n, max}}) when is_integer(n) and is_integer(max),
    do: %{
      code: "batch_too_large",
      message: "the mutations list carries #{n} mutations; the cap is #{max} per request",
      status: 422,
      details: %{count: n, max: max},
      hint: "Split the batch into requests of at most #{max} mutations and resend."
    }

  # task-c801daf4efd35a74 — a NARROWER sibling of the clause above, same
  # code/status (still "your batch exceeds this endpoint's cap — split and
  # resend"), but the overall-count cap's message would be WRONG here: a
  # batch can sit well under `@max_mutations` (1000) while still carrying
  # too many DELETE mutations specifically (each pays a per-op
  # reference-integrity scan the overall cap cannot see — see
  # `BarkparkWeb.Plugs.RequireWithinQuota`'s "## The delete cap"). `kind`
  # in `details` lets a machine caller tell the two shapes apart without
  # parsing the message.
  defp build({:error, {:delete_batch_too_large, n, max}}) when is_integer(n) and is_integer(max),
    do: %{
      code: "batch_too_large",
      message:
        "the mutations list carries #{n} delete mutations; the cap is #{max} deletes per request",
      status: 422,
      details: %{count: n, max: max, kind: "delete"},
      hint:
        "Split the delete mutations into requests of at most #{max} and resend; " <>
          "non-delete mutations in the same batch are unaffected by this cap."
    }

  defp build({:error, :forbidden_origin}),
    do: %{code: "cors_forbidden", message: "origin not allowed for dataset", status: 403}

  defp build({:error, :csrf_required}),
    do: %{
      code: "csrf_required",
      message: "cookie-authenticated mutation requires the x-requested-with header",
      status: 403
    }

  defp build({:error, :rev_mismatch}),
    do: %{code: "rev_mismatch", message: "document was modified by another writer", status: 409}

  defp build({:error, {:rev_mismatch, %{expected: _, actual: _} = details}}),
    do: %{
      status: 412,
      code: "precondition_failed",
      message: "document revision mismatch",
      details: Map.take(details, [:expected, :actual, :id, :index])
    }

  # task-826d977bfd0a6ad8, decision record 0022: a `fence: "fields"` patch whose own field
  # changed since its `ifRevisionID`. 422, not 412: the revision is not the problem the
  # caller must fix, the other editor's value in a named field is.
  defp build({:error, {:field_conflict, %{fields: [_ | _] = fields} = details}}),
    do: %{
      status: 422,
      code: "field_conflict",
      message:
        "another editor changed #{Enum.join(fields, ", ")} since revision #{details[:expected]}",
      details: Map.take(details, [:fields, :expected, :actual, :id, :index])
    }

  defp build({:error, :malformed}),
    do: %{code: "malformed", message: "request body is malformed", status: 400}

  # [mutation-shape-422] A mutate verb that requires `{id, type}` was sent
  # without one of them (Content.Mutations `missing_id_type/1`). REUSES the
  # already-registered `validation_failed` code on purpose: the meaning is the
  # canonical one ("well-formed, but it does not validate — here is the field"),
  # and a new token would have grown known_codes/0, the OpenAPI `Error.code`
  # enum and docs/api-v1.md §9 for zero client-visible gain. The message names
  # the verb and the field so the caller never has to read content/mutations.ex
  # to find the shape; `details` carries the same facts machine-readably.
  defp build({:error, {:missing_mutation_fields, verb, missing}})
       when is_binary(verb) and is_list(missing),
       do: %{
         code: "validation_failed",
         message: "#{verb} requires both id and type; missing: #{Enum.join(missing, ", ")}",
         status: 422,
         details: %{mutation: verb, missing: missing}
       }

  defp build({:error, {:fixed_document, action, type, id}}),
    do: Barkpark.Content.FixedDocuments.envelope(action, type, id)

  # Direct publish (`{"createOrReplace": doc, "publish": true}`,
  # task-6e2552cdeb223fa2) is for content types. A task, a paper and the other
  # system types are written through their own doors and fences, so the option
  # is refused for them under the registered `validation_failed` code.
  defp build({:error, {:direct_publish_unsupported, type}}) when is_binary(type),
    do: %{
      code: "validation_failed",
      message:
        "createOrReplace with publish: true is not supported for type #{inspect(type)}; " <>
          "send createOrReplace and then publish",
      status: 422,
      details: %{mutation: "createOrReplace", publish: true, type: type}
    }

  defp build({:error, {:invalid_visibility, value}}),
    do: %{
      code: "malformed",
      message: "visibility must be sync, async or deferred, got: #{inspect(value)}",
      status: 400,
      details: %{field: "visibility"}
    }

  defp build({:error, {:invalid_publish_flag, value}}),
    do: %{
      code: "malformed",
      message: "createOrReplace publish must be true or false, got: #{inspect(value)}",
      status: 400,
      details: %{field: "publish"}
    }

  # A block list carrying an element that is not an object. `render_blocks/2`
  # guards the LIST (`is_list`) but `render_block/2` guards the ELEMENT
  # (`is_map`), so `{"body":{"blocks":["notamap"]}}` used to clear the outer
  # guard and raise FunctionClauseError inside the WRITE projection — an
  # uncaught 500 whose body was an HTML debug page, violating §9 ("all errors
  # are {code, message, request_id}") and leaving the caller no request_id to
  # correlate. Refused at the writer door instead (Content.Writer
  # `refuse_non_map_block_elements/1`), under the EXISTING `malformed` code —
  # this is a request-body shape error, not a schema validation failure, and
  # reusing the registered code keeps `known_codes/0` (and therefore the
  # OpenAPI `Error.code` enum + docs/api-v1.md §9) unchanged. `details.blocks`
  # names every offending path so a client can fix the exact element.
  # A mutation object naming no known verb (Content.Mutations,
  # task-2f601b4f24e9af66). Still the generic `malformed` 400 (an unknown verb
  # is genuinely malformed, not a 422), but the message names the received keys
  # and the accepted verbs.
  defp build({:error, {:unknown_mutation_verb, received, supported}})
       when is_list(received) and is_list(supported) do
    shown =
      if received == [],
        do: "an empty mutation object",
        else: Enum.map_join(received, ", ", &inspect/1)

    %{
      code: "malformed",
      message: "unknown mutation kind: #{shown} — expected one of " <> Enum.join(supported, ", "),
      status: 400,
      details: %{received: received, supported: supported}
    }
  end

  # `dryRun` on the mutate door must be a boolean; a value that is neither is
  # refused rather than read as false, which would write for real.
  defp build({:error, {:invalid_dry_run, value}}),
    do: %{
      code: "malformed",
      message: "dryRun must be true or false, got: #{inspect(value)}",
      status: 400,
      details: %{field: "dryRun"}
    }

  defp build({:error, {:invalid_restore, value}}),
    do: %{
      code: "malformed",
      message: "restore must be true or false, got: #{inspect(value)}",
      status: 400,
      details: %{field: "restore"}
    }

  defp build({:error, {:malformed_blocks, details}}),
    do: %{
      code: "malformed",
      message: "block list contains an element that is not an object",
      status: 400,
      details: details
    }

  # A multi-op batch mutation carried an HTTP If-Match header. One ETag cannot
  # unambiguously gate N potentially-different documents, and silently dropping
  # it (the pre-fix behavior) discarded the caller's optimistic-lock intent →
  # lost update with no 412. Fail CLOSED with a 400 that steers the caller to the
  # per-op ifRevisionID/ifMatch fence, which is batch-size-independent.
  defp build({:error, :unsupported_if_match_for_batch}),
    do: %{
      code: "unsupported_if_match_for_batch",
      message:
        "If-Match is unsupported on a multi-op batch; put an ifRevisionID/ifMatch " <>
          "inside each mutation instead",
      status: 400
    }

  # An unknown filter operator (e.g. ?filter[status][bogus]=x). Fail CLOSED with
  # a 400 instead of the old fail-OPEN behaviour, where an unrecognized op fell
  # through the query builder's catch-all and silently returned EVERY row —
  # querying with a typo'd op looked like it filtered but didn't. Lists the valid
  # ops so the caller can fix it (Sanity/Strapi reject unknown operators too).
  defp build({:error, {:invalid_filter_op, field, op}}),
    do: %{
      code: "invalid_filter",
      message:
        "unknown filter operator #{inspect(op)} on field #{inspect(field)}; " <>
          "valid operators: " <>
          Enum.join(Barkpark.Content.Query.valid_filter_ops(), ", "),
      status: 400,
      details: %{field: field, op: op}
    }

  # The SAME refusal, raised from INSIDE the query builder rather than caught at
  # a controller door — `Barkpark.Content.InvalidFilterError` (defined at the
  # bottom of this file). Every door that does not pre-guard its filter map now
  # inherits this envelope through `BarkparkWeb.ErrorJSON`, so the code stays
  # `invalid_filter` and the status stays 400 instead of collapsing to a generic
  # `internal_error` 500.
  #
  # It names the OP but NOT the field: a builder-raised refusal does not inherit
  # `QueryController.forbidden_query_field/4`'s ordering (that gate runs before
  # the query is built, and never runs at all for internal doors), so echoing a
  # caller-supplied field name back out of the builder would sit past the
  # field-visibility gate. See the exception's moduledoc.
  defp build({:error, %Barkpark.Content.InvalidFilterError{} = e}),
    do: %{
      code: "invalid_filter",
      message: e.message,
      status: 400,
      # `op` is caller data of ANY shape (an atom key, a nested map from
      # array-bracket syntax), so it is rendered to a string here — a raw term
      # would raise inside Jason and cost the client its response.
      details: %{op: if(is_binary(e.op), do: e.op, else: inspect(e.op))}
    }

  # The modern /v1/data/query flat `--filter` string (QueryController.
  # normalize_filter_map/1). A non-empty string neither grammar family parses
  # used to fall through to an EMPTY filter map — fail-OPEN, the filter
  # silently discarded and every row returned (D75). Fail CLOSED with the same
  # "invalid_filter" code, naming the accepted flat grammar so the caller can
  # fix the string instead of trusting a result that was never filtered.
  defp build({:error, {:invalid_flat_filter, raw}}),
    do: %{
      code: "invalid_filter",
      message:
        "malformed filter #{inspect(raw)}; expected field<op>value " <>
          "(op: = == != > >= < <= ^= $= *=), '<field> is [not] null', " <>
          "'<field> [not] in a,b,c', or '<field> hasStrong <tag>:<min>'",
      status: 400,
      details: %{filter: raw}
    }

  # A filter clause that names a DOCUMENTED operator but whose value or shape
  # this route cannot honour — a non-scalar `eq`, a malformed `hasStrong`
  # value, an out-of-range `is`, a `$or` boolean group, two conflicting clauses
  # on one field. Same "invalid_filter" code (so it inherits the registered
  # @hints entry) as its siblings, but the MESSAGE is caller-supplied: the
  # shared `invalid_filter_op` wording CONTRADICTED ITSELF here — a malformed
  # `hasStrong` VALUE was reported as `unknown filter operator "hasStrong"` by
  # a message that went on to list hasStrong among the valid operators, and a
  # `filter[$or][0][…]` group reported `"0"` as the offending operator. Details
  # keep `field`/`op` where they are meaningful, so a caller parsing the
  # envelope reads the same keys `invalid_filter_op` emits.
  defp build({:error, {:invalid_filter_clause, message, details}})
       when is_binary(message) and is_map(details),
       do: %{code: "invalid_filter", message: message, status: 400, details: details}

  # A filter param the data query API cannot read at all (task-341a5d9e63ffdcc3):
  # a broken bracket spelling (`?filter[[=x` decodes to a top-level "filter[["
  # key nothing reads) or a blank/bracketed field. It used to run unfiltered and
  # answer every document. Same registered "invalid_filter" code; `param` is the
  # caller's own spelling, so echoing it reveals nothing they did not send.
  defp build({:error, {:malformed_filter_param, param}}) when is_binary(param),
    do: %{
      code: "invalid_filter",
      message:
        "malformed filter parameter #{inspect(param)}; use filter[field][op]=value, " <>
          "filter=field<op>value, or a repeated filter[]=field<op>value",
      status: 400,
      details: %{param: param}
    }

  # The legacy `/api/documents/:type?filter=...` surface's flat "field=value"
  # string parser (LegacyController.parse_legacy_filter/1). A non-empty string
  # that doesn't split into a field=value pair (e.g. "price>10") used to fall
  # through to an empty filter map — fail-OPEN, silently returning every
  # document. Fail CLOSED with the same "invalid_filter" code the modern
  # /v1/data/query surface uses for filter garbage (no new envelope code).
  defp build({:error, {:invalid_filter, raw}}),
    do: %{
      code: "invalid_filter",
      message: "malformed filter #{inspect(raw)}; expected \"field=value\"",
      status: 400,
      details: %{filter: raw}
    }

  # A filter/order targets a field the caller may not READ. 422 so the WHERE/ORDER
  # never runs over a hidden field (an oracle to binary-search or sort by its
  # value even though the body is redacted). Canonical envelope — QueryController
  # used to emit a bare %{error: "forbidden_field", field: field} with no code /
  # request_id, the same shape the halt/invalid_filter fixes replaced.
  defp build({:error, {:forbidden_field, field}}),
    do: %{
      code: "forbidden_field",
      message: "filter/order references a field you are not authorized to read",
      status: 422,
      details: %{field: field}
    }

  defp build({:error, :conflict}),
    do: %{code: "conflict", message: "document already exists", status: 409}

  # task-c6cbf346a07ff01e — Sanity's mutate semantics on the dated route would
  # write the published `id` past its draft twin; Barkpark's direct publish
  # would delete that draft, so the write is refused and the twin named.
  defp build({:error, {:draft_twin_exists, id}}),
    do: %{
      code: "conflict",
      message:
        "drafts.#{id} exists; writing #{id} here would discard that draft. " <>
          "Publish or discard drafts.#{id} first, or write it by its drafts. id",
      status: 409,
      details: %{id: id, draft: "drafts." <> id}
    }

  # task-078175e759f71b73 — Sanity's Content Releases id convention,
  # `versions.<release>.<id>`, has no analog here: there is no release/
  # version-set entity to resolve it against. `DraftId.draft_id/1` would
  # otherwise prepend "drafts." onto the WHOLE string unmodified, storing
  # `drafts.versions.<release>.<id>` as an ordinary document — an address
  # nobody asked for and nothing resolves back to the release or the real
  # document id. Refused at the door instead (`Writer.refuse_versions_id/1`).
  defp build({:error, {:versions_id_not_supported, raw_id}}),
    do: %{
      code: "versions_id_not_supported",
      message:
        "document id #{inspect(raw_id)} uses Sanity's Content Releases convention " <>
          "(versions.<release>.<id>), which this server does not support",
      status: 422,
      details: %{id: raw_id}
    }

  # A request-bound Idempotency mount (the chat send) saw this key with another
  # request (query string or body). 422: retrying the same request cannot succeed, and replaying the first
  # answer would describe a request the client did not make.
  defp build({:error, :idempotency_key_reused}),
    do: %{
      code: "idempotency_key_reused",
      message: "this Idempotency-Key was already used with a different request",
      status: 422
    }

  # Claim-first idempotency: a concurrent request already holds a fresh claim on
  # this Idempotency-Key. 409 so the client retries (Stripe-style) — the handler
  # never runs, so a non-idempotent mutation cannot double-apply.
  defp build({:error, :idempotency_key_in_use}),
    do: %{
      code: "idempotency_key_in_use",
      message: "a request with this Idempotency-Key is already in progress",
      status: 409
    }

  # A plugin lifecycle hook (before_save / before_publish) returned
  # {:halt, reason}, vetoing the write. 409 Conflict with the CANONICAL
  # envelope so the bp CLI + SDK can key on error.code and read request_id —
  # MutateController used to emit a bare %{error: "halted", reason: reason}
  # here that carried no code/request_id and was invisible to every machine
  # consumer. The plugin's reason string becomes the message verbatim.
  # Owner ruling #21: a block list bound a field the schema keeps private.
  # 422 — the write is well-formed but its body would publish a hidden field.
  defp build({:error, {:private_field_bound, names}}) when is_list(names),
    do: %{
      code: "private_field_bound",
      message: Barkpark.Content.BoundFieldGuard.message(names),
      status: 422,
      details: %{fields: names}
    }

  defp build({:error, {:halted, reason}}),
    do: %{code: "halted", message: halt_message(reason), status: 409}

  # The task dedup gate could not RUN (PDS wave 24). It carries its OWN internal
  # tag rather than reusing `:halted`, and that distinction is load-bearing
  # rather than cosmetic: `halted` means a policy DELIBERATELY vetoed the write,
  # so consumers treat it as deterministic and stop retrying —
  # `Plugins.Github.Intake` answers a clean 2xx on `{:halted, _}` on the explicit
  # reasoning that "GitHub redelivery would only hit the same veto forever". A
  # dedup outage is the opposite: TRANSIENT. Sharing the tag made a DB hiccup
  # into a permanently dropped GitHub issue, logged as a policy refusal that
  # never happened. The tag split is what lets Intake route the two apart.
  #
  # ON THE WIRE it is a 503 carrying its OWN hint — the same transient shape
  # `storage_unavailable` (below) already uses, and the answer a caller can act
  # on: the scan never ran, so nothing was written and nothing was refused on
  # the merits, and the correct move is to RESEND THE IDENTICAL REQUEST. It
  # shipped as a 409 whose code-keyed `halted` hint reads "adjust the document
  # to satisfy it" — an OUTAGE described to the caller as a policy decision,
  # sending an author to edit a document that is fine (charter D542). 409 also
  # told every generic client the opposite of the truth: a 4xx is the caller's
  # fault and terminal, while this is the server's and retryable.
  #
  # WHY THE `code` IS "storage_unavailable" AND NOT "halted". One public code
  # maps to ONE status: the CLI's exit-code table (internal/cli/errors.go) is
  # keyed on `code`, and internal/cli/errors_api_parity_test.go refuses a code
  # that this file emits at two statuses — `halted` at 409 (the plugin veto)
  # AND 503 (this arm) reddened main on 2026-09-02. Minting `dedup_unavailable`
  # as a new code is blocked too: a code must be registered in `@hints`, which
  # puts it in `known_codes/0`, which drives the served OpenAPI `Error.code`
  # enum (docs/openapi.json, behind a CI drift gate) and the documented
  # vocabulary `docs/api-v1.md` §9 UNION `docs/api/error-codes.md`
  # (errors_doc_coverage_test). PDS wave 25's relocation freed the §9 bytes
  # that used to make that unaffordable, so minting the code is now a cheap
  # change filed on its own row — what stays unaffordable is a SECOND status
  # for `halted`, which is the constraint this arm actually answers. So the arm
  # wears the code that already IS the transient-storage shape — public, 503,
  # exit 8, retry-is-the-right-reflex — and `reason: "dedup_unavailable"`
  # discriminates it from a media-volume fault, exactly as `:replay` does under
  # "unauthorized". The arm carries its OWN `hint`, so `put_hint/1` never
  # reaches the media-volume sentence for this term.
  defp build({:error, {:dedup_unavailable, reason}}),
    do: %{
      code: "storage_unavailable",
      message: halt_message(reason),
      status: 503,
      reason: "dedup_unavailable",
      hint:
        "Transient: the duplicate-scan could not complete, so this write was " <>
          "neither stored nor refused on its merits. Resend the identical " <>
          "request. If it keeps failing the database is degraded — this is an " <>
          "outage to report, not a document to fix."
    }

  # The database connection was lost MID-WRITE on the create path
  # (`Content.Writer.do_create_document/5`'s rescue): a pool checkout dropped
  # from the queue, a `tcp recv: closed`, a statement killed with the
  # connection. Before this arm existed the raise escaped the Writer entirely
  # and Phoenix RenderErrors rendered it through `BarkparkWeb.ErrorJSON` as 500
  # `internal_error / "unknown error (DBConnection.ConnectionError)"` — the
  # WRONG CLASS of answer. `BarkparkCloud.Sites.Deploy.transient_refusal?/1`
  # grants retry grace by matching the error CODE and `internal_error` is not on
  # its transient list, and the CLI's `internal_error` hint says to "report the
  # request_id to the API operator": a condition that clears on its own was
  # described to every caller as a permanent server defect to escalate.
  #
  # WHY THE `code` IS "storage_unavailable" (the `dedup_unavailable` reasoning
  # above, applied a second time). One public code maps to ONE status —
  # `internal/cli/errors.go` keys the CLI exit code on `code` and
  # `internal/cli/errors_api_parity_test.go` refuses a code this file emits at
  # two statuses — and minting a brand-new code is a four-place change
  # (`@hints` → `known_codes/0` → the served OpenAPI `Error.code` enum behind a
  # drift gate → `docs/api-v1.md` §9 under a byte cap). This arm is the same
  # transient-storage SHAPE the sibling already wears: public, 503, CLI exit 8,
  # retry-is-the-right-reflex. `reason: "connection_unavailable"` discriminates
  # it from a media-volume fault and from the dedup-scan outage, exactly as
  # `:replay` does under "unauthorized".
  #
  # THE MESSAGE CARRIES THE AMBIGUITY. Unlike the dedup outage — where the scan
  # never ran, so provably nothing was written — a connection lost mid-write
  # leaves the caller unable to know whether the draft row landed. The Writer
  # builds that sentence (it names `bp doc ls task --perspective drafts`) and it
  # rides through verbatim, because telling a caller to "resend the identical
  # request" without telling them to CHECK FIRST walks them into the dedup wall
  # and a duplicate-of-your-own-first-attempt refusal.
  # THE READ TWIN (task-5a7f007878b56e6a). Same fault, same code, same status,
  # same `reason` — and a DIFFERENT hint, because the two-element arm below
  # tells the caller to CHECK WHETHER THE WRITE LANDED and a read wrote
  # nothing. Handing an SSR build "`bp doc ls task --perspective drafts`" for a
  # dropped SELECT is advice it cannot act on, and the whole point of naming
  # this fault was to stop mis-captioning it.
  #
  # THE SENTENCE THIS ARM EXISTS TO SAY: an empty answer is not an answer. The
  # deploy failures that produced this row were captioned "bp-doc-id marker is
  # empty" — a build that read zero documents, rendered an empty page and got
  # refused at the HEALTH gate after paying for the whole build. So the hint
  # tells the renderer to RETRY THE RENDER, never to publish what it managed to
  # read. A 503 here is a refusal the caller must not round down to "no rows".
  #
  # `code` stays "storage_unavailable" and `status` stays 503 for the reason the
  # sibling arm argues at length: `internal/cli/errors.go` keys the CLI exit on
  # `code`, and `errors_api_parity_test.go` refuses one code at two statuses.
  # This arm adds NO code to the §9 vocabulary and needs no CLI change.
  defp build({:error, {:connection_unavailable, :read, reason}}),
    do: %{
      code: "storage_unavailable",
      message: halt_message(reason),
      status: 503,
      reason: "connection_unavailable",
      hint:
        "Transient: the database connection dropped mid-READ. This request " <>
          "read nothing and CHANGED nothing — there is no partial write to " <>
          "reconcile, so the correct move is simply to resend the identical " <>
          "request. IF A BUILD OR SSR RENDER HIT THIS, RETRY THE RENDER — do " <>
          "not publish the page it produced. This 503 is a REFUSAL, not an " <>
          "empty result set: treating it as \"no documents\" is what turns a " <>
          "transient pool fault into a deploy that ships an empty page. If it " <>
          "keeps failing the database is degraded: an outage to report, not a " <>
          "document to fix."
    }

  defp build({:error, {:connection_unavailable, reason}}),
    do: %{
      code: "storage_unavailable",
      message: halt_message(reason),
      status: 503,
      reason: "connection_unavailable",
      hint:
        "Transient: the database connection dropped mid-write, so this write " <>
          "was neither confirmed nor refused on its merits. CHECK WHETHER IT " <>
          "LANDED before retrying — `bp doc ls task --perspective drafts` for " <>
          "a task, otherwise re-read the id you sent — then resend the " <>
          "identical request only if it did not. If it keeps failing the " <>
          "database is degraded: an outage to report, not a document to fix."
    }

  # The publish wall's label spine (authoring-excellence D5): the document
  # failed `Barkpark.Content.LabelSpine.validate` at publish and is not in the
  # legacy exemption ledger. 422 with the validator's documentation-grade
  # details (field / rule / fix per violation) verbatim, so the one agent
  # retry can be exact. A NEW top-level atom — deliberately NOT the
  # task-scoped invalid_task_content and NOT the plugin {:halted, _} shape
  # (this is core enforcement, not a plugin veto).
  defp build({:error, {:label_spine, details}}),
    do: %{
      code: "label_spine",
      message: "document failed the publish wall's label spine",
      status: 422,
      details: details
    }

  defp build({:error, {:invalid_paper_structure, details}}),
    do: %{
      code: "invalid_paper_structure",
      message: "paper contains block content that readers cannot render",
      status: 422,
      details: details
    }

  defp build({:error, {:invalid_epic_paper_quality, details}}),
    do: %{
      code: "invalid_epic_paper_quality",
      message: "canonical Epic Paper failed the publish-quality floor",
      status: 422,
      details: details
    }

  # Find-or-create gate (task-obsession layer 1): a new task duplicates an
  # existing one. 409 Conflict; the similar-candidate list rides in `details` so
  # the CLI/SDK can show the author which task to claim/extend, or which id to
  # pass in `distinct_from` to confirm it is genuinely different.
  defp build({:error, {:duplicate_task, payload}}) when is_map(payload),
    do: %{
      code: "duplicate_task",
      message: Map.get(payload, :message, "task duplicates an existing task"),
      status: 409,
      details: Map.take(payload, [:similar, :advise])
    }

  # THE ONE RULE, READ SIDE (task-49eef068420df918 + task-baf9b74a0ffc83f4).
  # `Barkpark.Tasks.TwinResolver` RAISES this rather than picking a row when a
  # task doc_id lives in more than one dataset and the caller named none. 409 —
  # the `conflict` family: a resource-STATE collision, never a server fault, so
  # it must not collapse to `internal_error` on the RenderErrors path (the
  # pass-through clause in `BarkparkWeb.ErrorJSON` is what keeps this body).
  # `details.datasets` is the caller's remedy: it names every dataset that holds
  # the id, which is exactly what `?dataset=` needs.
  defp build({:error, %Barkpark.Tasks.AmbiguousTwinError{} = e}),
    do: %{
      code: "ambiguous_dataset",
      message: e.message,
      status: 409,
      details: %{doc_id: e.doc_id, datasets: e.datasets}
    }

  # THE ONE RULE, PRODUCER SIDE (task-49eef068420df918 C2).
  # `Barkpark.Tasks.DatasetTwinFence` refuses a task birth that would put an
  # existing (doc_id, type) into a SECOND dataset of the same workspace+project
  # — the 2026-08-07 sequence that made the eleven live twins. 409, same family
  # as `duplicate_task`: the row is not invalid, the LEDGER state collides.
  defp build({:error, {:dataset_twin, payload}}) when is_map(payload),
    do: %{
      code: "dataset_twin",
      message:
        Map.get(payload, :message, "task id already exists in another dataset of this project"),
      status: 409,
      details: Map.take(payload, [:doc_id, :datasets, :dataset, :advise])
    }

  # Publish dedup wall (authoring-excellence E4): a publish near-duplicates an
  # already-published document. 409 Conflict; the incumbent published id rides in
  # `details.duplicate_of` so the author can claim/extend it, and `details.similar`
  # lists every near-match with its similarity score. UNLIKE `duplicate_task`
  # above, this code carries a registered `@hints` entry (so it is a member of
  # `known_codes/0` and truthful in the served OpenAPI enum) — the drift-guard is
  # a tautology, so a DELIBERATE membership test pins it (see errors_test.exs).
  # One project owns a public /papers/<slug> (`Papers.SlugOwner`): 409, nothing published.
  defp build({:error, {:slug_taken, %{slug: slug, message: message}}}),
    do: %{code: "slug_taken", message: message, status: 409, details: %{slug: slug}}

  defp build({:error, {:duplicate_of, payload}}) when is_map(payload),
    do: %{
      code: "duplicate_of",
      message: Map.get(payload, :message, "document duplicates an already-published document"),
      status: 409,
      details: Map.take(payload, [:duplicate_of, :similar, :advise])
    }

  # Authoring-excellence publish wall, E3 gate (TagRegistry.validate_publish):
  # a publish referenced weighted tags[].tag names with no PUBLISHED type:tag
  # doc in the dataset scope. 422 with the unknown names and the trgm-nearest
  # registered tags in `details`, so an authoring agent's retry is one edit
  # away. NEW top-level code per charter D1 — never reuses the task-scoped
  # `invalid_task_content` or the plugin `{:halted, _}` shape.
  defp build({:error, {:unknown_tag, payload}}) when is_map(payload) do
    unknown = Map.get(payload, :unknown, [])

    %{
      code: "unknown_tag",
      message: "publish references unregistered tag(s): " <> Enum.join(unknown, ", "),
      status: 422,
      details: Map.take(payload, [:unknown, :suggestions])
    }
  end

  # A write's `dataset` STRING was REFUSED by dataset-row resolution
  # (WriteScope fail-closed contract, felix-w26-bl-write-scope-swallow-nil):
  # the Tenancy.Dataset changeset rejected the slug (format/length). 422 under
  # the canonical `validation_failed` code — already an @hints member, so
  # known_codes/OpenAPI are untouched — with the changeset messages re-keyed
  # under "dataset" (the key the caller actually sent; the row's :slug is an
  # internal name). Replaces the old silent degrade to a dataset_id=NULL stamp.
  defp build({:error, {:invalid_dataset, details}}) when is_map(details),
    do: %{
      code: "validation_failed",
      message: "dataset failed validation",
      status: 422,
      details: details
    }

  # validation_failed for an input that is NOT a document (a query parameter, a
  # webhook body): the caller names WHAT failed (`subject`, e.g. "query parameter
  # order") and the fix. The changeset arm below says "document failed
  # validation" and its code-keyed hint points at a schema, which misled callers
  # who never sent a document (task-7f0e58f885c3e363). Same code, status and
  # `details` shape, so clients keying on `validation_failed` are unaffected.
  defp build({:error, {:validation_failed, subject, details, hint}})
       when is_binary(subject) and is_map(details) and is_binary(hint),
       do: %{
         code: "validation_failed",
         message: "#{subject} failed validation",
         status: 422,
         details: details,
         hint: hint
       }

  # A NUL in a task or session write: the changeset refusal's shape.
  defp build({:error, %Barkpark.Content.NulByteError{field: field, message: message}}),
    do: %{
      code: "validation_failed",
      message: "document failed validation",
      status: 422,
      details: %{field => [message]}
    }

  defp build({:error, %Ecto.Changeset{} = cs}) do
    case Barkpark.Content.DocumentSize.refusal(cs) do
      {limit, size} -> document_too_large(limit, size)
      nil -> changeset_validation_failed(cs)
    end
  end

  defp build({:error, {:document_too_large, limit, size}}), do: document_too_large(limit, size)

  # Task content validation (Content.validate_task_kind → Tasks.
  # validate_kind_content): a per-field errors map, e.g. %{"kind" => ["is
  # required"]}. Before this clause it fell through to the catch-all and a
  # missing `kind` surfaced as a bare 500 "unknown error" — a validation
  # failure with ZERO signal about what to fix (found by the typed-verbatim
  # cheatsheet pass, 2026-06-10).
  # Publish and enforcing writes use the same per-field 422 envelope.
  defp build({:error, {:schema_validation_failed, errors}}) when is_map(errors) do
    %{
      code: "validation_failed",
      message: "document content failed schema validation",
      status: 422,
      details: errors
    }
  end

  # Same ENFORCE arm, PLUS the structured findings list (task-1dac662bed153203):
  # `details` is byte-identical to the 2-tuple clause above (same `errors` map,
  # same key, same strings) — `findings` is a purely additive sibling a caller
  # opts into reading for a per-code sentence (barkpark-studio), never a
  # replacement for `details`.
  defp build({:error, {:schema_validation_failed, errors, findings}})
       when is_map(errors) and is_list(findings) do
    %{
      code: "validation_failed",
      message: "document content failed schema validation",
      status: 422,
      details: errors,
      findings: Enum.map(findings, &finding_wire/1)
    }
  end

  # Owner ruling #47: publish refuses a scalar or reference list holding an
  # empty row. `details` names each field with one message per empty row.
  defp build({:error, {:empty_list_members, errors}}) when is_map(errors) do
    %{
      code: "validation_failed",
      message: "publish refused: a list field has an empty row; fill it in or remove it",
      status: 422,
      details: errors
    }
  end

  # A non-admin client write changed a field the schema marks `readOnly`
  # (`Barkpark.Content.ReadOnlyFields`, owner ruling #35). The canonical
  # `validation_failed` code and per-field `details` map, so clients keying on
  # `validation_failed` need no new branch.
  defp build({:error, {:read_only_fields, fields}}) when is_list(fields) do
    %{
      code: "validation_failed",
      message: "document changes read-only field(s): " <> Enum.join(fields, ", "),
      status: 422,
      details:
        Map.new(fields, fn field ->
          {field,
           [
             "is read-only: the server sets this field. Leave it out or send its " <>
               "stored value; only an admin can change it."
           ]}
        end)
    }
  end

  defp build({:error, {:invalid_task_content, errors}}) when is_map(errors) do
    %{
      code: "validation_failed",
      message: "task content failed validation",
      status: 422,
      details: errors
    }
  end

  # A schema upsert (`POST /v1/schemas/:dataset`) whose `fields` payload is
  # structurally invalid — `SchemaDefinition.parse/2` rejected it (missing field
  # name, unknown v2 type, reserved `plugin:` prefix, non-list fields, …). Fail
  # CLOSED with a 422 at write time under the canonical `validation_failed` code,
  # instead of persisting the bad definition and blowing up later when a document
  # of the type is validated. The parse reason rides in `details` so the caller
  # can see exactly which rule tripped.
  defp build({:error, {:invalid_schema_fields, reason}}),
    do: %{
      code: "validation_failed",
      message: "schema fields failed validation: #{schema_reason(reason)}",
      status: 422,
      details: %{reason: schema_reason(reason)}
    }

  # DELETE /v1/schemas/:dataset/:name refused because documents of the type still
  # exist — deleting the schema would orphan them (afterwards every public read
  # of those docs 404s, since `schema_public?` is false). 409 Conflict; the
  # caller either deletes the documents first or repeats with `?force=true`. The
  # orphan `count` rides in `details` so the caller can gauge the blast radius.
  # Delete and unpublish both return 409 while other documents still hold
  # strong references. The caller can fix the referrers listed in the details
  # or set `"force": true` on the operation.
  defp build({:error, {:document_referenced, id, referrers}}) when is_list(referrers),
    do: %{
      code: "document_referenced",
      message:
        "#{id} is referenced by #{length(referrers)} document(s); " <>
          "remove those references, or set \"force\": true on the operation",
      status: 409,
      details: %{id: id, referrers: referrers}
    }

  defp build({:error, {:schema_has_documents, count}}) when is_integer(count),
    do: %{
      code: "schema_has_documents",
      message:
        "schema still has #{count} document(s) of this type; " <>
          "delete them, or force it to remove the schema and orphan them " <>
          "(bp: --force; HTTP: ?force=true)",
      status: 409,
      details: %{count: count}
    }

  defp build({:error, :rate_limited}),
    do: %{code: "rate_limited", message: "rate limit exceeded", status: 429}

  # The media storage write path (Media.upload) could not persist the blob —
  # ENOSPC / EACCES / read-only mount. 503 Service Unavailable (transient,
  # retryable) with the canonical envelope, so a disk fault returns a typed
  # error instead of an uncaught File.*! raise → bare 500.
  defp build({:error, :storage_unavailable}),
    do: %{
      code: "storage_unavailable",
      message: "media storage is temporarily unavailable",
      status: 503
    }

  # A media upload was rejected by the config-gated allowlist (Media.upload →
  # validate_upload): the server-derived MIME / extension is not in the operator's
  # allowlist. 422 Unprocessable Entity with the canonical envelope. Only fires
  # when an allowlist is configured — an unconfigured server is allow-all and
  # never emits this.
  defp build({:error, :unsupported_media_type}),
    do: %{
      code: "unsupported_media_type",
      message: "media type is not allowed",
      status: 422
    }

  # A media upload exceeded the config-gated per-upload byte cap (Media.upload →
  # validate_upload). Reuses the canonical `payload_too_large`/413 envelope the
  # endpoint's 100 MB body bound also emits, so a caller keys on one code for
  # "too big" regardless of which bound tripped. Only fires when max_upload_bytes
  # is configured — an unconfigured server has no media-layer cap.
  defp build({:error, :payload_too_large}),
    do: %{
      code: "payload_too_large",
      message: "media file exceeds the maximum allowed size",
      status: 413
    }

  # The plug names the spent budget (task-fba67efa7f61c678) and when it refills.
  defp build({:error, :rate_limited, %{retry_after: retry_after, budget: budget}}),
    do: %{
      status: 429,
      code: "rate_limited",
      message:
        "too many requests: this #{if budget.principal == "ip", do: "IP", else: "token"}'s #{budget.class} budget " <>
          "(#{budget.per_minute} per minute, #{budget.scope}) is spent; " <>
          "a request is admitted again in #{retry_after} s",
      details: %{
        retry_after: retry_after,
        resets_at:
          DateTime.utc_now()
          |> DateTime.add(retry_after, :second)
          |> DateTime.truncate(:second)
          |> DateTime.to_iso8601(),
        budget: budget
      }
    }

  defp build({:error, :rate_limited, %{retry_after: retry_after}}),
    do: %{
      status: 429,
      code: "rate_limited",
      message: "too many requests",
      details: %{retry_after: retry_after}
    }

  # Write admission (C083, Barkdown migration): a dedicated instance that is
  # draining or holding writes for a library switch refuses new writes. Same
  # public 503 transient shape as `storage_unavailable` above, for the same
  # reason: one code, one status, retry is the right reflex, and `reason`
  # discriminates. `admission_closed` means hold in progress; `unavailable` or
  # `unconfigured` means the instance is enabled for admission but its
  # coordinator is not running, which fails closed rather than writing.
  defp build({:error, {:write_admission, reason}}) when is_atom(reason),
    do: %{
      code: "storage_unavailable",
      message: "writes are not admitted while this instance is being switched",
      status: 503,
      reason: "write_admission_#{reason}",
      hint:
        "Transient: this instance is holding writes for a migration step, so " <>
          "nothing was stored or refused on its merits. Retry once the switch " <>
          "completes; if it persists, the instance needs explicit recovery."
    }

  defp build({:error, reason}) when is_binary(reason),
    do: %{code: "internal_error", message: reason, status: 500}

  # A JSON route refused the request's Accept header: `plug(:accepts, ["json"])`
  # raised Phoenix.NotAcceptableError, which BarkparkWeb.ErrorJSON maps here
  # (task-701191424b8d15e8). It was an `internal_error` 406 with a "Retry
  # shortly" hint, which sent the caller to resend the same header forever.
  defp build({:error, :not_acceptable}),
    do: %{
      code: "not_acceptable",
      message: "the Accept header names no format this route can return",
      status: 406
    }

  # THE DELIBERATE "no fault in scope" SENTINEL, narrowed OUT of the catch-all.
  # `BarkparkWeb.ErrorJSON` renders `{:error, :unknown}` when Phoenix's
  # RenderErrors hands it a 500 carrying no `:kind`/`:reason` at all — there is
  # genuinely nothing to name, and its moduledoc promises the message is then
  # exactly "unknown error". Giving it its own clause is what lets the catch-all
  # below speak and LOG freely: every term that still reaches the catch-all is by
  # definition an unanticipated shape, never this one, so its log line is signal
  # rather than noise.
  defp build({:error, :unknown}),
    do: %{code: "internal_error", message: "unknown error", status: 500}

  # A POOL OR QUEUE TIMEOUT RETURNED AS A VALUE (task-61dbf8a21cd155d1).
  #
  # On a 2 vCPU test instance on 2026-11-03 a `bp import` batch got 500
  # `internal_error` after 15 s, and the server logged "no build/1 clause
  # matched" for a `DBConnection.ConnectionError`. The raised form of that fault
  # is typed already: the mutate batch rescue, the Writer rescue and
  # `BarkparkWeb.ErrorJSON` answer 503. The RETURNED form, an
  # `{:error, %DBConnection.ConnectionError{}}` or a tagged tuple carrying one,
  # fell through to the catch-all below. The import client shrinks and resends a
  # batch only on 503 `storage_unavailable`, so a 500 stopped the import.
  #
  # Only the two timeouts the pool itself raises are typed here. A queue drop
  # (`reason: :queue_timeout`, `DBConnection.ConnectionPool.drop/2`) handed over
  # no connection. A checkout deadline ("timed out because it queued and checked
  # out the connection for longer than Nms") disconnected the connection inside
  # the caller's transaction, which then rolled back. Both are transient and a
  # resend is the right move. Every other connection fault, such as a socket
  # closed mid-statement, keeps the catch-all's 500, the same split
  # `BarkparkWeb.PoolOverload.status/1` makes for the raised form.
  #
  # The answer is the `connection_unavailable` write arm above: 503
  # `storage_unavailable`, its hint says to check whether the write landed. The
  # message is fixed and never carries the exception text, which names a pid
  # and a stack location.
  defp build({:error, %DBConnection.ConnectionError{} = e} = term),
    do: pool_timeout_or_unmatched(e, term)

  defp build({:error, {tag, %DBConnection.ConnectionError{} = e}} = term) when is_atom(tag),
    do: pool_timeout_or_unmatched(e, term)

  # A CANCELLED STATEMENT IN A WRITE (task-0f07d4c008199ba0, rehearsal #24192).
  #
  # When the 15 s checkout deadline above fires while a statement is running,
  # the pool disconnects and Postgres cancels that statement. The write then
  # raises `Postgrex.Error` SQLSTATE 57014 (`:query_canceled`) instead of the
  # `DBConnection.ConnectionError`, and the batch transaction rolls back. A
  # statement cut off by `statement_timeout` raises the same code. Both are
  # transient, the transaction applied nothing, and a smaller resend is the
  # right move. The mutate batch hands the raised form here as a value. The
  # answer is the same write arm and the same fixed message as a pool timeout.
  defp build({:error, %Postgrex.Error{} = e} = term),
    do: query_canceled_or_unmatched(e, term)

  defp build({:error, {tag, %Postgrex.Error{} = e}} = term) when is_atom(tag),
    do: query_canceled_or_unmatched(e, term)

  # ── CATCH-ALL: an unanticipated reason term. NEVER BARE, NEVER SILENT ───────
  #
  # This clause used to render `message: "unknown error"` and log nothing, so an
  # operator holding the request_id learned exactly two things: that it was a
  # 500, and nothing else. THE REMEDY FOR THAT ALREADY EXISTED — TWICE — AND THE
  # CODE PATH ROUTES AROUND BOTH:
  #
  #   * the 2026-08-09 fault-family fix (#11364), which makes a crash-path 500
  #     name its fault family, lives in `BarkparkWeb.ErrorJSON` — and a RETURNED
  #     `{:error, term}` never reaches ErrorJSON at all; and
  #   * `BarkparkWeb.FallbackController`'s "NEVER SILENT ON 5xx" log
  #     (task-96d8ab2b582818a4) fires only for controllers that actually delegate
  #     to it — `BarkparkWeb.MutateController`, the write door the whole task
  #     ledger is filed through, declares `action_fallback` but renders these
  #     envelopes itself from `Errors.to_envelope/2`, so it never triggers.
  #
  # Both remedies are therefore re-seated HERE, in the one place every caller of
  # `to_envelope/2` inherits them without a controller edit: the message carries
  # a shape DESCRIPTOR in the same `unknown error (<family>)` form ErrorJSON
  # established, and the term is logged BEFORE the envelope is returned. A caller
  # that also routes through FallbackController now logs twice; two lines about
  # one defect is the cheap side of that trade.
  #
  # WHAT IS DISCLOSED, AND WHAT IS NOT. The descriptor speaks TAGS and TYPE NAMES
  # only — `{:some_tag, map}`, `%Ecto.StaleEntryError{}`, `:whatever` — never a
  # value. Binaries, numbers, list elements and map KEYS (which is where a JSON
  # body's caller-supplied strings land) all collapse to a type name, so no
  # document field, token, filter string or user text can ride out on a 500. The
  # full term is still `inspect`ed into the SERVER-SIDE log, bounded exactly as
  # FallbackController already bounds it.
  #
  # The `code` stays byte-identical "internal_error":
  # `BarkparkCloud.Sites.Deploy.transient_refusal?/1` grants its retry grace by
  # matching the CODE, and moving it turns that grace terminal (error_json.ex).
  defp build(other), do: unmatched(other)

  defp unmatched(other) do
    descriptor = reason_descriptor(other)

    Logger.error(
      "Barkpark.Content.Errors: no build/1 clause matched a returned error term — " <>
        "rendering 500 internal_error (#{descriptor}). " <>
        "term=#{inspect(other, limit: 25, printable_limit: 500)}"
    )

    %{code: "internal_error", message: "unknown error (#{descriptor})", status: 500}
  end

  defp pool_timeout_or_unmatched(%DBConnection.ConnectionError{} = e, term) do
    if pool_timeout?(e) do
      Logger.error(
        "Barkpark.Content.Errors: a database pool timeout came back as a returned " <>
          "error term — answering 503 storage_unavailable/connection_unavailable " <>
          "(#{reason_descriptor(term)})"
      )

      build(
        {:error,
         {:connection_unavailable,
          "the database connection pool timed out before this request finished. " <>
            "Nothing was refused on its merits and this is transient. A write batch " <>
            "is one transaction, so a timed-out batch applied nothing unless the " <>
            "connection was lost at commit. Re-read the ids you sent before " <>
            "resending the identical request."}}
      )
    else
      unmatched(term)
    end
  end

  defp query_canceled_or_unmatched(%Postgrex.Error{} = e, term) do
    if query_canceled?(e) do
      Logger.error(
        "Barkpark.Content.Errors: a write statement was cancelled (57014) " <>
          "— answering 503 storage_unavailable/connection_unavailable " <>
          "(#{reason_descriptor(term)})"
      )

      build(
        {:error,
         {:connection_unavailable,
          "the database cancelled a statement in this write before it finished, " <>
            "most often because the connection timed out under load. Nothing was " <>
            "refused on its merits and this is transient. A write batch is one " <>
            "transaction, so a cancelled batch applied nothing. Re-read the ids you " <>
            "sent, then resend the request, smaller if it was a large batch."}}
      )
    else
      unmatched(term)
    end
  end

  @doc false
  # Public so the mutate batch can tell a cancelled statement from every other
  # raised `Postgrex.Error`, which keeps propagating.
  def query_canceled?(%Postgrex.Error{postgres: %{code: :query_canceled}}), do: true
  def query_canceled?(_), do: false

  @doc false
  # Public for the test that pins which connection faults count as a pool
  # timeout. A queue drop carries `reason: :queue_timeout`. The checkout
  # deadline is a plain `:error` struct, so its message is what names it.
  def pool_timeout?(%DBConnection.ConnectionError{reason: :queue_timeout}), do: true

  def pool_timeout?(%DBConnection.ConnectionError{message: message}) when is_binary(message),
    do: String.contains?(message, "checked out the connection for longer than")

  def pool_timeout?(_), do: false

  # `Validation.finding()` (`%{path:, message:, code:, params:}`) onto the
  # wire: `code` is an atom internally (pinned to `Validation.known_codes/0`)
  # and becomes its string name here, same convention as every other `code`
  # this module emits.
  defp finding_wire(%{path: path, message: message, code: code, params: params}) do
    %{path: path, message: message, code: Atom.to_string(code), params: params}
  end

  # Longest descriptor the envelope will carry. A pathological term (a deeply
  # nested tuple) can only cost this many graphemes of the message.
  @descriptor_max_chars 120

  # `{:error, reason}` is described by its REASON — the tag the caller actually
  # returned. Anything else (a bare term, or an unmatched 3-tuple such as
  # `{:error, :rate_limited, opts}`) is described whole.
  defp reason_descriptor({:error, reason}), do: clamp_descriptor(term_family(reason))
  defp reason_descriptor(term), do: clamp_descriptor(term_family(term))

  # A struct is named by its MODULE (a compile-time name); a tuple by its
  # elements' families, so a tagged tuple keeps its tag; everything else by its
  # type name alone.
  defp term_family(%{__struct__: mod}), do: "%#{inspect(mod)}{}"

  defp term_family(tuple) when is_tuple(tuple),
    do: "{" <> (tuple |> Tuple.to_list() |> Enum.map_join(", ", &term_family/1)) <> "}"

  defp term_family(term), do: type_name(term)

  # Atoms are code-authored vocabulary — every `{:error, tag}` in this tree is a
  # literal, and a decoded JSON body yields STRINGS, never atoms — so an atom is
  # spoken verbatim; it is the part an operator routes on. Everything that can
  # carry caller bytes is reduced to its type and nothing else.
  defp type_name(v) when is_atom(v), do: inspect(v)
  defp type_name(v) when is_binary(v), do: "binary"
  defp type_name(v) when is_bitstring(v), do: "bitstring"
  defp type_name(v) when is_integer(v), do: "integer"
  defp type_name(v) when is_float(v), do: "float"
  defp type_name(%{__struct__: mod}), do: "%#{inspect(mod)}{}"
  defp type_name(v) when is_map(v), do: "map"
  defp type_name(v) when is_list(v), do: "list"
  defp type_name(v) when is_function(v), do: "function"
  defp type_name(v) when is_pid(v), do: "pid"
  defp type_name(v) when is_reference(v), do: "reference"
  defp type_name(v) when is_port(v), do: "port"
  defp type_name(_v), do: "term"

  defp clamp_descriptor(s) when byte_size(s) <= @descriptor_max_chars, do: s
  defp clamp_descriptor(s), do: String.slice(s, 0, @descriptor_max_chars) <> "…"

  # A halt reason is normally a human string the plugin author chose; use it
  # verbatim so "plugin authors can rely on it" stays true. Fall back to a
  # descriptive line for structured/blank reasons so the message is never empty.
  defp halt_message(reason) when is_binary(reason) and reason != "", do: reason

  defp halt_message(reason),
    do: "mutation vetoed by a plugin lifecycle hook: #{inspect(reason)}"

  # Render a `SchemaDefinition.parse/2` error term into a short, caller-facing
  # phrase. A `{tag, detail}` tuple keeps its detail (e.g. the reserved field
  # name); a bare atom is spelled out; anything else is inspected verbatim.
  defp schema_reason({tag, detail}) when is_atom(tag),
    do: "#{humanize_atom(tag)} (#{inspect(detail)})"

  defp schema_reason(reason) when is_atom(reason), do: humanize_atom(reason)
  defp schema_reason(reason), do: inspect(reason)

  defp humanize_atom(atom), do: atom |> to_string() |> String.replace("_", " ")

  # Code-keyed DEFAULT hint. A `build/1` arm that already set its own `:hint`
  # has spoken more precisely than the code-wide table can — two arms may share
  # one `code` and still need different fixes (`:forbidden` vs
  # `:forbidden_membership`) — so the arm's hint wins.
  defp put_hint(%{hint: hint} = env) when is_binary(hint) and hint != "", do: env

  defp put_hint(env) do
    case @hints[env.code] do
      nil -> env
      hint -> Map.put(env, :hint, hint)
    end
  end

  defp put_request_id(env, conn) do
    case request_id(conn) do
      nil -> env
      id -> Map.put(env, :request_id, id)
    end
  end

  defp request_id(conn) do
    case Logger.metadata()[:request_id] do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        case conn do
          %Plug.Conn{} ->
            case Plug.Conn.get_resp_header(conn, "x-request-id") do
              [id | _] when is_binary(id) and id != "" -> id
              _ -> nil
            end

          _ ->
            nil
        end
    end
  end

  # Owner ruling #39: one document over the configured size cap. 413 (the
  # request is too large for this door), named so a client can tell it from
  # the transport-level `payload_too_large`.
  defp document_too_large(limit, size) do
    %{
      code: "document_too_large",
      message:
        "the document is #{size} bytes of JSON (title + content), over this server's #{limit}-byte limit per document",
      status: 413,
      details: %{"limit_bytes" => limit, "size_bytes" => size}
    }
  end

  defp changeset_validation_failed(cs) do
    details =
      Ecto.Changeset.traverse_errors(cs, fn {msg, opts} ->
        Enum.reduce(opts, msg, fn {k, v}, acc ->
          String.replace(acc, "%{#{k}}", to_string(v))
        end)
      end)

    %{
      code: "validation_failed",
      message: "document failed validation",
      status: 422,
      details: details
    }
  end
end
