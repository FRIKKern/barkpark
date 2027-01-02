<!-- doc-tier: agent | canonical-for: stale-draft-publish | budget: 500tok -->
# A draft older than the published text

When the published document was changed after the draft was made, and the draft does not have that change, the [publish review](publish-approval.md) and the publish answer 409 `draft_behind_published`. Nothing is written. `details` has `fields` and `publishedRevision`. Saving the draft again does not change the answer.

- **Keep the published text:** discard the draft. It stays in the history.
- **Publish the draft anyway:** request the review again with `"overPublished":"<publishedRevision>"` (`bp doc publish --over-published <rev>`, MCP `over_published`), show `before`, and confirm. The review is good for that published revision only. The replaced text stays in the history.

A scheduled publish ends as `failed` with this reason. A bulk publish in the Studio names the document and publishes the others.

What the server writes in a published row by itself does not count, where the server owns it: `superseded_by`, export status and derived fields; the preview of a block list; in a `paper` the revision counter, the main tag and the HTML rendered from its blocks; the grid of a sheet block whose sheet exists. The HTML of a `paper` with no blocks, a grid with no sheet, and a field with one of these names in another type are text, and count.

A draft with no record of what it was made from is compared by time: a published row written after the draft was made counts as changed. For such a draft this includes a new render of the published `paper`, also when nobody changed the text.

Direct writes to the published row, synced publishes, sessions and tasks have rules of their own. `Barkpark.Content.StaleDraft` owns the comparison.
