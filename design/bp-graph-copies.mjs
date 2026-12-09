// The source and destinations for the generated graph renderer.
import { existsSync, readFileSync, readdirSync, realpathSync } from "node:fs";
import { dirname, join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

export const CANONICAL_REL = "api/priv/static/assets/bp-graph.js";
export const GRAPH_MIRRORS = [
  "web/public/bp-graph.js",
  "templates/search-starter/public/bp-graph.js",
  "templates/astro-search-starter/public/bp-graph.js",
];
export const GRAPH_PALETTE_PATHS = [CANONICAL_REL, ...GRAPH_MIRRORS];

const skipDirs = new Set([
  "node_modules", ".git", ".claude", "_build", "deps", "dist", ".next",
  ".turbo", "cache_manifest", "coverage",
]);

export function unregisteredGraphCopies(root) {
  const known = new Set(GRAPH_PALETTE_PATHS);
  const unregistered = [];
  function walk(dir) {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const path = join(dir, entry.name);
      if (entry.isDirectory()) {
        if (!skipDirs.has(entry.name)) walk(path);
      } else if (entry.name === "bp-graph.js") {
        const rel = relative(root, path).split(sep).join("/");
        if (!known.has(rel)) unregistered.push(rel);
      }
    }
  }
  walk(root);
  return unregistered.sort();
}

export function compareGraphMirror(root, path, expected) {
  try {
    const current = readFileSync(join(root, path));
    return { current, drift: !current.equals(expected) };
  } catch (error) {
    if (error.code === "ENOENT") return { current: null, drift: true };
    return { error: `cannot read ${path}: ${error.message}` };
  }
}

// A graph-only entry point for the existing CI jobs. The emitter also uses the
// byte comparator, with the newly generated palette spliced into the source.
export function graphCopyProblems(root) {
  let source;
  try {
    source = readFileSync(join(root, CANONICAL_REL));
  } catch (error) {
    return [error.code === "ENOENT" ? `MISSING CANONICAL ${CANONICAL_REL}` : error.message];
  }
  if (!source.length) return [`EMPTY CANONICAL ${CANONICAL_REL}`];

  const problems = unregisteredGraphCopies(root).map(path => `UNREGISTERED MIRROR ${path}`);
  for (const path of GRAPH_MIRRORS) {
    const { current, drift, error } = compareGraphMirror(root, path, source);
    if (error) problems.push(error);
    else if (current === null) problems.push(`MISSING MIRROR ${path}`);
    else if (drift) problems.push(`DRIFTED ${path} != ${CANONICAL_REL}`);
  }
  return problems;
}

const here = fileURLToPath(import.meta.url);
const entry = process.argv[1];
if (entry && existsSync(entry) && realpathSync(entry) === here) {
  const problems = graphCopyProblems(join(dirname(here), ".."));
  if (problems.length) {
    console.error(problems.join("\n"));
    console.error(`Edit ${CANONICAL_REL}, then run node design/emit.mjs --write.`);
    process.exitCode = 1;
  } else {
    console.log(`All ${GRAPH_MIRRORS.length} graph mirrors match ${CANONICAL_REL}.`);
  }
}
