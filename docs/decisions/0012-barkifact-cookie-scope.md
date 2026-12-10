<!-- doc-tier: agent | canonical-for: barkifact-cookie-scope | budget: 150tok -->
# 0012 — Barkifact cookie scope

**Status:** Accepted 2026-12-06 ([P1](https://github.com/FRIKKern/barkpark/pull/35968)), amended 2026-12-10.

Studio cookies are host-only `__Host-`, Secure, Path=/, SameSite=Strict.

SAML start and IdP-initiated ACS set `__Host-bp_saml_bind` (Secure, HttpOnly, Path=/,
SameSite=Lax, no Domain, Max-Age=300). Finish clears it (Max-Age=0).
HTTP uses `bp_saml_bind` without Secure.

Safari <16.4 sends no `Sec-Fetch-*`. Its cross-site finish needs Lax to sign in.
