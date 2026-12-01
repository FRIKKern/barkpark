---
---

Empty changeset: the BarkUI check's style guard waits for the page to be idle before each read, so UI SDK's own sheets, which UI SDK writes on an idle callback once the page has painted, are written before the guard reads; @barkpark/barkui is private and takes no version bump.
