# Reviewing a publication

Applying a proposal saves an edit in the draft. Its receipt records who accepted that edit. Publishing promotes the **whole document**, including other people's changes and deletions. The publisher must review and confirm it separately.

## Review

Save pending edits first. As the publishing principal, send `POST /w/:workspace_slug/p/:project_slug/v1/data/publish-review/:dataset` or the flat `POST /v1/data/publish-review/:dataset`.

```json
{"id":"havlys","type":"event"}
```

Show the full `result` and every difference from `before`. Each has a `title` and a `content` object. Compare the union of keys, including removed keys and changes between absent, null and empty values. A null `before` means first publication. A publisher who cannot read the whole pair cannot approve it.

The response includes `draftRevision`, `draftHash`, `publishedRevision`, `diffDigest` and a signed `review`. Keep the review with the displayed values. Treat it as opaque and discard it on cancel. For an atomic first `create` or `createIfNotExists` followed by `publish`, also send the proposed document as `create`, with matching `_id` and `_type`. Core previews it without writing. Its hash binds the content until the exclusive insert supplies a revision.

## Confirm

Only on explicit confirmation, send the displayed review back under the same identity. For the mutate endpoint use the following shape.

```json
{"mutations":[{"publish":{"id":"havlys","type":"event","publishApproval":{"review":"<signed review>","confirm":true}}}]}
```

For the Sanity document publish action, put `publishApproval` on the action. For `POST /w/:workspace_slug/p/:project_slug/v1/data/proposals/:dataset/:type/:id/publish`, send `{"publishApproval":{"review":"<signed review>","confirm":true}}` in the signed-in publisher's request. The proposal ID identifies the applied proposal. Request its review using the document ID.

Missing confirmation returns 428. A mismatched or expired review returns 409. Existing revision preconditions can still return 412. Show a fresh review and wait for a new confirmation. Never refresh the token and retry automatically. Reviews expire after 30 minutes. The publication transaction records the actual published revision, principal, draft and base revisions, diff digest, result hash and any proposal ID in `publish_approvals`.

This contract covers explicit document publication. Scheduled jobs, live-edit writes, direct replacement payloads and inline collaboration comment actions have separate semantics. Promoting a saved comment draft still requires review.
