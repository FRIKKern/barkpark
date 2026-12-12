<!-- doc-tier: human -->
# tooling/gate-map

Answers "which committed instruments read this path?" by modelling where checks scan (readdir, glob, `find`, `git ls-files`, literal paths), not only imports, so a brief can name every gate a change will meet. Run `node tooling/gate-map/gate-map.mjs --for <path>...`; `--verify` checks the map against the tree and `--population` lists what it covers. `pr-meta.yml` runs `--verify`, and `gate-map.test.mjs` runs as a shell-harness leg.
