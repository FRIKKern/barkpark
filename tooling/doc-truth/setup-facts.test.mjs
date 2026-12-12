// Tests for setup-facts.mjs: the extractor and matchers on small inputs, then
// planted wrong facts checked against this repo's real code.
//
//   node --test tooling/doc-truth/setup-facts.test.mjs

import { test, before } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";

import {
  scanMarkdown, githubSlug, anchorsOf, setupSectionLines, extractFacts, routeMatches,
  parsePhoenixRouter, parsePlugRouter, loadRoutes, codeDocLinks, parseAllow, applyAllow, nearest,
  editDistance, isOurHost, loadContext, checkDocText, formatFinding,
  NUMBER_SOURCES, NUMBER_FACTS, readNumberSource, checkNumberFacts, checkPgMajors,
} from "./setup-facts.mjs";

const ROOT = execFileSync("git", ["rev-parse", "--show-toplevel"], { cwd: dirname(fileURLToPath(import.meta.url)) }).toString().trim();
const kinds = (facts, kind) => facts.filter((f) => f.kind === kind).map((f) => f.value);
const TICKS = "```";

// ── markdown ────────────────────────────────────────────────────────────────

test("scanMarkdown separates fences, spans and prose", () => {
  const lines = scanMarkdown(["a `x` b", TICKS + "bash", "echo `y`", TICKS, "<!-- `hidden` -->", "c"].join("\n"));
  assert.deepEqual(lines.map((l) => [l.line, l.fenced]), [[1, false], [3, true], [5, false], [6, false]]);
  assert.deepEqual(lines[0].spans, ["x"]);
  assert.equal(lines[1].lang, "bash");
  assert.deepEqual(lines[2].spans, []);
});

test("githubSlug follows GitHub's heading ids", () => {
  assert.equal(githubSlug("Path A: a single VM"), "path-a-a-single-vm");
  assert.equal(githubSlug("Set `BARKPARK_KEK` now"), "set-barkpark_kek-now");
  assert.equal(githubSlug("[Link](x.md) and *bold*"), "link-and-bold");
  assert.equal(githubSlug("Rotate keys / KEK"), "rotate-keys--kek");
});

test("anchorsOf numbers repeated headings and reads explicit ids", () => {
  const a = anchorsOf("# Top\n## Step\n## Step\n<a id=\"manual\"></a>\n## Custom {#own}\n" + TICKS + "\n## not a heading\n" + TICKS);
  for (const id of ["top", "step", "step-1", "manual", "own", "custom"]) assert.ok(a.has(id), id);
  assert.ok(!a.has("not-a-heading"));
});

test("setupSectionLines keeps only setup sections of a README", () => {
  const keep = setupSectionLines("# P\nintro\n## Get started\nrun\n### Sub\nmore\n## License\nMIT");
  assert.deepEqual([...keep], [3, 4, 5, 6]);
});

// ── extraction ──────────────────────────────────────────────────────────────

test("extractFacts finds env names in code and BARKPARK_* in prose", () => {
  const f = extractFacts("docs/setup/X.md", [
    "Set `DATABASE_URL` and BARKPARK_KEK in prose; plain WORD_IN_PROSE is ignored.",
    TICKS + "bash",
    'export PHX_HOST=x; echo "$CLIENT_ID" ${OTHER_VAR} $BARKPARK_TOKEN',
    TICKS,
    "Any `BARKPARK_S3_*` setting.",
  ].join("\n"));
  assert.deepEqual(kinds(f, "env").sort(), ["BARKPARK_KEK", "BARKPARK_S3_", "BARKPARK_TOKEN", "DATABASE_URL", "PHX_HOST"]);
});

