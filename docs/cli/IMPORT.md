<!-- doc-tier: human | canonical-for: bp-import-bulk | budget: 1500tok -->
# Bulk import with `bp import`

`bp import` restores a `bp export` NDJSON file or a `sanity dataset export` tarball into the active dataset. One command streams the file, writes published documents directly in parallel batches, uploads each referenced file once, and resumes where a stopped run left off.

## The recipe

```bash
bp -s <target> -w <ws> -d production import backup.ndjson --dry-run
bp -s <target> -w <ws> -d production import backup.ndjson --concurrency 8 --batch-bytes 5000000
# stopped, killed or cut off? run the same command again
bp -s <target> -w <ws> -d production import backup.ndjson --concurrency 8 --batch-bytes 5000000
```

When the target is remote, or a local server named `prod` or `production`, the import asks before it writes. In a script there is nobody to ask and it stops with exit 2, so add `--yes` to both import commands there, the re-run too. The `--dry-run` never asks.

For a Sanity tarball, add `--asset-concurrency N` to set how many files upload at once.

## What it does

- **Direct publish.** A published row is one `{"createOrReplace": doc, "publish": true}` mutation. The server writes the published row in one step, with one revision, one event and one audit row. The two-step `createOrReplace` + `publish` writes a draft, publishes it and deletes the draft, so it costs three rows. Every publish gate still runs. A type the server writes through its own door (papers and system types) is refused for the direct publish. The import then sends that type's rows as `createOrReplace` + `publish` and says so. `--two-step-publish` sends every published row that way, for a server older than the direct publish.
- **Parallel batches.** Batches go out on up to `--concurrency` connections (default 4, at most 32). Each batch holds at most 1000 mutations and is one transaction on the server. Every published row is confirmed before the first draft row is sent, because a direct publish deletes the draft twin of the id it writes. A batch the server cannot finish in time is sent again at half its documents. A batch that times out is sent again on a new connection.
- **Assets.** Each referenced file of a Sanity tarball is hashed first. Files with the same SHA-1 upload once and share one Barkpark asset. The uploads run `--asset-concurrency` at a time (default 6). Each one is recorded in `<tarball>.assets.json` as it lands, so a re-run uploads only the rest. `--media <dir>` uploads run the same way and keep their asset ids.
- **Resume.** Each batch is recorded in `<file>.import-journal.ndjson` when it is sent and when the server confirms it. A re-run with the same file, server and scope skips the confirmed rows. A row that was sent without an answer may already be on the target. The re-run overwrites it instead of refusing it as a collision; with `--missing` it is skipped like any other id the target holds. A finished import removes its journal entries. `--no-resume` ignores the journal. `--from-line N` still works and is printed when a run stops.

## Measured numbers

These numbers come from a local synthetic benchmark, not from a real Barkpark server. The benchmarks run `bp import` end to end in process against the test fake in `internal/cli/import_bench_test.go`. The fake holds each mutate request for 25 ms plus 50 µs per mutation, and each upload for 20 ms. Measured on 2026-12-16 on an Apple M5 with Go 1.26.8, with `go test ./internal/cli/ -run '^$' -bench BenchmarkImport -benchtime 3x -count 3`. Ranges are across the three runs.

20,000 published documents of about 450 bytes:

| Mode | Requests | docs/s |
|---|---|---|
| two-step, `--concurrency 1` (the old path) | 40 | 4,609–4,630 |
| direct publish, `--concurrency 1` | 20 | 8,633–8,706 |
| direct publish, `--concurrency 4` (default) | 20 | 24,573–25,805 |
| direct publish, `--concurrency 8` | 20 | 31,756–33,692 |
| direct publish, `--concurrency 4`, no modeled server time | 20 | 39,625–46,927 |

The last row shows what the client itself can do: parsing, packing, the journal and loopback HTTP. The model counts a two-step row as two mutations. A real server writes three rows for it, so the model understates the gain from the direct publish.

200 referenced Sanity files of 64 KiB, where half are byte copies of the other half:

| `--asset-concurrency` | Uploads | files/s |
|---|---|---|
| 1 | 100 | 83.3–84.3 |
| 6 (default) | 100 | 402–427 |

Measure your own target before a large run: time an import of part of the data into a scratch dataset. If the server answers `storage_unavailable` or times out, the import halves its batches on its own. Lower `--concurrency` if that keeps happening.
