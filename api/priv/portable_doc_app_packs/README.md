# Barkpark render fixtures

[ADR 0014, decision 4](../../../docs/decisions/0014-block-schema-split-before-r4-2.md#decision)
places papers among the seven app packs outside the public format. Decisions 2
and 3 list the public blocks. The ADR does not name `embed` or `master-ref`
individually. [The pack registry](../../lib/barkpark/portable_doc/spec/packs.ex)
added in #37072 (`d2d5a5cb4f`) assigns both to [papers](papers.schema.json).
Importers that emit either block need the papers pack.

The 34 private render cases cover 33 stored spellings including the `tasks`
alias, plus the synthetic `pre-gate-badge`. Decision 4 excludes that badge from
every schema. The reader renders an unresolved `embed` as a placeholder.
It resolves `master-ref` on the server before rendering, so that type has no
standalone render golden or report row.

From `api/`, run `MIX_ENV=test mix barkpark.portable_doc.gen_pd_parity` to
rebuild both golden trees. Run
`CONFORMANCE_WRITE=1 MIX_ENV=test mix barkpark.portable_doc.conformance` to
refresh both Elixir reports. The other five reports retain the original
renderer results and run SHAs from the combined pack. The split preserved
their per-block inputs, HTML, shapes and canvas fragments byte for byte.
The public sync includes only the sibling `portable_doc/` tree.
