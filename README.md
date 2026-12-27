<!-- doc-tier: human | canonical-for: project-overview | budget: 5750tok -->
<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/wordmark-dark.svg">
    <img src="docs/readme/wordmark-light.svg" width="630" alt="Barkpark">
  </picture>
</h1>

**Barkpark is an open-source content server for teams that publish to websites and apps.** Run it on your laptop or your own server, then use Studio, the `bp` command line or an agent to edit the same documents through one API.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/milestones-dark.svg">
    <img src="docs/readme/milestones-light.svg" width="830" alt="The server, CLI and Studio desk work today. Live updates across apps are in progress. One-click Vercel deployment is pending.">
  </picture>
</p>

### Three things matter most

1. **[Keep your content on your own server](docs/setup/SELF-HOST-VPS.md).** One Postgres database holds your documents and their revision history.
2. **[Protect a teammate’s edit](api/test/barkpark_web/controllers/mutate_field_conflict_test.exs).** A patch can check just the fields it changes and tell you which ones someone else edited.
3. **[Publish once](api/test/barkpark_web/controllers/listen_controller_test.exs).** A site, an editor and an agent can listen for changes to the same post.

<p align="center">
  <a href="docs/images/hero.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/images/brand/hero-dark.svg">
      <img src="docs/images/brand/hero-light.svg" width="830" alt="A teammate changed the meeting point for Sunday’s walk. Barkpark refuses a stale patch. After review, bp publishes Meet at the pines and the site, Studio and an agent all read the same revision.">
    </picture>
  </a>
</p>

In [the example request](docs/readme/walk.json), `bp doc mutate` sends a patch and a publish together. With `ifRevisionID` and `"fence": "fields"`, a competing edit to the body stops both operations with [`422 field_conflict`](docs/decisions/0022-field-conflict-422.md). The editor reviews the change and sends the patch against the new revision.

<a id="quick-start"></a>

## Run it

On macOS or Linux, start with Git, Elixir, PostgreSQL and libvips. Check the [versions and database role](docs/setup/SETUP.md) or follow the [Windows guide](docs/setup/WINDOWS.md).

```sh
curl -fsSL https://raw.githubusercontent.com/FRIKKern/barkpark/main/scripts/install-cli.sh | sh
export PATH="$HOME/.local/bin:$PATH"
bp setup --target local --dry-run
```

Read the plan first. **Local setup drops and recreates `barkpark_dev`.** When the plan looks right, run `bp setup --target local --yes`. To keep an existing database, add `--db-name barkpark_trial` to both commands and choose a name you haven’t used.

