<!-- doc-tier: human | canonical-for: chronicle-paper-generator | budget: 700tok -->
# Barkpark Chronicle

The Chronicle is Barkpark's living changelog rendered as native Papers. One first-parent Git scan projects the selected UTC date into the index plus every calendar day, ISO week, month, and year since the first recorded change. Quiet days are explicit Papers, never missing pages.

How the scheduled runs work: [ROUTINE.md](ROUTINE.md). The README's daily News is written separately, into `docs/news/`. The other changelog is the weekly GitHub-issue journal in [../CHANGELOG.md](../CHANGELOG.md); `editorial.json` feeds it through `scripts/weekly-changelog.py`.

- `/papers/barkpark-chronicle`
- `/papers/barkpark-changelog-YYYY-MM-DD`, `-YYYY-wWW`, `-YYYY-MM`, `-YYYY`

Generate the complete archive locally (`--help` lists the date, lens, horizon and editorial options):

```sh
python3 scripts/chronicle-paper.py --ref HEAD --full-history --output-dir /tmp/barkpark-chronicle
```

Publish it through the Bulldocs ingest route (`BARKPARK_API_URL` picks another API; default `https://guerrilla.barkpark.cloud`):

```sh
BARKPARK_INGEST_TOKEN=… python3 scripts/chronicle-paper.py --ref HEAD --full-history --publish
```

The optional editorial pass (`--editorial-provider claude`) is additive. Git stays the system of record for dates, counts, navigation, media, links and the ledger. Each model story must cite supplied commits; unsupported numeric, customer, financial, adoption, deadline or guarantee claims are rejected, and bad or missing model output falls back to a deterministic review.

`chronicle-paper.yml` runs daily. It reviews the completed previous UTC day (which also advances its week, month and year), publishes when `BARKPARK_INGEST_TOKEN` exists, adds the editorial pass when `ANTHROPIC_API_KEY` exists, and keeps historical reviews stable. An unchanged edition costs one read and no write.

Years link months; months link weeks and days; weeks link days; the index holds a full calendar. Changed screenshots and casts become `figure` or `asciicast` evidence with commit provenance. Every period payload sets `dedup_bypass: true`: its calendar key and Git digest are the identity. Every generated block has an `auto:` ID; the model supplies only validated copy, never structure, URLs, counts or identity.
