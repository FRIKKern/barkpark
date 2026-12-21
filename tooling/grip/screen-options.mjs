// Read options for classification. Execution also requires the smaller table
// in screen-allow.mjs. See readOptionReason in screen-shell.mjs for the fields.
import { gitRefWriteReason } from "./screen-shell.mjs";

const NONE = {};
const GREP = {
  short: "ncrRlLivEohwFqHsxIa", value: "ABCefm",
  flags: ["--line-number", "--recursive", "--ignore-case", "--fixed-strings", "--count", "--files-with-matches"],
  values: ["--include", "--exclude", "--exclude-dir", "--regexp", "--file", "--max-count", "--context"],
};
const GIT_LOG = {
  short: "pc", value: "nSL", numeric: true,
  flags: ["--oneline", "--no-merges", "--follow", "--stat", "--name-only", "--name-status", "--all", "--graph", "--reverse"],
  inline: ["--format", "--pretty", "--since", "--until", "--grep", "--date", "--max-count", "--author"],
};
const GIT_OPTIONS = {
  flags: ["--no-pager"], values: ["-C", "-c", "--work-tree", "--namespace"],
  verbs: {
    show: { short: "scp", flags: ["--stat", "--name-only", "--name-status", "--oneline"], inline: ["--format", "--pretty", "--date"] },
    log: GIT_LOG, whatchanged: GIT_LOG,
    diff: { short: "wbu", value: "O", flags: ["--stat", "--name-only", "--name-status", "--cached", "--staged", "--check", "--quiet", "--exit-code"] },
    status: { short: "sb", flags: ["--short", "--branch", "--porcelain"], inline: ["--porcelain"] },
    "rev-parse": { flags: ["--verify", "--quiet", "--short", "--abbrev-ref", "--show-toplevel"], inline: ["--short"] },
    "rev-list": { flags: ["--left-right", "--count", "--all"], inline: ["--max-count"], numeric: true },
    "cat-file": { short: "tesp" },
    "ls-files": { short: "zsom", flags: ["--cached", "--others", "--exclude-standard", "--stage"] },
    "ls-tree": { short: "rzl", flags: ["--name-only"] },
    "merge-base": { flags: ["--is-ancestor", "--all", "--octopus"] },
    describe: { flags: ["--tags", "--always", "--dirty"], inline: ["--abbrev"] },
    blame: { short: "sp", value: "L", flags: ["--porcelain", "--line-porcelain"] },
    shortlog: { short: "sne" },
    grep: { short: "nrclEhiwFvHq", value: "eABC", flags: ["--heading", "--count", "--line-number"] },
    "count-objects": { short: "vH" },
    worktree: { verbs: { list: { short: "vz", flags: ["--porcelain", "--verbose"] } } },
    remote: { short: "vn", flags: ["--verbose"], end: false },
    config: { short: "l", flags: ["--get", "--get-all", "--get-regexp", "--list", "--show-origin", "--local", "--global"], end: false },
    stash: { verbs: { list: GIT_LOG } },
    branch: gitRefWriteReason,
    tag: (verb, argv) => gitRefWriteReason(verb, argv) ??
      (argv.slice(1).every((t) => t.startsWith("-")) || argv.includes("-l") || argv.includes("--list") ? null : "git tag may only LIST (`git tag -l`)"),
    "show-ref": { flags: ["--heads", "--tags", "--verify", "--quiet"] },
    "for-each-ref": { inline: ["--format", "--sort", "--count"] },
    "check-ignore": { short: "vq", flags: ["--verbose", "--quiet"] },
  },
};

const GH_REPO = { value: "R", values: ["--repo"] };
const GH_VIEW = { value: "Rq", values: ["--repo", "--json", "--jq", "--template"] };
const GH_LIST = { value: "RqL", values: [...GH_VIEW.values, "--limit", "--state", "--search", "--author", "--label"] };
const GH_OPTIONS = {
  ...GH_REPO,
  verbs: {
    api: { short: "i", value: "qXH", flags: ["--paginate", "--include"], values: ["--jq", "--method", "--header"] },
    pr: { verbs: { view: { ...GH_VIEW, flags: ["--comments"] }, list: GH_LIST, checks: GH_VIEW, diff: GH_REPO, status: GH_VIEW } },
    issue: { verbs: { view: { ...GH_VIEW, flags: ["--comments"] }, list: GH_LIST, status: GH_VIEW } },
    run: { verbs: {
      view: { ...GH_VIEW, flags: ["--log", "--log-failed"], values: [...GH_VIEW.values, "--job"] },
      list: { ...GH_LIST, values: [...GH_LIST.values, "--workflow", "--branch", "--status"] }, watch: GH_REPO,
    } },
    repo: { verbs: { view: GH_VIEW, list: GH_LIST } },
    release: { verbs: { view: GH_VIEW, list: GH_LIST } },
    workflow: { verbs: { view: GH_VIEW, list: GH_LIST } },
    cache: { verbs: { list: GH_LIST } }, label: { verbs: { list: GH_LIST } },
    search: GH_LIST, auth: { verbs: { status: NONE } }, status: NONE, version: NONE,
  },
};

