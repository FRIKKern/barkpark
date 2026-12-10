<!-- doc-tier: agent | canonical-for: barkifact-cookie-scope | budget: 150tok -->
# Barkifact cookie scope

The 2026-12-06 Barkifact decision requires host-only `__Host-` Studio cookies with `Secure`, `Path=/`, and `SameSite=Strict`. [Barkifact P1](https://github.com/FRIKKern/barkpark/pull/35968)

Exception (2026-12-10). The SAML ACS may set `__Host-bp_saml_bind` with `Secure`, `HttpOnly`, `Path=/`, `SameSite=Lax`, no Domain, and `Max-Age=60`. Finish clears it with `Max-Age=0`. Plain HTTP uses `bp_saml_bind` without `Secure`.
