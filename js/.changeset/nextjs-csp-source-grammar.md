---
'@barkpark/nextjs': patch
---

`buildCspPolicy` (`@barkpark/nextjs/csp`) now parses every source it writes into the header instead of string-matching it. Three inputs used to get through: `'UNSAFE-EVAL'` in `script-src` (CSP keywords are case-insensitive, so the browser honoured it), `https://x 'unsafe-eval'` (one entry, two tokens), and `x; object-src *` in any extendable directive (the `;` started a new directive placed ahead of the fixed `object-src 'none'`, and browsers keep the first one).

Each `additional` entry is now split on spaces and tabs, and every token must be a scheme-source, a host-source, a known quoted keyword, or a hash. Anything else throws an error naming the token, including `;`, `,`, stray quotes, newlines and `'nonce-…'` (a nonce from static config is the same on every response). The `'unsafe-inline'` / `'unsafe-eval'` refusal in `script-src` is case-insensitive. `reportUri` may not contain whitespace, `;`, `,` or quotes, and the `nonce` argument must be base64.

Only code that passed one of these malformed values sees a change: it now throws where it used to emit a broken or weakened header.
