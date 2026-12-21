#!/usr/bin/env python3
"""clean-profile-schemas.py: does a `clean` box register only the schemas the
docs promise? (plan v2 step 2.5, "the clean profile stays clean")

    python3 scripts/clean-profile-schemas.py --evidence DIR [--setup-doc PATH]
                                             [--plugins-dir PATH]
    python3 scripts/clean-profile-schemas.py --print-allowed

THE PROMISE. docs/setup/SETUP.md, "What seeding produces", says the `clean`
profile's schemas are "plugin schemas only (paper, media and tasks) and core
schemas (tag)". The plugin group is required; the core group is optional. This
script reads that row and nothing else, so the doc and the check cannot drift: change the
row and the check changes with it. Names are split on commas and "and", so
"(paper, media and tasks)" is three names.

FROM DOC NAMES TO PLUGINS. The row names things a reader knows, "paper" and
"media". Each name resolves to exactly one plugin under api/priv/plugins/:
  * the plugin with that name (media), or
  * the plugin that ships schemas/<name>.json (paper -> bulldocs, which
    declares the `paper` schema).
A name that resolves to no plugin, or to more than one, is a refusal (exit 2),
never a guess.

CORE SCHEMAS. A core schema (`tag`, Barkpark.Content.TagRegistry, #21965) is
registered by the app on every box, outside the plugin registry, so no plugin
list removes it. The row's "core schemas (...)" group names them by schema
name. A listed core schema is allowed only while no plugin registered it, and
one the box does not register fails like a missing plugin: the doc must name
exactly what a clean box holds. There is no core list in this code.

THE EVIDENCE (what scripts/clean-profile-schemas.sh --ci collects from a
freshly booted compose box, all read-only):
  profile.txt   the seed profile the running app resolved
                (Barkpark.Seeds.profile/0 over `bin/barkpark rpc`)
  census.json   Barkpark.Plugins.Census.report_json/0: each plugin and the
                schema names it registered on this boot
  schemas.json  GET /v1/schemas/<dataset> with the seeded admin token: every
                schema the app serves in that dataset

Every schema is judged: the API's list and the census's names, joined. A
schema's plugin is the census plugin that registered it. A schema no plugin
registered (a legacy seeded type, a hand-made schema) has no plugin, and it is
a stray like any other, unless the row names it as core: the rule is "only
these plugins and these core schemas", never "not those".

EXIT: 0 clean · 1 stray schemas, or a documented plugin or core schema this
box does not have · 2 cannot judge (missing or unreadable evidence, a profile that is not
`clean`, a doc row that does not parse, an empty schema list).
"""

import argparse
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DOC = os.path.join(ROOT, "docs", "setup", "SETUP.md")
DEFAULT_PLUGINS = os.path.join(ROOT, "api", "priv", "plugins")
NO_PLUGIN = "(no plugin)"


class Refusal(Exception):
    """Cannot judge: exit 2."""


def split_names(group):
    names = [n.strip().strip("`") for n in re.split(r",|\band\b", group)]
    return [n for n in names if n]


def documented_names(doc_path):
    """(plugin names, core schema names) from the `clean` cell of SETUP.md's `| Schemas |` row."""
    try:
        lines = open(doc_path, encoding="utf-8").read().splitlines()
    except OSError as e:
        raise Refusal("cannot read %s: %s" % (doc_path, e))

    header = None
    for line in lines:
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if not line.lstrip().startswith("|"):
            header = None
            continue
        if header is None:
            if any(re.match(r"^`?clean`?\b", c) for c in cells):
                header = cells
            continue
        if cells and cells[0] == "Schemas":
            col = next(i for i, c in enumerate(header) if re.match(r"^`?clean`?\b", c))
            if col >= len(cells):
                raise Refusal("%s: the Schemas row has no `clean` cell" % doc_path)
            cell = cells[col]
            groups = {}
            for kind, inner in re.findall(r"\b(plugin|core) schemas\b[^(]*?\(([^)]*)\)", cell):
                groups.setdefault(kind, inner)
            if "plugin" not in groups:
                raise Refusal("%s: the `clean` Schemas cell %r names no plugins in "
                              "parentheses, e.g. \"plugin schemas only (paper, media and tasks)\""
                              % (doc_path, cell))
            names, core = split_names(groups["plugin"]), split_names(groups.get("core", ""))
            if not names or ("core" in groups and not core):
                raise Refusal("%s: the `clean` Schemas cell %r lists nothing" % (doc_path, cell))
            return names, core
    raise Refusal("%s: no table with a `clean` column and a `| Schemas |` row "
                  "(\"What seeding produces\")" % doc_path)


def resolve_plugins(names, plugins_dir):
    """Doc name -> plugin id: the plugin named so, or the one shipping schemas/<name>.json."""
    try:
        plugins = sorted(p for p in os.listdir(plugins_dir)
                         if os.path.isfile(os.path.join(plugins_dir, p, "plugin.json")))
    except OSError as e:
        raise Refusal("cannot list plugins in %s: %s" % (plugins_dir, e))
    if not plugins:
        raise Refusal("no plugins under %s" % plugins_dir)

    resolved = {}
    for name in names:
        hits = set()
        if name in plugins:
            hits.add(name)
        for p in plugins:
            if os.path.isfile(os.path.join(plugins_dir, p, "schemas", name + ".json")):
                hits.add(p)
        if len(hits) != 1:
            raise Refusal("SETUP.md names %r for `clean`, which matches %s plugins (%s) "
                          "by plugin name or by schemas/%s.json under %s; it must match "
                          "exactly one" % (name, len(hits), ", ".join(sorted(hits)) or "none",
                                           name, plugins_dir))
        resolved[name] = hits.pop()
    return resolved


