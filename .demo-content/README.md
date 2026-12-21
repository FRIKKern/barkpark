<!-- doc-tier: human -->
# .demo-content

PortableDoc JSON that tests and gates read. Nothing seeds it into an instance.

- `papers/`: 70 papers, read by glob as part of the paper editor's sweep corpus
  (`api/assets/paper-editor/src/canvas/__source_inside_edit_sweep.test.mjs`).
- `repo-papers/`: 49 hand-made PortableDoc copies of repo docs, also in that sweep.
  `__source_wall_carriers_mounted.test.mjs` pins blocks of `readme.json`, and
  `scripts/repo-papers-freshness.mjs` (run in `lane-gates.yml`, mapped by
  `scripts/repo-papers-freshness.manifest.json`) checks that their headings and code
  still appear in the source doc. If you remove a heading or code from a mirrored
  doc, update its snapshot too.

`paper-editor.yml` runs on changes to either folder.
