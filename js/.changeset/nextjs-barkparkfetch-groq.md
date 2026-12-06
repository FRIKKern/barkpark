---
"@barkpark/nextjs": minor
---

`barkparkFetch` runs a GROQ query: pass `groq` and `params` and it resolves to the query's `result`, read from `/v1/data/groq/<dataset>` under the workspace/project scope when one is set. Outside draft mode the read is cached under the dataset-wide tag plus the caller's `tags`; in draft mode it stays `no-store`. `groq` together with `id` or `query` throws `BarkparkValidationError`.
