---
---

The BarkUI check turns a part red when another stage paints over it on the showroom page. The part's own stage and the stage immediately after it stay drawn during the comparison. A pixel counts as painted over when a channel moves by more than 8 of 255, above the 1 to 3 of 255 that re-rasterising the part's own edges produces.
