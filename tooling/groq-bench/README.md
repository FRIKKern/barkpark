# GROQ server calls: Barkpark and Sanity

The same GROQ queries, sent to Barkpark and to Sanity over the same documents, from one GitHub runner. Sanity answers some faster, Barkpark others; both are below.

<img src="results/server-time.svg" width="760" alt="GROQ server time per query, median, Barkpark and Sanity API">

## Results

| Query | Rows | Server time, ms p50 / p95<br>Barkpark | Server time, ms p50 / p95<br>Sanity API | Round trip, ms p50 / p95<br>Barkpark ¹ | Round trip, ms p50 / p95<br>Sanity API | Round trip, ms p50 / p95<br>Sanity CDN | Response<br>Barkpark / Sanity |
|---|--:|--:|--:|--:|--:|--:|--:|
| Filter by type | 14 | 5 / 11 | 4 / 5 | 9 / 16.2 | 152 / 161.8 | 19.4 / 22.9 | 1.2 KB / 1.2 KB |
| Slug lookup | 1 | 5 / 6 | 3 / 5 | 8.8 / 10.7 | 109.8 / 164.2 | 13 / 22.6 | 281 B / 247 B |
| Order + slice | 20 | 4 / 6 | 3 / 5 | 8.3 / 10 | 119.8 / 164 | 12.3 / 22.1 | 1.2 KB / 1.1 KB |
| Projection + count() | 14 | 5 / 6 | 6 / 7 | 8.8 / 10 | 155.7 / 166.2 | 10.1 / 20.1 | 1.6 KB / 1.6 KB |
| Reference join (->) | 5 | 6 / 7 | 6 / 10 | 9.4 / 11 | 160.9 / 169.3 | 17 / 22.9 | 772 B / 502 B |
| Nested array + join | 4 | 5 / 6 | 16 / 27 | 9 / 10.2 | 150.3 / 190.3 | 11.1 / 19.5 | 1.7 KB / 1.1 KB |
| count() | 1 | 3 / 3 | 7 / 37 | 6.7 / 7.9 | 145.3 / 198.9 | 13.7 / 23.7 | 391 B / 254 B |
| Text match | 12 | 8 / 10 | 3 / 7 | 12.1 / 13.8 | 154.6 / 172.9 | 14.5 / 19.2 | 822 B / 787 B |
| references() subquery | 14 | 334 / 386 | 33 / 64 | 337.9 / 390.2 | 156.4 / 221.5 | 14.5 / 22.4 | 836 B / 781 B |
| Whole document by _id | 1 | 3 / 3 | 3 / 5 | 6.3 / 7 | 141.5 / 173.5 | 9.7 / 19.6 | 4.7 KB / 4.6 KB |
| **All 10 queries** | | **5 / 334** | **6 / 35** | **8.9 / 337.9** | **154.6 / 188.8** | **18.4 / 22.5** | |

Cold (fresh connection, cache-busting parameter), round trip ms p50 / p95 over all included queries: Barkpark 10.3 / 325.3 ¹, Sanity API 199.1 / 255.5, Sanity CDN 203.6 / 262.2.

Measured from GitHub-hosted runners (ubuntu26), 2 run(s), samples pooled: 2026-12-01 22:58 UTC, eastus2; 2026-12-01 23:16 UTC, northcentralus. Dataset: Sanity's public movies example (project `zp7mbokg`, dataset `production`), 203 published documents (3 screening, 14 movie, 186 person); image asset documents left out. The same documents were imported into a fresh Barkpark dataset; every query is the same text on both sides, GET `/v2025-02-19/data/query`, published perspective, and its result was checked equal (ignoring `_rev`, `_createdAt`, `_updatedAt`) before it was timed. Per run, query and target: 30 warm requests on one keep-alive connection and 3 cold ones (pooled here: 60 warm and 6 cold), one request at a time, at least 250 ms apart, round-robin across targets. Server time is the `ms` each API reports in its response body (whole milliseconds). Sanity: anonymous reads (answered by `gcp-eu-w1-01-prod-1043`) of `https://zp7mbokg.api.sanity.io/v2025-02-19/data/query/production` (live API) and `https://zp7mbokg.apicdn.sanity.io/v2025-02-19/data/query/production` (CDN, which may answer warm requests from cache). Barkpark: version 0.2.41.0, built on the runner from `8104a198b`, `090e4c0fa` (server tree `api/` = `121d766ae`), self-host compose stack with Postgres, admin token, read limit lifted.

¹ Barkpark ran on the same runner as the client, so its round trip has no network in it; Sanity's does (runner to the Sanity region that answered, and back). Compare round trips within one service, and compare the two services on server time. With about 200 documents both engines answer in a few milliseconds; a larger dataset can rank them differently.

<img src="results/round-trip.svg" width="760" alt="GROQ round trip per query, median: Barkpark on the runner, Sanity API and Sanity CDN over the internet">

## What the numbers say

