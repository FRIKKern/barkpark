---
---

Empty changeset: the BarkUI check reads 2 parts at a time on a runner instead of 3, each part's limit held at 360 s, and sends each of its own changes to the page together with the frame after it, in one call, in the order they always ran, so parts read sooner and with more headroom for the same runner time; @barkpark/barkui is private and takes no version bump.
