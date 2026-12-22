<!-- doc-tier: agent | canonical-for: http-api-error-codes | budget: 400tok -->
# Error codes

[§9](../api-v1.md)

ingest `invalid_paper`/`invalid_text`/`malformed_op`/`invalid_op`/`malformed_proposal`/`invalid_proposal`/`missing_source`/`source_not_found`/`constraint`/`bpml`/`bpml_unavailable`/`bpml_unprintable`/`bpml_stale_copy`/`bpml_inline_body`/`bpml_kept`/`bpml_unshown`/`unknown_format`/`hollow_paper`/`structure`; sessions `missing_slug`/`invalid_kind`/`invalid_conversation`/`conflict_retry`; sheets `malformed_ops`/`session_restarting`/`session_start_failed`/`replay_unavailable`/`invalid_request_id`; mutate `versions_id_not_supported`/`batch_too_large` (+sheets); media `share_expired`; deploy `build_id_mismatch`/`deploy_runner_unavailable`/`invalid_deploy_mode`; grants `invalid_grant`/`unprocessable`; sign-in `mfa_required`/`mfa_enrolment_required`/`no_mapped_group`; bundles `bundle_import_disabled`/`invalid_import_mode`/`workspace_slug_conflict`/`blob_path_conflict`/`import_constraint_violation`/`import_failed`/`export_transport_failed`/`export_build_failed`/`import_body_read_failed`/`import_body_too_large`/`import_spill_write_failed`/`insufficient_disk_space`; chat `runtime_capacity`/`runtime_unavailable`/`chat_unsupported`/`host_cannot_receive_attachments`/`chat_create_failed`/`host_execution_not_permitted`/`host_admin_required`/`invalid_enrollment`/`host_limit_reached`/`name_taken`/`already_enrolled`/`invalid_state_report`; tokens `owner_only`/`workspace_required`/`studio_token_forbidden`/`override_requires_admin`; prefs `invalid_pref`/`no_user_identity`

`publish_approval_required` 428, `pairing_expired` 410 (or used)

409 `sheet_being_replaced`/`publish_review_stale`/`workspace_archived`/`default_workspace_not_archivable`/`export_already_running`/`ambiguous_dataset`/`dataset_twin`/`document_referenced`/`fixed_document` ([fix](conflict-409-resolution.md))
