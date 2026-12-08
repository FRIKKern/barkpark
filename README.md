<!-- doc-tier: human | canonical-for: project-overview | budget: 5750tok -->
<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/wordmark-dark.svg">
    <img src="docs/readme/wordmark-light.svg" width="760" alt="Barkpark">
  </picture>
</h1>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/milestones-dark.svg">
  <img src="docs/readme/milestones-light.svg" width="760" alt="Server and GROQ, CLI and agents, and Studio Desk are the three working milestones. Live surfaces are in progress. Hosted Cloud and public alpha are next.">
</picture>

**Barkpark is an open-source content management system you can run offline on your laptop or share from your own server. Define your own content fields, edit together in Studio, and give your site and your agents access to the same content.**

### Three things matter most

1. **[Keep your content yours](#quick-start).** One server and one Postgres database hold your content. You choose where they run and how to back them up.
2. **[Edit together](#studio).** See a teammate's typing arrive as you work in another field.
3. **[Share work with agents](#agents).** Give people and agents one queue for claiming tasks and recording what shipped.

## Studio

<a href="docs/readme/studio-live-dark.png"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/studio-live-dark.webp">
  <img src="docs/readme/studio-live-dark.webp" width="768" alt="Barkpark Studio in dark mode, two editors in one post: the other editor's avatar sits on the Title field while their words arrive, as this editor types in the Excerpt, then both edits save">
</picture></a>

<sub>Two editors in one post, recorded in <a href="https://github.com/FRIKKern/barkpark-studio/actions/runs/46763350031">Barkpark Studio's live-editing test</a>. Select the recording for a still.</sub>

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/architecture-dark.svg">
  <img src="docs/readme/architecture-light.svg" width="768" alt="Editors, the bp CLI and agents connect to one Elixir server and Postgres database. The server provides the HTTP API, GROQ, live updates, media, Papers, Tasks and Sheets for sites and apps.">
</picture>

### Agents

Run `bp mcp serve` to connect a coding agent to the same task queue people use in Studio. Agents can find ready work, claim it and close it with evidence. The [agent setup guide](docs/setup/AGENT-ONRAMPS.md) covers Codex, Claude Code and other clients.

## Quick start

For a local server on macOS or Linux, start with git, Elixir, Postgres and libvips for media. See the [setup guide](docs/setup/SETUP.md) for versions and the local database role, or use the [Windows guide](docs/setup/WINDOWS.md).

```sh
curl -fsSL https://raw.githubusercontent.com/FRIKKern/barkpark/main/scripts/install-cli.sh | sh
bp setup --target local --dry-run
```

For a fresh dev database, run `bp setup --target local --yes` and open [Studio](http://localhost:4000/studio) or the [welcome Paper](http://localhost:4000/papers/welcome). Local setup resets the dev database. Use `bp setup --target connect` for an existing server.

<details>
<summary>Copy a setup prompt for your coding agent</summary>

```text
Follow the Quick start at https://github.com/FRIKKern/barkpark.
Install bp and show me the plan from bp setup --target local --dry-run.
Run the setup with --yes once I confirm it can reset the dev database.
Verify with bp whoami and bp capabilities. Give me the Studio and welcome
Paper URLs. Keep the admin token local.
```

</details>

[Quickstart guide](docs/setup/QUICKSTART.md) · [Self-host guide](docs/setup/SELF-HOST.md) · [Barkpark Cloud](docs/setup/CLOUD-QUICKSTART.md)

[![Deploy with Barkpark](https://barkpark.cloud/button.svg)](https://barkpark.cloud/new?template=blog-starter) opens the hosted blog starter setup ([Deploy guide](docs/setup/DEPLOY-WITH-BARKPARK.md)).

## How an app reads Barkpark

```ts
import { createClient } from '@barkpark/core'

const bp = createClient({ projectUrl: 'http://localhost:4000', dataset: 'production', apiVersion: '2026-04-01' })
const posts = await bp.docs('post').find() // After the blog starter seeds posts.
```

[Blog and website starters](js/packages/create-barkpark-app/templates) · [JavaScript SDK](docs/cards/js-sdk.md) · [HTTP API](docs/api-v1.md)

## What works today, and what does not yet

Barkpark is pre-alpha. Pin CLI releases with `BARKPARK_CLI_VERSION` if you need a repeatable install.

| Area | Status |
|---|---|
| Server and GROQ | Local and self-hosted servers support custom fields, drafts, live updates and media. All 7,731 GROQ tests passed with the external movies dataset excluded. |
| Studio | The built-in Studio includes Papers, Sheets and Tasks. [Barkpark Studio has 51 of 66 editing journeys signed off](https://github.com/FRIKKern/barkpark-studio). |
| CLI and agents | `bp` handles setup, deploys, tasks and the terminal desk. The MCP server exposes the task queue to agents. |
| Hosted starters | The hosted demo is unavailable. One-click Vercel deploy still needs a platform token and a registered GitHub App. |
| npm packages | The SDK packages are previews. The published `create-barkpark-app` trails the starters in this repository. |

In a [ten-query benchmark](tooling/groq-bench/README.md) on 203 documents, median server time was 5 ms for Barkpark and 6 ms for Sanity. Sanity ran the `references()` subquery in 33 ms against Barkpark's 334 ms.

## News

<!-- news:start -->
**Sunday 6 December.** Besides BarkUI's own, 108 pull requests merged. Barkpark gained a terminal UI stack on tui 0.2.1 — @barkpark/tui-kit, Studio TUI with 32 walks in CI, and the terminal desk redrawn with BarkUI's shared tokens — while the web desk added a calendar picker, Publish tooltips, Discard changes dialog, focused-field presence, published perspective and desk_default landing. Security fixes closed a high-severity Bulldocs draft-copy gap, locked down desk seats and redactions, and hardened Sheets exports and Next.js CSP; CI workflows folded into fewer jobs and a real next-sanity site now builds against Barkpark on main. [The full day](docs/news/2026-12-06.md)
- **Terminal UI stack and Studio TUI:** BarkUI's 22 parts ported as @barkpark/tui-kit with API.md; Studio TUI runs the structure tool in a terminal with 32 CI walks; the terminal desk shares BarkUI's neutral skin and 1,110 tokens; bp doc groq --explain prints query plans ([#35812](https://github.com/FRIKKern/barkpark/pull/35812), [#35858](https://github.com/FRIKKern/barkpark/pull/35858), [#35905](https://github.com/FRIKKern/barkpark/pull/35905), [#35830](https://github.com/FRIKKern/barkpark/pull/35830), [#35734](https://github.com/FRIKKern/barkpark/pull/35734))
- **Web desk, security and Sanity parity:** desk gets Open calendar, Publish tooltip, Discard changes, field presence, published perspective and desk_default; Bulldocs detached inserts copy published masters only; cut admin seats leave the desk and old views redact; /v1 refuses strings in Portable Text; range patch paths and next-sanity CI land ([#35800](https://github.com/FRIKKern/barkpark/pull/35800), [#35811](https://github.com/FRIKKern/barkpark/pull/35811), [#35998](https://github.com/FRIKKern/barkpark/pull/35998), [#36061](https://github.com/FRIKKern/barkpark/pull/36061), [#36076](https://github.com/FRIKKern/barkpark/pull/36076), [#35898](https://github.com/FRIKKern/barkpark/pull/35898), [#35988](https://github.com/FRIKKern/barkpark/pull/35988), [#35825](https://github.com/FRIKKern/barkpark/pull/35825), [#35896](https://github.com/FRIKKern/barkpark/pull/35896), [#35888](https://github.com/FRIKKern/barkpark/pull/35888), [#36037](https://github.com/FRIKKern/barkpark/pull/36037), [#35863](https://github.com/FRIKKern/barkpark/pull/35863), [#35948](https://github.com/FRIKKern/barkpark/pull/35948))
- **Sheets, ONIX and lighter CI:** Sheets adds XMATCH, XLOOKUP search_mode, ISOWEEKNUM and OWASP CSV/Markdown hardening; 11 ONIX PRs carry DRM, cited content, ISNI and cover metadata; PR meta and four advisory workflows fold into single jobs ([#35626](https://github.com/FRIKKern/barkpark/pull/35626), [#35716](https://github.com/FRIKKern/barkpark/pull/35716), [#35854](https://github.com/FRIKKern/barkpark/pull/35854), [#35855](https://github.com/FRIKKern/barkpark/pull/35855), [#35758](https://github.com/FRIKKern/barkpark/pull/35758), [#35722](https://github.com/FRIKKern/barkpark/pull/35722), [#35805](https://github.com/FRIKKern/barkpark/pull/35805), [#35982](https://github.com/FRIKKern/barkpark/pull/35982), [#35987](https://github.com/FRIKKern/barkpark/pull/35987), [#35838](https://github.com/FRIKKern/barkpark/pull/35838), [#35839](https://github.com/FRIKKern/barkpark/pull/35839))

**Saturday 5 December.** Besides BarkUI's own, 60 pull requests merged. The README is now Barkpark's full front door, with a status line per part, measured numbers and a quick start. Sanity's listen answers effectFormat=mendoza and its mutate route keys array items itself, and the terminal desk opens a singleton's own document, sorts lists as Studio does and saves numbers as numbers. Twelve pull requests bring Sheets formulas and Excel files closer to Excel, and ONIX export writes a book's languages, page counts, audiences, sales rights and edition. [The full day](docs/news/2026-12-05.md)
- **Sanity's ways:** listen sends Mendoza apply and revert effects; mutate fills missing array _keys; a set through a cleared object builds it; the doc read takes a perspective stack; webhook and listen filters read before() and after() ([#35380](https://github.com/FRIKKern/barkpark/pull/35380), [#35301](https://github.com/FRIKKern/barkpark/pull/35301), [#35385](https://github.com/FRIKKern/barkpark/pull/35385), [#35459](https://github.com/FRIKKern/barkpark/pull/35459), [#35394](https://github.com/FRIKKern/barkpark/pull/35394))
- **Terminal desk and bp:** a singleton opens its declared document; lists sort by the desk's orderings; number and date fields save typed; bulk unpublish asks for U twice; bp tinker runs GROQ; bp seed meets each field's bounds ([#35274](https://github.com/FRIKKern/barkpark/pull/35274), [#35340](https://github.com/FRIKKern/barkpark/pull/35340), [#35430](https://github.com/FRIKKern/barkpark/pull/35430), [#35354](https://github.com/FRIKKern/barkpark/pull/35354), [#35395](https://github.com/FRIKKern/barkpark/pull/35395), [#35577](https://github.com/FRIKKern/barkpark/pull/35577))
- **Sheets, books and the front door:** TEXTSPLIT, Excel's SORT, wildcards in VLOOKUP and ROUND on the decimal view; ONIX writes languages, page counts, audiences, sales rights and edition; the README rewritten ([#35420](https://github.com/FRIKKern/barkpark/pull/35420), [#35408](https://github.com/FRIKKern/barkpark/pull/35408), [#35499](https://github.com/FRIKKern/barkpark/pull/35499), [#35552](https://github.com/FRIKKern/barkpark/pull/35552), [#35386](https://github.com/FRIKKern/barkpark/pull/35386), [#35480](https://github.com/FRIKKern/barkpark/pull/35480), [#35550](https://github.com/FRIKKern/barkpark/pull/35550), [#35555](https://github.com/FRIKKern/barkpark/pull/35555), [#33516](https://github.com/FRIKKern/barkpark/pull/33516))
<!-- news:end -->

[Earlier editions](CHANGELOG.md)

## Working on Barkpark

Start with [the docs](docs/INDEX.md), [AGENTS.md](AGENTS.md) and [CLAUDE.md](CLAUDE.md). Each pull request names an active task on a `Task:` line. See the [task system guide](docs/setup/TASK-SYSTEM.md).

## The Barkpark family

<img src="docs/readme/mark.svg" width="48" height="48" alt="Maske, the Barkpark mascot">

| Project | What it does |
|---|---|
| [Barkpark](https://github.com/FRIKKern/barkpark) | The server, API and CLI. |
| [Agility Editor](https://github.com/FRIKKern/agility-editor) | True 1:1 visual editing built as web and adapted with taste for email, terminal, and documents. |
| [Barkpark Studio](https://github.com/FRIKKern/barkpark-studio) | A browser desk for editing content side by side. |
| [PortableDoc](https://github.com/FRIKKern/portable-doc) | One document format for apps and renderers. |
| [Fluid Editor](https://github.com/FRIKKern/fluid-editor) | A responsive grid for moving and resizing page blocks. |
| [Barkever](https://github.com/FRIKKern/barkever) | Notes, notebooks and tasks with a map of note links. |
| [BarkBot](https://github.com/FRIKKern/barkbot) | An AI agent with its own computer. |
| [Barkdown](https://github.com/FRIKKern/barkdown) | Notes, agents and browsing in one desktop app. |
| [MinMacs](https://github.com/FRIKKern/minmacs) | A macOS menu bar app for Macs that run coding agents. |
| [Supervision](https://github.com/FRIKKern/barkpark-supervision) | News, planning and oversight for the Barkpark family. |

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/park-scene-dark.svg">
  <img src="docs/readme/park-scene-light.svg" width="768" alt="Maske trots through a Nordic park and sits beside a rose.">
</picture></p>

---

Barkpark is licensed under [Apache-2.0](LICENSE). Maske and the knitted letters with their rose stitch are Barkpark house art.
