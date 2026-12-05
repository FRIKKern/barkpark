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