def load_json(path, what):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        raise Refusal("cannot read the %s (%s): %s" % (what, path, e))


def judge(profile, census, schemas_env, allowed, core=()):
    """Return (lines, strays, missing). Pure: the unit test drives this directly."""
    if profile != "clean":
        raise Refusal("the box resolved seed profile %r, not 'clean'; this check "
                      "judges a clean box only" % profile)
    if not isinstance(census, dict) or not isinstance(census.get("plugins"), list):
        raise Refusal("the census has no `plugins` list")
    if not isinstance(schemas_env, dict) or not isinstance(schemas_env.get("schemas"), list):
        raise Refusal("the schema list has no `schemas` list")

    owners = {}
    census_plugins = set()
    for p in census["plugins"]:
        name = p.get("name")
        census_plugins.add(name)
        for s in p.get("schemas") or []:
            owners.setdefault(s, set()).add(name)

    served = set()
    for s in schemas_env["schemas"]:
        n = s.get("name") if isinstance(s, dict) else None
        if not n:
            raise Refusal("the schema list has an entry with no name: %r" % (s,))
        served.add(n)

    every = sorted(served | set(owners))
    if not every:
        raise Refusal("the box registered ZERO schemas: a clean verdict over nothing "
                      "is not a measurement")

    strays = []  # (schema, plugin)
    kept, kept_core = [], []
    for s in every:
        plugs = sorted(owners.get(s) or [NO_PLUGIN])
        if any(p in allowed for p in plugs):
            kept.append(s)
        elif s in core and s not in owners:
            kept_core.append(s)
        else:
            strays.append((s, ", ".join(plugs)))

    missing = sorted(p for p in set(allowed) if p not in census_plugins)
    missing += sorted("core schema %s" % c for c in set(core) if c not in every)

    core_part = (", %d core (%s)" % (len(kept_core), ", ".join(kept_core) or "none")) if core else ""
    lines = ["clean profile: %d schemas registered, %d from the documented plugins (%s)%s, %d stray"
             % (len(every), len(kept), ", ".join(sorted(set(allowed))), core_part, len(strays))]
    return lines, strays, missing


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--evidence", help="dir with profile.txt, census.json, schemas.json")
    ap.add_argument("--setup-doc", default=DEFAULT_DOC)
    ap.add_argument("--plugins-dir", default=DEFAULT_PLUGINS)
    ap.add_argument("--print-allowed", action="store_true",
                    help="print the doc names and the plugins they resolve to, then exit")
    a = ap.parse_args(argv)

    try:
        names, core = documented_names(a.setup_doc)
        resolved = resolve_plugins(names, a.plugins_dir)
        allowed = set(resolved.values())
        if a.print_allowed:
            for n in names:
                print("%s -> %s" % (n, resolved[n]))
            return 0
        if not a.evidence:
            raise Refusal("--evidence DIR is required")
        try:
            profile = open(os.path.join(a.evidence, "profile.txt"), encoding="utf-8").read().strip()
        except OSError as e:
            raise Refusal("cannot read the seed profile (profile.txt): %s" % e)
        census = load_json(os.path.join(a.evidence, "census.json"), "plugin census")
        schemas_env = load_json(os.path.join(a.evidence, "schemas.json"), "schema list")
        lines, strays, missing = judge(profile, census, schemas_env, allowed, core)
    except Refusal as e:
        print("CANNOT JUDGE  %s" % e, file=sys.stderr)
        return 2

    print("documented for `clean` (docs/setup/SETUP.md): %s"
          % ", ".join(["%s -> plugin %s" % (n, resolved[n]) for n in names]
                      + ["%s -> core" % c for c in core]))
    for line in lines:
        print(line)
    for s, p in strays:
        print("  stray schema %-22s plugin %s" % (s, p))
    for p in missing:
        print("  documented %s is not on this box" % p if p.startswith("core schema ")
              else "  documented plugin %s registered nothing on this box (not in the census)" % p)

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        try:
            with open(summary, "a", encoding="utf-8") as f:
                f.write("### Clean profile schemas\n\n%s\n" % lines[0])
                if strays:
                    f.write("\n| Stray schema | Plugin |\n|---|---|\n")
                    for s, p in strays:
                        f.write("| `%s` | %s |\n" % (s, p))
                f.write("\n")
        except OSError:
            pass

    if strays or missing:
        by_plugin = {}
        for s, p in strays:
            by_plugin.setdefault(p, []).append(s)
        parts = ["%s from %s" % (", ".join(v), k) for k, v in sorted(by_plugin.items())]
        msgs = []
        if strays:
            msgs.append("the clean profile registers %d schema(s) SETUP.md does not list "
                        "for it: %s" % (len(strays), "; ".join(parts)))
        if missing:
            plugs = [p for p in missing if not p.startswith("core schema ")]
            cores = [p[len("core schema "):] for p in missing if p.startswith("core schema ")]
            if plugs:
                msgs.append("documented plugin(s) with nothing registered on this box: "
                            + ", ".join(plugs))
            if cores:
                msgs.append("documented core schema(s) this box does not register: "
                            + ", ".join(cores))
        print("FAIL  " + ". ".join(msgs), file=sys.stderr)
        return 1
    print("PASS  every schema on the clean box belongs to a documented plugin, or is a documented core schema")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
