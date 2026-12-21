<!-- doc-tier: agent | canonical-for: grade-critique | budget: 1400tok -->
# Grade Critique — the honest layer over the 14 critics

**Mandate (standing).** A Cody grade is never reported as bare numbers. Every grade run is paired with an *agent-judged* critique that states, per dimension and overall: **why** the number is what it is (cite file:line), the **honest cons** / where it is inflated or blind, whether the metric is **plainly missing important factors**, and **concrete suggestions** to make the dimension true. A high/perfect score is treated as a *red flag for a narrow detector*, not proof of a clean codebase, until an agent has verified it. Coverage *presence* ≠ test *quality*; threshold metrics (Modularity) are checked for gaming, not just for crossing the line.

**Protocol.** On any grade/report: dispatch read-only critic agents (Sonnet/Opus, never Haiku) over the *real* artifacts — the test files, the detectors, the diff — one per suspect dimension. Each agent is told to be skeptical and prove claims with file:line. Synthesize their findings into the report; fold confirmed blind spots into the worklist below; fix grader bugs that make it lie. Re-run only after the artifacts that feed it are regenerated together (`node tooling/status/status.mjs`) so the scorecard is internally consistent.

---
## Current note

The 14 critics measure how **maintainable** the code is to change, not whether
it is correct, secure or fast at runtime. Read any grade with that in mind, and
treat a 100 as a sign of a narrow detector until an agent has checked it.

Today `web/` has 69 `node:test` files (the floor in `web/package.json`), but
they write no Istanbul `coverage-final.json`, so Tested still scores web files
through the presence proxy only (`tooling/risk/test-proxy.mjs`). The reach gate
that decides what is worth testing also decides what is measured, so reach-0
surfaces (web routes, Go `main`) count for little in Tested.

Measured lessons (A/B runs, kept in the `ai-score` paper): a tidy tree and doc
pointers did **not** lower an agent's navigation cost; clear names and code an
agent can trace did. A competing second implementation of the same capability
**did** raise cost (about +20% tokens) and split the agents' answers, so
capability duplication is the one structural lever measured so far.

## Known grader defects

- **False 100 from a missing input (Architecture).** `quality.mjs` read
  `results/_layering.json` / `_dup.json`, which a plain `consistency.mjs scan`
  never writes, saw `[]` and scored 100 while confirmed layering violations
  existed. Fixed: it falls back to `verdict-cache.json` (a local, git-ignored
  file). The lesson stands: an absent input must never score as perfect.
- **Binary "ledger non-empty" trophy (Evaluated).** Evaluated was
  `non-empty ? 100 : 0` on a local artifact: a false 100 locally and a false 0
  in CI. Fixed: it reads the graded `pct` from `coverage-report.json` and is
  excluded from the composite when that report is absent.
- **Proxy hatch (Tested).** The presence proxy gave +60 to any file with a
  sibling test, so an empty placeholder scored like a real suite. Fixed: the
  bonus is gated on assertion density (`tooling/risk/test-proxy.mjs`, proven by
  `test-proxy.test.mjs`).

Still a limit: the layering rule set is two regexes (`Repo.` in web,
`BarkparkWeb.` in core), so it cannot see god-context fan-in, plugin-to-plugin
edges or runtime/PubSub cycles.

---

## Blind-spot worklist (what a glowing grade still hides)

Ranked by danger × cheapness. Rows marked done are wired into the grade.

| Gap | Why it's dangerous for a public multi-tenant CMS | Cost | How |
|---|---|---|---|
| **Security-critical coverage** | cross-tenant leak / GROQ-or-SQL injection ships green; grade is silent | cheap | tag auth/tenancy seams (`scope.ex`, token plug, query compiler), assert sibling isolation test; regress if dropped |
| **API-contract stability** · done (`Contract` dim) | a `/v1/capabilities` shape change bricks the Go CLI + JS SDK | done | the Contract critic reads the `blast-radius` seam guards; all 4 wire seams carry an executable `.exs` contract test |
| **Dependency / supply chain** · done (`Dependencies` dim) | CVE in Phoenix/Plug/Oban/npm on the open internet | done | `tooling/deps/deps.mjs` (`mix hex.audit` + `npm`/`pnpm audit`; `govulncheck` when installed); criticals dominate the score linearly |
| **`web/` measured coverage** | web has 69 `node:test` files, but no coverage report, so Tested sees only the presence proxy | medium | write Istanbul `coverage-final.json` under `web/`; `risk.mjs` already ingests any it finds |
| **Type safety (dialyzer)** | spec rot in the dynamically-typed core | medium | dialyzer warnings/module as a critic (PLT cacheable) |
| **Runtime perf / N+1** | the classic CMS killer; "Hotspots" measures change-difficulty, not runtime cost | medium→hard | static `Repo.all`-inside-`Enum.map` lint cheap; true N+1 needs a telemetry harness |
| **OTP discipline / resilience** | blanket `rescue`, unsupervised `Task.start`, no Oban `max_attempts` | medium | static finding kinds; "Reliability" today is only *past* bug-fix density |
| **Code clarity is the real AI lever** (naming, readable structure) | A/Bs showed neither tidiness nor doc pointers cut AI cost; agents reach the key from code. Cody only proxies this via Modularity | hard | reward small traceable functions + clear names; do not grade "has a pointer" (pointers steer fix shape, not cost). Stale pointers still hurt (gated by `docs-anchors-check.sh`) |
| **Semantic (capability) duplication** — the one measured structural lever | a competing second implementation cost agents about +20% tokens and split their answers; the textual Jaccard critic (`consistency.mjs`) cannot see cross-language, intra-file or function-body duplicates | medium | build a capability-key detector (fn name + doc verbs + input→output shape) matched across stack and language, with carve-outs (draft/published, server/client by design, public/internal, test/prod); then collapse each cluster to its canonical implementation (prod changes need tests and a greenlight). Backlog: the `ai-score` paper |

## Code anchors
- tooling/quality/quality.mjs — the 14 `dims` (weights renormalized over wsum 1.20), the verdict-cache fallback, the inline Contract signal, the filebase read + synthetic-blast push (`AES_BLAST`), the honest dim notes
- tooling/aesthetics/aesthetics.mjs — the filebase critic (Bloat + Aesthetics): root-clutter / tracked-artifact / fan-out / spotlight-clutter (a top-level dir holding one niche file steals the root index; penalty min(10,3×C)) + dead-doc / dead-task / YAGNI-orphan; documented deterministic formulas; writes aesthetics-report.json
- tooling/deps/deps.mjs — the Dependencies critic (`mix hex.audit` + `npm`/`pnpm audit` + `govulncheck`); writes deps-report.json
- tooling/consistency/consistency.mjs — writes consistency-report.json; the agent cycle's verdicts land in verdict-cache.json (git-ignored), the grader's fallback when results/_*.json are absent
- tooling/risk/risk.mjs — coverage measurement; tooling/risk/test-proxy.mjs — the presence proxy and its assertion-density gate
- tooling/blast-radius/config.json — the four wire seams + their guards (now read by the Contract critic)