- **Sanity's engine wins the `references(^._id)` subquery by about ten times**: 33 ms against 334 ms (p50). Barkpark runs the inner `count(*[... references(^._id)])` once per person, and per [the query contract](../../docs/contracts/groq-query.md#evaluation-and-limits) a count with `references()` is counted in chunks, not in SQL. This is the one query where the gap is large.
- **Sanity is faster** on the slug lookup (3 ms against 5 ms) and `match` (3 ms against 8 ms).
- **Barkpark is faster** on the nested array with joins (5 ms against 16 ms) and the top-level counts (3 ms against 7 ms).
- **Within 1 ms** on filter by type, order and slice, the projection with `count()`, the `->` join and the whole document by `_id`.
- **Tails.** Over the other nine queries, server time p50 / p95 / max is 5 / 9 / 20 ms for Barkpark and 4 / 19 / 214 ms for Sanity.
- **Round trip.** From these US runners Sanity's live API (answered from its EU region) takes 110 to 160 ms, almost all network; its CDN answers warm requests in 10 to 19 ms. Barkpark's 6 to 12 ms (338 ms on the subquery) has no network in it, so it is not a comparison with either.
- **Size.** Barkpark's response bodies are up to about 600 bytes larger than Sanity's for the same result.

## Method

- **Dataset.** Sanity's public movies example, project `zp7mbokg`, dataset `production`, the one Sanity's own `movies-studio` example and `next-sanity` fixtures read. It is readable without a token. The job reads every published document that is not a Sanity system document (image asset documents are left out) in one anonymous query, and records the count, the count per type and a SHA-256 of the documents. The documents are not stored in this repository; each run fetches them again.
- **Barkpark.** Built from the commit being run, started on the runner with the self-host `docker-compose.yml` (Postgres, fresh database, secrets generated for the run). The documents go in through the Sanity-shaped write API (`createOrReplace`) into a fresh dataset named `bench-groq-<date>`, after three small schemas ([schemas.json](schemas.json)) that declare the fields; the import is checked by a count per type. The per-token read limit is lifted so the limiter is not what is measured. Queries carry the run's admin token; Sanity's are anonymous.
- **Queries.** Ten, in [queries.mjs](queries.mjs): filter by type, slug lookup, order and slice, projection with `count()`, a `->` join, a nested array with a join, top-level counts, `match`, a `references(^._id)` subquery, a whole document by `_id`. The same text goes to both sides, `GET /v2025-02-19/data/query/<dataset>`, published perspective.
- **Equality first.** Before a query is timed, its result from Barkpark must equal the result from the Sanity API (keys sorted; `_rev`, `_createdAt`, `_updatedAt` ignored, since each side stamps its own; a query without `order()` is compared as a multiset). A query that differs, or any request that is not a 200, is excluded and listed under the table.
- **Samples.** Per run, query and target: 3 cold requests (a new TCP and TLS connection, and an unused `$benchNonce` parameter so no cache can answer), one untimed request on a keep-alive connection (the one the equality check reads), then 30 warm requests on that connection. One request at a time, round-robin across the three targets, at least 250 ms apart. About 680 requests go to Sanity per run.
- **Measures.** Round trip is the client's time from sending to the last body byte. Server time is the `ms` field each API puts in its response body, in whole milliseconds; for Barkpark it spans the controller from its first line to the encoded result. Response size is the decoded body.

## Caveats

- **Network distance.** Barkpark runs on the runner, so its round trip has no network in it, while Sanity's crosses the internet to Sanity's region. Read round trips within one service and compare services on server time. A hosted Barkpark, measured the same way, would add its own network distance.
- **CDN caching.** Warm requests to the CDN host are answered from cache when the CDN has the response; that is what the CDN is for, and its numbers show it. The cold rows bust the cache.
- **Dataset size.** About 200 documents. Both engines answer most queries in a few milliseconds here; a dataset a hundred times larger can rank them differently.
- **Runner.** A shared GitHub-hosted VM: noisy neighbours move the tail. Every figure pools all committed runs (2 here: 60 warm and 6 cold samples per query and target).
- **Server time is self-reported**, by two different codebases, in whole milliseconds (Barkpark rounds down).
- **Cold Barkpark requests** open a plain HTTP connection on the runner, with no TLS handshake; Sanity's cold requests include one.

## Run it

Actions, `groq-bench`, Run workflow, mode `measure` (inputs: warm and cold sample counts). The run's artifact holds the raw JSON (every sample), `source.json`, `status.json`, and that run's summary and charts. To add a run to this page: put its `raw-*.json` in `results/`, run the workflow in mode `summarize` (it pools every committed raw file), and commit its `summary.md`, `summary.json` and SVGs to `results/`; paste `summary.md` into the Results section above. Locally the same is `node tooling/groq-bench/summarize.mjs --out tooling/groq-bench/results tooling/groq-bench/results/raw-*.json`.

## Conformance tools

`conformance/` holds two dev-only scripts that no workflow runs. `build-conformance-fixture.mjs` rebuilds `api/test/fixtures/groq_test_suite/suite.ndjson.gz` from groq-js's release suite (see that folder's `NOTICE`). `compare.mjs` runs a query corpus through groq-js and a Barkpark GROQ endpoint and reports where they differ; usage is in its header.
