<!-- doc-tier: human | canonical-for: studio-create-journey-smoke | budget: 1800tok -->
# studio-journey — can a person ADD A THING in the Studio?

`journey.mjs` drives a real headless Chrome through the create → type → save
journey on a live Barkpark and asserts, at every step, a binary the DOM or the
API answers.

It exists because the owner reported that the desk buttons looked inert and that
he could not add things; wave 17 of the space-priority-desk epic found three real
defects on that seam and fixed them; and the confirmation that the fix *worked*
was then a hand-driven walk written down as prose. **This epic has six logged
overturns of exactly that shape.** A sentence about a screen somebody remembers
seeing is not evidence. This is.

## Run it

```bash
scripts/studio-journey-smoke.sh self-test              # offline: no network, no credentials
scripts/studio-journey-smoke.sh live                   # deployed host, real verdict
scripts/studio-journey-smoke.sh report                 # deployed host, never exits 1
scripts/studio-journey-smoke.sh report --legs c        # the CENSUS ALONE — creates nothing
```

`--legs <abc>` selects which legs run (default `abc`). **`--legs c` is the mode
for a host other people are using**: LEG A creates a real document, and the
desk-row census needs none of it. With `a` absent, an `authOnly` beat mints the
same ticket, makes the same desk navigation, applies the same 5xx guard and
asserts the same admin discriminator LEG A's AUTH beat does — a census recorded
against a login wall would call every row dead for a reason that is not about
the rows. An unknown letter is a GUARD, never a silently narrower run. The run
summary names what it tallied (`legs=c gating 1/1 beats PASS`), because printing
a census run under "LEG A" would report it as a create-journey run.

Credentials for `live`/`report` come from `~/.config/barkpark/config.json` (the
`guerrilla` entry that `bp login` wrote) or, where there is no such file, from
`JOURNEY_BASE` + `JOURNEY_TOKEN` **together**. `--keep` leaves the document the
run created; by default the run deletes it, so re-running never litters.

### The sweep keys on PROVENANCE, not on the title

Every document the run creates is stamped over the API the moment the run learns
its id and **before** the TYPE beat:

    journeyRun: { harness: "tooling/studio-journey/journey.mjs", run_id, host, stamped_at }

and the sweep has two arms.

**Arm 1 — stamped.** Any draft carrying that mark is this harness's, whatever its
title, its content or its age, and it is reclaimed when it belongs to *this* run
or to a run that is provably dead (older than `STALE_DEBRIS_MS`, 30 minutes — two
orders of magnitude past the slowest observed run). A concurrent run's in-flight
document is therefore never taken. The query is a server-side filter
(`filter[journeyRun.harness][eq]`), not a fifty-row recency page, so old debris
cannot fall out of the window.

**Arm 2 — unstamped, window + shape.** The one class the stamp cannot reach: a
`+` that *creates without navigating*, whose id the run never learns and so
cannot patch. Those must have been created **after** the `+` press *and* still
look untouched (no title of their own, no more blocks than the seeded
`tpl-title` + `tpl-body` template). A seconds-wide window remains in which an
empty untitled draft somebody else created could be swept — pass `--keep` when
running against a host other people are using right now.

**Why the title could never work** (task-d582be9d064f35dc). The predicate used to
require an empty or `Untitled` title — and this harness's own TYPE beat sets a
title, so a run that died after TYPE left a draft no sweep could select, on that
run or any later one. Six such drafts were measured on guerrilla on 2026-09-22.
The time clause alone was already fatal: `since` is always *this* run's press, so
a leftover is out of every later run's window whatever its title says. A longer
list of titles was never the fix; a key nothing but this file writes is.

`tooling/studio-journey/sweep-predicate.test.mjs` asserts the predicate offline,
both directions, against the shapes read off the live host
(`node --test tooling/studio-journey/sweep-predicate.test.mjs`). The browser
self-test pre-seeds four specimens — a dead run's leftover that **must** be
swept, a sibling run's live document, a human's paper and a pre-stamp untitled
draft that all **must** survive — so the sweep is asserted in both directions
end to end as well.

