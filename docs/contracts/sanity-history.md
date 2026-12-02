<!-- doc-tier: agent | canonical-for: sanity-history-api | budget: 400tok -->
# Sanity's history API

`GET /w/:ws/p/:proj/v{apiVersion}/data/history/:dataset/documents/:ids` answers a document as it was, for Sanity Studio's history view and rollback scripts. Code: `BarkparkWeb.DocumentHistoryController`, `Content.Revisions.revision_at/4`.

- `?revision=<_rev>`: the revision that saved that `_rev` (`get_revision_by_rev/3`). A rev of another document leaves the id out.
- `?time=<ISO 8601>`: the newest revision of that id saved at or before the time. An id with none by then, or whose newest one removed it (a delete, an unpublish, a discarded or published draft), is left out.
- `:ids`: up to 100, comma-separated. `drafts.<id>` reads the draft's revisions, a bare id the published document's.
- Answer: `{"documents": [...]}`, in the order asked, each shaped as the GROQ API's raw document (`_id`, `_type`, `_rev`, `_createdAt`, `_updatedAt`, then the fields).
- Checks: the token, scope, grant and owner rules of `GET /v1/data/revision`, and the same field redaction ([history](document-graph-and-history.md)).
- A bad `time`, neither or both of `revision` and `time`, or no id: 400 `malformed`.