Open [Studio](http://localhost:4000/studio) or the [welcome Paper](http://localhost:4000/papers/welcome). Keep the admin token local. If you already run a server, [connect to it](docs/setup/QUICKSTART.md) with `bp setup --target connect`.

[Self-host guide](docs/setup/SELF-HOST-VPS.md) · [Set up Cloud](docs/setup/CLOUD-QUICKSTART.md) · [Connect an agent](docs/setup/AGENT-ONRAMPS.md)

[![Deploy with Barkpark](https://barkpark.cloud/button.svg)](https://barkpark.cloud/new?template=blog-starter) opens the [hosted blog starter](docs/setup/DEPLOY-WITH-BARKPARK.md).

## Where we are

| Area | What you can do today | Where to take care |
| --- | --- | --- |
| Server | Define fields, save drafts and query posts with [GROQ](docs/api-v1.md). | The [Docker Compose stack](docs/setup/SELF-HOST-VPS.md) is experimental. |
| Studio | [Watch two people edit one post](docs/readme/studio-live-dark.webp) in a [recorded test](https://github.com/FRIKKern/barkpark-studio/actions/runs/46763350031). | Live editing support varies by app. |
| CLI and agents | Use `bp mcp serve` to share the [task queue](docs/setup/TASK-SYSTEM.md) with an agent. | Give new tokens the [publish permission](docs/auth.md) only if they need to publish. |
| Sites | Read posts with the [JavaScript SDK](docs/cards/js-sdk.md). | The SDK packages are previews. The [starter templates](js/packages/create-barkpark-app/templates) here can be ahead of npm. |
| Hosting | [Barkpark Cloud](docs/setup/CLOUD-QUICKSTART.md) runs the server for you. | [One-click Vercel deploy](docs/setup/DEPLOY-WITH-BARKPARK.md) still needs a platform token. |

## How we build it

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/architecture-dark.svg">
    <img src="docs/readme/architecture-light.svg" width="830" alt="Editors, bp and agents connect to an Elixir and Phoenix server backed by Postgres. Sites and apps use its API, and PortableDoc renders the same content for different readers.">
  </picture>
</p>

The [Phoenix API](docs/api-v1.md) handles documents and live updates. [Plugins](docs/cards/plugins.md) add schemas, routes and hooks for tools such as Tasks and Sheets. [PortableDoc](https://github.com/FRIKKern/portable-doc) describes the blocks in a document. [BarkUI](js/packages/barkui) supplies the controls people use to edit them.

Read the [architecture decisions](docs/decisions), [developer guides](docs/INDEX.md) and [contributor instructions](AGENTS.md). Each pull request names an active [task](docs/setup/TASK-SYSTEM.md) on a `Task:` line.

To change the illustration, edit [the generator](scripts/generate-hero.mjs) and run `node scripts/generate-hero.mjs`. Run `node scripts/check-readme.mjs` with Node 22 and Python 3 to check the README and artwork offline.

## News

<details>
<summary>Recent changes in Barkpark</summary>

<!-- news:start -->
**Saturday 26 December.** Lose the connection while you write in Studio, and your words are saved when it comes back, never over somebody else’s. What can’t be saved safely is told, not lost in silence. In a paper’s table, the row and column buttons now act where you stand, so “− row” no longer takes the last row. The command line tool bp now asks before you leave a document with unsaved edits. All of this is on main; bp 1.26.40, out on Saturday, takes long lines in its desk. [The full day](docs/news/2026-12-26.md)
- **Studio and papers:** Words written without a connection are saved when it returns, text in a number field is marked and not stored, and ticks and images in rows are saved where they belong. ([#37441](https://github.com/FRIKKern/barkpark/pull/37441), [#37679](https://github.com/FRIKKern/barkpark/pull/37679), [#37672](https://github.com/FRIKKern/barkpark/pull/37672), [#37525](https://github.com/FRIKKern/barkpark/pull/37525), [#37676](https://github.com/FRIKKern/barkpark/pull/37676), [#37697](https://github.com/FRIKKern/barkpark/pull/37697))
- **The bp command line:** The desk asks before it leaves unsaved edits (on main), and a single-line field takes more than 500 characters (in bp 1.26.40). ([#37638](https://github.com/FRIKKern/barkpark/pull/37638), [#37665](https://github.com/FRIKKern/barkpark/pull/37665))
- **Chat, sessions and export:** The answer to a sent chat message says which stored message it became, publishing a session keeps the log from both versions, and workspace export works after a server goes back a version. ([#37674](https://github.com/FRIKKern/barkpark/pull/37674), [#37687](https://github.com/FRIKKern/barkpark/pull/37687), [#37663](https://github.com/FRIKKern/barkpark/pull/37663), [#37683](https://github.com/FRIKKern/barkpark/pull/37683), [#37678](https://github.com/FRIKKern/barkpark/pull/37678))

**Friday 25 December.** The command line tool bp can publish again on a server that wants a draft reviewed first: it shows every change and asks. Add --help to a command and it prints help and never carries the command out, and with --dry-run it sends no write. In Studio, a copy is the document as it is stored now, and a rich text you emptied can be written in again. The bp changes are in version 1.26.39; the rest is on main. [The full day](docs/news/2026-12-25.md)
- **The bp command line:** Publish with a review, read the help of any command safely, and use a dry run that never writes. In bp 1.26.39. ([#37562](https://github.com/FRIKKern/barkpark/pull/37562), [#37536](https://github.com/FRIKKern/barkpark/pull/37536), [#37649](https://github.com/FRIKKern/barkpark/pull/37649), [#37652](https://github.com/FRIKKern/barkpark/pull/37652), [#37655](https://github.com/FRIKKern/barkpark/pull/37655), [#37658](https://github.com/FRIKKern/barkpark/pull/37658))
- **Studio:** A copy has the words that are stored now, an emptied rich text opens as an empty editor, and pressing Remove, Add or Move in a list of rows does its work once. ([#37483](https://github.com/FRIKKern/barkpark/pull/37483), [#37467](https://github.com/FRIKKern/barkpark/pull/37467), [#37657](https://github.com/FRIKKern/barkpark/pull/37657))
- **Building and testing:** One step gives another repository’s tests a real Barkpark, a new project’s first seed publishes its samples, and the paper editor’s tests take about half the time. ([#37442](https://github.com/FRIKKern/barkpark/pull/37442), [#37563](https://github.com/FRIKKern/barkpark/pull/37563), [#37613](https://github.com/FRIKKern/barkpark/pull/37613))
<!-- news:end -->

[Earlier editions](CHANGELOG.md)

</details>

## The Barkpark family

| Project | What it does |
| --- | --- |
| [Barkpark](https://github.com/FRIKKern/barkpark) | Runs the server, API, plugins and `bp` CLI. |
| [Barkpark Studio](https://github.com/FRIKKern/barkpark-studio) | Opens documents side by side in a browser. |
| [PortableDoc](https://github.com/FRIKKern/portable-doc) | Defines document blocks, editing operations and renderers. |
| [Agility Editor](https://github.com/FRIKKern/agility-editor) | Edits pages as they appear on the web. |
| [Fluid Editor](https://github.com/FRIKKern/fluid-editor) | Arranges page blocks on a responsive grid. |
| [Barkever](https://github.com/FRIKKern/barkever) | Keeps notes and projects on an offline canvas. |
| [BarkBot](https://github.com/FRIKKern/barkbot) | Gives an agent its own computer. |
| [Barkdown](https://github.com/FRIKKern/barkdown) | Brings notes, agents and browsing to one desktop app. |
| [MinMacs](https://github.com/FRIKKern/minmacs) | Helps reclaim CPU and memory from the macOS menu bar. |
| [Supervision](https://github.com/FRIKKern/barkpark-supervision) | Tracks news, plans and artwork across the family. |

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/park-scene-dark.svg">
    <img src="docs/readme/park-scene-light.svg" width="830" alt="Maske trots through a Nordic park and sits beside a rose.">
  </picture>
</p>

[Apache-2.0](LICENSE) · Maske, the knitted letters and their rose stitch are Barkpark house art. [Geist and Geist Mono](scripts/hero/Geist-OFL.txt) are licensed under the SIL Open Font License.