test("extractFacts finds links, routes and repo paths", () => {
  const f = extractFacts("docs/setup/X.md", [
    "See [guide](SELF-HOST.md#pensum-settings) and [ext](https://example.org/a).",
    "[ref]: ../ops/x.md",
    "Open `https://<host>/v1/auth/oidc/<org>/start` or https://learn.microsoft.com/v1/x.",
    "Probe /livez, not /opt/barkpark/.env, and `/studio/new`.",
    "Run `scripts/doc-drift-check.sh:12` and `config/runtime.exs`; not `.cursor/mcp.json` or `~/x/y.md`.",
  ].join("\n"), { routeFirst: new Set(["studio"]), topLevel: new Set(["scripts", "api"]) });
  assert.deepEqual(kinds(f, "link"), ["SELF-HOST.md#pensum-settings", "https://example.org/a", "../ops/x.md"]);
  assert.deepEqual(kinds(f, "route").sort(), ["/livez", "/studio/new", "/v1/auth/oidc/<org>/start"]);
  assert.deepEqual(kinds(f, "path"), ["scripts/doc-drift-check.sh", "config/runtime.exs"]);
  assert.equal(f.find((x) => x.value === "config/runtime.exs").anchored, false);
});

test("extractFacts skips a path the doc says does not exist", () => {
  const f = extractFacts("docs/setup/X.md", "There is no `/register`.\nthere is no\nworkspace-scoped `/w/a/v1/graph` twin. Use `/v1/x`, not /opt/y, and `/v1/z`.", { routeFirst: new Set(["register", "w"]) });
  assert.deepEqual(kinds(f, "route"), ["/v1/x", "/v1/z"]);
});

test("extractFacts honours the line filter", () => {
  const f = extractFacts("README.md", "`BARKPARK_A`\n`BARKPARK_B`", { inScope: (ln) => ln === 2 });
  assert.deepEqual(kinds(f, "env"), ["BARKPARK_B"]);
});

test("isOurHost accepts placeholders and local hosts only", () => {
  for (const h of ["<host>", "{server}", "$HOST", "localhost:4000", "127.0.0.1", "api.example.com"]) assert.ok(isOurHost(h), h);
  for (const h of ["github.com", "learn.microsoft.com", "portal.azure.com"]) assert.ok(!isOurHost(h), h);
});

// ── routers ─────────────────────────────────────────────────────────────────

const ROUTER = `
defmodule R do
  scope "/v1/auth", W do
    pipe_through(:api)
    get("/oidc/:org/start", C, :start)
    post(
      "/oidc/:org/callback",
      C,
      :cb
    )
    scope "/nested" do
      get "/deep", C, :d
    end
  end
  scope "/", W do
    get("/livez", S, :live)
    forward "/mcp", Plug
  end
  scope "/v1/plugins" do
    plugin_routes(scope: :api)
  end
end`;

test("parsePhoenixRouter joins nested scopes, multi-line calls and plugin routes", () => {
  const r = parsePhoenixRouter(ROUTER, "router.ex", [{ path: "/tasks/:id", at: "p.ex:1" }]);
  assert.deepEqual(r.map((x) => x.path), ["/v1/auth/oidc/:org/start", "/v1/auth/oidc/:org/callback", "/v1/auth/nested/deep", "/livez", "/mcp", "/v1/plugins/tasks/:id"]);
  assert.equal(r.find((x) => x.path === "/mcp").prefix, true);
});

test("loadRoutes mounts route tuples from built-in and bundled priv plugins", () => {
  const files = {
    "api/lib/barkpark_web/router.ex": ROUTER,
    "api/lib/barkpark/plugins/tasks.ex": '  {:get, "/tasks/:id", C, :show}',
    "api/priv/plugins/barkifact/lib/barkifact.ex": '      {:get, "/a/:id", Shell, :show, auth: :browser_root},',
    "api/priv/plugins/barkifact/test/x_test.exs": '  {:get, "/not-a-route", C, :x}',
  };
  const r = loadRoutes({ files: Object.keys(files), read: (f) => files[f] ?? null });
  const paths = r.routes.map((x) => x.path);
  assert.ok(paths.includes("/v1/plugins/tasks/:id"));
  assert.ok(paths.includes("/v1/plugins/a/:id"), "a bundled plugin under api/priv/plugins/<name>/lib");
  assert.ok(!paths.some((p) => p.endsWith("/not-a-route")), "plugin tests are not routes");
});

