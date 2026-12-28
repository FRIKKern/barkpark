---
'create-barkpark-app': patch
---

website-starter: the contact form keeps what the visitor typed when the message could not be sent.

Name, email and message were emptied after every try, also when the server could not be reached or the message was over 5000 characters. `submitContact` now returns the typed values with the error and the page puts them back in the fields. The fields are emptied only when the message is sent.

Projects scaffolded from an earlier version can copy `app/contact/actions.ts` and `app/contact/page.tsx`.
