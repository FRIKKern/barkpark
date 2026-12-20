<!-- doc-tier: agent | canonical-for: paper-stale-title-repair | budget: 900tok -->
# Stale Paper titles: audit and repair plan

**The problem.** Before #37319, removing a Paper's first heading kept the stored
title. If that heading held a hidden bound value, the `documents.title` column
kept the hidden text after the last binding was gone. Nothing then marked it as
hidden.

**What already protects readers.** For a Paper without bindings, readers get the
save-rule title (`ReaderTitle.save_title/2`, the same rule as `BlockOps.paper_title/2`)
whenever the column differs from it. Envelope, filters, sort, search, Indx, link
cards and history all use this. Admins and internal writers still see the column.
The repair below only makes the column agree, so admins, exports and backups stop
carrying the text too.

**Not covered.** A Paper that still has a visible binding keeps its column. The
census counts these as `bound_mismatched`.

**New writes.** The Writer stores a title that a create or update sets or changes
as `content.title`, so it follows the save rule. An unchanged column is never
recorded.

## 1. Audit (read-only, owner runs it)

```
bin/barkpark eval 'Barkpark.OneShot.boot!(); IO.inspect(Barkpark.Content.Papers.StaleTitleAudit.run(), limit: :infinity)'
```

Or `mix barkpark.paper.stale_title_audit` on a host with the source.

- All reads run in one `READ ONLY` transaction, which is then rolled back. A write
  fails. The task takes no arguments.
- Output: `unbound`, `unbound_mismatched`, `bound_mismatched`, `candidates` and
  `candidate_ids` (document UUIDs). It never prints titles, slugs or content.
- `candidates` are unbound rows where the title column, `preview.title` or
  `preview.image.alt` differs from the save rule and equals the title, or the
  save-rule title, of a revision of that Paper that had a binding. It is a lower
  bound: a stale copy with no such revision on record is not found.
- The census holds its read locks for the whole run. Do not run it during a
  migration.
- `unbound_mismatched` is the reader guard's full reach: every unbound Paper whose
  readers now see the save-rule title, including column-only renames.

## 2. Repair (owner decision, not merged code)

For each `candidate_id`, reset `documents.title` to `ReaderTitle.save_title(content, doc_id)`
and clear the preview copies of the old text: if `content.preview.title` or
`content.preview.image.alt` differs from the save-rule title, set `preview.title`
to the save-rule title and remove `preview.image.alt`. Resetting only the column
would let the envelope serve those copies again, because the guard drops them only
while the column differs. Nothing else changes: not the blocks, the rev or other
rows. Run it as a reviewed one-off `bin/barkpark eval`, with the ids pasted in. In
one transaction:

1. Back up: `CREATE TABLE stale_title_backup_YYYYMMDD AS SELECT id, rev, title, content->'preview' AS preview FROM documents WHERE id = ANY($ids)`.
2. Per id: `SELECT … FOR UPDATE`, then re-check that the row has no bindings, the
   same `rev` as the backup, and a column or preview copy that still differs from
   the save rule. If any check fails, skip the id.
3. `UPDATE documents SET title = <save-rule title>, content = <content with the preview fixed> WHERE id = $id AND rev = $rev`.
4. Print counts only: updated and skipped.

A Paper may need a new search projection after the update. Run
`Barkpark.Release.fill_title_folds/0` as a dry run first, and apply it only if
that run reports pending rows.

## 3. Verify

- Run the audit again. `candidates` should be 0.
- As a non-admin reader, filter `filter[title]=` with one old title (the owner
  reads it from the backup table, never from logs). It should find no Paper.
- As an admin, the list shows the same title as a reader.

## 4. Roll back

`UPDATE documents d SET title = b.title, content = CASE WHEN b.preview IS NULL THEN d.content - 'preview' ELSE jsonb_set(d.content, '{preview}', b.preview) END FROM stale_title_backup_YYYYMMDD b WHERE d.id = b.id`.
The readers keep seeing the save-rule title, so a rollback brings back no hidden
text. Drop the backup table once the owner signs off, since it holds the old text.
