<!-- doc-tier: agent | canonical-for: cli-error-exit-mapping | budget: 2500tok -->
# Barkpark CLI — Error-code ↔ Exit-code Table (M0 frozen)

> This is the canonical mapping (contract spine rule #3). Some commands choose
> their own exit: see "Commands with their own exits".

## How the mapping works

Every coded error from the Barkpark API arrives in the v1 envelope shape:

```json
{ "error": { "code": "<string>", "message": "<string>", "details": { … }, "request_id": "…" } }
```

The CLI maps `error.code` to an exit code, not the HTTP status: one status covers
many codes (409 is both `rev_mismatch` and `conflict`), and a status can drift.

When the code is not in the table, or there is none, the body's shape decides:

| Body | Exit |
|---|---|
| `error.code` is unknown | `1` |
| Bare-string `error`, or `ok:false` with a `reason`, and the string is unknown | `2` |
| `error.message` and no `code` | `2`, or `4` when the message contains "not found", "no such" or "does not exist" |
| No known error shape (a gateway's HTML page) | By HTTP status: 429→`7`, 5xx→`8`, 401/403→`3`, 404/410→`4`, other 4xx→`2`, else `1`. The body is cut to 200 characters. |

**Compound reason tokens.** Many tasks-API reasons carry their detail inline as
`<family>:<detail>` (`not_holder:<worker>`, `criteria_unmet:<i,j>`, …). The CLI
looks up the literal token first, then the part before the first `:`
(`lookupExit`, `internal/cli/errors.go`). The coded envelope and both string
shapes use that one lookup. A known `reason` beside a bare-string `error` wins over
it (not over `halted` or `not_found`): `forbidden` with `no_team` exits `1`.

**Retryability is what 5 vs 6 encodes** for the stamp/close family: `6` means the
world moved (re-read/re-claim, then retry); `5` means the request itself is wrong
and a verbatim retry can never work.

## The stable exit-code scheme

> **Codes 0–5 are byte-identical in meaning to the published CLI handbook (§29);
> 6–9 are purely ADDITIVE. No handbook code meaning is redefined.**

| Exit | Bucket | Meaning |
|---|---|---|
| `0` | success | Command completed. |
| `1` | generic / unexpected | Other / network / timeout; the fallback for an unknown envelope `code`. |
| `2` | usage / unknown command | Bad arguments, malformed request body, unknown command/sub-command. |
| `3` | auth / forbidden | Missing/invalid credential or insufficient permission. |
| `4` | not-found | Resource or schema does not exist. |
| `5` | validation | Document/payload failed schema or op validation (the message names the field). |
| `6` | conflict | Optimistic-concurrency / write-conflict / precondition failure (ADDITIVE). |
| `7` | rate-limited | Throttled; honor `Retry-After` (ADDITIVE). |
| `8` | server (5xx) | Server-side `internal_error` / 5xx fallthrough (ADDITIVE). |
| `9` | ambiguous write | `bp task create` sent the request, and the task may or may not exist. Check with the printed command; do not resend (ADDITIVE). |

## The canonical table

The codes are **verbatim** from the API (`Barkpark.Content.Errors.build/1` plus the
direct emitters), and so is the HTTP status.

| `code` | HTTP status | Exit | Meaning | CLI message guidance |
|---|---|---|---|---|
| *(no error; success)* | 2xx | `0` | Command succeeded. | Print the result (or the minimal receipt on writes). |
| `not_found` | 404 | `4` | Resource (doc/media/task/etc.) does not exist. | `not found: <noun> <id>` — suggest `barkpark <noun> ls`. |
| `unauthorized` | 401 | `3` | Missing or invalid credential. | `authentication required` — suggest `barkpark login`. |
| `unauthorized` (+`reason:"replay"`) | 401 | `3` | Idempotency-key replay rejected. | `request replayed; retry with a fresh key`. |
| `forbidden` | 403 | `3` | Authenticated but lacks permission. | `forbidden: token lacks <tier> for this command`. |
| `cors_forbidden` | 403 | `3` | Origin not allowed (browser-origin path). | `origin not permitted` — rare from the CLI; treat as auth. |
| `csrf_required` | 403 | `3` | CSRF token missing (session-cookie path). | `csrf required` — rare from the CLI; treat as auth. |
| `forbidden_field` | 422 | `3` | Filter/order over a field the caller may not read. | `forbidden field: <field>` — use a token that can read it (keys on code, not the 422). |
| `malformed` | 400 | `2` | Request body/args were invalid. | `bad request: <message>` — name the arg. |
| `invalid_filter` | 400 | `2` | Unknown filter operator, or a `filter[<key>]` the route cannot honour (`GET /v1/tasks`). | `invalid filter operator: <op>` — print the valid set from the message. |
| `validation_failed` | 422 | `5` | Document failed schema validation. | `validation failed` — print `details`/`errors` paths. |
| `field_conflict` | 422 | `5` | Another editor changed the fields in `details.fields`. | Fetch the document, merge those fields, and retry with the current `_rev`. |
| `invalid_paper` | 422 | `5` | Bulldocs paper payload invalid. | `invalid paper: <message>`. |
| `malformed_op` | 422 | `5` | Bulldocs block-op malformed. | `malformed op: <message>`. |
| `invalid_op` | 422 | `5` | Bulldocs/PortableDoc op rejected. | `invalid op: <message>`. |
| `block_not_found` | 422 | `5` | Patch target block id absent (dynamic). | `block not found: <block_id>`. |
| `type_mismatch` | 422 | `5` | Patch op type mismatch (dynamic). | `type mismatch in op`. |
| `duplicate_id` | 422 | `5` | Patch would create a duplicate block id (dynamic). | `duplicate id: <id>`. |
| `invalid_path` | 422 | `5` | Blob push rejected: the path failed the server-blob allowlist (traversal, absolute, malformed segment) before any disk write. | `invalid blob path: <path>` — use the server-generated `YYYY/MM/<slug>-<hex8>.<ext>` sidecar path. |
| `empty_body` | 422 | `5` | Blob push rejected: zero-byte body (usually a mislabeled content-type `Plug.Parsers` consumed). | `empty blob body` — send raw bytes as `application/octet-stream`. |
| `rev_mismatch` | 409 | `6` | Optimistic-concurrency revision mismatch. | `conflict: document changed; re-fetch and retry`. |
| `paper_exists` | 409 | `6` | Create-only slug is occupied. | Choose a new slug; existing content is preserved. |
| `slug_taken` | 409 | `6` | Another project owns this `/papers/<slug>`; nothing published. | Use another slug. |
| `paper_not_in_scope` | 409 | `6` | Anchored push for a Paper this token may not write; nothing written. | Pull with a token seated in its workspace, or push from rev 0. |
| `precondition_failed` | 412 | `6` | `ifRev` precondition failed (carries `expected`/`actual`). | `precondition failed: expected rev <e>, got <a>`. |
| `conflict` | 409 | `6` | Generic write conflict. | `conflict: <message>` — retry or re-fetch. |
| `halted` | 409 | `6` | Plugin lifecycle veto (canonical envelope). | `halted: <message>` — the plugin's reason. The bare-string shape is handled too (below); both bucket to `6`. |
| `fenced_off` · `stale_claim` · `stale_rev` · `not_ready` · `blocked_by_unsatisfied_deps` · `resource_conflict` · `already_claimed`† | 409 | `6` | Task claim/close contention (`/v1/tasks/*` `ok:false` reasons). †`already_claimed` is a defensive CLI mapping (`internal/cli/errors.go`); the API does not emit it. | Re-claim / re-fetch; `resource_conflict` carries `conflicts[]` naming the holders. |
| `not_holder` · `not_in_progress` | 409 | `6` | Stamp/close refused: the lease moved (another worker holds the claim) or the task left `in_progress`. Minted COMPOUND — `not_holder:<worker>`, `not_in_progress:<status>` (`tasks_controller/params.ex`). | `bp task get`, re-claim under your worker id, retry — RETRYABLE. |
| `doc_changed_since_claim` · `claimed_has_worker` | 409 | `6` | The brief changed under your claim, or a named worker holds it. | Re-read / reconcile, then retry (the CLI hint names the recovery). |
| `acknowledgement_unposted` | 409 | `5` | The task was born from an OUTSIDER's GitHub issue (`gh-<num>`) and its `ack_gate` criterion is unmet, so a `done`/`cancelled` close would end the row with the reporter never told. Compound: `acknowledgement_unposted:<issue>`. | Post the outcome on the issue and stamp the criterion with the comment URL — or `--set ack_override="<why not>"`. NOT retryable as sent; `criteria_override` does not discharge it. |
| `criteria_mismatch` · `criteria_index_out_of_range` · `criterion_text_required` · `note_required` · `invalid_criteria` · `evidence_required` · `observed_rev_required` | 409/422 | `5` | Stamp payload guards: `--criterion-text` mismatches the row at `--criterion N`, the index is off the end, a `--met` without its text or without evidence, a `--miss` without a note, a criteria payload of the wrong shape, or a withdrawal with no live claim to fence against. | Fix the flag and re-send (`observed_rev_required`: pin `--observed-rev <rev>`) — NOT retryable. |
| `criteria_unmet` · `criteria_raised_on_abandon` | 409 | `5` | A `done` close over criteria unmet ON THE TASK AS STORED (flips in the same close do not count), or a `cancelled`/`blocked` close that would RAISE a `met` false→true — a cancel may ABANDON criteria, never assert them (`tasks/close.ex`). Both compound: `:<i,j>`, 0-based. | `bp task stamp` each criterion, or `--set criteria_override="<why anyway>"` — which does NOT discharge `criteria_raised_on_abandon`: drop the `met` flips instead. NOT retryable as sent. |
| `invalid_lifecycle` · `sentinel_worker_id` | 409 | `5` | A terminal status the transition table disallows (`tasks/close.ex`), or a placeholder worker id — `none`, `null`, `nil`, `-` (`tasks/internal.ex`). Both compound: `:<s>` / `:<w>`. | Send an allowed status, or the worker id holding the claim. NOT retryable as sent. |
| `merge_gated_criterion` | 409 | `5` | A builder `--met` on a criterion the LEAD closes on merge (`tasks/stamp.ex`). Minted BARE, no `:<detail>` suffix. | `--merge-gated "<why>"`; bare → `merge_gated_reason_required`, or set `"merge_gate": false` if the match was on its prose. NOT retryable as sent. |
| `illegal_transition` | 422 | `5` | A lifecycle stage the task cannot make from its current state (`tasks_controller.ex`). Also arrives BARE-STRING as `{"error":"illegal_transition"}` from the cloud router. | `the transition is impossible from this state`. NOT retryable. |
| `share_expired` · `unknown_task` | 410/409 | `4` | Media share link expired/gone; or the task row vanished between lookup and close. | `share expired` — gone; no retry brings it back. |
| `rate_limited` | 429 | `7` | Throttled. | `rate limited; retry after <Retry-After>s`. |
| `rate_limited` (+`details.retry_after`) | 429 | `7` | Throttled with an explicit hint. | Same; back off on `details.retry_after`. |
| `internal_error` | 500 | `8` | Server-side failure. | `server error (<request_id>)` — surface it for support. |
| `label_spine` | 422 | `5` | Publish wall: description/weighted tags break the spine; `details` is `{field, rule, fix, index}`. `bp task create` exits differently (below). | Fix the named field. NOT retryable. |
| `unknown_tag` | 422 | `5` | Publish wall: a weighted tag is not a published `type:tag` doc; `details` is `{unknown, suggestions}`. `bp task create` exits differently (below). | `bp doc ls tag --all`, use a registered name. NOT retryable. |
| `duplicate_of` · `duplicate_task` | 409 | `6` | Publish wall: near-duplicates a published doc; `details.duplicate_of` names the incumbent. | Extend it, or declare `content.supersedes`/`distinct_from` with that id. |
| `tag_registry_unreadable` | *(client-only)* | `2` | `bp task create --publish` could not read the tag registry; `details.unchecked_tags` lists the tags. | Retry when the read works, or file as a draft. Nothing was created. |

## Other codes, by exit

Codes from the server, also in `codeExit`:

```
1  no_team
2  bad_request import_body_read_failed invalid_contract not_acceptable unknown_format
   unsupported_if_match_for_batch
3  bundle_import_disabled host_admin_required host_execution_not_permitted invalid_enrollment
   mfa_enrolment_required mfa_required no_mapped_group no_user_identity override_requires_admin
   owner_only studio_token_forbidden workspace_suspended
4  build_id_mismatch event_not_found pairing_expired request_gone webhook_not_found
5  amended_criterion_required amendment_unconfirmed batch_too_large bpml bpml_inline_body
   bpml_kept bpml_stale_copy bpml_unavailable bpml_unprintable bpml_unshown cancel_reason_required
   chat_unsupported close_reason_needs_artifact constraint create_wall document_too_large
   export_build_failed host_cannot_receive_attachments idempotency_key_reused
   import_body_too_large invalid_conversation invalid_deploy_mode invalid_epic_paper_quality
   invalid_grant invalid_import_mode invalid_kind invalid_paper_structure invalid_pref
   invalid_proposal invalid_request_id invalid_state_report invalid_text malformed_ops
   malformed_proposal merge_gated_reason_required missing_slug missing_source nothing_to_confirm
   paper_rev_unreadable payload_too_large private_field_bound quota_exceeded
   searchable_text_too_large self_confirmation session_start_failed slug_mismatch
   source_not_found unprocessable unsupported_media_type versions_id_not_supported
   workspace_required workspace_scope_required
6  already_enrolled ambiguous_dataset blob_path_conflict conflict_retry dataset_twin
   default_workspace_not_archivable document_referenced export_already_running fixed_document
   host_limit_reached idempotency_key_in_use import_constraint_violation name_taken
   publish_approval_required publish_review_stale request_mismatch request_retired
   schema_has_documents session_conflict workspace_archived workspace_slug_conflict
7  save_capacity
8  chat_create_failed deploy_runner_unavailable export_transport_failed import_failed
   import_spill_write_failed insufficient_disk_space replay_unavailable runtime_capacity
   runtime_unavailable session_restarting storage_unavailable
```

Codes the CLI writes itself:

```
1  aborted box_unbound box_unreachable capture_failed config decode deploy-mismatch deploy-stall
   dev_pull_blob_shortfall dev_pull_config dev_pull_manifest_unreadable dev_pull_workdir
   discard_twin_unchecked fetch_failed http_error network no_samples pagination_shifted
   pagination_stalled read_token remote_enroll_failed schema slot_too_young
   stamp_expectation_unchecked static timeout unknown_window unreadable_list_page
   unreadable_read unreadable_response unreadable_write_receipt unsupported vercel workspace
2  cli_manifest_drift dev_pull_same_server invalid_release_pin invalid_team no_dry_run
   no_local_site same_scope same_server_media tag_registry_empty unknown_command usage
3  auth dev_pull_no_token
4  dev_pull_resume_missing empty no_admin_token
5  amended_criterion_source claimed_draft_mutation claimed_draft_patch claimed_restore_revision
   criterion_text_not_discriminating criterion_text_source dev_pull_grain_mismatch
   dev_pull_profile_mismatch dev_pull_workspace_grain draft_only_discard duplicate_withheld
   miss_requires_note miss_takes_note_not_evidence prose_text_source rerun_would_orphan
   stamp_expectation_unmet unread_secret_name
6  not_live
9  write_ambiguous
```

`failed`, `refused`, `request_failed`, `seed` and `dev_pull_*_failed` have no fixed
exit: it follows the cause.

### Commands with their own exits

| Command | Exit |
|---|---|
| `bp task create`, refused by the server | `1` for any code; `6` when it names an existing task; `7` for a 429 with `--no-retry`; `9` on a 5xx |
| `bp task create --publish`, stopped before sending (`label_spine`, `unknown_tag`) | `2` |
| `bp chat-host` | `1` for `not_found`, `name_taken` and other server refusals; `2` for `already_enrolled` from `new-code`; 401/403→`3` |
| A saved server name that is not known (`not_found`) | `2` |
| `bp login` `--sso` and `bp sites logs`, `not_found` | `1` |
| `bp export --media`, checksum mismatch (`validation_failed`) | `1` |
| `bp cloud site`, `rollback`, `update` | By HTTP status, whatever the code: 401/403→`3`, 404→`4`, 409→`6`, 5xx→`8`, else `1`; `no_team` is always `1` |
| `bp cloud deployments`, `deliveries` | By HTTP status: 401/403→`3`, 404→`4`, 422→`5`, 5xx→`8`, else `1` |

## Which STREAM the refusal goes to

Where the answer lands depends on the resolved output shape, never the verb:

| `-o` shape | stdout | stderr |
|---|---|---|
| `json` / `yaml` | the `{ok:false, error:{code,message,status,retry_after,details,hint,request_id}}` envelope — **exactly one document** | silent |
| `table` / `minimal` | *(empty)* | human line, `details`, hint, `  code: <code>`; `request_id` on `-v` |

So `bp … -o json > out.json` always parses: a non-zero exit leaves a body there,
the client-side publish-wall refusals included.

## Codes that don't cleanly fit — proposed buckets

A few real wire shapes are **not** the canonical `{code, message}` object:

| Real shape | HTTP | Where | Exit | Rationale |
|---|---|---|---|---|
| `{"error":"halted","reason":…}` | 409 | mutate / legacy / history lifecycle-veto | `6` | The CLI special-cases the literal `"halted"`. A veto is a refused write, i.e. a conflict. |
| `{"ok":false,"reason":"invalid_edge",…}` | (tasks) | `tasks_controller` add-edge | `2` | `invalid_edge` is not in `codeExit`, so it exits as usage. A known reason keys normally (`not_found` → `4`). |
| `{"ok":false,"error":"not_found","id":…}` | (intents) | `bulldocs_intents_controller` | `4` | Same bucket as the canonical `not_found`. |
| plugin-settings bare strings: `"not_found"` | — | `plugin_settings_controller` | `4` | As above. |
| plugin-settings bare strings: `"invalid"`, `"settings_object_required"` | — | `plugin_settings_controller` | `2` | Both are client-side validation. |
| `{"error":{"message":…}}` with **no `code`** | — | `search_controller`, `v1/media_controller` ("from and to are required", "synonym not found") | `2` or `4` | Nothing to key on, so the message decides (see above). |

> **Internal-only codes — NOT exit-mapped.** `"legacy"` and `"unknown"` appear as
> the `code` *inside* a v2 validation violation object (the
> `errors`/`warnings`/`infos` tree), never as top-level `error.code`. The CLI keys
> on the top-level `validation_failed` → exit `5` and prints them in the message.

## `codeExit` is the authority

This page is written by hand; `codeExit` in `internal/cli/errors.go` decides.

1. **`codeExit` must be a superset of `Barkpark.Content.Errors.known_codes/0`.**
   `TestCodeExitCoversKnownAPICodes` (`internal/cli/errors_api_parity_test.go`)
   reds when a public code has neither a bucket nor a named exclusion. The
   close/stamp refusals (`tasks/{close,stamp}.ex`) have their own gate,
   `TestCodeExitCoversCloseRefusalVocabulary`.
2. **A maintainer picks the bucket by the status the emitter returns**, never the
   code's name: `400`/`406`→`2`, `401`/`403`→`3`, `404`/`410`→`4`, `409`/`412`→`6`,
   `402`/`413`/`422`→`5`, `429`→`7`, `5xx`→`8`. So `source_not_found` (**422**) is `5`.

`hollow_paper` and `structure` are left out on purpose (`codeExitNotWireBucketable`):
they are violation entries nested in another body, never a top-level `error.code`.
A token emitted at two statuses with opposite retryability must be split in the
API, not excluded here.

## Envelope-version note (does not change the table)

The v2 envelope (opt-in via `Accept-Version: 2`) reshapes only the
`validation_failed` **422** body, swapping the flat `details` map for an
`errors`/`warnings`/`infos` JSON-pointer tree. The top-level `error.code` is
identical across versions, so the mapping above is version-invariant.

## A 2xx that is not a plain success

**`webhook test-send` and `webhook replay`** always answer 200 with the outcome in
the body: `{"delivery":{"status":"ok"|"failed_giveup", …}}`. **Decided
(task-60887badc1d2900f): exit `0` stands**; the `delivery: failed_giveup: …` line is
the truth, the exit code is not. `webhook test-send --fail-on-failed-delivery`
exits `1` when `delivery.status` is anything but `"ok"`; `webhook replay` lacks it.

**`chat approve`** answers HTTP **204** with no body. It exits **0** and `-o json`
prints `{"ok":true,"confirmed":false,"reason":"HTTP 204, no content returned …"}`,
human/table `not confirmed: <reason>`. **Key on `confirmed`, not `ok`.** An
UNDECLARED empty **200** refuses: `unreadable_write_receipt`, exit **1**.

## Schema field references

This document keys off the v1 error **envelope** (`error.code`, `error.message`,
`error.details`, `error.request_id`), not the capabilities **manifest**. From
`manifest.schema.json` it uses each command's `auth_tier` (what the CLI sends a
credential for), `dry_run: false` (why `--dry-run` degrades to client-side
request-printing, see `m0-decisions.md`) and `default_output: "minimal"` (the
receipt printed on a successful write).
