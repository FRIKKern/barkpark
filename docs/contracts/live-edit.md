<!-- doc-tier: agent | canonical-for: schema-live-edit-deprecated | budget: 300tok -->
# Live-edit and deprecated types

Two Sanity document-type keys (`Content.LiveEdit`, gh-27014). `GET /v1/schemas` serves each only when set.

**`live_edit`** (`liveEdit` on the wire): the type has no drafts. On the mutate door, on both routes:

- `create`, `createOrReplace`, `createIfNotExists`, `replace` and `patch` write the published id, even when they name `drafts.<id>`. `ifRevisionID` is the published row's rev. Every publish gate runs on each write, so a seat that may not publish may not write the type.
- `replace` or `patch` of a missing document: 404. `create` of an existing one: 409.
- `publish` with no draft is a no-op (`operation: "noop"`). `unpublish` is refused: 409 `halted`.
- A draft left from before the type turned live is not written past: 409 `draft_twin_exists`. Use `publish` or `discardDraft` on it.
- `delete`, `discardDraft` and the sync mirror are unchanged. Papers and system types are never live.

**`deprecated`**: `{"reason": "<text>"}`; any other shape is 422. Writes are not refused. A studio shows the reason and leaves the type out of "Create new".
