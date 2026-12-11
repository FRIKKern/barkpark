<!-- doc-tier: agent | canonical-for: offline-sync-history-pull | budget: 450tok -->
# History since a rev

The second step of [offline sync](offline-sync.md): after the changed-since cursor names a paper, the client pulls the revisions it has not seen.

## The pull [token]

`GET /v1/data/history/:dataset/:type/:doc_id?sinceRev=` returns the document's revisions after a point, oldest first. The point is a revision id, which is exact, or a `_rev`, which anchors on the first revision that captured it, because delete, publish and discard snapshots repeat the last `_rev`. Each revision carries its content, redacted as `GET …/revision` redacts it. The response is `{revisions, count, limit, since_rev, has_more, next_since_rev}`. `next_since_rev` is the last revision's id; send it back while `has_more` is true. Without `sinceRev` the listing is unchanged. `sinceRev` with `offset` is a 400.

A document the caller cannot see in its scope answers 404 `document not found`. That covers an unknown id, another workspace's document, a document out of grant, and another owner's document. A visible document whose history lacks the rev answers 404 with `details.parameter: "sinceRev"`, so the client resyncs that paper.

**Scoping.** The pull rides history's pipeline and adds no gate. A dataset-bound token on another dataset still gets 403 `dataset_not_bound`; a token with no seat in the workspace still gets 403 `not_a_member`.
