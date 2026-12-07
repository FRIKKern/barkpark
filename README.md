<!-- doc-tier: human | canonical-for: project-overview | budget: 5750tok -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/banner-night.svg">
  <img src="docs/readme/banner-paper.svg" width="768" alt="Barkpark: the knitted park band, and Maske the sitting spitz beside the name">
</picture>

**The open-source CMS you run yourself. Your fields, your server, a Studio that opens fast, and an API for your site and your agents.**

Barkpark is one Elixir server on one Postgres database. Run it on your laptop, where it works offline, or on a server, where several people share it. Sanity Cloud keeps your content in Sanity's hosted Content Lake. Barkpark keeps it on the machine you choose, under Apache-2.0, and it still speaks GROQ: it passes Sanity's own GROQ test suite, 7,731 of 7,731, run without the suite's external movies dataset.

Three things matter most:

1. **[Yours to run](#1-yours-to-run).** Two commands give you a server on your laptop, and one more puts it on a server you own.
2. **[Fast to edit in](#2-fast-to-edit-in).** Barkpark Studio's desk was usable in 154 ms, against 1,162 ms for Sanity Studio. It sent 254 KB of JavaScript, against 1,975 KB. Both were production builds on one machine, measured on 15 October 2026.
3. **[Agents included](#3-agents-included).** `bp mcp serve` gives a coding agent the same task queue your team uses. There are ready setups for 10 agent tools, from Claude Code to ChatGPT.

> [!NOTE]
> Barkpark is heading for its first alpha in December 2026 and changes every day. The `@barkpark/*` npm packages are previews. Pin `bp` with `BARKPARK_CLI_VERSION`.

<a href="docs/readme/studio-live-dark.png"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/studio-live-dark.webp">
  <img src="docs/readme/studio-live-dark.webp" width="768" alt="Barkpark Studio in dark mode, two editors in one post: the other editor's avatar sits on the Title field while their words arrive, as this editor types in the Excerpt, then both edits save">
</picture></a>

<sub>Barkpark Studio, the Sanity-style editor in <a href="https://github.com/FRIKKern/barkpark-studio">barkpark-studio</a>. Two editors in one post: the other's avatar sits on the title and their typing arrives live while you type in the excerpt. Filmed from journey J05/J06 (two browsers, one post) in dark mode, on a GitHub Actions runner on 1 December 2026: real app, fixture data, 1440×900 at 2x, 8 seconds. <a href="https://github.com/FRIKKern/barkpark-studio/actions/runs/46763350031">Capture run</a>. Click for the still.</sub>

### Contents

- [Why Barkpark](#why-barkpark)
- [Quick start](#quick-start)
- [How an app reads Barkpark](#how-an-app-reads-barkpark)
- [How it works](#how-it-works)
- [The apps](#the-apps)
- [What works today, and what does not yet](#what-works-today-and-what-does-not-yet)
- [News](#news)
- [Working on Barkpark](#working-on-barkpark)

---

## Why Barkpark

### 1. Yours to run

- **One server, one database.** The server is Elixir and Phoenix, and everything it holds is in Postgres. Back it up the way you back up Postgres.
- **Local or remote, on purpose.** On your computer it all stays with you and works offline. On a server, several people share it. Each instance holds its own data, and you move data between them when you choose to.
- **Your own server in one command.** `bp setup --target deploy --ssh-host root@VPS_IP --domain api.example.com --yes` installs Docker, PostgreSQL 17 and Caddy over SSH, then runs the published Barkpark image under systemd ([self-host guide](docs/setup/SELF-HOST.md)). [Barkpark Cloud](https://barkpark.cloud) is optional hosting, and it funds development.

### 2. Fast to edit in

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/studio-vs-sanity-night.svg">
  <img src="docs/readme/studio-vs-sanity-paper.svg" width="768" alt="Barkpark Studio against Sanity Studio, production builds, 15 October 2026. Desk usable: 154 ms against 1,162 ms at normal CPU, 288 ms against 1,614 ms at 4x slower CPU. JavaScript for the desk: 254 KB against 1,975 KB gzip.">
</picture>

More from the same rig, measured on 11 October 2026 at normal CPU, 4× slower CPU, and Fast 3G with 4× CPU:

| Step | Barkpark Studio | Sanity Studio |
|---|---|---|
| Cold load until the list is usable | 0.1–0.5 s / 0.4–0.5 s / 2.9 s | 1.7–2.0 s / 3.0 s / 27 s |
| Open a reference in the next pane | 13–15 / 35 / 43 ms | 226–252 / 738 / 1,589 ms |
| Search as you type, last key to first hit | 93 / 113 / 106 ms | 576 / 713 / 2,882 ms |

<sub>How these were measured: Barkpark Studio's Playwright rig (<code>e2e/rig</code>), with headless Chrome at 1440×900 on one Mac. Both sides were production builds: <code>vite preview</code> for Barkpark Studio, and <code>sanity build</code> with <code>sanity preview</code> for Sanity Studio. Both used the same seeded fixtures, with Sanity Studio on Sanity's cloud API and ours on a hosted Barkpark server. The cache was disabled. The chart shows medians of 3. The table shows the range over 3 cold or warm runs, or one value where only one was recorded. Sources: barkpark-studio <a href="https://github.com/FRIKKern/barkpark-studio/pull/607">#607</a> (15 October) and <a href="https://github.com/FRIKKern/barkpark-studio/pull/513">#513</a> (11 October). The raw run files were not kept, and the numbers have not been re-run since.</sub>

**The API, measured too.** The same 10 GROQ queries went to Barkpark and to Sanity's API over the same 203 documents, from GitHub runners on 1 December 2026. Median server time over all ten was 5 ms for Barkpark and 6 ms for Sanity. Sanity's engine wins the `references()` subquery by about ten times, 33 ms against 334 ms, so its p95 is far lower: 35 ms against 334 ms. With about 200 documents, a larger dataset could rank them differently. [The benchmark, its method and caveats](tooling/groq-bench/README.md).

### 3. Agents included

- **One MCP server.** `bp mcp serve` gives an agent the task tools: find ready work, claim it, report, close. The same queue shows in Studio, so people and agents share one board.
- **Ten ready setups.** [Agent onramps](docs/setup/AGENT-ONRAMPS.md) cover Cursor, Cursor Cloud, Claude Code, Codex, Windsurf, Gemini CLI, VS Code with Copilot, Zed, and any `AGENTS.md` agent. ChatGPT works through Custom GPT Actions ([remote](docs/setup/REMOTE.md)). Claude.ai still waits on its invite-gated connector auth.
- **Work leaves a trail.** A claimed task has a lease, a heartbeat and acceptance criteria, and it closes with evidence, so a lost session can be picked up from the record.

### Barkpark and Sanity, side by side

| | Barkpark | Sanity |
|---|---|---|
| Where content lives | A server you run (Elixir + Postgres), or Barkpark Cloud | Sanity's hosted Content Lake |
| Licence | Apache-2.0, server included | Studio is MIT; the Content Lake is a hosted service |
| Query | GROQ (Sanity's suite: 7,731 of 7,731) and the `/v1` HTTP API | GROQ and GraphQL |
| Editing | The built-in Studio, and Barkpark Studio (51 of 66 journeys) | Sanity Studio |
| Offline | A local server works without a network | Needs Sanity's API |

**Trade-offs.** Sanity is mature: versioned releases, a large plugin ecosystem, a global CDN, and many teams in production. Barkpark is pre-alpha. It changes daily, its npm packages are previews, and Barkpark Studio still has 15 journeys to sign off. You also run the server yourself, which means updates and backups are yours. The Studio numbers above are from October, and both Studios have changed since.

---

## Quick start

These steps target macOS and Linux. Windows has its own installer: see [WINDOWS.md](docs/setup/WINDOWS.md).

### 1. Prerequisites

- **git**, to clone the server.
- **Elixir 1.15 or newer.** The repo pins 1.18.4, and SETUP.md was verified on 1.19.5.
- **PostgreSQL 14 or newer on :5432**, with a `postgres` role whose password is `postgres`. The dev config uses that role ([the role gotcha](docs/setup/SETUP.md#the-postgres-role-gotcha-verified-real)).
- **libvips** for media (`brew install vips`). Without it, `bp` warns and image derivatives are degraded.

`bp` checks that git, Elixir and Postgres are there and prints the install command for anything missing. It does not check versions or the role, and it never runs brew or apt itself.

### 2. Let a coding agent do it

Give Claude Code, or another coding agent, this prompt:

```text
Install Barkpark by following https://github.com/FRIKKern/barkpark's README.
Install bp, run `bp setup --target local --dry-run` and show me the plan, then
run it with --yes and keep the admin token it prints. Check it with
`bp whoami` and `bp capabilities`, then open the Studio at localhost:4000/studio
and the welcome Paper at localhost:4000/papers/welcome for me.
```

### 3. Or run it yourself

```sh
curl -fsSL https://raw.githubusercontent.com/FRIKKern/barkpark/main/scripts/install-cli.sh | sh
bp setup --target local --dry-run   # the plan; runs nothing
bp setup --target local --yes       # clone, reset the dev database, start on :4000
```

- **Open `localhost:4000/studio`.** A local dev Studio opens without signing in. The first Paper is at `localhost:4000/papers/welcome`.
- **The admin token is printed once.** Keep it: `bp` saves it, and agents and apps use it. Sign in with it at `/login`.
- **`--target local` resets the dev database.** Stop a running dev server first.
- **If `bp` is not found,** open a new shell.
- **Time:** we have not timed a first run yet. The long step is the first `mix` compile of the server.
- **Next reading:** [Quickstart](docs/setup/QUICKSTART.md) for every route: connect, deploy, provision and demo data.

Other ways in: [Barkpark Cloud](docs/setup/CLOUD-QUICKSTART.md) · [your own server](docs/setup/SELF-HOST.md) · [an agent](docs/setup/AGENT-ONRAMPS.md)

[![Deploy with Barkpark](https://barkpark.cloud/button.svg)](https://barkpark.cloud/new?template=blog-starter) starts a hosted instance with the blog starter ([what it does](docs/setup/DEPLOY-WITH-BARKPARK.md)).

---

## How an app reads Barkpark

The smallest read, with `@barkpark/core` from npm:

```ts
import { createClient } from '@barkpark/core'

const bp = createClient({ projectUrl: 'http://localhost:4000', dataset: 'production', apiVersion: '2026-04-01' })
const posts = await bp.docs('post').find() // once a starter has seeded posts
```

A complete site is the blog starter in [`js/packages/create-barkpark-app/templates`](js/packages/create-barkpark-app/templates). It uses Next.js 15 and `@barkpark/nextjs`, with draft preview and webhook revalidation, and its seed holds 2 authors, 3 tags and 7 posts. The other starter is `website-starter`. The npm `create-barkpark-app` is still April's `1.0.0-preview.1` and lags these templates; see [what does not work yet](#what-works-today-and-what-does-not-yet). Full client reference: [JS SDK](docs/cards/js-sdk.md) · [HTTP API](docs/api-v1.md).

---

## How it works

```text
 Studio (browser)   bp (terminal)   agents (MCP)
        \                |                /
         v               v               v
   Barkpark server: Elixir + Phoenix, Postgres
   /v1 API · GROQ · live updates · media · plugins
                         |
                         v
   your site or app: @barkpark/core, react, nextjs
```

1. **Server ([`api/`](api)).** It holds the `/v1` API, GROQ (`api/lib/barkpark/groq`), live updates, media, and the plugins: Papers, Tasks, Sheets, ONIX and more (`api/lib/barkpark/plugins`). It also serves the built-in Studio, written in Phoenix LiveView.
2. **`bp` ([`cmd/barkpark`](cmd/barkpark), [`internal/`](internal)).** The Go CLI and terminal Studio. It handles setup, deploys, tasks and the MCP server.
3. **JavaScript ([`js/packages`](js/packages)).** `core`, `react`, `nextjs`, `codegen`, BarkUI, and `create-barkpark-app`.
4. **Starters ([`templates/`](templates)).** Most carry a `barkpark.template.json` manifest that the Deploy button reads.
5. **PortableDoc.** A document is one ordered list of blocks. The server renders it (`api/lib/barkpark/portable_doc`), and so does `@barkpark/react`. The [portable-doc][pd] repo holds the goldens that every renderer must pass.
6. **Cloud ([`cloud/`](cloud)).** Barkpark Cloud: hosted instances and the Deploy flow.

---

## The apps

<table>
  <tr>
    <td width="33%"><img src="docs/readme/app-barkdown.png" width="250" alt="Barkdown: a conversation beside a Paper in dark mode"></td>
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/readme/app-barkever-dark.webp"><img src="docs/readme/app-barkever-light.webp" width="250" alt="Barkever: sidebar, note list, editor and a map of a note's links"></picture></td>
    <td width="33%"><img src="docs/readme/app-fluid-editor.png" width="250" alt="The Fluid editor during a drag: the grid, the block's old place dashed, its new place in blue"></td>
  </tr>
  <tr valign="top">
    <td><a href="https://github.com/FRIKKern/barkdown"><b>Barkdown</b></a><br>A desktop app: a chat with Claude Code beside a live Paper, edited against a local Barkpark.</td>
    <td><a href="https://github.com/FRIKKern/barkever"><b>Barkever</b></a><br>Notes, notebooks and tasks, with each note's links drawn as a map.</td>
    <td><a href="https://github.com/FRIKKern/fluid-editor"><b>Fluid editor</b></a><br>Drag and resize blocks on a grid, with a separate phone layout.</td>
  </tr>
</table>

<sub>Each picture is taken from that app's own README.</sub>

---

## What works today, and what does not yet

**Working**

| Write | Work | Run |
|---|---|---|
| Content: own fields, drafts | Tasks, agent queues, tickets | Websites, deploys, domains |
| Papers that update live | Agents you task and check | Servers: start, restore |
| Sheets: formulas, Excel | Search with facets | Tokens, sharing, sign-on |
| Media: tags, rights | Quizzes, ONIX book data | Revisions to go back to |

**Not yet**

- **The hosted demo:** `create-barkpark-app --hosted-demo` refuses, because the demo host does not answer.
- **The Deploy button's last step:** one-click Vercel deploy answers 503 until a platform token is set, and the GitHub App is not registered. The starters live only in this repo ([details](docs/setup/DEPLOY-WITH-BARKPARK.md)).
- **Stable npm packages:** `@barkpark/*` are previews, and `@barkpark/groq` is a placeholder.
- **A current `create-barkpark-app` on npm:** the published `1.0.0-preview.1` (April) lags the starters in this repo.
- **Measured first-run time,** and fresh Studio numbers against Sanity.

**Where each part stands**

| Part | Status, 5 December 2026 | What it is |
|---|---|---|
| Server and `/v1` API | Works | Elixir and Postgres: content, GROQ, live updates, media, plugins |
| `bp` | Works. `cli-v1.26.29` | The CLI and terminal Studio: setup, deploy, tasks, MCP |
| Built-in Studio | Works | Editing in the browser at `/studio`, with Papers, Sheets and Tasks |
| [Barkpark Studio][st] | 51 of 66 journeys signed off | A Studio held to Sanity Studio's feel, side by side |
| JS SDK | Preview: core and nextjs `1.0.0-preview.3`, react `1.0.0-preview.1` | `@barkpark/core`, `@barkpark/react`, `@barkpark/nextjs` |
| [BarkUI](js/packages/barkui) | 22 parts in the showroom | One UI kit for every Barkpark app |
| [Fluid editor][fe] | 3 of 7 milestones | A page editor where you place blocks freely on a grid |
| [Barkever][be] | 3 of 8 milestones | Notes and projects for visual thinkers |
| [BarkBot][bb] | 1 of 8 slices | An AI agent with its own computer |
| [Barkdown][bd] | Profiles accepted; Paper migration in progress ([roadmap](https://github.com/FRIKKern/barkdown/blob/main/docs/ROADMAP.md)) | A desktop app for notes, agents and browsing |
| [PortableDoc][pd] | In use; 6 renderers are checked against its goldens, and they still differ ([conformance](https://github.com/FRIKKern/portable-doc/blob/main/conformance/CONFORMANCE.md)) | One document format for every app |

---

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

Earlier: [weekly editions](CHANGELOG.md)

---

## Working on Barkpark

- **Start with** [`AGENTS.md`](AGENTS.md) and [`CLAUDE.md`](CLAUDE.md). Coding agents read them first, and people should too.
- **Every pull request names an active task** on a `Task:` line, and a required check holds the merge until it does ([task system](docs/setup/TASK-SYSTEM.md)).
- **Docs:** [index](docs/INDEX.md) · [concepts](docs/learn/README.md) · [plugins](docs/cards/plugins.md) · [principles](docs/PHILOSOPHY.md) · [JavaScript docs site](js/docs/README.md) · [GROQ vs Sanity, measured](tooling/groq-bench/README.md)
- **The family:** [Studio][st], the editing room · [Barkdown][bd], notes, agents and browsing on the desktop · [Barkever][be], notes and projects for visual thinkers · [PortableDoc][pd], one document format for every app · [Fluid editor][fe], a grid where blocks go anywhere · [BarkBot][bb], an AI agent with its own computer.

[Apache-2.0 licensed](LICENSE).

[st]: https://github.com/FRIKKern/barkpark-studio
[bd]: https://github.com/FRIKKern/barkdown
[be]: https://github.com/FRIKKern/barkever
[pd]: https://github.com/FRIKKern/portable-doc
[fe]: https://github.com/FRIKKern/fluid-editor
[bb]: https://github.com/FRIKKern/barkbot