## Exit codes

| code | means |
|---|---|
| 0 | LEG A green (or `--report`, which never fails on content) |
| 1 | a LEG A beat FAILED — a fact about the **product** |
| 2 | GUARD — the **environment** or the invocation: no Chrome, no Node 22, no credentials, a ticket that would not mint, a 5xx from the host, or a deploy that landed mid-run |

The 1/2 split is load-bearing. A transport failure must never be reported as a
product fact, and a misconfigured runner must never red with a message that reads
like a defect in the Studio.

## The three legs

**LEG A** creates its own document — never `--doc`, never "the first row", because
the drill that clicked the first row is how a draft-only fossil made three
verifiers time out on a selector that could never appear. Beats: AUTH (a minted
login ticket plus an admin identity discriminator), DESK (Structure rows, and
`#item-paper` really is a `<button>`, and the LiveView socket has joined), CREATE
(the row patches the URL, the pane lands document rows, the "+" has an accessible
name, a new document id appears), HYDRATE, TYPE (real key events), PERSIST (read
back from the API), RELOAD, and a PRE/POST served-commit stamp.

**LEG B** opens the two named draft-only fossils and reports each one's shell /
body / contenteditable / add-block / footer counts, **the named state it finds by
`data-test-id`**, and *which region the visible-character count was measured
against*. LEG B never moves the exit code: it measures a known defect, it does not
gate on it, and it goes green on its own when the named-state contract ships.

> Its oracle was **vacuous until this wave**. It looked for the editor region as
> `.bp-paper-editor || [data-test-id=studio-editor]`, and the unrenderable notice
> renders in `main.bp-paper-shell > article#paper-body-<slug>` with no
> `.bp-paper-editor` anywhere on that branch — so the region was `null`, the char
> count was measured against nothing, and the beat printed **`WORDLESSLY BLANK`
> for a page whose server HTML carried the shipped named state**, for both id
> forms. A count taken against a null region is not a low number, it is *no
> measurement*, which is why the region is now printed on every line.

**LEG C — the desk-row census** presses every row the desk offers, of every *kind*
it offers, and records **row kind · element id · visible label · outcome** on one
line. Report-only, and it cannot be made a gate.

A row goes green **only on an effect that names it**: `aria-current` landing on
that element, or the URL newly carrying that row's own `phx-value-id` *as a path
segment*, or — for a plugin entry, which is an `<a>` with neither witness — the
page becoming its own `href`. Pane and row counts are recorded and **decide
nothing**: a snapshot diff over `{url, aria-current, pane count, row count}`
credited a dead row with its neighbour's answer arriving 900 ms later, and no
quiesce can fix that, because measured answer latency runs from 1.6 s to
never-within-15 s.

Controls that cannot be pressed without destroying the measurement are
**inventoried with the reason instead**: the `+` creates a document and the
airdrop/access buttons open a modal over the desk. None of those three carries an
`id` (two have a `data-test-id`, the `+` has neither), which is recorded, because
`#id` addressing cannot reach them at all. Each inventory row *asserts its own
reason*, so the day one of them stops being true the row reds and says
"re-decide" rather than quietly staying green.

**`.pane-section-header` is a tripwire, not an inventory row.** Measured on
served `c81b8e66d` (guerrilla, 2026-09-06) it renders **zero** times on the
deployed desk, on the bare desk and again with the Papers pane open.
**Ruling (lead-studio-9, 2026-09-06): the deployed desk should NOT render
`.pane-section-header` today.** Its only desk call site is the `:header ->` arm
at `api/lib/barkpark_web/live/studio/studio_live/components.ex:1434`, and
`git grep 'type: :header' origin/main -- api/lib` returns **zero producers** — no
pane builder emits a `:header` item, so the arm is unreachable and the zero count
on guerrilla is correct. The harness used to publish a PASS-by-construction
verdict for the shape against a fixture that rendered it itself, an assertion
that could never have fired against production. So the `/good` fixture now
renders none, the `/rot` fixture renders one — which is how the tripwire's red is
demonstrated offline on every run — and any `.pane-section-header` on a *real*
desk reds with *"a shape that had no producer on 2026-09-06 has appeared:
re-decide (components.ex:1434)"*.

