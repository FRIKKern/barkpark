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
**Tuesday 22 December.** Studio now keeps more of what is around your edit. Type a word in a rich text and its custom blocks, links, marks and styles stay as stored, each row in a list keeps its own texts when another row moves, and an image keeps its caption, credit and crop. A Studio page that is open during an update asks you to reload instead of saving, and a refused publish lists each error with its path, as a refused save does. All of this is on main. [The full day](docs/news/2026-12-22.md)
- **Editing in Studio:** Rich texts, list rows and images keep everything around your edit, a row’s dialog stays open while you work in it, and an open page says when Studio has been updated. ([#37427](https://github.com/FRIKKern/barkpark/pull/37427), [#37498](https://github.com/FRIKKern/barkpark/pull/37498), [#37444](https://github.com/FRIKKern/barkpark/pull/37444), [#37454](https://github.com/FRIKKern/barkpark/pull/37454), [#37458](https://github.com/FRIKKern/barkpark/pull/37458), [#37479](https://github.com/FRIKKern/barkpark/pull/37479))
- **Paper editor and API:** A host app can turn off the canvas’s typing rules and shortcuts, a refused publish lists its errors, and a whole array or document can be sent back without changing the rest. ([#37407](https://github.com/FRIKKern/barkpark/pull/37407), [#37490](https://github.com/FRIKKern/barkpark/pull/37490), [#37404](https://github.com/FRIKKern/barkpark/pull/37404), [#37402](https://github.com/FRIKKern/barkpark/pull/37402), [#37461](https://github.com/FRIKKern/barkpark/pull/37461), [#37523](https://github.com/FRIKKern/barkpark/pull/37523))
- **Checks and docs:** CI runs every plugin’s own tests, the nightly full suite finishes in three jobs, Postgres comes from our own copy, and both apps have a README. ([#37423](https://github.com/FRIKKern/barkpark/pull/37423), [#37396](https://github.com/FRIKKern/barkpark/pull/37396), [#37445](https://github.com/FRIKKern/barkpark/pull/37445), [#37453](https://github.com/FRIKKern/barkpark/pull/37453), [#37485](https://github.com/FRIKKern/barkpark/pull/37485), [#37410](https://github.com/FRIKKern/barkpark/pull/37410), [#37399](https://github.com/FRIKKern/barkpark/pull/37399))

**Monday 21 December.** A Paper save whose reply got lost can now be looked up by its request ID instead of being sent again, so a late write can no longer bring back text the author has undone. Long Papers stop fetching every video and picture when they open, and bp import refuses an older schema file that would cut nested fields. An open pull request’s stale check no longer turns main red. [The full day](docs/news/2026-12-21.md)
- **Paper saves and editing:** Saves settle by request ID, locked fields are named, the open slash menu follows its packs, the date-time picker keeps a second edit, and empty Papers stay empty on import. ([#37323](https://github.com/FRIKKern/barkpark/pull/37323), [#37342](https://github.com/FRIKKern/barkpark/pull/37342), [#37329](https://github.com/FRIKKern/barkpark/pull/37329), [#37355](https://github.com/FRIKKern/barkpark/pull/37355), [#37356](https://github.com/FRIKKern/barkpark/pull/37356), [#37340](https://github.com/FRIKKern/barkpark/pull/37340))
- **Reading:** Long Papers load their videos and pictures late instead of all at once. ([#37362](https://github.com/FRIKKern/barkpark/pull/37362))
- **Imports, Agility and checks:** Schema import refuses cut-down files, Agility pages are checked before a save, main stays green on others’ stale checks, and the paper editor’s contract test catches more. ([#37358](https://github.com/FRIKKern/barkpark/pull/37358), [#37366](https://github.com/FRIKKern/barkpark/pull/37366), [#37373](https://github.com/FRIKKern/barkpark/pull/37373), [#37377](https://github.com/FRIKKern/barkpark/pull/37377), [#37321](https://github.com/FRIKKern/barkpark/pull/37321), [#37341](https://github.com/FRIKKern/barkpark/pull/37341), [#37386](https://github.com/FRIKKern/barkpark/pull/37386), [#37364](https://github.com/FRIKKern/barkpark/pull/37364), [#37374](https://github.com/FRIKKern/barkpark/pull/37374), [#37380](https://github.com/FRIKKern/barkpark/pull/37380), [#37363](https://github.com/FRIKKern/barkpark/pull/37363), [#37383](https://github.com/FRIKKern/barkpark/pull/37383), [#37392](https://github.com/FRIKKern/barkpark/pull/37392))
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
