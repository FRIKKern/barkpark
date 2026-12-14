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
| npm packages | The SDK packages are previews. The published `create-barkpark-app` trails the starters in this repository. |

In a [ten-query benchmark](tooling/groq-bench/README.md) on 203 documents, median server time was 5 ms for Barkpark and 6 ms for Sanity. Sanity ran the `references()` subquery in 33 ms against Barkpark's 334 ms.

## News

<!-- news:start -->
**Saturday 12 December.** 41 pull requests merged in Barkpark outside BarkUI. Publishing now needs its own token permission: write-only tokens made before 11 January 2027 can still publish with a warning until then, and are refused after. Operators can seat a reader and hand over a one-time sign-in link without a mail server, pair a phone app with a code approved in Studio, and publish a whole folder as a Barkifact page with bp. Two clean-up trains removed 1,562 files and about 303,000 lines, and a deadlock between tests and writes was traced to two lock orders and fixed. [The full day](docs/news/2026-12-12.md)
- **Who may publish, share and sign in:** Give publish its own permission, seat readers and send one-time links without mail, pair phones from Studio, turn a folder’s share link off at unpublish, and ask before Delete and Clear. ([#36735](https://github.com/FRIKKern/barkpark/pull/36735), [#36651](https://github.com/FRIKKern/barkpark/pull/36651), [#36535](https://github.com/FRIKKern/barkpark/pull/36535), [#36607](https://github.com/FRIKKern/barkpark/pull/36607), [#36603](https://github.com/FRIKKern/barkpark/pull/36603), [#36786](https://github.com/FRIKKern/barkpark/pull/36786), [#36715](https://github.com/FRIKKern/barkpark/pull/36715), [#36616](https://github.com/FRIKKern/barkpark/pull/36616), [#36793](https://github.com/FRIKKern/barkpark/pull/36793))
- **Building and running Barkpark:** Publish a folder as a Barkifact page, resume a listen stream knowing when replay ends, follow an unpublished sheet live, set up a local or self-hosted box safely, and cap the local server log. ([#36606](https://github.com/FRIKKern/barkpark/pull/36606), [#36610](https://github.com/FRIKKern/barkpark/pull/36610), [#36613](https://github.com/FRIKKern/barkpark/pull/36613), [#36662](https://github.com/FRIKKern/barkpark/pull/36662), [#36643](https://github.com/FRIKKern/barkpark/pull/36643), [#36654](https://github.com/FRIKKern/barkpark/pull/36654), [#36657](https://github.com/FRIKKern/barkpark/pull/36657), [#36572](https://github.com/FRIKKern/barkpark/pull/36572), [#36653](https://github.com/FRIKKern/barkpark/pull/36653), [#36719](https://github.com/FRIKKern/barkpark/pull/36719), [#36736](https://github.com/FRIKKern/barkpark/pull/36736), [#36721](https://github.com/FRIKKern/barkpark/pull/36721))
- **CI, tests and clean-up:** Remove dead files, fix lock-order deadlocks and flaky tests, cancel superseded runs, batch the shell harnesses and keep main green. ([#36635](https://github.com/FRIKKern/barkpark/pull/36635), [#36737](https://github.com/FRIKKern/barkpark/pull/36737), [#36746](https://github.com/FRIKKern/barkpark/pull/36746), [#36765](https://github.com/FRIKKern/barkpark/pull/36765), [#36781](https://github.com/FRIKKern/barkpark/pull/36781), [#36744](https://github.com/FRIKKern/barkpark/pull/36744), [#36751](https://github.com/FRIKKern/barkpark/pull/36751), [#36763](https://github.com/FRIKKern/barkpark/pull/36763), [#36762](https://github.com/FRIKKern/barkpark/pull/36762), [#36774](https://github.com/FRIKKern/barkpark/pull/36774), [#36776](https://github.com/FRIKKern/barkpark/pull/36776), [#36725](https://github.com/FRIKKern/barkpark/pull/36725), [#36595](https://github.com/FRIKKern/barkpark/pull/36595), [#36749](https://github.com/FRIKKern/barkpark/pull/36749), [#36766](https://github.com/FRIKKern/barkpark/pull/36766), [#36770](https://github.com/FRIKKern/barkpark/pull/36770), [#36777](https://github.com/FRIKKern/barkpark/pull/36777), [#36739](https://github.com/FRIKKern/barkpark/pull/36739), [#36660](https://github.com/FRIKKern/barkpark/pull/36660), [#36714](https://github.com/FRIKKern/barkpark/pull/36714))

**Friday 11 December.** 53 pull requests merged in Barkpark outside BarkUI. The change feed that offline sync reads is now gap-free with an opaque signed cursor, a client can pull a paper’s history since a version, and a new test shows two devices editing one paper lose nothing. Tokens got narrower: a tasks-only scope, admin-only task overrides, a health-only token for the box agent, and platform admins by user id. Many fixes went into a main branch that was red on 28 of 100 tips, and the core suite with plugins off went from 161 failures to 0. [The full day](docs/news/2026-12-11.md)
- **Tokens and operators:** Use a tasks-only token, need admin for task overrides, keep the operator list current through rotation, and give the box agent a health-only token. ([#36543](https://github.com/FRIKKern/barkpark/pull/36543), [#36519](https://github.com/FRIKKern/barkpark/pull/36519), [#36540](https://github.com/FRIKKern/barkpark/pull/36540), [#36480](https://github.com/FRIKKern/barkpark/pull/36480), [#36503](https://github.com/FRIKKern/barkpark/pull/36503), [#36505](https://github.com/FRIKKern/barkpark/pull/36505), [#36507](https://github.com/FRIKKern/barkpark/pull/36507), [#36527](https://github.com/FRIKKern/barkpark/pull/36527), [#36547](https://github.com/FRIKKern/barkpark/pull/36547), [#36570](https://github.com/FRIKKern/barkpark/pull/36570), [#36495](https://github.com/FRIKKern/barkpark/pull/36495), [#36532](https://github.com/FRIKKern/barkpark/pull/36532), [#36539](https://github.com/FRIKKern/barkpark/pull/36539))
- **Sync, Barkifact and apps:** Read a gap-free change feed, pull history since a version, read a Barkifact file by revision, pair the mobile app with a code, and see a publish without a redeploy. ([#36548](https://github.com/FRIKKern/barkpark/pull/36548), [#36454](https://github.com/FRIKKern/barkpark/pull/36454), [#36456](https://github.com/FRIKKern/barkpark/pull/36456), [#36424](https://github.com/FRIKKern/barkpark/pull/36424), [#36587](https://github.com/FRIKKern/barkpark/pull/36587), [#36586](https://github.com/FRIKKern/barkpark/pull/36586), [#36589](https://github.com/FRIKKern/barkpark/pull/36589), [#36584](https://github.com/FRIKKern/barkpark/pull/36584), [#36612](https://github.com/FRIKKern/barkpark/pull/36612), [#36608](https://github.com/FRIKKern/barkpark/pull/36608), [#36614](https://github.com/FRIKKern/barkpark/pull/36614), [#36556](https://github.com/FRIKKern/barkpark/pull/36556))
- **A greener main:** Fix flaky and slow tests, run plugins-off with no failures, retry a failed census dispatch, and cut CI runs that cannot change a result. ([#36557](https://github.com/FRIKKern/barkpark/pull/36557), [#36592](https://github.com/FRIKKern/barkpark/pull/36592), [#36598](https://github.com/FRIKKern/barkpark/pull/36598), [#36549](https://github.com/FRIKKern/barkpark/pull/36549), [#36529](https://github.com/FRIKKern/barkpark/pull/36529), [#36593](https://github.com/FRIKKern/barkpark/pull/36593), [#36576](https://github.com/FRIKKern/barkpark/pull/36576), [#36578](https://github.com/FRIKKern/barkpark/pull/36578), [#36575](https://github.com/FRIKKern/barkpark/pull/36575), [#36558](https://github.com/FRIKKern/barkpark/pull/36558), [#36536](https://github.com/FRIKKern/barkpark/pull/36536), [#36573](https://github.com/FRIKKern/barkpark/pull/36573), [#36537](https://github.com/FRIKKern/barkpark/pull/36537), [#36542](https://github.com/FRIKKern/barkpark/pull/36542), [#36646](https://github.com/FRIKKern/barkpark/pull/36646), [#36554](https://github.com/FRIKKern/barkpark/pull/36554), [#36560](https://github.com/FRIKKern/barkpark/pull/36560), [#36563](https://github.com/FRIKKern/barkpark/pull/36563), [#36567](https://github.com/FRIKKern/barkpark/pull/36567), [#36569](https://github.com/FRIKKern/barkpark/pull/36569), [#36577](https://github.com/FRIKKern/barkpark/pull/36577), [#36597](https://github.com/FRIKKern/barkpark/pull/36597), [#36599](https://github.com/FRIKKern/barkpark/pull/36599), [#36634](https://github.com/FRIKKern/barkpark/pull/36634), [#36638](https://github.com/FRIKKern/barkpark/pull/36638), [#36641](https://github.com/FRIKKern/barkpark/pull/36641), [#36564](https://github.com/FRIKKern/barkpark/pull/36564), [#36566](https://github.com/FRIKKern/barkpark/pull/36566))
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