test("parsePlugRouter reads flat routes", () => {
  const r = parsePlugRouter('  get "/health" do\n  post("/v1/launch", x)\n  match _ do', "c.ex");
  assert.deepEqual(r.map((x) => x.path), ["/health", "/v1/launch"]);
});

test("routeMatches handles params, placeholders, prefixes and mounts", () => {
  const r = parsePhoenixRouter(ROUTER, "router.ex", []);
  assert.ok(routeMatches("/v1/auth/oidc/<org>/start", r));
  assert.ok(routeMatches("/v1/auth/oidc/acme/callback", r));
  assert.ok(routeMatches("/v1/auth", r), "a prefix of a route");
  assert.ok(routeMatches("/mcp/anything", r), "under a forward");
  assert.ok(routeMatches("/v1/auth/*", r));
  assert.ok(!routeMatches("/v1/auth/oidc/<org>/begin", r));
  assert.ok(!routeMatches("/livez/extra", r));
  assert.ok(!routeMatches("/readyz", r));
});

// ── code link constants ─────────────────────────────────────────────────────

test("codeDocLinks reads string literals and skips comments", () => {
  const go = codeDocLinks("x.go", [
    '// see "docs/setup/A.md#gone"',
    'const d = "docs/setup/A.md#here"',
    'u := "https://github.com/FRIKKern/barkpark/blob/main/docs/setup/B.md#b"',
  ].join("\n"));
  assert.deepEqual(go.map((l) => [l.line, l.target]), [[2, "docs/setup/A.md#here"], [3, "docs/setup/B.md#b"]]);
  const ex = codeDocLinks("x.ex", ['  @moduledoc """', '  "docs/in/doc.md"', '  """', '  # "docs/c.md"', '  @url "docs/setup/C.md"'].join("\n"));
  assert.deepEqual(ex.map((l) => l.target), ["docs/setup/C.md"]);
});

// ── allow-list ──────────────────────────────────────────────────────────────

test("parseAllow wants a task or a label and a reason", () => {
  const e = parseAllow("# c\ndocs/a.md | env | X_Y | task-0123456789abcdef | wrong name\ndocs/b.md | env | Z_Q | external | set by Copilot\n");
  assert.equal(e.length, 2);
  assert.equal(e[1].task, "external");
  assert.throws(() => parseAllow("docs/a.md | env | X | | why"), /want/);
  assert.throws(() => parseAllow("docs/a.md | env | X | task-1 | why"), /want/);
  assert.throws(() => parseAllow("docs/a.md | env | X | task-0123456789abcdef |"), /want/);
});

test("applyAllow splits fresh, allowed and stale, ignoring line numbers", () => {
  const entries = parseAllow("a.md | env | A_B | task-0123456789abcdef | x\nb.md | env | GONE_X | task-0123456789abcdef | y");
  const { fresh, allowed, stale } = applyAllow([
    { file: "a.md", line: 9, kind: "env", value: "A_B" },
    { file: "a.md", line: 3, kind: "env", value: "NEW_X" },
  ], entries);
  assert.deepEqual(allowed.map((f) => f.value), ["A_B"]);
  assert.deepEqual(fresh.map((f) => f.value), ["NEW_X"]);
  assert.deepEqual(stale.map((e) => e.value), ["GONE_X"]);
});

test("nearest picks the closest candidate", () => {
  assert.equal(editDistance("kitten", "sitting"), 3);
  assert.equal(nearest("BARKPARK_API_TOKN", ["BARKPARK_API_TOKEN", "BARKPARK_API_URL"]), "BARKPARK_API_TOKEN");
});

// ── planted facts against this repo ─────────────────────────────────────────

let ctx;
before(async () => { ctx = await loadContext(ROOT); });

