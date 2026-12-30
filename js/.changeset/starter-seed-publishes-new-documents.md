---
'create-barkpark-app': patch
---

`seed` in both starters works on a server that asks for a review before a stored draft is published. It used to save every sample as a draft and then stop with a 428, so a new site had no content. Each sample is now created and published in one request. A document that is already there is left as it is, so the seed can be run again.
