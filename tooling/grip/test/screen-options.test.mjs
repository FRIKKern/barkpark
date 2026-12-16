import { test } from "node:test";
import assert from "node:assert/strict";
import { ALLOWED_HEADS, screenCommand, screenSegment } from "../screen.mjs";
import { screenForExecution } from "../screen-allow.mjs";

// Keep a working read beside every refusal. A missing verb or a blanket
// refusal of the head would otherwise pass the unknown-option test.
const reads = {
  cd: "cd", pwd: "pwd -P", echo: "echo -n hello", printf: "printf %s hello",
  true: "true", false: "false", cat: "cat -n notes", head: "head -3 notes",
  tail: "tail -n 4 notes", wc: "wc -l notes", ls: "ls -la", stat: "stat notes",
  file: "file -b notes", du: "du -sh docs", df: "df -h", basename: "basename docs/notes",
  dirname: "dirname docs/notes", realpath: "realpath docs", readlink: "readlink current",
  find: "find . -name notes -print", tree: "tree -L 2 docs", grep: "grep -rn word docs",
  egrep: "egrep -i word notes", fgrep: "fgrep -n word notes", rg: "rg -n word docs",
  ag: "ag -i word docs", ack: "ack -n word docs", sort: "sort -rn notes",
  uniq: "uniq -c notes", cut: "cut -d, -f2 notes", tr: "tr -d x", nl: "nl notes",
  comm: "comm -12 a b", diff: "diff -u a b", sed: "sed -n 1p notes", jq: "jq -r .name data",
  column: "column -t notes", rev: "rev notes", command: "command -v git", type: "type git",
  which: "which git", uname: "uname -a", date: "date -u +%Y", hostname: "hostname -f",
  id: "id -u", whoami: "whoami", env: "env", ps: "ps -ef", pgrep: "pgrep -f server",
  kill: "kill -0 42", lsof: "lsof -nP", dig: "dig example.org", git: "git -C repo log -1",
  gh: "gh -R owner/repo pr view 42 --json title", bp: "bp task ready --limit=5",
  go: "go test -count=1 ./...", mix: "mix test --trace", curl: "curl -sS http://localhost/",
  docker: "docker -D ps -a", systemctl: "systemctl --no-pager status app",
  journalctl: "journalctl -u app", launchctl: "launchctl list", npm: "npm ls --depth 0",
  pnpm: "pnpm ls --depth=1",
};

test("every allowed head has an explicit read and unknown-option case", () => {
  assert.deepEqual(Object.keys(reads).sort(), [...ALLOWED_HEADS.keys()].sort());
});

for (const head of ALLOWED_HEADS.keys()) {
  test(`${head} refuses unlisted short and long options`, () => {
    const read = reads[head];
    assert.equal(read.split(" ")[0], head);
    // The pre-filter refuses even bare env as a wrapper. Exercise its actual
    // head rule directly too, so that earlier refusal cannot mask a gap.
    assert.equal(screenSegment(read), null, read);
    assert.equal(screenCommand(read).ok, head !== "env", read);
    for (const flag of ["--grip-unknown", "--grip-unknown=value", "-Z"]) {
      const cmd = `${read} ${flag}`;
      assert.notEqual(screenSegment(cmd), null, cmd);
      assert.equal(screenCommand(cmd).ok, false, cmd);
    }
  });
}

test("read options consume exactly their values and stop at a real end of options", () => {
  for (const cmd of [
    "bp task --help", "bp doc --help", "bp paper view notes", "bp schema get example -o json",
    "grep -rnA2 word docs", "grep -rnA 2 word docs", "grep --include=*.js word docs",
    "grep -e word -- --grip-unknown", "cat - -- -Z", "git grep -rn word -- --grip-unknown",
    "git --no-pager -C repo worktree list --porcelain", "git log --format=%h -3",
    "git -c color.ui=false grep -c word", "gh --repo=owner/repo pr view 1 --json=title",
    "bp -s http://localhost:4000 task get task-abc -o json", "docker -Dl debug ps --format=json",
    "systemctl -p ActiveState show app --value", "go test -run TestRead -count=1 ./...",
    "sed -ne 1p notes", "sort -uk2,2 notes", "curl -so/dev/null http://localhost/",
  ]) {
    const result = screenCommand(cmd);
    assert.equal(result.ok, true, `${cmd} → ${result.reason}`);
  }
});

test("a miss anywhere in a bundle, option value or pipeline refuses the command", () => {
  for (const cmd of [
    "grep -rZn word docs", "grep -rnZ word docs", "grep -rnA", "grep -rnA --grip-unknown",
    "grep -e -- --grip-unknown", "grep --include", "grep --include=", "grep --count=1 word",
    "grep --incl=*.js word", "cat '--grip-unknown'", "cat notes | wc -lZ", "find . -- -unknown",
    "grep -e 2>/dev/null", "grep --include 2>&1", "curl '-sZ1\nmore' http://localhost/",
    "bp task --help --grip-unknown", "bp task constructor", "gh pr __proto__", "git toString",
    "head -4Z notes", "sed --quiet=yes 1p notes", "sed -n --expression", "go test -count",
    "git --grip-unknown log", "git -- log --grip-unknown", "git log --oneline=yes",
    "git log --format", "git log --format -- --grip-unknown", "git grep --stat word",
    "git -C repo log -1 --grip-unknown", "git worktree list --grip-unknown", "git branch --grip-unknown",
    "gh --grip-unknown pr view 1", "gh pr --grip-unknown view 1", "gh pr view 1 --log-failed",
    "bp --grip-unknown task get x", "bp task --grip-unknown get x", "bp task get x --filter=y",
    "docker -DZ ps", "docker --grip-unknown ps", "docker ps --tail 2", "systemctl --grip-unknown status app",
    "npm ls --json=yes", "pnpm ls --depth", "curl -sSZ http://localhost/", "curl --silent=yes http://localhost/",
  ]) assert.equal(screenCommand(cmd).ok, false, cmd);
});

test("classification still leaves execution to the smaller allowlist", () => {
  for (const cmd of ["git status --short", "npm ls --json", "curl -s https://example.org/"]) {
    assert.equal(screenCommand(cmd).ok, true, cmd);
    assert.equal(screenForExecution(cmd).ok, false, cmd);
  }
});

test("git remote show requires -n as an option and refuses the end marker", () => {
  const positional = screenCommand("git remote show -- -n https://example.com/repo");
  assert.equal(positional.ok, false);
  assert.match(positional.reason, /git remote sub-verb/);

  // Even a real -n cannot make the option table accept -- for git remote.
  const marker = screenCommand("git remote show -n -- origin");
  assert.equal(marker.ok, false);
  assert.match(marker.reason, /git remote option -- /);

  for (const cmd of ["git remote -v", "git remote show -n origin"]) {
    assert.equal(screenCommand(cmd).ok, true, cmd);
  }
});
