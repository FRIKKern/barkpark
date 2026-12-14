<!-- doc-tier: agent | canonical-for: field-conflict-refusal | budget: 750tok -->
# 0022 — A concurrent edit to the same field is a 422 `field_conflict` that names the field

**Status:** Accepted 2026-12-14
**Deciders:** lead (task-826d977bfd0a6ad8)
**Related:** [api-v1 §9](../api-v1.md) · [sanity-mutate](../contracts/sanity-mutate.md) · task-61e9a7d8a8b51192 (the field fence)

## Context

- A `patch` with `ifRevisionID` and `"fence": "fields"` applies when the fields it touches read the same at that rev as now. When one of them changed, the editor got `412 precondition_failed`, the same answer a whole-document fence gives, and nothing said which field.
- Mutate batches take a per-document advisory lock before they read, so two mutate patches never interleave. A writer that skips that lock does (a core `Content.upsert_document/4`, as an in-process editor calls it). The fenced patch read the rev both had seen, passed the field check on it, and then lost at the writer's `WHERE rev = expected`, which never looks at fields: a bare 412, even for a write to a different field.

## Decision

1. A patch with `ifRevisionID` and `fence: "fields"` whose own field changed since that rev is refused with **422 `field_conflict`**. `details.fields` lists the changed fields (`["title"]`), next to `expected`, `actual`, `id` and `index`, as the 412 carries them. The other editor's value stays.
2. The fenced patch locks its base row (`FOR UPDATE`, inside the batch transaction) before it compares fields. It waits for any writer holding the row to commit, then compares against that write: the same field is a `field_conflict`, a different field applies on top.
3. A whole-document fence (no `fence` key) keeps its 412. So does a fields-fenced patch whose `ifRevisionID` has no snapshot left (pruned history): no comparison is possible, so it is never applied and never called a field conflict.
4. `fence: "fields"` stays opt-in. It does not become the default yet.
5. The field-ops route (`/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops`) answers the same code: `fence: "fields"` there narrows a stale `ifRev` to its one field, and a change to that field is a 422 `field_conflict`.

## Consequences

- A client resends a 412 after a re-read, and merges after a 422: the field it names holds another editor's value.
- Fenced patches on one document serialize on its row lock. Unfenced patches are unchanged.
- `field_conflict` joins `Errors.known_codes/0`, so the OpenAPI `Error.code` enum and api-v1 §9 carry it.
