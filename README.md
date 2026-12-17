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
**Wednesday 16 December.** A stale page no longer undoes another editor’s work in five more places: appended rows, a paragraph reorder, nested picks, a newer code and a row moved between lists. Task writes, Studio saves and the Desk for read-only viewers now enforce publish rights, read-only fields and private fields on the server. bp import sends published rows in parallel batches and resumes after a crash; in a synthetic benchmark, 20,000 documents went from about 4,600 to about 25,000 per second. [The full day](docs/news/2026-12-16.md)
- **Two editors at once:** Appended rows, paragraph order, nested picks, newer codes and moved rows survive a stale post, and followed panes refresh. ([#37011](https://github.com/FRIKKern/barkpark/pull/37011), [#37015](https://github.com/FRIKKern/barkpark/pull/37015), [#37010](https://github.com/FRIKKern/barkpark/pull/37010), [#37028](https://github.com/FRIKKern/barkpark/pull/37028), [#37031](https://github.com/FRIKKern/barkpark/pull/37031), [#37027](https://github.com/FRIKKern/barkpark/pull/37027), [#37019](https://github.com/FRIKKern/barkpark/pull/37019), [#37029](https://github.com/FRIKKern/barkpark/pull/37029))
- **Who may see and change what:** Task writes need publish rights, Studio saves check read-only fields inside objects, viewers stop seeing private titles, and a fresh box shares less. ([#36994](https://github.com/FRIKKern/barkpark/pull/36994), [#36995](https://github.com/FRIKKern/barkpark/pull/36995), [#37013](https://github.com/FRIKKern/barkpark/pull/37013), [#37001](https://github.com/FRIKKern/barkpark/pull/37001), [#36985](https://github.com/FRIKKern/barkpark/pull/36985), [#37003](https://github.com/FRIKKern/barkpark/pull/37003), [#36998](https://github.com/FRIKKern/barkpark/pull/36998))
- **Content API and import:** Contract 0.2 returns field revisions, bp import runs parallel batches and resumes, and nested rich text is checked as Portable Text. ([#36993](https://github.com/FRIKKern/barkpark/pull/36993), [#37002](https://github.com/FRIKKern/barkpark/pull/37002), [#37008](https://github.com/FRIKKern/barkpark/pull/37008), [#37018](https://github.com/FRIKKern/barkpark/pull/37018), [#37014](https://github.com/FRIKKern/barkpark/pull/37014), [#37026](https://github.com/FRIKKern/barkpark/pull/37026), [#37005](https://github.com/FRIKKern/barkpark/pull/37005), [#37024](https://github.com/FRIKKern/barkpark/pull/37024))

**Tuesday 15 December.** When two people change the same field at once, the second save now gets a clear 422 field_conflict that names the field, while a change to another field still lands. Turning off the Sheets or Tasks add-on now leaves nothing behind, down from 4 processes and 5 routes, so all 16 add-ons pass the removal test. Tuesday saw 20 merges outside BarkUI, with work on Barkpark 2 contracts A to F. [The full day](docs/news/2026-12-15.md)
- **Editing at the same time:** A field-checked patch names the field it collides with, a browser retry with the same key writes once, and Desk sends each person’s draft saves in order. ([#36945](https://github.com/FRIKKern/barkpark/pull/36945), [#36969](https://github.com/FRIKKern/barkpark/pull/36969), [#36984](https://github.com/FRIKKern/barkpark/pull/36984), [#36981](https://github.com/FRIKKern/barkpark/pull/36981))
- **Who may change what:** Proposals, draft writes and publishing are separate rights, proposals wait for a person’s approval, and the chat bridge offers three read-only tools. ([#36954](https://github.com/FRIKKern/barkpark/pull/36954), [#36966](https://github.com/FRIKKern/barkpark/pull/36966), [#36976](https://github.com/FRIKKern/barkpark/pull/36976), [#36980](https://github.com/FRIKKern/barkpark/pull/36980), [#36979](https://github.com/FRIKKern/barkpark/pull/36979), [#36978](https://github.com/FRIKKern/barkpark/pull/36978), [#36977](https://github.com/FRIKKern/barkpark/pull/36977))
- **Core, add-ons and PortableDoc:** Pick exactly which add-ons start, run without Sheets or Tasks leaving anything behind, and see place layouts drawn as CSS grids. ([#36941](https://github.com/FRIKKern/barkpark/pull/36941), [#36943](https://github.com/FRIKKern/barkpark/pull/36943), [#36958](https://github.com/FRIKKern/barkpark/pull/36958), [#36950](https://github.com/FRIKKern/barkpark/pull/36950), [#36964](https://github.com/FRIKKern/barkpark/pull/36964), [#36968](https://github.com/FRIKKern/barkpark/pull/36968), [#36982](https://github.com/FRIKKern/barkpark/pull/36982), [#36972](https://github.com/FRIKKern/barkpark/pull/36972), [#36974](https://github.com/FRIKKern/barkpark/pull/36974))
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
