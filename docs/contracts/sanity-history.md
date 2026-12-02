<!-- doc-tier: agent | canonical-for: sanity-history-api | budget: 300tok -->
# Sanity's history read

`GET /w/:ws/p/:proj/v{apiVersion}/data/history/:dataset/documents/:ids` [token]: the documents as they were, for Sanity Studio's history view and rollback scripts. Same gates as `/v1/data/history` ([document-graph-and-history.md](document-graph-and-history.md)).

- `ids`: one id or several, comma-separated (at most 100). A `drafts.` id reads the draft's history.
- `?revision=<_rev>`: the document at that revision. A rev of another document, or of the other side (draft or published), is left out.
- `?time=<ISO 8601>`: the newest revision at or before that time. An id with none by then is left out, and so is one a delete, unpublish (published side) or publish (draft side) had removed by then.
- Answer: `{documents:[<envelope>]}` in the order asked; each shaped as the GROQ read shapes a stored document ([groq-query.md](groq-query.md)), with the field redaction of `revision` (an `owner_only` field drops for a non-admin). `_updatedAt` is the revision's time, `_createdAt` the document's first.
- A bad `time`, both or neither parameter → 400 `malformed`.
