---
'create-barkpark-app': patch
---

website-starter: the contact form keeps what the visitor typed when the form answers that the message was not sent.

The error line was shown, but name, email and message were emptied, also when Barkpark could not be reached or the message was over 5000 characters. `submitContact` now returns the typed values with the error and the page puts them back in the fields. The next try does not send the previous text again, so a shortened message is not rejected because of the long one before it. The fields are emptied when the message is sent.

If the connection between the browser and the site breaks, or a single try is over the site's 2 MB request limit, the visitor still gets the error page and the text is lost.

Projects scaffolded from an earlier version can copy `app/contact/actions.ts` and `app/contact/page.tsx`.
