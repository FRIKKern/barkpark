#!/usr/bin/env python3
"""plugin-core-edges.py — core reaches OnixEdit, Indx and Tickets only through
the plugin API (step 2.2c of the core & add-ons plan, decision 0020).

RULE. In `mix xref graph --label runtime`, no core file has an edge to a file
of these plugins. The one exception is a macro route mount: a router edge to a
module the router's code never names, so it can only come from
`plugin_routes/1` expanding the plugin's own `register_routes/1`. A router edge
to a module it names (outside comments) is hand-wiring and fails.

  plugin file  lib/barkpark/plugins/<name>.ex, anything under
               lib/barkpark/plugins/<name>/, and any other lib file whose
               basename names the plugin (`onix`, `indx`, `tickets`), so a
               plugin piece parked in core counts as the plugin's.
  core file    a lib file that belongs to no plugin in priv/plugins/ (any
               plugin, not only these three) and is not one of these three.

NOTHING TO CHECK FAILS (QUALITY Z8). Exit 2 when the graph has no edges, when
a plugin has no files, or when no core file was read.

USAGE (from the repo root)
  python3 scripts/plugin-core-edges.py               # runs mix xref in api/
  python3 scripts/plugin-core-edges.py --graph FILE  # a saved `--format dot`
  python3 scripts/plugin-core-edges.py --selftest    # proves it can fail

EXIT CODES  0 clean · 1 a core edge into a plugin · 2 cannot measure (not a pass)
"""
import argparse
import os
import re
import subprocess
import sys

PLUGINS = {"onixedit": "onix", "indx": "indx", "tickets": "tickets"}
ROUTER = "lib/barkpark_web/router.ex"
EDGE = re.compile(r'^\s*"([^"]+)"\s*->\s*"([^"]+)"(.*)$')


def plugin_names(api_dir):
    priv = os.path.join(api_dir, "priv", "plugins")
    names = {n for n in os.listdir(priv) if os.path.isfile(os.path.join(priv, n, "plugin.json"))}
    return names | set(PLUGINS)


def owner(path, all_plugins):
    """The plugin a lib file belongs to, or None for core."""
    m = re.match(r"lib/barkpark/plugins/([a-z_]+)(?:\.ex|/)", path)
    if m and m.group(1) in all_plugins:
        return m.group(1)
    base = os.path.basename(path)
    for name, token in PLUGINS.items():
        if token in base:
            return name
    return None


def parse(dot_text):
    edges = []
    for line in dot_text.splitlines():
        m = EDGE.match(line)
        if m:
            edges.append((m.group(1), m.group(2), m.group(3)))
    return edges


MODULE_REF = r"[A-Z][A-Za-z0-9_]*(?:\.[A-Z][A-Za-z0-9_]*)*"


def router_names(text):
    """Every full module name the router's code can mean, comments dropped.

    A bare reference resolves through each `scope "...", Mod` and `alias Mod`
    in the file. Over-resolving only makes the check stricter."""
    code = "\n".join(line.split("#", 1)[0] for line in text.splitlines())
    refs = set(re.findall(MODULE_REF, code))
    scopes = set(re.findall(r"scope\(?\s*(?:\"[^\"]*\"\s*,\s*)?(" + MODULE_REF + ")", code))
    aliases = set(re.findall(r"alias\(?\s*(" + MODULE_REF + ")", code))
    names = set(refs)
    for ref in refs:
        names.update(f"{scope}.{ref}" for scope in scopes)
        for alias in aliases:
            parent, _, last = alias.rpartition(".")
            if parent and ref.split(".")[0] == last:
                names.add(f"{parent}.{ref}")
    return names


def module_of(path, api_dir):
    try:
        with open(os.path.join(api_dir, path)) as fh:
            m = re.search(r"^defmodule\s+([A-Za-z0-9_.]+)", fh.read(), re.M)
    except OSError:
        return None
    return m.group(1) if m else None


def check(edges, all_plugins, files, named_by_router=lambda dst: True):
    """Returns (violations, mounts, problems)."""
    problems = []
    if not edges:
        problems.append("the xref graph has no edges")
    for name in PLUGINS:
        if not any(owner(f, all_plugins) == name for f in files):
            problems.append(f"no files found for plugin {name}")
    if not any(f.startswith("lib/") and owner(f, all_plugins) is None for f in files):
        problems.append("no core file in the graph")

    violations, mounts = [], []
    for src, dst, attrs in edges:
        if "compile" in attrs or "export" in attrs:
            continue
        if not src.startswith("lib/") or owner(src, all_plugins) is not None:
            continue
        target = owner(dst, all_plugins)
        if target not in PLUGINS:
            continue
        if src == ROUTER and not named_by_router(dst):
            mounts.append((src, dst))
        else:
            violations.append((src, dst, target))
    return violations, mounts, problems