**`LEG_C_MAX_ROWS` caps each KIND, not the roster.** Measured on deployed
guerrilla, 2026-09-06: the desk opens with 7 `.pane-item` rows and no doc rows,
and the first press grows the roster by ~100 `.pane-doc-item` rows. Under the old
roster-wide cap of 40 those doc rows consumed every slot and the census reported
**0 inventoried** and `587 further row(s) beyond LEG_C_MAX_ROWS=40` — the
`add_btn` rows the leg exists to inventory never entered the roster at all, and a
reader could not tell that from "this desk has no inventory rows". A roster-wide
cap makes coverage a function of DOM order: the most numerous kind decides which
kinds get censused. Per kind, every kind the desk offers is represented no matter
how many members another kind has, the run stays bounded (the ceiling is
`LEG_C_MAX_ROWS × kinds`, and only the four *pressable* kinds cost time), and
**every drop names its kind** — `add_btn ×3` in the drop line is itself the
statement that `add_btn` rows exist and were not measured. The kinds censused
whole are printed beside it. Raising the default instead would have bought
coverage by removing the bound; that is a different thing.

Bounded by a hard `LEG_C_BUDGET` (default 90 s, `LEG_C_BUDGET_MS`); per-row
`LEG_C_ROW_CAP_MS` (default 3 s) and `LEG_C_MAX_ROWS` (default 40, **per row
kind**). An unanswered row costs a measured 6.09–6.10 s — the nominal
2 x 3.0 s cap plus ~90 ms, of which 99.6 % is the witness loop's own
`pause(POLL_TICK)` sleeps; `page.click` is 1–3 ms and all 42 witness
evaluates together are 9–16 ms, and neither moves under host load. Run
`LEG_C_TRACE=1` for the per-phase breakdown. Anything the
budget does not reach is reported **`UNMEASURED, which is not the same as
working`** — never FAIL. Turning an exhausted runner budget into a dead row would
fabricate a defect, which is the failure this epic exists to stop.

## Three traps this file exists to not fall into

1. **Hydration is not `_editor` existing.** Measured on deployed guerrilla:
   `{ed:true, blocks:0}` at t≈2s, `{ed:true, blocks:85}` at t≈4s. Readiness is
   `el.blocks.length` / `.ProseMirror` child count, and a canvas still empty at
   the ceiling is a **failed beat**, never "wait longer".
2. **Poll, never sleep.** The Papers patch has been measured from 936 ms to >8 s.
   Every wait is `poll(predicate, cap, label)` and reports how long it took.
   Also: Structure rows and document rows *both* carry `phx-click="select"`, so
   discriminate by class.
3. **There is no Save button.** `[data-test-id="bp-paper-footer-save"]` is a
   `role="status"` span with `tabIndex -1`. Persistence is autosave on a 300 ms
   debounce, and the oracle is the API — the canvas wrapper is
   `phx-update="ignore"`, so no DOM state inside it proves anything.

## The wire reading: SENT / NOT SENT / CANNOT READ

A press that was **never sent** and a press that was **sent and ignored** are the
same silence in the DOM, and they need opposite fixes. Every "this row is dead"
verdict this harness printed before was blind to that difference, and one of them
literally ended *"the row's phx-click never reached the server"* — a claim it had
no instrument for.

It has one now. `Page` subscribes to `Network.webSocketCreated` /
`Network.webSocketFrameSent` (the `Network` domain was already on for the status
line), keeps the requestIds whose URL contains `/live/websocket`, and counts
frames whose payload carries `"type":"click"` — the field the LiveView server
switches on, absent from every join, heartbeat, form and hook push on the same
socket. `page.wireMark()` before a press, `page.wireVerdict(mark)` after:

| verdict | meaning | where the fix belongs |
|---|---|---|
| `SENT` | ≥1 click frame left the browser | the **server** handler's latency |
| `NOT SENT` | the socket was open and carried zero | the **client** affordance |
| `CANNOT READ` | no `/live/websocket` socket was ever observed | the instrument |

