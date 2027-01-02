---
'@barkpark/nextjs': patch
---

`barkparkMetadata` keeps an explicit title override, even an empty string.
Otherwise it uses the first nonblank string from the SEO title, document title
or name for the page and share cards. If none qualifies, it omits the title.