def run_xref(api_dir):
    out = subprocess.run(
        ["mix", "xref", "graph", "--label", "runtime", "--format", "dot", "--output", "-"],
        cwd=api_dir, capture_output=True, text=True,
    )
    if out.returncode != 0:
        sys.stderr.write(out.stderr)
        return None
    return out.stdout


def router_namer(api_dir):
    """True when the router's code names the module in `dst`."""
    with open(os.path.join(api_dir, ROUTER)) as fh:
        names = router_names(fh.read())

    def named(dst):
        module = module_of(dst, api_dir)
        return module is None or module in names

    return named


def report(edges, all_plugins, api_dir):
    files = {f for e in edges for f in e[:2]}
    violations, mounts, problems = check(edges, all_plugins, files, router_namer(api_dir))
    if problems:
        for p in problems:
            print(f"CANNOT MEASURE: {p}")
        return 2
    print(f"{len(edges)} runtime edges read, {len(mounts)} route-mount edges allowed")
    for src, dst in sorted(set(mounts)):
        print(f"  mount  {src} -> {dst}")
    if violations:
        print(f"FAIL: {len(violations)} core edge(s) into {', '.join(sorted(PLUGINS))}:")
        for src, dst, name in sorted(set(violations)):
            print(f"  {name:9} {src} -> {dst}")
        print("Reach the plugin through the plugin API (a callback, a capability or a slot).")
        return 1
    print(f"OK: no core edge into {', '.join(sorted(PLUGINS))} beyond route mounts")
    return 0


def selftest():
    plugins = set(PLUGINS) | {"tasks"}
    clean = parse(
        '"lib/barkpark_web/router.ex" -> "lib/barkpark/plugins/tickets/web/tickets_controller.ex"\n'
        '"lib/barkpark/plugins/tickets.ex" -> "lib/barkpark/plugins/tickets/keys.ex"\n'
        '"lib/barkpark/plugins/onixedit.ex" -> "lib/barkpark/repo.ex"\n'
        '"lib/barkpark/plugins/indx.ex" -> "lib/barkpark/repo.ex"\n'
        '"lib/barkpark/plugins/tasks.ex" -> "lib/barkpark/plugins/onixedit.ex"\n'
        '"lib/barkpark_web/router.ex" -> "lib/barkpark/plugins/onixedit.ex" [label="(compile)"]\n'
    )
    dirty = clean + parse(
        '"lib/barkpark/application.ex" -> "lib/barkpark/plugins/indx/supervisor.ex"\n'
        '"lib/barkpark_web/components/studio_components/editor.ex" -> '
        '"lib/barkpark_web/components/onix_preview.ex"\n'
    )
    files = lambda es: {f for e in es for f in e[:2]}
    named = lambda dst: dst.endswith("inbox_live.ex")
    ok = []
    v, m, p = check(clean, plugins, files(clean), named)
    ok.append(("clean graph passes", not v and not p and len(m) == 1))
    v, m, p = check(dirty, plugins, files(dirty), named)
    ok.append(("core -> plugin dir fails", any(t == "indx" for _, _, t in v)))
    ok.append(("core -> plugin-named core file fails", any(t == "onixedit" for _, _, t in v)))
    wired = clean + parse('"lib/barkpark_web/router.ex" -> "lib/barkpark/plugins/tickets/inbox_live.ex"\n')
    v, m, p = check(wired, plugins, files(wired), named)
    ok.append(("router naming a plugin module fails", len(v) == 1 and len(m) == 1))
    names = router_names('scope "/", BarkparkWeb do\n  get "/x", ExportController # Tickets.InboxLive\n')
    ok.append(("router names resolve through scope", "BarkparkWeb.ExportController" in names
               and "Barkpark.Plugins.OnixEdit.Web.ExportController" not in names
               and not any("InboxLive" in n for n in names)))
    v, m, p = check([], plugins, set())
    ok.append(("empty graph cannot measure", bool(p)))
    for name, passed in ok:
        print(f"{'ok  ' if passed else 'FAIL'} {name}")
    return 0 if all(p for _, p in ok) else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--graph", help="a saved `mix xref graph --label runtime --format dot`")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    api_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "api")
    if args.graph:
        with open(args.graph) as fh:
            text = fh.read()
    else:
        text = run_xref(api_dir)
        if text is None:
            print("CANNOT MEASURE: mix xref graph failed")
            return 2
    return report(parse(text), plugin_names(api_dir), api_dir)


if __name__ == "__main__":
    sys.exit(main())
