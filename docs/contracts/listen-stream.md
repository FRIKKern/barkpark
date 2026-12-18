<!-- doc-tier: agent | canonical-for: listen-stream-frames | budget: 700tok -->
# Listen stream — frame order

`GET …/data/listen/:dataset` ([API §7](../api-v1.md)) sends, in this order:

1. **`event: welcome`.** `id:` is the newest event id in the stream's scope (no `id:` on an empty log). `data`: `{"type":"welcome","eventLogId":"<uuid>"}`. `eventLogId` names the event log: the same on every reconnect to one database, another value for another instance, a reset database or a dump restored into another database. A client holding another id starts over (empty buffer, reload) instead of resuming. A physical backup restored over the same database keeps the id; delete the `event_log_identity` row after such a restore and the next stream makes a new one.
2. **The replay**, with `Last-Event-ID: <int>` (or `?lastEventId=`): later events this reader may see, as `event: mutation`.
3. **One `event: replay-finished`**, with no `id:` line, so a client's own cursor stays put. `data`: `{"type":"replay-finished","lastEventId":<int|null>}`, the newest event id the replay read, sent to this reader or not. With nothing read it is the cursor sent; without a cursor, the welcome head (`null` on an empty log). Resume from it and the next replay reads only later events. It is not sent when a `?query=` geo budget ends the stream during the replay.
4. **Live** `event: mutation` frames and `: keepalive` comments (30 s idle).

**`mutations`** on each `event: mutation`: Sanity's write behind the event, built as the history API builds it: `[{"delete":{"id":<documentId>}}]` for a `delete`, `unpublish` or `discardDraft`, else `[{"createOrReplace":<result>}]`. It is built before `includeResult=false` drops `result`, so it still carries the document. `?includeMutations=false` leaves the key out.

**`actor`** on each `event: mutation`: server-authenticated caller `{"kind","id","label"}` (never request body), matching doc history. `api_token`: id and history label (owner name for app tokens; none for service tokens). `user`: kind and id only, no label. No-caller writes (jobs/system) and `/v1/preview/listen` omit `actor`. Live and replay agree.

**Closes:** `event: overloaded` for a slow reader or, before welcome, `replay_pending` if writes still block replay after 2 s. Retry with the same cursor. Past 20 streams a credential+address, 100 in all: `event: disconnect`.

**Older clients** keep working: `@barkpark/core` yields `replay-finished` as a `welcome` event (its rule for any unknown event name), `bp listen` prints it as one more NDJSON line, the Elixir sync reader and the site's listen proxy drop it, and every client ignores the new `eventLogId` key.

Code: `api/lib/barkpark_web/controllers/listen_controller.ex`, `api/lib/barkpark/content/event_log.ex`.