const BP_FORMAT = { value: "o" };
const BP_LIST = { ...BP_FORMAT, values: ["--limit", "--offset", "--status", "--filter"] };
const BP_OPTIONS = {
  values: ["-s", "--server", "-d", "--dataset", "-o"],
  verbs: {
    task: { terminal: ["--help"], verbs: { get: BP_FORMAT, show: BP_FORMAT, ready: BP_LIST, list: BP_LIST, ls: BP_LIST, search: BP_LIST } },
    doc: { terminal: ["--help"], verbs: { get: BP_FORMAT, query: BP_LIST, list: BP_LIST, ls: BP_LIST } },
    paper: { verbs: { view: NONE } }, schema: { verbs: { get: BP_FORMAT } },
    secret: { verbs: { get: NONE, ls: NONE } },
    search: BP_LIST, capabilities: BP_FORMAT, version: BP_FORMAT,
  },
};

// Go uses exact, single-dash names with either a separate or an inline value.
const goOptions = (flags, values) => ({ flags, values, inline: values, end: false });
const GO_OPTIONS = {
  values: ["-C"],
  verbs: {
    test: goOptions(
      ["-v", "-test.v", "-cover", "-trimpath", "-short", "-json", "-race", "-failfast"],
      ["-run", "-count", "-tags", "-timeout", "-parallel", "-mod", "-test.run"],
    ),
    vet: goOptions(["-v"], ["-tags", "-mod"]),
    list: goOptions(["-deps", "-json", "-m", "-test", "-e"], ["-f", "-tags", "-mod"]),
    version: NONE, env: { flags: ["-json"] }, doc: { flags: ["-all", "-src", "-u"] }, fmt: { flags: ["-n", "-l"] },
  },
};

const DOCKER_LIST = { short: "aq", value: "f", flags: ["--all", "--quiet", "--no-trunc"], values: ["--filter", "--format"] };
const DOCKER_FORMAT = { values: ["--format"] };
const DOCKER_OPTIONS = {
  short: "Dv", value: "l", flags: ["--debug"], values: ["--config", "--log-level", "--tlscacert"],
  verbs: {
    ps: DOCKER_LIST, images: DOCKER_LIST,
    logs: { short: "ft", value: "n", flags: ["--timestamps", "--follow"], values: ["--tail", "--since", "--until"] },
    inspect: { value: "f", values: ["--format", "--type"] }, version: DOCKER_FORMAT, info: DOCKER_FORMAT,
    stats: { flags: ["--no-stream"], values: ["--format"] }, top: NONE, port: NONE,
  },
};
const UNIT = { short: "q", flags: ["--quiet", "--no-pager", "--user", "--system"] };
const UNITS = { ...UNIT, value: "t", flags: [...UNIT.flags, "--all", "--no-legend"], values: ["--type", "--state"] };
const SYSTEMCTL_OPTIONS = {
  ...UNITS, value: "tp", values: [...UNITS.values, "--property"],
  verbs: {
    "is-active": UNIT, "is-enabled": UNIT, "is-failed": UNIT,
    status: { ...UNIT, value: "n", values: ["--lines"] },
    show: { ...UNIT, value: "p", flags: [...UNIT.flags, "--value"], values: ["--property"] },
    cat: UNIT, "list-units": UNITS, "list-unit-files": UNITS, "get-default": UNIT,
  },
};
const NPM_LIST = {
  short: "aglpv", flags: ["--json", "--all", "--long", "--parseable", "--global", "--no-color", "--version"],
  values: ["--depth", "--omit", "--include"],
};
const NPM_OPTIONS = { verbs: {
  ls: NPM_LIST, view: NPM_LIST, info: NPM_LIST, outdated: NPM_LIST, why: NPM_LIST, root: NPM_LIST, bin: NPM_LIST,
  config: { verbs: { get: NPM_LIST, list: NPM_LIST, ls: NPM_LIST } }, version: NONE,
} };
const PNPM_LIST = {
  short: "rDPgv", flags: ["--json", "--long", "--recursive", "--dev", "--prod", "--global", "--version"], values: ["--depth"],
};
const PNPM_OPTIONS = { verbs: {
  ls: PNPM_LIST, list: PNPM_LIST, view: PNPM_LIST, info: PNPM_LIST, outdated: PNPM_LIST, why: PNPM_LIST, root: PNPM_LIST, bin: PNPM_LIST,
} };

