---
'create-barkpark-app': patch
---

website-starter: with JavaScript on, the contact form keeps what the visitor sent when the form answers that the message was not sent.

The error line was shown, but name, email and message were emptied, also when Barkpark could not be reached or the message was over 5000 characters. The page now keeps the text in the browser and puts it back in the fields. The fields are emptied when the message is sent.

Without JavaScript the form works as before: it can be sent, and the fields are empty after an error. If the connection between the browser and the site breaks, or a single try is over the site's 2 MB request limit, the visitor still gets the error page and the text is lost.

Projects scaffolded from an earlier version can copy `app/contact/page.tsx`.