const PLANTED = [
  /* 1 */ "Set `BARKPARK_API_TOKEN` and `BARKPARK_NOT_A_REAL_SETTING`.",
  /* 2 */ "Run `bp login --email a@b.c` and `bp login --no-such-flag-here`.",
  /* 3 */ "Run `bp nosuchnoun ls` and `bp task nosuchverb`.",
  /* 4 */ "Run `bp org create acme Acme` and `bp onramp cursor --write`.",
  /* 5 */ "Probe `/livez` and `https://<host>/v1/auth/oidc/<org>/start`, then `/v1/auth/oidc/<org>/begin`.",
  /* 6 */ "Run `scripts/doc-drift-check.sh`, not `scripts/no-such-script-here.sh`.",
  /* 7 */ "See [ok](../../tooling/doc-truth/README.md#what-it-does) and [bad](../../tooling/doc-truth/README.md#no-such-heading).",
  /* 8 */ "See [missing](./NO-SUCH-DOC.md).",
].join("\n");

test("sources load from this repo", () => {
  assert.ok(ctx.ok, (ctx.errors || []).join("; "));
  assert.ok(ctx.rt.routes.length > 500);
  assert.ok(ctx.env.has("BARKPARK_API_TOKEN"));
});

test("checks commands declared by a bundled plugin", () => {
  const path = "docs/plugins/barkifact.md";
  const example = "`bp barkifact publish --dir ./site --id page --ifRev 2`";
  assert.deepEqual(checkDocText(ctx, path, example), []);
  const wrong = checkDocText(ctx, path, example.replace("publish", "publsih"));
  assert.deepEqual(wrong.map((f) => [f.kind, f.value]), [["cmd", "bp barkifact publsih"]]);
});

test("root Plug.Static mount exposes the entries in BarkparkWeb.static_paths()", () => {
  const { routes } = ctx.rt;
  for (const path of [
    "/assets/phoenix.js", "/assets/phoenix_live_view.js",
    "/fonts/example.woff2", "/images/example.png", "/favicon.ico", "/robots.txt",
  ]) {
    assert.ok(routeMatches(path, routes), path);
  }
  assert.ok(!routeMatches("/robots.txt/extra", routes));
  assert.ok(!routeMatches("/unknown-static-dir/example.js", routes));
});

test("every planted wrong fact is caught, and nothing else", () => {
  const found = checkDocText(ctx, "docs/setup/PLANTED.md", PLANTED);
  const got = found.map((f) => `${f.line} ${f.kind} ${f.value}`).sort();
  assert.deepEqual(got, [
    "1 env BARKPARK_NOT_A_REAL_SETTING",
    "2 flag --no-such-flag-here",
    "3 cmd bp nosuchnoun",
    "3 cmd bp task nosuchverb",
    "5 route /v1/auth/oidc/<org>/begin",
    "6 path scripts/no-such-script-here.sh",
    "7 link ../../tooling/doc-truth/README.md#no-such-heading",
    "8 link ./NO-SUCH-DOC.md",
  ].sort(), found.map(formatFinding).join("\n"));
});

test("findings name the nearest correct value", () => {
  const found = checkDocText(ctx, "docs/setup/PLANTED.md", "`BARKPARK_API_TOKN` and `bp task claimm` and `/readyzz`");
  const by = Object.fromEntries(found.map((f) => [f.kind, f.nearest]));
  assert.equal(by.env, "BARKPARK_API_TOKEN");
  assert.equal(by.cmd, "bp task claim");
  assert.equal(by.route, "/readyz");
  assert.match(formatFinding(found[0]), /^docs\/setup\/PLANTED\.md:1: \w+: .*; nearest: /);
});

// ── numbers ─────────────────────────────────────────────────────────────────

const fakeRepo = (files) => ({ read: (rel) => (rel in files ? files[rel] : null) });
const SRC = {
  cron: { file: "main.bicep", re: /backupCron string = '(\d+ \d+) \* \* \*'/, fmt: (s) => { const [m, h] = s.split(" "); return `${h.padStart(2, "0")}:${m}`; } },
  quota: { file: "main.bicep", re: /shareQuota: (\d+)/ },
  steps: { file: "w.ex", re: /@steps \[([\d, ]+)\]/, norm: (s) => s.match(/\d+/g).sort().join() },
  gone: { file: "main.bicep", re: /param nothingHere = (\d+)/ },
};
const SRC_FILES = { "main.bicep": "param backupCron string = '30 2 * * *'\nshareQuota: 100\nshareQuota: 50\n", "w.ex": "@steps [7, 14, 30]" };

