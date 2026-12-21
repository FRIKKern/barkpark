<!-- doc-tier: agent | canonical-for: document-sync-tags | budget: 300tok -->
# 0024 — Cache single documents by published ID

Amends [ADR 0003](0003-sync-tags.md) for single-document reads.

A publish sends document and type tags. The Next.js webhook bridge also invalidates the dataset tag. Registering a single document under either broad tag evicts unrelated documents on each publish.

For a plain document fetch, `barkparkFetch` registers the published ID tag followed by caller tags and known sync tags. GROQ and expanded fetches use the dataset fallback unless callers supply the complete readable dependencies from an earlier response. Lists keep their type and dataset tags. Draft mode, scoped and legacy namespaces, and webhook payloads stay unchanged.
