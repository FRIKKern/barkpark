<!-- doc-tier: agent | canonical-for: dataset-validation | budget: 450tok -->
# Dataset validation

`GET /v1/data/validate/:dataset` runs the schema rules a save runs (`Validation.check_findings/3` and `cross_findings/3`) over every stored document and streams NDJSON. Same pipelines and row narrowing as `/v1/data/export` (flat and scoped), through `Content.Export.row_stream/2`.

- One line per document that breaks a rule: `{_id, _type, errors, warnings, cut}`; a finding is `{path, code, message}`. At most 100 findings per document; `cut` counts the rest.
- Then one summary: `{"_barkpark_validate":"summary", checked, failing, errors, warnings, stopped}`. `stopped` is true after 50,000 documents. A failure mid-stream sends `{"_barkpark_validate":"summary","incomplete":true}`.
- `?type=a,b` (at most 50), `?perspective=drafts|published` (default: drafts for an editor, published for a read-only caller; a caller pinned to published reads published). Bad input is a 400 before the stream.
- Rows are read 200 at a time. A field the caller may not read reports nothing; a type with no schema reports nothing.

`bp doc validate [--type a,b] [--level error] [-o json]` prints the findings by document and exits 1 when any error is found.
