<!-- doc-tier: agent | canonical-for: publish-approval | budget: 1300tok -->
# Reviewing a publication

Applying a proposal saves an edit in the draft. Its receipt records who accepted that edit. Publishing promotes the **whole document**, including other people's changes and deletions. The publisher must review and confirm it separately.

## Review

Save pending edits first. As the publishing principal, send `POST /w/:workspace_slug/p/:project_slug/v1/data/publish-review/:dataset` or the flat `POST /v1/data/publish-review/:dataset`.

```json
{"id":"havlys","type":"event"}
```

Show the full `result` and every difference from `before`. Each has a `title` and a `content` object. Compare the union of keys, including removed keys and changes between absent, null and empty values. A null `before` means first publication. A publisher who cannot read the whole pair cannot approve it.

The response includes `draftRevision`, `draftHash`, `publishedRevision`, `diffDigest` and a signed `review`. Keep the review with the displayed values. Treat it as opaque and discard it on cancel.

## Confirm

Only on explicit confirmation, send the displayed review back under the same identity. For the mutate endpoint use the following shape.

```json
{"mutations":[{"publish":{"id":"havlys","type":"event","publishApproval":{"review":"<signed review>","confirm":true}}}]}
```

For the Sanity document publish action, put `publishApproval` on the action. For the proposal publish endpoint (`ProposalController.publish` under `api/lib/barkpark_web/router/proposals.ex`), send `{"publishApproval":{"review":"<signed review>","confirm":true}}` in the signed-in publisher's request. The proposal ID identifies the applied proposal. Request its review using the document ID.

Missing confirmation returns 428. A mismatched or expired review returns 409. Existing revision preconditions can still return 412. Show a fresh review and wait for a new confirmation. Never refresh the token and retry automatically. Reviews expire after 30 minutes. The publication transaction records the actual published revision, principal, draft and base revisions, diff digest, result hash and any proposal ID in `publish_approvals`.

A retry by the same publisher on an already published proposal returns its original revision. It cannot promote a subsequent edit. Another publisher cannot reuse that receipt.

## First publication in one transaction

A batch containing exactly a `create` followed by a `publish` may omit review when the first operation exclusively creates a new document. Supply the complete document with a fresh `_id` and matching `_type`. The second operation must publish the same row and revision with no prior draft or public version. New folder, `bp task create --publish` and MCP `task_create` use this form. A refusal rolls back both operations.

To preview a first publication, include the proposed document as `create` in the review request. Its hash binds the content until the insert supplies a revision. A conditional `createIfNotExists` never grants permission to publish. If a draft already exists, review the stored draft. Save edits before requesting review, including a patch to an existing comment. Promoting a saved comment from the desk shows the resulting thread state alongside its other edits.

## Scheduling

Send `POST /v1/data/schedules/:dataset` (or its workspace/project URL) after confirming the review.

```json
{"id":"havlys","type":"event","publishAt":"2030-06-10T12:00:00Z","publishApproval":{"review":"<signed review>","confirm":true}}
```

The server verifies the review when scheduling and saves its fingerprint and draft revision. When due, the job checks the scheduler’s access again and compares the draft, published base and final values with the confirmed version. The job can run after the review token expires. On a mismatch it leaves both versions intact. A successful job writes the approval audit row. Resume keeps the same consent. Cancel and schedule again after edits or for older pending jobs without a review.

## CLI and SDK callers

At a terminal, `bp doc publish <type> <id>` fetches the review, prints every difference and asks. A no sends nothing. In a script, use two steps:

```bash
bp doc publish event havlys --review -o json > review.json
# read it, then (- is stdin):
bp doc publish event havlys --confirm-review review.json --yes
```

`bp doc schedule` takes the same two flags. The MCP tools `bp_doc_publish` and `bp_doc_schedule` take `review` and `confirm_review`. Without a review, a script gets 428. Neither `--yes` nor an idempotency key confirms one, and bp never renews a stale review.

`@barkpark/core`’s `client.publish(id, type)`, the transaction publish helper and `bp doc mutate` send only the document identity and receive 428 when promoting stored drafts. The same applies to scheduling clients that omit `publishApproval`. Use Studio’s review dialog, `bp doc publish` or the two HTTP requests above, with one account or token for both requests and distinct idempotency keys if supplied. Proposal publication requires a signed-in reviewer. `bp seed --publish` and `bp vercel` create and publish new documents only.