**`CANNOT READ` is not a zero and never prints like one.** A failed read that
rendered as "0 frames" would manufacture a confident client-side verdict out of a
broken tap, so it is a FAILED check and the run exits non-zero.

It applies only to presses that *are* socket pushes: `plugin_link` rows navigate
by plain `href` and report `N/A`, and inventoried rows (`add_btn`,
`section_header`) are never pressed at all.

The fixture serves a real `/live/websocket` (a 12-line 101 handshake; it never
replies, because the tap reads the browser's *sent* side) and reproduces **both**
of the shipped client's silent drop gates — `pushWithReply`'s
`Promise.reject(new Error("no connection"))` before the channel joins, and
`bindClick`'s early return on `data-phx-ref-src`. `/rot` therefore carries one row
that is dead *client*-side (`#item-sheet`, rendered with `data-phx-ref-src`
already stamped → `NOT SENT`) beside rows that are dead *server*-side (their press
goes out and nothing answers → `SENT`), so both verdicts are demonstrated offline
on every run rather than promised in a comment.

## `--self-test` is the mutation proof

**The coverage guard is the part that keeps the rest honest.** The self-test used
to verify by walking the *expected* beat keys, so a beat the run produced and
`SELF_TEST_EXPECT` did not name was **silently unasserted** — LEG C's first
version failed on `/rot/` with five FAIL rows and the self-test still printed
`SELF-TEST PASS` and exited 0. So it now also walks the **produced** keys and reds
on anything nobody named, at both levels: beats, and LEG C's individual census
rows. Every future leg is asserted by default instead of decorative by default,
and the `HARNESS` beat that `journeyOne` adds when the harness itself throws can
no longer read as a pass. Prove it by mutation: delete one key from
`SELF_TEST_EXPECT` and the self-test reds while the run is unchanged.

Two in-process fixtures, no network. `/good/` is a healthy miniature Barkpark.
`/rot/` upgrades the canvas element with a truthy `_editor` and leaves `blocks`
empty **forever** — the trap a `_editor` readiness check cannot see. The fixture
also mints a USER-shaped ticket when the mint body is not `{}`, reproduces the
add-button decoy (the airdrop share button shares the class *and* the
`phx-value-type`), and drops a click that arrives before the socket joins. Every
one of those rules is therefore enforced offline rather than remembered.

For LEG C the fixture desk is a **row-kind roster in the real markup**: a plugin
`<a class="pane-item">`, a collapsed strip (`button.pane-column--collapsed`), a
`.pane-doc-item` DIV whose control is the inner `button.bp-doc-row-body`, and
three id-less `.pane-add-btn` header controls.
`/good/` is **honest** — every row on it answers or names its refusal — and
`/rot/` differs on purpose: its rows are dead, and `#item-counts-decoy` moves the
pane and row counts *without naming itself*, so "counts cannot make a row green"
is demonstrated rather than promised.

Two asymmetries between the sites are load-bearing. `/good/` carries **three**
`.pane-doc-item` rows and pressing one **replaces the pane the other two live
in** — the structural shape measured on guerrilla, where 235 of 236 doc rows
reported *"the row was gone from the desk when its turn came"*. The census
recovers by re-navigating to the URL the row was **enumerated** at, once per row
and only when the row is genuinely missing; a row still absent afterwards says so
and stays `UNMEASURED`. Unwire the recovery and those two rows go `PENDING` and
the self-test reds — which is the offline proof that the coverage fix works.
And `/rot/` renders the only `.pane-section-header` in the fixture, so the
presence tripwire above has its red demonstrated on every run while `/good/`
models the deployed desk truthfully by rendering none. `/rot/` carries one doc
row rather than three because on `/rot/` every row is dead and each extra one
costs a full per-row cap against the `LEG_C_BUDGET`. `/good/`'s unrenderable page renders the
shipped shape (`main.bp-paper-shell`, **no** `.bp-paper-editor`), so reverting the
region list re-reds LEG B offline.

## LEG D — the cold-load press floor, and its refusal

`--legs d`, **opt-in** (it costs ten full navigations) and **report-only**.
Ten consecutive loads, one press each on the Structure row, placed **as early as
the row is physically pressable** — present, boxed, and hit-testable at its
centre, with no socket gate and no settle. Every latency is quoted; the
`readyState=complete → dispatchable` gap is timed per iteration; and the
`data-phx-ref-src` second-press no-op is exercised as its own probe with a
control arm.

**The leg refuses.** `QUIET_LOAD_PER_CORE` (default `0.20`, i.e. 2.00 on ten
cores) is read off the clock before and after the run and on every iteration.
An iteration that began or ended at or above the ceiling is **discarded by
name**, never averaged through, and if any iteration crosses, the `FLOOR` beat
publishes **no latency at all** and prints the load it refused at. That refusal
is a complete result: a press latency taken on a loaded host is the host's
number, not the code's. The *mechanism* beats — did a `"type":"click"` frame
leave the socket — are load-independent and still stand.

`FLOOR` **is not graded on the answer rate.** Its status asks only whether every
iteration was *decidable* (`ANSWERED` or `UNANSWERED`, never `NO ROW`). Grading
it on the rate would make the beat red on precisely the defect it exists to
record, and would make it mean one thing on a quiet host and another on a loaded
one.

**The frame-count trap, and it is why this leg reads a typed oracle.** The
question "was this press sent" is answered by **matching `"type":"click"`** on
`/live/websocket` and **never by counting frames**: `phx_join`, the heartbeat and
the `WidthBucket` hook push all ride the same socket, so a *discarded* press
reads as two frames while sending no click. The match lives in `Page.open`'s
`Network.webSocketFrameSent` subscription; `wireVerdict`'s `frames` field counts
only frames that already matched. Nothing in this leg reads a raw total.

**Cold and early pull in opposite directions.** `FLOOR_COLD=1` (the default)
disables the HTTP cache per iteration so iteration 2 is not measuring a warm
parse — but on a cold load the row is not hit-testable until ~230ms, so the
earliest press is ~230ms in. `FLOOR_COLD=0` serves the desk warm and reaches
~140ms. The 11–48ms presses that failed deterministically in earlier runs are
only reachable warm. Both arms are needed; neither subsumes the other.

**The refusal is per-field, and the direction is why.** It would be tidier to
withhold everything a loaded host touched, and the tidiness would be wrong. Load
is **monotone upward** on a wait. `latency_ms` is a *product* number — load
inflates it, so publishing it under load misleads *in the direction of the
claim*, and it stays withheld. `gap_ms` is a claim that a **5-second phenomenon
is absent** — load can only make it *bigger*, so a 2ms reading at load 10.1 is
***a fortiori***, stronger than the same 2ms on an idle box. It is **published
over all iterations**, with each iteration's load attached. A uniform rule is
easier to trust when the fields are alike; these are not — one measures the
system, the other measures an absence — so the difference is written down *at
the field*, with the argument, rather than inherited as a rule.

**Every null says which null it is.** `gap_spread: null` once meant either
"withheld by design" or "nothing was measured", indistinguishable by inspection
— and that ambiguity is what let a hand-computed figure be read as an instrument
reading. Every spread now ships a `_status` string, and `floor.disclosure`
indexes each field's policy in one line.

**Read `run.provenance`, not a curl you typed.** Every run stamps the served
commit PRE and POST into the run object it writes. The first write-up of these
runs reported the served commit from a hand-typed `curl` at the prod micro-block
IP instead, called the difference a correction to the brief, and was wrong twice
for one reason. The instrument had already written the answer to a file.

## Not a merge gate

`.github/workflows/studio-journey-smoke.yml` runs the self-test on PRs, on
main pushes and daily. **It gates no merge and cannot be made to** — that
workflow's header gives the reasons. No CI job walks the deployed Studio: its
credential (`GUERRILLA_ADMIN_TOKEN`) does not exist on the repository, so the
walk is `scripts/studio-journey-smoke.sh report`, run by hand on a machine
that has one.
