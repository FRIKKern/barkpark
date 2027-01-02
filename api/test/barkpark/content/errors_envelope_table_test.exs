defmodule Barkpark.Content.ErrorsEnvelopeTableTest do
  @moduledoc """
  THE GOLDEN TABLE over every `Barkpark.Content.Errors.build/1` arm.

  WHY IT EXISTS. `to_envelope/2` is one shared function that every v1 door
  renders through, so a one-line edit to ONE arm — a status bumped, a `hint`
  added, a `details` key dropped — silently re-classifies whatever else that
  arm's `code` is shared with. The dedup-outage arm's 503 upgrade
  (dr-w32-bl-dedup-unavailable-is-an-outage-called-a-veto) is exactly that
  shape of edit: it moves ONE term from 409 to 503 while `{:halted, reason}`
  — which it shares the `halted` code with — must not move at all.

  WHAT IT PINS, per arm: the `code`, the HTTP `status`, and the exact KEY SET of
  the envelope (so an added or dropped `details`/`reason`/`hint` reds too). The
  MESSAGE is deliberately not pinned — several arms interpolate caller data, and
  their wording is pinned where it is load-bearing (errors_test.exs,
  errors_unmatched_reason_test.exs).

  NON-VACUITY. A table is worthless if an arm can be added without a row: the
  last test COUNTS the `defp build(` clauses in the source file and asserts the
  table has exactly that many rows. Add an arm and this file reds until it is
  described here.

  SCOPE NOTE (shared test database): every row is a pure function call on a
  literal term. Nothing touches `Repo`, so no other agent's rows can reach it.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Barkpark.Content.Errors

  @errors_source Path.expand("../../../lib/barkpark/content/errors.ex", __DIR__)

  setup do
    prev = Logger.metadata()
    on_exit(fn -> Logger.reset_metadata(prev) end)
    Logger.metadata(request_id: nil)
    :ok
  end

  # {label, reason term, expected code, expected status, keys BEYOND
  #  code/message/status/hint}. Every arm below builds a code that carries a
  # registered @hints entry (or sets its own hint), so `:hint` is present on all
  # of them; the extras column is where `details` / `reason` are declared.
  defp changeset do
    {%{}, %{title: :string}}
    |> Ecto.Changeset.cast(%{}, [:title])
    |> Ecto.Changeset.validate_required([:title])
  end

  defp table do
    [
      {"not_found", {:error, :not_found}, "not_found", 404, []},
      {"not_found/message", {:error, {:not_found, "secret not found"}}, "not_found", 404, []},
      {"validation_failed/subject",
       {:error, {:validation_failed, "query parameter order", %{"order" => ["bad"]}, "Fix it."}},
       "validation_failed", 422, [:details]},
      {"not_found/message+hint",
       {:error, {:not_found, "schema not found", hint: "Check the schema name."}}, "not_found",
       404, []},
      {"not_found/coded", {:error, {:not_found, "webhook_not_found", "no such webhook"}},
       "webhook_not_found", 404, []},
      {"unauthorized", {:error, :unauthorized}, "unauthorized", 401, []},
      {"replay", {:error, :replay}, "unauthorized", 401, [:reason]},
      {"forbidden", {:error, :forbidden}, "forbidden", 403, []},
      # A preview JWT reading outside its doc_ids / workspace (owner ruling #17).
      {"preview_scope", {:error, :preview_scope}, "forbidden", 403, [:reason]},
      {"forbidden_membership", {:error, :forbidden_membership}, "forbidden", 403, [:reason]},
      # The same membership refusal for an API TOKEN (task-7d4d405e0ee4bcbf):
      # byte-identical code/status/reason, with the workspace named in the
      # message and a hint on how to get a seated token.
      {"token_not_a_member", {:error, {:token_not_a_member, "acme"}}, "forbidden", 403,
       [:reason]},
      # The membership arm SIBLING (task-d63f91a7f817b4a3): same `forbidden`
      # code and same 403 - deliberately, so no client keying on either moves -
      # with `reason` the only discriminator between "you hold no seat here" and
      # "you hold a seat but not this capability". The two have OPPOSITE
      # remedies, so if this row ever collapses into the one above, the envelope
      # has gone back to telling an insider it is a stranger.
      {"forbidden_capability", {:error, :forbidden_capability}, "forbidden", 403, [:reason]},
      {"forbidden_capability_admin", {:error, {:forbidden_capability, :admin}}, "forbidden", 403,
       [:reason]},
      {"forbidden_workspace_role", {:error, :forbidden_workspace_role}, "forbidden", 403,
       [:reason]},
      {"forbidden_token_write", {:error, :forbidden_token_write}, "forbidden", 403, [:reason]},
      # A dataset-bound token on another dataset (task-4418b517649a58ce).
      {"forbidden_dataset", {:error, :forbidden_dataset}, "forbidden", 403, [:reason]},
      {"dataset_binding", {:error, :dataset_binding}, "forbidden", 403, [:reason]},
      {"publish_not_permitted", {:error, :publish_not_permitted}, "forbidden", 403, [:reason]},
      {"reader_write_refused", {:error, {:reader_write_refused, "mutation 0: no"}}, "forbidden",
       403, [:reason]},
      {"workspace_suspended", {:error, :workspace_suspended}, "workspace_suspended", 403, []},
      {"workspace_suspended/reason", {:error, {:workspace_suspended, "abuse"}},
       "workspace_suspended", 403, [:details]},
      # Reversible workspace archive (task-55474a106554e65a): 409 on both the
      # read and the write refusal; the slug arm names WHICH workspace.
      {"workspace_archived", {:error, :workspace_archived}, "workspace_archived", 409, []},
      {"workspace_archived/slug", {:error, {:workspace_archived, "acme"}}, "workspace_archived",
       409, [:details]},
      {"default_workspace_not_archivable", {:error, :default_workspace_not_archivable},
       "default_workspace_not_archivable", 409, []},
      # The unscoped-WRITE ruling (task-6fa023cdabdc5f6a): 422, well-formed but
      # unactionable as sent. The list arm carries the writable slugs.
      {"workspace_scope_required", {:error, :workspace_scope_required},
       "workspace_scope_required", 422, []},
      {"workspace_scope_required/workspaces", {:error, {:workspace_scope_required, ["a", "b"]}},
       "workspace_scope_required", 422, [:details]},
      # The generated documents.search_vector column overflowed Postgres' single
      # tsvector cap (SQLSTATE 54000). 422, NOT the 413 payload_too_large the
      # request-body bound emits: the cap is on the derived index, so the two must
      # never collapse into one code.
      {"searchable_text_too_large/located",
       {:error,
        {:searchable_text_too_large, 1_048_575,
         %{document: "doc-1", field: "/body", bytes: 1_700_000}}}, "searchable_text_too_large",
       422, [:details]},
      {"searchable_text_too_large/unlocated",
       {:error, {:searchable_text_too_large, 1_048_575, nil}}, "searchable_text_too_large", 422,
       [:details]},
      # Owner ruling #39: one document over the per-document size cap.
      {"document_too_large", {:error, {:document_too_large, 10_000_000, 10_000_001}},
       "document_too_large", 413, [:details]},
      # Owner ruling #47: publish refuses an empty list row.
      {"empty_list_members",
       {:error, {:empty_list_members, %{"keywords" => ["Keywords row 3 is empty"]}}},
       "validation_failed", 422, [:details]},
      # Owner ruling #21: a body block binds a field the schema keeps private.
      {"private_field_bound", {:error, {:private_field_bound, ["budget"]}}, "private_field_bound",
       422, [:details]},
      {"quota_exceeded", {:error, :quota_exceeded}, "quota_exceeded", 402, []},
      {"quota_exceeded/quota", {:error, {:quota_exceeded, %{writes: 10}}}, "quota_exceeded", 402,
       [:details]},
      {"batch_too_large/mutate-gate", {:error, {:batch_too_large, 1001, 1000}}, "batch_too_large",
       422, [:details]},
      {"batch_too_large/delete-gate", {:error, {:delete_batch_too_large, 600, 500}},
       "batch_too_large", 422, [:details]},
      {"forbidden_origin", {:error, :forbidden_origin}, "cors_forbidden", 403, []},
      {"csrf_required", {:error, :csrf_required}, "csrf_required", 403, []},
      {"publish_approval_required", {:error, :publish_approval_required},
       "publish_approval_required", 428, []},
      {"publish_review_stale", {:error, :publish_review_stale}, "publish_review_stale", 409, []},
      {"rev_mismatch", {:error, :rev_mismatch}, "rev_mismatch", 409, []},
      {"rev_mismatch/expected-actual", {:error, {:rev_mismatch, %{expected: "a", actual: "b"}}},
       "precondition_failed", 412, [:details]},
      {"field_conflict",
       {:error,
        {:field_conflict, %{fields: ["title"], expected: "a", actual: "b", id: "d", index: 0}}},
       "field_conflict", 422, [:details]},
      {"invalid_contract", {:error, :invalid_contract}, "invalid_contract", 400, []},
      {"malformed", {:error, :malformed}, "malformed", 400, []},
      # [mutation-shape-422] The catch-all's NARROWER sibling: a known {id,type}
      # mutate verb sent without one of the two keys. It leaves the 400 above
      # for the already-registered `validation_failed` 422 and names the verb
      # and the missing key(s) in `details`, so the caller never has to read
      # content/mutations.ex to find the shape.
      {"missing_mutation_fields", {:error, {:missing_mutation_fields, "publish", ["type"]}},
       "validation_failed", 422, [:details]},
      # Same registered `malformed` code, one step narrower: a block list whose
      # element is not an object. It rides `malformed` on purpose (a request-body
      # SHAPE error, not a schema validation failure), so known_codes/0 and the
      # OpenAPI Error.code enum stay unchanged — and it carries `details` naming
      # every offending path, which is the only way it differs from the row above.
      {"malformed_blocks",
       {:error, {:malformed_blocks, %{"blocks" => ["blocks[0] must be an object"]}}}, "malformed",
       400, [:details]},
      # An object naming no known mutation verb (task-2f601b4f24e9af66): still
      # `malformed` 400, now naming the received keys and the accepted verbs.
      {"unknown_mutation_verb",
       {:error, {:unknown_mutation_verb, ["frobnicate"], ["create", "patch"]}}, "malformed", 400,
       [:details]},
      # The mutate door's `dryRun` was neither true nor false
      # (task-ca600d55736bc9ca): refused, never read as a real write.
      {"invalid_dry_run", {:error, {:invalid_dry_run, "yes"}}, "malformed", 400, [:details]},
      # The mutate door's `restore` was neither true nor false
      # (task-419052f535f92f4b).
      {"invalid_restore", {:error, {:invalid_restore, "yes"}}, "malformed", 400, [:details]},
      # Direct publish (task-6e2552cdeb223fa2): a type that keeps its own door,
      # and a `publish` flag that is not a boolean.
      {"direct_publish_unsupported", {:error, {:direct_publish_unsupported, "task"}},
       "validation_failed", 422, [:details]},
      {"invalid_publish_flag", {:error, {:invalid_publish_flag, "yes"}}, "malformed", 400,
       [:details]},
      # A type with fixed documents (task-f4c80d82cc25b19b).
      {"fixed_document", {:error, {:fixed_document, :create, "side", "ny"}}, "fixed_document",
       409, [:details]},
      # The mutate door's `visibility` was not sync, async or deferred.
      {"invalid_visibility", {:error, {:invalid_visibility, "later"}}, "malformed", 400,
       [:details]},
      {"unsupported_if_match_for_batch", {:error, :unsupported_if_match_for_batch},
       "unsupported_if_match_for_batch", 400, []},
      {"invalid_filter_op", {:error, {:invalid_filter_op, "status", "bogus"}}, "invalid_filter",
       400, [:details]},
      {"InvalidFilterError", {:error, Barkpark.Content.InvalidFilterError.new("status", "bogus")},
       "invalid_filter", 400, [:details]},
      {"invalid_flat_filter", {:error, {:invalid_flat_filter, "price>"}}, "invalid_filter", 400,
       [:details]},
      {"invalid_filter_clause", {:error, {:invalid_filter_clause, "bad value", %{field: "tags"}}},
       "invalid_filter", 400, [:details]},
      {"invalid_filter/legacy", {:error, {:invalid_filter, "price>10"}}, "invalid_filter", 400,
       [:details]},
      {"malformed_filter_param", {:error, {:malformed_filter_param, "filter[["}},
       "invalid_filter", 400, [:details]},
      {"forbidden_field", {:error, {:forbidden_field, "secret"}}, "forbidden_field", 422,
       [:details]},
      {"conflict", {:error, :conflict}, "conflict", 409, []},
      {"draft_twin_exists", {:error, {:draft_twin_exists, "p1"}}, "conflict", 409, [:details]},
      {"versions_id_not_supported", {:error, {:versions_id_not_supported, "versions.r1.post-02"}},
       "versions_id_not_supported", 422, [:details]},
      {"idempotency_key_in_use", {:error, :idempotency_key_in_use}, "idempotency_key_in_use", 409,
       []},
      {"idempotency_key_reused", {:error, :idempotency_key_reused}, "idempotency_key_reused", 422,
       []},
      # THE VETO — deterministic, 409, and it must NOT move when the outage arm
      # below does.
      {"halted", {:error, {:halted, "tenant is over quota"}}, "halted", 409, []},
      # A session's draft and its published row cannot be combined.
      {"session_conflict",
       {:error, {:session_conflict, %{id: "s1", draft: "drafts.s1", reason: "text"}}},
       "session_conflict", 409, [:details]},
      # The published text was changed after the draft was made.
      {"draft_behind_published",
       {:error,
        {:draft_behind_published,
         %{
           id: "p1",
           draft: "drafts.p1",
           type: "post",
           fields: ["body"],
           publishedRevision: "r2"
         }}}, "draft_behind_published", 409, [:details]},
      # THE OUTAGE — transient, 503, its own retry hint, wearing the public
      # transient-storage code (one code = one status: `halted` stays 409),
      # `reason` discriminating it from a media-volume fault.
      {"dedup_unavailable", {:error, {:dedup_unavailable, "backlog scan timed out"}},
       "storage_unavailable", 503, [:reason]},
      # THE OTHER OUTAGE (task-a0ce4e18f6776400) — the connection dropped
      # MID-WRITE on the create path rather than during the dedup scan, so
      # unlike the arm above the write is AMBIGUOUS. Same public code, same 503,
      # its own `reason` and its own hint (which says to check for the debris
      # before resending). Pinned here so a later status edit to either transient
      # arm cannot move the other one silently.
      {"connection_unavailable", {:error, {:connection_unavailable, "tcp recv: closed"}},
       "storage_unavailable", 503, [:reason]},
      # Write admission (Barkdown C083): a dedicated instance holding writes for
      # a library switch. Same public transient code and 503; `reason` carries
      # the admission state so a client can tell a hold from a media fault.
      {"write_admission_closed", {:error, {:write_admission, :admission_closed}},
       "storage_unavailable", 503, [:reason]},
      # The READ twin (task-5a7f007878b56e6a). Same public code, same 503, same
      # `reason` — a DIFFERENT hint, because the write arm above tells the
      # caller to check whether the write LANDED and a read wrote nothing.
      # Pinned here so a later edit cannot silently collapse the two arms back
      # into one and hand an SSR build check-the-drafts advice for a dropped
      # SELECT.
      {"connection_unavailable_read",
       {:error, {:connection_unavailable, :read, "tcp recv: closed"}}, "storage_unavailable", 503,
       [:reason]},
      # A pool or queue timeout RETURNED as a value (task-61dbf8a21cd155d1):
      # the bare struct and a tagged tuple carrying one. Same write arm as
      # `connection_unavailable` above.
      {"pool_timeout_returned",
       {:error,
        DBConnection.ConnectionError.exception(
          "connection not available and request was dropped from queue after 2000ms",
          :queue_timeout
        )}, "storage_unavailable", 503, [:reason]},
      {"pool_timeout_returned_tagged",
       {:error,
        {:batch,
         DBConnection.ConnectionError.exception(
           "client #PID<0.1.0> timed out because it queued and checked out the connection for longer than 15000ms"
         )}}, "storage_unavailable", 503, [:reason]},
      # A write statement cancelled by Postgres, 57014 (task-0f07d4c008199ba0).
      # Same write arm as a pool timeout.
      {"query_canceled_returned",
       {:error,
        %Postgrex.Error{
          postgres: %{
            code: :query_canceled,
            pg_code: "57014",
            severity: "ERROR",
            message: "canceling statement due to user request"
          }
        }}, "storage_unavailable", 503, [:reason]},
      {"query_canceled_returned_tagged",
       {:error,
        {:batch,
         %Postgrex.Error{
           postgres: %{
             code: :query_canceled,
             pg_code: "57014",
             severity: "ERROR",
             message: "canceling statement due to statement timeout"
           }
         }}}, "storage_unavailable", 503, [:reason]},
      {"label_spine", {:error, {:label_spine, %{"tags" => ["required"]}}}, "label_spine", 422,
       [:details]},
      {"invalid_paper_structure", {:error, {:invalid_paper_structure, %{"blocks" => []}}},
       "invalid_paper_structure", 422, [:details]},
      {"invalid_epic_paper_quality", {:error, {:invalid_epic_paper_quality, %{failures: []}}},
       "invalid_epic_paper_quality", 422, [:details]},
      {"duplicate_task", {:error, {:duplicate_task, %{similar: []}}}, "duplicate_task", 409,
       [:details]},
      # THE ONE RULE (task-49eef068420df918 + task-baf9b74a0ffc83f4): the task
      # doors' read refusal and its producer-side twin. Both 409 — the
      # `conflict` family, a ledger-STATE collision, never a server fault.
      {"ambiguous_dataset",
       {:error, Barkpark.Tasks.AmbiguousTwinError.new("task-1", ["aker-brygge", "production"])},
       "ambiguous_dataset", 409, [:details]},
      {"dataset_twin", {:error, {:dataset_twin, %{doc_id: "task-1", datasets: ["production"]}}},
       "dataset_twin", 409, [:details]},
      {"slug_taken", {:error, {:slug_taken, %{slug: "s", message: "taken"}}}, "slug_taken", 409,
       [:details]},
      {"duplicate_of", {:error, {:duplicate_of, %{duplicate_of: "doc-1"}}}, "duplicate_of", 409,
       [:details]},
      {"unknown_tag", {:error, {:unknown_tag, %{unknown: ["nope"], suggestions: []}}},
       "unknown_tag", 422, [:details]},
      {"invalid_dataset", {:error, {:invalid_dataset, %{"dataset" => ["is invalid"]}}},
       "validation_failed", 422, [:details]},
      {"changeset", {:error, changeset()}, "validation_failed", 422, [:details]},
      # A NUL in a task or session write (task-b456c48d916f7cbc): the
      # changeset's shape.
      {"nul_byte",
       {:error,
        %Barkpark.Content.NulByteError{field: :content, message: "holds a NUL byte at /x"}},
       "validation_failed", 422, [:details]},
      {"invalid_task_content", {:error, {:invalid_task_content, %{"kind" => ["is required"]}}},
       "validation_failed", 422, [:details]},
      # A non-admin write changed a schema `readOnly` field (owner ruling #35).
      {"read_only_fields", {:error, {:read_only_fields, ["key_id"]}}, "validation_failed", 422,
       [:details]},
      # The mutate-path schema check's ENFORCE arm (task-41a740fd6701ec28).
      # Only reachable for a dataset that opted in; the DEFAULT advises and
      # never renders an envelope at all. Shares `validation_failed` + 422 +
      # a `details` map with `invalid_task_content` and `unknown_fields` on
      # purpose — the CLI and SDK need no new branch — which is exactly why it
      # needs a row: an edit to either sibling must not drag this one along.
      {"schema_validation_failed",
       {:error, {:schema_validation_failed, %{"title" => ["Required"]}}}, "validation_failed",
       422, [:details]},
      # Same arm, PLUS the structured `finding()` list (task-1dac662bed153203):
      # `findings` rides as a purely additive sibling key — `details`/`code`/
      # `status` are byte-identical to the 2-tuple row above, which is exactly
      # why this needs its OWN row rather than reusing that one's assertion.
      {"schema_validation_failed/findings",
       {:error,
        {:schema_validation_failed, %{"title" => ["Required"]},
         [%{path: "/title", message: "Required", code: :required, params: %{}}]}},
       "validation_failed", 422, [:details, :findings]},
      {"invalid_schema_fields", {:error, {:invalid_schema_fields, :missing_name}},
       "validation_failed", 422, [:details]},
      {"schema_has_documents", {:error, {:schema_has_documents, 3}}, "schema_has_documents", 409,
       [:details]},
      {"document_referenced", {:error, {:document_referenced, "a1", [%{id: "p1", type: "post"}]}},
       "document_referenced", 409, [:details]},
      {"rate_limited", {:error, :rate_limited}, "rate_limited", 429, []},
      {"storage_unavailable", {:error, :storage_unavailable}, "storage_unavailable", 503, []},
      {"unsupported_media_type", {:error, :unsupported_media_type}, "unsupported_media_type", 422,
       []},
      {"payload_too_large", {:error, :payload_too_large}, "payload_too_large", 413, []},
      {"not_acceptable", {:error, :not_acceptable}, "not_acceptable", 406, []},
      {"rate_limited/budget",
       {:error, :rate_limited,
        %{
          retry_after: 30,
          budget: %{class: "write", per_minute: 60, scope: "ds", principal: "token"}
        }}, "rate_limited", 429, [:details]},
      {"rate_limited/retry_after", {:error, :rate_limited, %{retry_after: 30}}, "rate_limited",
       429, [:details]},
      {"binary reason", {:error, "boom"}, "internal_error", 500, []},
      {"unknown sentinel", {:error, :unknown}, "internal_error", 500, []},
      {"catch-all", :totally_unexpected, "internal_error", 500, []}
    ]
  end

  test "every to_envelope arm renders its pinned code, status and key set" do
    # The catch-all arm LOGS by design; capture so the table run is quiet.
    capture_log(fn ->
      for {label, term, code, status, extras} <- table() do
        env = Errors.to_envelope(term)
        expected_keys = Enum.sort([:code, :message, :status, :hint | extras])

        assert {label, env.code, env.status, Enum.sort(Map.keys(env))} ==
                 {label, code, status, expected_keys},
               "the #{label} arm's envelope moved — a shared-envelope change " <>
                 "re-classified it. Expected code=#{code} status=#{status} " <>
                 "keys=#{inspect(expected_keys)}, got code=#{env.code} " <>
                 "status=#{env.status} keys=#{inspect(Enum.sort(Map.keys(env)))}."

        assert is_binary(env.message) and env.message != "",
               "the #{label} arm rendered an empty message"

        assert is_binary(env.hint) and env.hint != "",
               "the #{label} arm rendered an empty hint"
      end
    end)
  end

  # ── The transient-outage arm, pinned in full (criterion 1) ──────────────────

  test "a dedup outage renders a RETRYABLE 503 whose hint tells the caller to resend" do
    env = Errors.to_envelope({:error, {:dedup_unavailable, "backlog scan timed out"}})

    assert env.status == 503, "a transient dedup outage must not render as a 4xx"

    assert env.code == "storage_unavailable",
           "one code = one status: `halted` is the 409 plugin veto; the CLI exit-code parity refuses a code at two statuses"

    assert env.message == "backlog scan timed out"
    assert env.reason == "dedup_unavailable"
    assert env.hint =~ "Transient"
    assert env.hint =~ "Resend the identical request"

    refute env.hint =~ "adjust the document",
           "the plugin-veto hint tells the caller to edit a document that is fine"
  end

  test "the plugin VETO stays a deterministic 409 with the veto hint (the split holds)" do
    env = Errors.to_envelope({:error, {:halted, "tenant is over quota"}})

    assert env.status == 409
    assert env.code == "halted"
    assert env.hint =~ "plugin's lifecycle hook vetoed this write"
    refute Map.has_key?(env, :reason)
  end

  # ── Non-vacuity: the table must describe EVERY arm ──────────────────────────

  test "the table has one row per build/1 clause (a new arm cannot slip through)" do
    source = File.read!(@errors_source)

    arms =
      source
      |> String.split("\n")
      |> Enum.count(&String.starts_with?(&1, "  defp build("))

    assert arms > 40, "the arm counter found #{arms} clauses — it stopped matching the source"

    assert length(table()) == arms,
           "Content.Errors has #{arms} build/1 clauses but this table describes " <>
             "#{length(table())}. Every arm must carry a row here, or a status/shape " <>
             "change to the new one ships unpinned."
  end
end
