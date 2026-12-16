<!-- doc-tier: agent | canonical-for: js-sdk-consumption | budget: 500tok -->
# JS SDK (js/ monorepo)

## Consumption path

- `@barkpark/core` provides a framework-free server and edge client. Use `createClient(config)` for queries, search, reads, mutations, transactions, papers, media, schemas, webhooks and live updates. `resolve: 'tasks'` fills task blocks. A stale `ifRev` on block operations throws 412 `BarkparkConflictError`. See js/packages/core/README.md.
- `@barkpark/nextjs` supports App Router (`.`, `./server`, `./client`, `./actions`, `./webhook`, `./draft-mode`, `./revalidate`, `./preload`, `./csp`). Import `revalidateBarkpark` from `@barkpark/nextjs/revalidate`. The root stub throws.
- The web demo needs `NEXT_PUBLIC_BARKPARK_LIVE=1` and a listen-capable token for live updates. See web/README.md for versions, rollback and CORS.

Stored shapes include reference `{_ref}`, slug `{current}`, Portable Text blocks, UTC instants and image `{asset:{_ref}}` (scope `imageUrl` by client or dataset). Read legacy strings, HTML and dates without zones too. See starter helpers `refOf` and `slugOf`.

## CMS SDK touchpoints

For a new CMS method, trace one request from the public import to the server.

1. Under `js/packages/core/src/`, wire the implementation into `client.ts`, update `types.ts` and export from `index.ts`. Check package exports for new subpaths.
2. Compare the route and verb with `/v1/capabilities`. The coverage map is the `coverage` list in `sdk-capabilities-parity.json`. Edit it, run `cd api && mix run test/support/fixtures/refresh-sdk-capabilities-parity.exs`, then `manifest-parity.test.ts` and `sdk_manifest_parity_test.exs`.
3. Repack starter copies with `scripts/recut-vendor-tarballs.sh`. Run `node scripts/check-vendor-freshness.mjs` and check each entry against `.size-limit.json`. Trim first.

Discover touchpoints or make the check name the missing file and line. See js/CONTRIBUTING.md, docs/contracts/webhook-realtime.md and docs/decisions/{0001-sdk-envelope,0002-npm-dist-tag,deferred}.md.

## Code anchors
- js/packages/core/src/client.ts — createClient
- js/packages/nextjs/src/index.ts — root-export stub
- js/packages/create-barkpark-app/templates/blog-starter/ — living example (queries, webhook revalidation, draft mode)
- web/lib/barkpark-client.ts — raw @barkpark/core consumption
