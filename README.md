<!-- doc-tier: human | canonical-for: project-overview | budget: 5750tok -->
<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/wordmark-dark.svg">
    <img src="docs/readme/wordmark-light.svg" width="760" alt="Barkpark">
  </picture>
</h1>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/milestones-dark.svg">
  <img src="docs/readme/milestones-light.svg" width="760" alt="Server and GROQ, CLI and agents, and Studio Desk are the three working milestones. Live surfaces are in progress. Hosted Cloud is next.">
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

To run Barkpark on a server of your own, follow the [Self-host guide](docs/setup/SELF-HOST-VPS.md). It needs only Docker, takes about 5 minutes on a 4-core machine including the image build, and prints the admin token as its last line.

For a dev server on macOS or Linux, start with git, Elixir, Postgres and libvips for media. The first run compiles the server, which takes about 12 minutes. See the [setup guide](docs/setup/SETUP.md) for versions and the local database role, or use the [Windows guide](docs/setup/WINDOWS.md).

```sh
curl -fsSL https://raw.githubusercontent.com/FRIKKern/barkpark/main/scripts/install-cli.sh | sh
bp setup --target local --dry-run
```

For a fresh dev database, run `bp setup --target local --yes` and open [Studio](http://localhost:4000/studio) or the [welcome Paper](http://localhost:4000/papers/welcome). The admin token is the last line it prints. Local setup resets the dev database `barkpark_dev`, and asks first if it already exists. Add `--db-name <name>` or `--port <port>` to keep yours. Use `bp setup --target connect` for an existing server.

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

[Quickstart guide](docs/setup/QUICKSTART.md) · [Self-host guide](docs/setup/SELF-HOST-VPS.md) · [Barkpark Cloud](docs/setup/CLOUD-QUICKSTART.md)

[![Deploy with Barkpark](https://barkpark.cloud/button.svg)](https://barkpark.cloud/new?template=blog-starter) opens the hosted blog starter setup ([Deploy guide](docs/setup/DEPLOY-WITH-BARKPARK.md)).

## How an app reads Barkpark

```ts
import { createClient } from '@barkpark/core'

const bp = createClient({ projectUrl: 'http://localhost:4000', dataset: 'production', apiVersion: '2026-04-01' })
const posts = await bp.docs('post').find() // After the blog starter seeds posts.
```

[Blog and website starters](js/packages/create-barkpark-app/templates) · [JavaScript SDK](docs/cards/js-sdk.md) · [HTTP API](docs/api-v1.md)

## What works today, and what does not yet

To get the same install every time, pin the CLI release with `BARKPARK_CLI_VERSION`.

| Area | Status |
|---|---|
| Server and GROQ | Local and self-hosted servers support custom fields, drafts, live updates and media. All 7,731 GROQ tests passed with the external movies dataset excluded. |
| Studio | The built-in Studio includes Papers, Sheets and Tasks. [Barkpark Studio has 51 of 66 editing journeys signed off](https://github.com/FRIKKern/barkpark-studio). |
| CLI and agents | `bp` handles setup, deploys, tasks and the terminal desk. The MCP server exposes the task queue to agents. |
| Hosted starters | The hosted demo is unavailable. One-click Vercel deploy still needs a platform token and a registered GitHub App. |
| npm packages | The SDK packages are previews. `npx create-barkpark-app` (1.0.0-preview.2) scaffolds both starters, and they build against the published packages. |

In a [ten-query benchmark](tooling/groq-bench/README.md) on 203 documents, median server time was 5 ms for Barkpark and 6 ms for Sanity. Sanity ran the `references()` subquery in 33 ms against Barkpark's 334 ms.

## News

<!-- news:start -->
**Sunday 13 December.** 45 pull requests merged in Barkpark outside BarkUI. In Studio, deleting a sheet tab, restoring an old version and closing a ticket now ask first, desk comments gain reply, edit, delete and reactions, and more phone controls reach 44 px. Core and add-ons moved further apart: plugins mount their own routes and sockets, a new test fails when core names a plugin, and a new clean install registers 8 schemas instead of 42. Required checks on main went from 5 to 9, and two clean-up trains removed 4,274 files and about 150,000 lines. [The full day](docs/news/2026-12-13.md)
- **Studio, papers and accounts:** Get a question before a sheet tab, old version or ticket goes, reply, edit and react in desk comments, tap 44 px controls on a phone, see a new reader theme at once, edit laid-out sections in BPML, and see Bulldocs edits in the change feed. ([#36788](https://github.com/FRIKKern/barkpark/pull/36788), [#36631](https://github.com/FRIKKern/barkpark/pull/36631), [#36801](https://github.com/FRIKKern/barkpark/pull/36801), [#36791](https://github.com/FRIKKern/barkpark/pull/36791), [#36817](https://github.com/FRIKKern/barkpark/pull/36817), [#36826](https://github.com/FRIKKern/barkpark/pull/36826), [#36807](https://github.com/FRIKKern/barkpark/pull/36807), [#36803](https://github.com/FRIKKern/barkpark/pull/36803), [#36734](https://github.com/FRIKKern/barkpark/pull/36734), [#36718](https://github.com/FRIKKern/barkpark/pull/36718), [#36582](https://github.com/FRIKKern/barkpark/pull/36582), [#36823](https://github.com/FRIKKern/barkpark/pull/36823), [#36868](https://github.com/FRIKKern/barkpark/pull/36868), [#36784](https://github.com/FRIKKern/barkpark/pull/36784), [#36808](https://github.com/FRIKKern/barkpark/pull/36808))
- **Running a box and its add-ons:** Move Barkifact files with a workspace bundle, sweep orphaned ones, start a clean box with three add-ons, and turn a plugin off knowing its routes and sockets go with it. ([#36623](https://github.com/FRIKKern/barkpark/pull/36623), [#36626](https://github.com/FRIKKern/barkpark/pull/36626), [#36720](https://github.com/FRIKKern/barkpark/pull/36720), [#36664](https://github.com/FRIKKern/barkpark/pull/36664), [#36663](https://github.com/FRIKKern/barkpark/pull/36663), [#36668](https://github.com/FRIKKern/barkpark/pull/36668), [#36667](https://github.com/FRIKKern/barkpark/pull/36667), [#36834](https://github.com/FRIKKern/barkpark/pull/36834), [#36733](https://github.com/FRIKKern/barkpark/pull/36733), [#36732](https://github.com/FRIKKern/barkpark/pull/36732), [#36860](https://github.com/FRIKKern/barkpark/pull/36860))
- **CI, tests and clean-up:** Rely on four more required checks on main, wait on fewer hosted jobs, and work in a tree with 4,274 fewer files, after flaky tests and red main runs were fixed. ([#36568](https://github.com/FRIKKern/barkpark/pull/36568), [#36839](https://github.com/FRIKKern/barkpark/pull/36839), [#36845](https://github.com/FRIKKern/barkpark/pull/36845), [#36864](https://github.com/FRIKKern/barkpark/pull/36864), [#36849](https://github.com/FRIKKern/barkpark/pull/36849), [#36859](https://github.com/FRIKKern/barkpark/pull/36859), [#36854](https://github.com/FRIKKern/barkpark/pull/36854), [#36754](https://github.com/FRIKKern/barkpark/pull/36754), [#36814](https://github.com/FRIKKern/barkpark/pull/36814), [#36805](https://github.com/FRIKKern/barkpark/pull/36805), [#36821](https://github.com/FRIKKern/barkpark/pull/36821), [#36867](https://github.com/FRIKKern/barkpark/pull/36867), [#36797](https://github.com/FRIKKern/barkpark/pull/36797), [#36799](https://github.com/FRIKKern/barkpark/pull/36799), [#36858](https://github.com/FRIKKern/barkpark/pull/36858), [#36841](https://github.com/FRIKKern/barkpark/pull/36841), [#36780](https://github.com/FRIKKern/barkpark/pull/36780), [#36861](https://github.com/FRIKKern/barkpark/pull/36861), [#36865](https://github.com/FRIKKern/barkpark/pull/36865))

**Saturday 12 December.** 41 pull requests merged in Barkpark outside BarkUI. Publishing now needs its own token permission: write-only tokens made before 11 January 2027 can still publish with a warning until then, and are refused after. Operators can seat a reader and hand over a one-time sign-in link without a mail server, pair a phone app with a code approved in Studio, and publish a whole folder as a Barkifact page with bp. Two clean-up trains removed 1,562 files and about 303,000 lines, and a deadlock between tests and writes was traced to two lock orders and fixed. [The full day](docs/news/2026-12-12.md)
- **Who may publish, share and sign in:** Give publish its own permission, seat readers and send one-time links without mail, pair phones from Studio, turn a folder’s share link off at unpublish, and ask before Delete and Clear. ([#36735](https://github.com/FRIKKern/barkpark/pull/36735), [#36651](https://github.com/FRIKKern/barkpark/pull/36651), [#36535](https://github.com/FRIKKern/barkpark/pull/36535), [#36607](https://github.com/FRIKKern/barkpark/pull/36607), [#36603](https://github.com/FRIKKern/barkpark/pull/36603), [#36786](https://github.com/FRIKKern/barkpark/pull/36786), [#36715](https://github.com/FRIKKern/barkpark/pull/36715), [#36616](https://github.com/FRIKKern/barkpark/pull/36616), [#36793](https://github.com/FRIKKern/barkpark/pull/36793))
- **Building and running Barkpark:** Publish a folder as a Barkifact page, resume a listen stream knowing when replay ends, follow an unpublished sheet live, set up a local or self-hosted box safely, and cap the local server log. ([#36606](https://github.com/FRIKKern/barkpark/pull/36606), [#36610](https://github.com/FRIKKern/barkpark/pull/36610), [#36613](https://github.com/FRIKKern/barkpark/pull/36613), [#36662](https://github.com/FRIKKern/barkpark/pull/36662), [#36643](https://github.com/FRIKKern/barkpark/pull/36643), [#36654](https://github.com/FRIKKern/barkpark/pull/36654), [#36657](https://github.com/FRIKKern/barkpark/pull/36657), [#36572](https://github.com/FRIKKern/barkpark/pull/36572), [#36653](https://github.com/FRIKKern/barkpark/pull/36653), [#36719](https://github.com/FRIKKern/barkpark/pull/36719), [#36736](https://github.com/FRIKKern/barkpark/pull/36736), [#36721](https://github.com/FRIKKern/barkpark/pull/36721))
- **CI, tests and clean-up:** Remove dead files, fix lock-order deadlocks and flaky tests, cancel superseded runs, batch the shell harnesses and keep main green. ([#36635](https://github.com/FRIKKern/barkpark/pull/36635), [#36737](https://github.com/FRIKKern/barkpark/pull/36737), [#36746](https://github.com/FRIKKern/barkpark/pull/36746), [#36765](https://github.com/FRIKKern/barkpark/pull/36765), [#36781](https://github.com/FRIKKern/barkpark/pull/36781), [#36744](https://github.com/FRIKKern/barkpark/pull/36744), [#36751](https://github.com/FRIKKern/barkpark/pull/36751), [#36763](https://github.com/FRIKKern/barkpark/pull/36763), [#36762](https://github.com/FRIKKern/barkpark/pull/36762), [#36774](https://github.com/FRIKKern/barkpark/pull/36774), [#36776](https://github.com/FRIKKern/barkpark/pull/36776), [#36725](https://github.com/FRIKKern/barkpark/pull/36725), [#36595](https://github.com/FRIKKern/barkpark/pull/36595), [#36749](https://github.com/FRIKKern/barkpark/pull/36749), [#36766](https://github.com/FRIKKern/barkpark/pull/36766), [#36770](https://github.com/FRIKKern/barkpark/pull/36770), [#36777](https://github.com/FRIKKern/barkpark/pull/36777), [#36739](https://github.com/FRIKKern/barkpark/pull/36739), [#36660](https://github.com/FRIKKern/barkpark/pull/36660), [#36714](https://github.com/FRIKKern/barkpark/pull/36714))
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