// These keys define the allowed heads. A tool with no options uses NONE.
export const READ_OPTIONS = {
  cd: NONE,
  pwd: { short: "LP" },
  echo: { short: "neE" },
  printf: NONE,
  true: NONE,
  false: NONE,

  cat: { short: "nbsvET", flags: ["--number", "--squeeze-blank"] },
  head: { short: "qv", value: "nc", numeric: true, values: ["--lines", "--bytes"] },
  tail: { short: "qvf", value: "nc", numeric: true, values: ["--lines", "--bytes"] },
  wc: { short: "lcwmL", flags: ["--lines", "--bytes", "--words", "--chars"] },
  ls: { short: "1laAhtrSdRFipgGn", flags: ["--all", "--almost-all", "--human-readable", "--reverse", "--recursive"] },
  stat: { short: "Lt", value: "c", values: ["--format", "--printf"] },
  file: { short: "biL", flags: ["--brief", "--mime", "--mime-type"] },
  du: { short: "ahskm", value: "d", values: ["--max-depth"], flags: ["--summarize", "--human-readable"] },
  df: { short: "ahkmiPT", flags: ["--human-readable"] },
  basename: { short: "a", value: "s", values: ["--suffix"] },
  dirname: NONE,
  realpath: { short: "ems", values: ["--relative-to"] },
  readlink: { short: "femn", flags: ["--canonicalize"] },
  find: {
    flags: ["-not", "-o", "-a", "-or", "-and", "-print", "-print0", "-empty", "-prune", "-ls"],
    values: ["-name", "-iname", "-path", "-maxdepth", "-mindepth", "-type", "-printf", "-size", "-mtime"],
    end: false,
  },
  tree: { short: "adfih", values: ["-L", "-P", "-I"], flags: ["--noreport", "--dirsfirst"] },

  grep: GREP,
  egrep: GREP,
  fgrep: GREP,
  rg: {
    short: "nclLiFowqHsxvUu", value: "ABCefgmtEr",
    flags: ["--files", "--hidden", "--no-ignore", "--line-number", "--count", "--fixed-strings", "--files-with-matches"],
    values: ["--glob", "--type", "--pre-glob", "--regexp", "--file", "--max-count", "--context"],
  },
  ag: { short: "nilcw", value: "ABC", values: ["--path-to-ignore"] },
  ack: { short: "nilcw", value: "ABC" },
  sort: {
    short: "urnfhV", value: "kt", flags: ["--unique", "--reverse", "--numeric-sort"],
    values: ["--key", "--field-separator", "--files0-from"],
  },
  uniq: { short: "cdiu", value: "fsw", flags: ["--count", "--unique"], values: ["-f", "-s", "-w", "--skip-fields", "--skip-chars", "--check-chars"] },
  cut: { short: "s", value: "dfcb", values: ["--delimiter", "--fields", "--bytes", "--characters"] },
  tr: { short: "cdsC" },
  nl: { value: "bnsw" },
  comm: { short: "123" },
  diff: { short: "uqriwb", value: "U", flags: ["--brief", "--recursive", "--unified"], inline: ["--unified"] },
  sed: {
    short: "nErsuza", value: "e", values: ["--expression"],
    flags: ["--quiet", "--silent", "--regexp-extended", "--separate", "--unbuffered", "--null-data", "--posix", "--debug", "--sandbox"],
  },
  jq: { short: "rsceRnSM", value: "f", flags: ["--raw-output", "--compact-output", "--slurp", "--exit-status"], values: ["--from-file"] },
  column: { short: "t", value: "s" },
  rev: NONE,

  command: { flags: ["-v"] },
  type: { short: "afptP" },
  which: { short: "as" },
  uname: { short: "asnrvmpio" },
  date: { short: "uR", value: "drf", flags: ["--utc"], values: ["--date", "--reference", "--file"] },
  hostname: { flags: ["-f", "-s", "-i", "-I", "-d", "-a", "-A", "--fqdn", "--short"] },
  id: { short: "ugGnr" },
  whoami: NONE,
  env: NONE,
  ps: { short: "aefuxAw", value: "op", values: ["--pid", "--sort"] },
  pgrep: { short: "falx", value: "uP" },
  kill: { flags: ["-0"] },
  lsof: { short: "nPta", value: "p", flags: ["-i"] },
  dig: { value: "txq", end: false },

  git: GIT_OPTIONS,
  gh: GH_OPTIONS,
  bp: BP_OPTIONS,
  go: GO_OPTIONS,
  mix: { verbs: { test: {
    flags: ["--trace", "--failed", "--stale", "--no-start", "--no-compile", "--warnings-as-errors"],
    values: ["--seed", "--only", "--exclude", "--include", "--max-cases", "--timeout"],
  } } },
  curl: {
    short: "sSfiLI", value: "HwobcDXm",
    flags: ["--silent", "--show-error", "--fail", "--include", "--location", "--head"],
    values: ["--header", "--write-out", "--output", "--cookie", "--cookie-jar", "--dump-header", "--request", "--max-time", "--connect-timeout"],
  },
  docker: DOCKER_OPTIONS,
  systemctl: SYSTEMCTL_OPTIONS,
  journalctl: {
    short: "qfrxb", value: "unpoS", flags: ["--no-pager", "--quiet", "--reverse", "--user", "--system", "--boot", "--follow"],
    values: ["--unit", "--lines", "--since", "--until", "--priority", "--output", "--grep"], inline: ["--boot"],
  },
  launchctl: { verbs: { list: NONE, print: NONE } },
  npm: NPM_OPTIONS,
  pnpm: PNPM_OPTIONS,
};
