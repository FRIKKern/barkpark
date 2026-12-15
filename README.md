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

[Self-host with Docker](docs/setup/SELF-HOST-VPS.md) · [Set up Cloud](docs/setup/CLOUD-QUICKSTART.md) · [Connect an agent](docs/setup/AGENT-ONRAMPS.md)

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
