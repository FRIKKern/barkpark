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
**Tuesday 29 December.** A new version of the command line tool, bp 1.26.42, came out on Tuesday. With it, bp doc patch can remove, add to and subtract from fields, and an agent can read a long chat to its last word. On main, a chat message you send while the bot is answering waits for its turn, moving a block in a paper gets its own Undo step, and the media library lets go of ticked files when you open another folder. The Next.js guides, the starters and the mobile app got fixes too. [The full day](docs/news/2026-12-29.md)
- **The bp command line:** bp 1.26.42 sends field changes in a form the server accepts, refuses null as an amount, and gives agents long chats in pages. ([#37969](https://github.com/FRIKKern/barkpark/pull/37969), [#38004](https://github.com/FRIKKern/barkpark/pull/38004), [#38001](https://github.com/FRIKKern/barkpark/pull/38001))
- **Studio, papers and chat:** Messages wait in order, search and replace finds words that are partly bold, ticked files stay in their folder, and older versions can be read on a phone. ([#37556](https://github.com/FRIKKern/barkpark/pull/37556), [#38009](https://github.com/FRIKKern/barkpark/pull/38009), [#38015](https://github.com/FRIKKern/barkpark/pull/38015), [#37952](https://github.com/FRIKKern/barkpark/pull/37952), [#38018](https://github.com/FRIKKern/barkpark/pull/38018), [#38041](https://github.com/FRIKKern/barkpark/pull/38041))
- **Websites and guides:** The guides’ examples read and save posts, checklists show what is done, numbered steps keep counting, and an old search no longer replaces a new one. ([#38036](https://github.com/FRIKKern/barkpark/pull/38036), [#38077](https://github.com/FRIKKern/barkpark/pull/38077), [#38081](https://github.com/FRIKKern/barkpark/pull/38081), [#38059](https://github.com/FRIKKern/barkpark/pull/38059), [#38013](https://github.com/FRIKKern/barkpark/pull/38013), [#38185](https://github.com/FRIKKern/barkpark/pull/38185))

**Monday 28 December.** A new version of the command line tool, bp 1.26.41, came out on Monday. Its desk calls a document saved only when the server has confirmed it, and bp asks before more commands write to production. On main, Barkpark Cloud keeps late answers out of the dialog you have open, and coming back from payment waits for the paid plan. In Studio, a drag you cancel puts the row back, and Enter in the desk search opens the document that is highlighted. [The full day](docs/news/2026-12-28.md)
- **The bp command line:** bp 1.26.41 keeps your words marked as unsaved until the server confirms them, and asks before it writes to a local address too, unless that server says it is not production. ([#37890](https://github.com/FRIKKern/barkpark/pull/37890))
- **Barkpark Cloud:** Dialogs for domains and GitHub stay with the site you opened them for, Billing shows your plan when it arrives, and Enter on a link in a row follows the link. ([#37888](https://github.com/FRIKKern/barkpark/pull/37888), [#37833](https://github.com/FRIKKern/barkpark/pull/37833), [#37889](https://github.com/FRIKKern/barkpark/pull/37889), [#37904](https://github.com/FRIKKern/barkpark/pull/37904), [#37870](https://github.com/FRIKKern/barkpark/pull/37870))
- **Studio and code packages:** Cancelled drags, the desk search and reference fields do what you see, and getDoc keeps a field named result. ([#37860](https://github.com/FRIKKern/barkpark/pull/37860), [#37867](https://github.com/FRIKKern/barkpark/pull/37867), [#37900](https://github.com/FRIKKern/barkpark/pull/37900), [#37824](https://github.com/FRIKKern/barkpark/pull/37824))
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
