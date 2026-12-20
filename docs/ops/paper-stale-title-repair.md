<!-- doc-tier: agent | canonical-for: paper-stale-title-repair | budget: 900tok -->
# Stale Paper titles: audit and repair plan

**Problem.** Before #37319, removing a Paper's first heading kept the stored
title. If that heading held a hidden bound value, `documents.title` kept the
hidden text after the last binding was gone.

**Already guarded.** Readers of a Paper without bindings get the save-rule title
(`ReaderTitle.save_title/2`) when the column differs, on every read route. Admins
still see the column. New writes store a title they set or change as
`content.title`. The repair makes the column and its preview copies agree, so
admins, exports and backups stop carrying the text. Bound Papers are not covered
(`bound_mismatched`).

## 1. Audit (read-only, owner runs it)

```
bin/barkpark eval 'Barkpark.OneShot.boot!(); IO.inspect(Barkpark.Content.Papers.StaleTitleAudit.run(), limit: :infinity)'
```

- One `READ ONLY` transaction, always rolled back. No arguments. It holds read
  locks for the run, so not during a migration.
- Prints counts and document UUIDs only, never titles, slugs or content.
- `unbound_mismatched`: every unbound Paper whose readers now see the save-rule
  title, including column-only renames.
- `candidates`: unbound rows whose column, `preview.title` or `preview.image.alt`
  differs from the save rule and equals the title of a revision that had a
  binding. A lower bound: no revision on record, no candidate.

## 2. Repair (owner decision, not merged code)

A reviewed one-off `bin/barkpark eval` with the candidate ids, in one transaction:

1. Per id, `SELECT … FOR UPDATE`, then re-check the candidate evidence under
   the lock: still no bindings, and a column or preview copy that differs from
   the save rule and equals a bound revision's title. Otherwise skip the id.
2. Set `title` to the save-rule title. Set `preview.title` to it and remove
   `preview.image.alt` when they differ. Blocks stay as they are.
3. For changed rows only, insert into `stale_title_repair_YYYYMMDD`: id, the
   before image (`title`, `content->'preview'`, `rev`) and the after image.
4. Print counts only: updated and skipped.

## 3. Verify

- Run the audit again: `candidates` is 0.
- As a reader, `filter[title]=` one old title (read from the repair table, never
  from logs) finds no Paper. An admin sees the same title as a reader.

## 4. Roll back

One transaction. For each repair row, lock the document and restore the before
image only if its `title`, `preview` and `rev` still equal the after image. Any
later edit changes them: leave that row and report its id as a conflict. Readers
still get the save-rule title. Drop the repair table after sign-off: it holds
the old text.
