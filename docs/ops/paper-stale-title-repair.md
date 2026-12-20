<!-- doc-tier: agent | canonical-for: paper-stale-title-repair | budget: 900tok -->
# Stale Paper titles: census

**Problem.** Before #37319, removing a Paper's first heading kept the stored
title. If that heading held a hidden bound value, `documents.title` kept the
hidden text after the last binding was gone, and readers still see it.

**Proposed, not applied.** A reader rule: show readers of a Paper without
bindings the save-rule title (`ReaderTitle.save_title/2`: content title, else
first printable heading, else slug) when the stored title differs. A repair
would then reset the evidenced rows. Neither is part of this change. The census
below measures what they would reach.

## 1. Audit (read-only, owner runs it)

```
bin/barkpark eval 'IO.inspect(Barkpark.Content.Papers.StaleTitleAudit.report(), limit: :infinity)'
```

Or `mix barkpark.paper.stale_title_audit` on a host with the source.

- Starts only the repo, never the application tree, whose schema bootstrap can
  write. Do not use `OneShot.boot!()` for it.
- One `READ ONLY` transaction on one connection, always rolled back. A write
  inside it fails. No arguments. Each statement keeps the repo's timeout; the
  scan has no overall deadline and holds read locks for the run, so not during a
  migration.
- Prints counts and document UUIDs only, never titles, slugs or content.
- `unbound_mismatched`: unbound Papers with a non-NULL title that differs from
  the save rule. This is everything the proposed rule would change for readers,
  column-only renames included.
- `bound_mismatched`: the same for Papers with bindings, which the proposed rule
  leaves alone.
- `candidates`: unbound rows whose column, `preview.title` or `preview.image.alt`
  differs from the save rule and equals the title of a revision that had a
  binding. A lower bound: no revision on record, no candidate. A match is
  evidence, not proof of privacy, and does not authorize a repair.
