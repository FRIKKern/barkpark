<!-- doc-tier: human | canonical-for: project-overview | budget: 1750tok -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/banner-night.svg">
  <img src="docs/readme/banner-paper.svg" width="768" alt="Barkpark: a knitted park band, and Maske the dog beside the name">
</picture>

**An open-source CMS you can run on your own computer or a server.**
Define your own fields, edit content visually, and publish it through an API.
Build a website or keep a recipe collection. Use only what you need.

[![Deploy with Barkpark](https://barkpark.cloud/button.svg)](https://barkpark.cloud/new?template=blog-starter)

[What the button does](docs/setup/DEPLOY-WITH-BARKPARK.md), and how to add it to your template.

## What you can do

| Write | Work | Run |
|---|---|---|
| Content: own fields, drafts | Tasks, agent queues, tickets | Websites, deploys, domains |
| Papers that update live | Agents you task and check | Servers: start, restore |
| Sheets: formulas, Excel | Search with facets | Tokens, sharing, sign-on |
| Media: tags, rights | Quizzes, ONIX book data | Revisions to go back to |

In the browser, the terminal, the CLI or through an agent.

<img src="docs/readme/paper-dark.webp" width="768" alt="A Paper in the reader">

## Where we're going

As of 26 November: an alpha in December, and the focus now is good and stable.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/progress-night.svg">
  <img src="docs/readme/progress-paper.svg" width="768" alt="Paws walk toward the bone, one row for each pillar in the table's order; the further along, the more is done. BarkUI's row only marks it as building.">
</picture>

| Pillar | Now |
|---|---|
| UI kit: [BarkUI](js/packages/barkui) | Building. 14 parts |
| Next-gen editor: [Fluid editor][fe] | Advanced. 3 of 7 milestones |
| [BarkBot][bb] | Building. 1 of 8 slices |
| Apps in use: [Studio][st], Papers, Sheets | Early. Studio: 51 of 66 journeys signed off |
| Invisible Barkpark: [Barkdown][bd], [Barkever][be] | Partial. Barkever: 3 of 8 milestones |

<img src="docs/readme/barkui-dark.webp" width="768" alt="BarkUI's buttons, in the showroom">

## The family

- **Barkpark**, here: the core, the API, Papers, Sheets, the CLI, BarkUI.
- **[Studio][st]**: the editing room, fast and calm.
- **[Barkdown][bd]**: a desktop app for notes, agents and browsing.
- **[Barkever][be]**: notes and projects for visual thinkers.
- **[PortableDoc][pd]**: one document format for every app.
- **[Fluid editor][fe]**: a grid editor where you place blocks freely.
- **[BarkBot][bb]**: an AI agent with its own computer.

## Local or remote

On your computer it all stays with you and works offline; on a server, several people share it.
Each holds its own data, and you move it between them on purpose.

## News

<!-- news:start -->
**Monday 30 November.** Besides BarkUI's own, 61 pull requests merged, 24 of them on keeping every editor's words in rows. While A's save has not landed, B's move, add or removal of a row now stands, inside sections too, and A's caret and rich text editor stay in A's row when B moves rows. The open editor keeps the save that committed last, and Discard no longer deletes a newer draft A never saw. A desk re-open within 30 s reads nothing, and a taken paper URL is named, in Norwegian too. [The full day](docs/news/2026-11-30.md)
- **Rows another editor changed:** on an unsaved list B's move, add or removal stands, in sections too; A's caret and rich text editor stay in A's row ([#31254](https://github.com/FRIKKern/barkpark/pull/31254), [#31264](https://github.com/FRIKKern/barkpark/pull/31264), [#29943](https://github.com/FRIKKern/barkpark/pull/29943), [#30690](https://github.com/FRIKKern/barkpark/pull/30690))
- **The newest save:** the open editor keeps the save that committed last; Discard keeps a draft A never saw ([#30694](https://github.com/FRIKKern/barkpark/pull/30694), [#31229](https://github.com/FRIKKern/barkpark/pull/31229), [#29825](https://github.com/FRIKKern/barkpark/pull/29825), [#30020](https://github.com/FRIKKern/barkpark/pull/30020))
- **Desk and Papers:** a re-open within 30 s reads nothing; a schema change shows at the next click; a taken paper URL is named, in Norwegian too ([#29509](https://github.com/FRIKKern/barkpark/pull/29509), [#30010](https://github.com/FRIKKern/barkpark/pull/30010), [#30026](https://github.com/FRIKKern/barkpark/pull/30026), [#31236](https://github.com/FRIKKern/barkpark/pull/31236))

**Sunday 29 November.** 35 pull requests merged, 24 of them on keeping every editor's words when a document changes under them. A post sent before A's page heard B move, add or remove rows keeps B's rows, and Remove and the moves act on the row A clicked. After a rejoin, as on a deploy, a row's rich text typed while away is saved with no false banner, and a hold shows B's words. A desk document now loads in its type's form, and a warm re-open's median fell from 49 to 67 ms to 38 ms. [The full day](docs/news/2026-11-29.md)
- **Rows another editor changed:** a post from before B's move, add or removal keeps B's rows; Remove and the moves go by key; stale words go to the banner ([#29385](https://github.com/FRIKKern/barkpark/pull/29385), [#29395](https://github.com/FRIKKern/barkpark/pull/29395), [#29442](https://github.com/FRIKKern/barkpark/pull/29442), [#29425](https://github.com/FRIKKern/barkpark/pull/29425))
- **After a rejoin:** rich text typed while away is saved, no false banner; a hold shows B's words; B's row note is not written over ([#29411](https://github.com/FRIKKern/barkpark/pull/29411), [#29472](https://github.com/FRIKKern/barkpark/pull/29472), [#29476](https://github.com/FRIKKern/barkpark/pull/29476), [#29392](https://github.com/FRIKKern/barkpark/pull/29392))
- **Desk and Papers:** a document loads in its type's form, labels where the editor's land; warm re-open 38 ms; one project owns a paper URL ([#29465](https://github.com/FRIKKern/barkpark/pull/29465), [#29485](https://github.com/FRIKKern/barkpark/pull/29485), [#29492](https://github.com/FRIKKern/barkpark/pull/29492), [#29417](https://github.com/FRIKKern/barkpark/pull/29417))
<!-- news:end -->

Earlier: [weekly editions](CHANGELOG.md)

## Get started

[Run locally](docs/setup/QUICKSTART.md) · [Open Studio](https://api.barkpark.cloud/studio) · [Deploy a server](docs/setup/SELF-HOST.md) · [Connect an agent](docs/setup/AGENT-ONRAMPS.md)

[Documentation](docs/INDEX.md) · [JavaScript docs site](js/docs/README.md) · [Build a plugin](docs/cards/plugins.md) · [Principles](docs/PHILOSOPHY.md) · [GROQ vs Sanity, measured](bench/groq-vs-sanity/README.md)

[Apache-2.0 licensed](LICENSE). Optional [Barkpark Cloud](https://barkpark.cloud) hosting funds development.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/rib-night.svg">
  <img src="docs/readme/rib-paper.svg" width="768" alt="">
</picture>

[st]: https://github.com/FRIKKern/barkpark-studio
[bd]: https://github.com/FRIKKern/barkdown
[be]: https://github.com/FRIKKern/barkever
[pd]: https://github.com/FRIKKern/portable-doc
[fe]: https://github.com/FRIKKern/fluid-editor
[bb]: https://github.com/FRIKKern/barkbot
