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
**Thursday 10 December.** Seventy pull requests merged in Barkpark outside BarkUI. Publishing through the API now runs the same schema checks as Studio and Desk, and a refused publish no longer leaves a stray draft. A workspace admin can mint a personal token with an admin seat for one workspace, and SAML sign-in is tied to the browser and the request that started it. Barkifact pages gained file storage, a sandbox page shell and bp and MCP commands, but production still needs a sandbox host before it serves them. [The full day](docs/news/2026-12-10.md)
- **Publishing and drafts:** API publishes run Studio’s schema checks, refused publishes roll back their drafts, and share links survive concurrent publishes, stale saves and imports. ([#36297](https://github.com/FRIKKern/barkpark/pull/36297), [#36344](https://github.com/FRIKKern/barkpark/pull/36344), [#36342](https://github.com/FRIKKern/barkpark/pull/36342), [#36362](https://github.com/FRIKKern/barkpark/pull/36362), [#36366](https://github.com/FRIKKern/barkpark/pull/36366), [#36423](https://github.com/FRIKKern/barkpark/pull/36423), [#36445](https://github.com/FRIKKern/barkpark/pull/36445), [#36451](https://github.com/FRIKKern/barkpark/pull/36451))
- **Sign-in and tokens:** Mint a workspace admin seat token, bind SAML responses to the browser and the request, and match operators by token id instead of email. ([#36375](https://github.com/FRIKKern/barkpark/pull/36375), [#36427](https://github.com/FRIKKern/barkpark/pull/36427), [#36338](https://github.com/FRIKKern/barkpark/pull/36338), [#36358](https://github.com/FRIKKern/barkpark/pull/36358), [#36370](https://github.com/FRIKKern/barkpark/pull/36370), [#36391](https://github.com/FRIKKern/barkpark/pull/36391), [#36489](https://github.com/FRIKKern/barkpark/pull/36489))
- **Barkifact and sync:** Store page files inline or as private blobs, serve pages from a sandbox shell, drive them with bp and MCP, and read a per-dataset change cursor. ([#36380](https://github.com/FRIKKern/barkpark/pull/36380), [#36388](https://github.com/FRIKKern/barkpark/pull/36388), [#36407](https://github.com/FRIKKern/barkpark/pull/36407), [#36452](https://github.com/FRIKKern/barkpark/pull/36452))

**Wednesday 9 December.** Twenty-five pull requests merged in Barkpark outside BarkUI. Desk, the document editor, opens to workspace members with read access. Editors can file tasks from the sidebar, follow reference rows into the next pane, and review a peer’s changes in the Beta block editor. Published Papers and queries check field access before showing values borrowed from other documents. [The full day](docs/news/2026-12-09.md)
- **Desk and Studio editing:** File a task from the sidebar, open a reference in the next pane, and keep pending switch edits through refreshes. ([#35817](https://github.com/FRIKKern/barkpark/pull/35817), [#36273](https://github.com/FRIKKern/barkpark/pull/36273), [#36263](https://github.com/FRIKKern/barkpark/pull/36263), [#36272](https://github.com/FRIKKern/barkpark/pull/36272), [#36288](https://github.com/FRIKKern/barkpark/pull/36288))
- **Access and publishing:** Open Desk with a read-capable seat, enforce publish and comment permissions, record role changes, and close old token-backed editor tabs on sign-out. ([#36241](https://github.com/FRIKKern/barkpark/pull/36241), [#36264](https://github.com/FRIKKern/barkpark/pull/36264), [#36209](https://github.com/FRIKKern/barkpark/pull/36209), [#36262](https://github.com/FRIKKern/barkpark/pull/36262), [#36312](https://github.com/FRIKKern/barkpark/pull/36312))
- **Papers and project APIs:** Check access to linked field values, keep authored status separate from publication state, and enable the Barkifact project API per workspace. ([#36289](https://github.com/FRIKKern/barkpark/pull/36289), [#36293](https://github.com/FRIKKern/barkpark/pull/36293), [#36265](https://github.com/FRIKKern/barkpark/pull/36265), [#36226](https://github.com/FRIKKern/barkpark/pull/36226))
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
