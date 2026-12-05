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
**Friday 4 December.** Besides BarkUI's own, 48 pull requests merged. Sanity's Actions, history and export routes, which answered 404, now work, and listen events carry Sanity's mutations array. The desk can schedule a draft's publish from the document menu, and the server checks Sanity's number, exact length and case rules. A pull request now starts only the CI jobs its diff can reach, expected to take a typical api PR from about 65 to about 30 runner minutes; main still runs everything. [The full day](docs/news/2026-12-04.md)
- **Sanity's ways:** the Actions API publishes, edits and replaces drafts; the history API answers a document at a revision or a time; the export route streams NDJSON; listen events carry mutations ([#33980](https://github.com/FRIKKern/barkpark/pull/33980), [#33984](https://github.com/FRIKKern/barkpark/pull/33984), [#34139](https://github.com/FRIKKern/barkpark/pull/34139), [#34687](https://github.com/FRIKKern/barkpark/pull/34687))
- **Desk, rules and bp:** Schedule publish in the document menu; number, exact length and case rules checked on the server; bp import --missing; bp doc patch --unset and --inc ([#33981](https://github.com/FRIKKern/barkpark/pull/33981), [#34698](https://github.com/FRIKKern/barkpark/pull/34698), [#34987](https://github.com/FRIKKern/barkpark/pull/34987), [#34727](https://github.com/FRIKKern/barkpark/pull/34727), [#34916](https://github.com/FRIKKern/barkpark/pull/34916))
- **CI and books:** a pull request starts only the CI jobs its diff can reach; main pushes of 28 workflows queue one run each; ONIX keeps status, prizes and related products ([#34877](https://github.com/FRIKKern/barkpark/pull/34877), [#34949](https://github.com/FRIKKern/barkpark/pull/34949), [#34697](https://github.com/FRIKKern/barkpark/pull/34697), [#35014](https://github.com/FRIKKern/barkpark/pull/35014))

**Thursday 3 December.** Besides BarkUI's own, 8 pull requests merged. The bp command line can copy a dataset into another on the same server, carry its media files across, download media, read a GROQ query from a file and draw it as a table, and check every stored document against its schema. Image transforms take AVIF, TIFF and HEIC originals, and Sanity's transactions API lists a document's changes. The dog with its tongue out is on the README banners and on the login, Studio and Cloud pages. [The full day](docs/news/2026-12-03.md)
- **The command line:** bp migrate --to-dataset copies production into staging, --media too; bp media download saves files; bp doc groq takes a file, -o table and --watch; bp doc validate lists failing documents ([#34168](https://github.com/FRIKKern/barkpark/pull/34168), [#34199](https://github.com/FRIKKern/barkpark/pull/34199), [#34180](https://github.com/FRIKKern/barkpark/pull/34180), [#34238](https://github.com/FRIKKern/barkpark/pull/34238))
- **Media and Sanity's ways:** transforms and presets render AVIF, TIFF and HEIC, and a source past a cap is 400 naming the limit; the transactions API streams a document's changes as NDJSON ([#34193](https://github.com/FRIKKern/barkpark/pull/34193), [#34243](https://github.com/FRIKKern/barkpark/pull/34243))
- **The dog mark:** the banners and the login, Studio and Cloud pages draw the ink dog with its rose tongue ([#34142](https://github.com/FRIKKern/barkpark/pull/34142), [#34143](https://github.com/FRIKKern/barkpark/pull/34143))
<!-- news:end -->

Earlier: [weekly editions](CHANGELOG.md)

## Get started

[Run locally](docs/setup/QUICKSTART.md) · [Open Studio](https://api.barkpark.cloud/studio) · [Deploy a server](docs/setup/SELF-HOST.md) · [Connect an agent](docs/setup/AGENT-ONRAMPS.md)

[Documentation](docs/INDEX.md) · [JavaScript docs site](js/docs/README.md) · [Build a plugin](docs/cards/plugins.md) · [Principles](docs/PHILOSOPHY.md) · [GROQ vs Sanity, measured](tooling/groq-bench/README.md)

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