test("readNumberSource formats the capture and refuses two values", () => {
  const repo = fakeRepo(SRC_FILES);
  assert.deepEqual(readNumberSource(repo, "cron", SRC), { value: "02:30", at: "main.bicep:1" });
  assert.match(readNumberSource(repo, "quota", SRC).why, /sets quota to 100 and 50/);
  assert.match(readNumberSource(repo, "gone", SRC).why, /no longer matches/);
  assert.match(readNumberSource(repo, "nope", SRC).why, /no source named nope/);
});

test("checkNumberFacts flags a wrong number, a lost phrase and a lost source", () => {
  const docs = { "d.md": "Runs daily at 02:30 UTC.\nA mail 30, 14 and 7 days before.\nThen daily at 03:00 UTC again." };
  const facts = [
    ["d.md", /daily at (\d\d:\d\d) UTC/, "cron"],
    ["d.md", /mail (\d+, \d+ and \d+) days/, "steps"],
    ["d.md", /keeps (\d+) days/, "cron"],
    ["d.md", /daily/, "gone"],
  ];
  const got = checkNumberFacts(fakeRepo(SRC_FILES), (rel) => docs[rel] ?? null, facts, SRC);
  assert.deepEqual(got.map((f) => `${f.line} ${f.value} ${f.nearest}`), ["3 cron 02:30", "1 cron 02:30 (main.bicep:1)", "1 gone null"]);
  assert.match(got[0].why, /the doc says 03:00, main\.bicep:1 says 02:30/);
  assert.match(got[1].why, /update its NUMBER_FACTS row/);
});

test("every number source resolves in this repo", () => {
  for (const name of Object.keys(NUMBER_SOURCES)) {
    const r = readNumberSource(ctx.repo, name);
    assert.ok(!r.why, `${name}: ${r.why}`);
  }
  for (const [doc, , name] of NUMBER_FACTS) assert.ok(NUMBER_SOURCES[name], `${doc} names unknown source ${name}`);
  assert.equal(readNumberSource(ctx.repo, "backupCron").value.length, 5);
});

test("a planted drift in a setup doc fails the number check", () => {
  const real = ctx.repo.read("docs/setup/IT-HANDOVER.md");
  const planted = real.replace(/A daily backup, kept \d+ days/, "A daily backup, kept 99 days");
  assert.notEqual(planted, real);
  const got = checkNumberFacts(ctx.repo, (rel) => (rel === "docs/setup/IT-HANDOVER.md" ? planted : ctx.repo.read(rel)));
  assert.deepEqual(got.map((f) => `${f.file} ${f.value} ${f.nearest}`), [`docs/setup/IT-HANDOVER.md backupRetentionDays ${readNumberSource(ctx.repo, "backupRetentionDays").value}`]);
});

test("deploy.sh and main.bicep run one PostgreSQL major", () => {
  assert.deepEqual(checkPgMajors(ctx.repo), []);
  assert.equal(readNumberSource(ctx.repo, "deployPgMajor").value, readNumberSource(ctx.repo, "postgresVersion").value);
  const files = { "deploy.sh": "PG_MAJOR=16\n", "main.bicep": "    version: '17'\napk add postgresql17-client\n" };
  const src = {
    deployPgMajor: { file: "deploy.sh", re: /^PG_MAJOR=(\d+)$/m },
    postgresVersion: { file: "main.bicep", re: /\bversion: '(\d+)'/ },
    postgresClient: { file: "main.bicep", re: /\bpostgresql(\d+)-client\b/ },
  };
  const got = checkPgMajors(fakeRepo(files), src);
  assert.deepEqual(got.map((f) => `${f.file}:${f.line} ${f.value}`), ["deploy.sh:1 deployPgMajor", "main.bicep:1 postgresVersion", "main.bicep:2 postgresClient"]);
  assert.match(got[0].why, /deployPgMajor 16 \(deploy\.sh:1\), postgresVersion 17/);
});
