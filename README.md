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
**Saturday 19 December.** Self-hosters can now rotate the key that encrypts stored secrets without downtime, the server refuses a duplicate slug on writes, publishes and imports, and a Desk Paste document leaves one revision instead of one per field. Review found holes in five of the day’s own merges, among them a private slug shown in a warning and a BPML push that could overwrite a private heading; all five were fixed the same day. Five merges cleared red checks on main, and the required-checks shell tests now run in 205 s instead of 2,810 s. [The full day](docs/news/2026-12-19.md)
- **Two editors and the Desk:** Tag edits, stale list posts, Sheets undo and Paper write fences keep the other editor’s work, and Paste document writes one revision. ([#37186](https://github.com/FRIKKern/barkpark/pull/37186), [#37195](https://github.com/FRIKKern/barkpark/pull/37195), [#37201](https://github.com/FRIKKern/barkpark/pull/37201), [#37204](https://github.com/FRIKKern/barkpark/pull/37204), [#37193](https://github.com/FRIKKern/barkpark/pull/37193), [#37199](https://github.com/FRIKKern/barkpark/pull/37199), [#37187](https://github.com/FRIKKern/barkpark/pull/37187), [#37189](https://github.com/FRIKKern/barkpark/pull/37189), [#37188](https://github.com/FRIKKern/barkpark/pull/37188), [#37224](https://github.com/FRIKKern/barkpark/pull/37224))
- **Publishing and who may see what:** Duplicate slugs are refused, reader reviews check the exact rows signed, BPML pushes need the pulled view, and the encryption key can rotate. ([#37196](https://github.com/FRIKKern/barkpark/pull/37196), [#37191](https://github.com/FRIKKern/barkpark/pull/37191), [#37226](https://github.com/FRIKKern/barkpark/pull/37226), [#37248](https://github.com/FRIKKern/barkpark/pull/37248), [#37232](https://github.com/FRIKKern/barkpark/pull/37232), [#37246](https://github.com/FRIKKern/barkpark/pull/37246), [#37211](https://github.com/FRIKKern/barkpark/pull/37211), [#37225](https://github.com/FRIKKern/barkpark/pull/37225), [#37249](https://github.com/FRIKKern/barkpark/pull/37249), [#37205](https://github.com/FRIKKern/barkpark/pull/37205))
- **Portable Doc, MinMacs and upkeep:** Markdown import parity, a marks vocabulary, tighter field shapes, MinMacs 2.0 owner records and a check suite 13.7 times faster. ([#37218](https://github.com/FRIKKern/barkpark/pull/37218), [#37203](https://github.com/FRIKKern/barkpark/pull/37203), [#37219](https://github.com/FRIKKern/barkpark/pull/37219), [#37239](https://github.com/FRIKKern/barkpark/pull/37239), [#37247](https://github.com/FRIKKern/barkpark/pull/37247), [#37223](https://github.com/FRIKKern/barkpark/pull/37223), [#37245](https://github.com/FRIKKern/barkpark/pull/37245), [#37217](https://github.com/FRIKKern/barkpark/pull/37217), [#37207](https://github.com/FRIKKern/barkpark/pull/37207))

**Friday 18 December.** Publishing now asks for a signed review of the whole change, in Studio and the API, and a publish without one is refused. Repeated GROQ queries are served from a memory cache that a publish expires only for the reads that held that document, and three media upload routes stream files up to 500 MB. A resumed listen stream lost 1 event in 300 under concurrent writes; it now waits for them. Seven merges moved 76 shell tests onto one shared harness, and main went red twice, fixed the same day. [The full day](docs/news/2026-12-18.md)
- **Publish review and who may write what:** A publish needs a signed review of the full diff, schema apply refuses system type names, and templates keep the draft quota. ([#37156](https://github.com/FRIKKern/barkpark/pull/37156), [#37170](https://github.com/FRIKKern/barkpark/pull/37170), [#37130](https://github.com/FRIKKern/barkpark/pull/37130), [#37177](https://github.com/FRIKKern/barkpark/pull/37177), [#37123](https://github.com/FRIKKern/barkpark/pull/37123), [#37124](https://github.com/FRIKKern/barkpark/pull/37124))
- **Two editors at once:** Revision views, offline rejoins, per-language text, refused edits and presses on a switched document no longer undo or misplace work. ([#37111](https://github.com/FRIKKern/barkpark/pull/37111), [#37122](https://github.com/FRIKKern/barkpark/pull/37122), [#37112](https://github.com/FRIKKern/barkpark/pull/37112), [#37131](https://github.com/FRIKKern/barkpark/pull/37131), [#37127](https://github.com/FRIKKern/barkpark/pull/37127), [#37175](https://github.com/FRIKKern/barkpark/pull/37175), [#37182](https://github.com/FRIKKern/barkpark/pull/37182), [#37121](https://github.com/FRIKKern/barkpark/pull/37121), [#37142](https://github.com/FRIKKern/barkpark/pull/37142), [#37143](https://github.com/FRIKKern/barkpark/pull/37143))
- **Queries, media and feeds:** A GROQ result cache, per-document syncTags, 500 MB streamed uploads, a commit-ordered change feed and Sanity schema features. ([#37126](https://github.com/FRIKKern/barkpark/pull/37126), [#37100](https://github.com/FRIKKern/barkpark/pull/37100), [#37105](https://github.com/FRIKKern/barkpark/pull/37105), [#37173](https://github.com/FRIKKern/barkpark/pull/37173), [#37125](https://github.com/FRIKKern/barkpark/pull/37125), [#37132](https://github.com/FRIKKern/barkpark/pull/37132), [#37165](https://github.com/FRIKKern/barkpark/pull/37165), [#37183](https://github.com/FRIKKern/barkpark/pull/37183))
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
