// __binding_census.mjs — THE ELEVATED-WRITE BINDING CENSUS over the Cloud console SPA.
//
// Charter D383/D409/D421 (wave 37). The law this instrument enforces:
//
//     A BUTTON THE SERVER WILL REFUSE IS A LIE THE CONSOLE TOLD.
//
// The console draws write affordances. Some of those writes need more than
// plain team membership — owner, admin, primary-team admin, platform operator.
// When the console renders such an affordance with NO client predicate in front
// of it, a plain member sees a button, clicks it, and is handed a 403. The
// console told them they could do a thing it cannot support.
//
// ── WHAT THIS CENSUS IS NOT ─────────────────────────────────────────────────
//
// It is NOT an agreement census. Charter D409 already REFUTED that premise by
// measurement: every client predicate the console owns MATCHES the gate behind
// it, 6 for 6. An agreement census would go green on day one and stay green —
// exactly the clause-4 vacuity D383 exists to prevent. The live population is
// not disagreement, it is ABSENCE: elevated writes with no predicate at all.
//
// THAT SENTENCE IS NARROWED, and narrowing it is what arm (2k) below is for.
// D409 measured LABEL agreement on the ACTOR axis, and on that axis the answer
// still holds, 6 for 6. It could not see a predicate that agrees because it is
// asking a COARSER question: both member writes were pinned `assignableRoles`,
// arity 1 over the actor, in front of a server law that is a RELATION over
// (actor, target). No agreement test on the actor axis can ever red on that,
// which is why this arm compares RELATION ARITY instead of labels. So the
// claim this file may make is "agreement, on the actor axis, where the gate is
// actor-tier" — never a completeness this instrument does not have.
//
// It is also NOT a drift gate. Charter D421 defers that arm, and names why: the
// only available oracle for a route's tier
// (cloud/test/barkpark_cloud/web/router_moduledoc_table_test.exs's tier map) is
// keyed by {METHOD, LITERAL path}, and it resolves the six inline-`cond`
// refusal sites to their OUTER `Auth.require_user`. Wired as a drift oracle it
// would report tier `user` for routes that refuse every non-admin — a gate that
// certifies the opposite of the truth. Filed, with its prerequisite, as
// cch-w37-bl-binding-census-drift-arm.
//
// ── WHAT IT IS: AN ADD/REMOVE SET DIFF, KEYED BY CALL SITE ──────────────────
//
//   ADD    — a write call site that no PIN row predicts reds. This is the arm
//            that loses on the disease: grow an elevated affordance, get a red.
//   REMOVE — a pinned call site whose function/route pair has vanished reds, so
//            the pin keeps describing the tree instead of decaying into fiction.
//
// THE GATE IS A PINNED SET DIFF, NEVER A COUNT (charter D383). A count gate is
// fail-green: one commit that predicates an affordance and ships a fresh
// unpredicated one keeps the population identical, and `count <= N` passes over
// a live regression. Both arms name the arrival AND the departure by call site.
//
// KEYING BY CALL SITE IS THE WHOLE POINT, and it is not a style preference.
// The 91 write call sites collapse to 79 route keys; 11 of those keys are
// multi-site. The decisive case is POST /v1/providers:
//
//   submitProviderCred()        — reached from the launch wizard's
//                                 `.launch-connect-provider` button, drawn by
//                                 catalogPanelHtml. NO PREDICATE OF ITS OWN —
//                                 and note the correction (cch-w48-s4): this
//                                 file used to say the button "renders
//                                 unconditionally", naming a `renderLaunchConnect`
//                                 that app.js does not declare at all. What is
//                                 true on main is narrower and does NOT make the
//                                 row predicated: the button only exists inside
//                                 the launch wizard, and launchFlow withholds
//                                 that whole form unless launchAuthority() ===
//                                 "grant" — a fence in a DIFFERENT band, three
//                                 hops away, guarding a different route. See the
//                                 row's own note.
//   submitInlineProviderCred()  — reached only through renderConnectCard,
//                                 which renderProviderPage mounts only when
//                                 providerCanWrite().
//
//   (Re-derive both: grep -n 'function submitProviderCred' app.js, and the same
//   for submitInlineProviderCred. NO LINE NUMBER IS WRITTEN DOWN IN THIS FILE,
//   and every line number this census prints — app.js sites and the router
//   overlay sites alike — is DERIVED at run time from the live file. That is a
//   description of the file as it stands, not an aspiration: it was FALSE until
//   charter D528, when every documentary `line:` field the PIN then carried was
//   deleted (nothing read them; every one of them was stale) and the
//   inline-cond overlay's typed-and-printed router lines were replaced by a
//   resolver over the live router source. Line numbers rot on any sibling
//   shift — charter D41 / bp-honest-gates D5 — so the PIN is keyed on the
//   function name, and a printed numeral is only ever this run's reading of
//   the tree. cch-w47-rv
//   made that sentence a CHECK rather than a promise: (2h) below reads this
//   file's own bytes and exits 2 on any typed `<file>:<digits>`. It had to —
//   D528 left seven of them behind in `note:` prose, all seven already stale.)
//
// Route-keyed, those two collapse into one row, the row scores "predicated",
// and the ONE REAL DEFECT this instrument exists to see becomes structurally
// invisible. So the key is `<enclosing function>|<VERB> <route>` — stable under
// line drift, and it holds those two apart with opposite verdicts.
//
// ── THREE RULINGS ENCODED HERE (charter D421) ───────────────────────────────
//
// (a) `require_ability` IS NOT ELEVATED FOR THE CONSOLE. A browser session
//     carries the abilities `["root"]` — router.ex says so itself, in go_live's
//     own comment: "a SESSION carries [\"root\"], so `require_ability` is a
//     no-op for it". The check discriminates PATs, not people. Every console
//     call site whose only guard above membership is `require_ability` (or
//     `with_team_site(conn, {:ability, "write"}, …)`) is therefore PLAIN
//     MEMBER here: 10 rows — loadSite (PATCH /v1/sites/:*), runPromote,
//     runCancel, runSiteRollback, runSiteDelete, createAndDeploy, runDeploy and
//     the three form-inbox writes in wireSiteForms (N-08). Note who
//     is NOT among them: openSiteEnvModal's guard is `with_team_site(conn, fn)`,
//     tenancy with no ability term at all, so promoting it would need a
//     different mistake than this one. A builder who counts `require_ability`
//     as elevated gets 61, not 50 — those 10 plus the 1 row whose whole
//     authority lives below the router in Accounts.pat_abilities_allowed?/2,
//     submitToken (see (c)).
//
// (b) THE VACUITY FLOOR ASSERTS "RESOLVED TO A ROUTE", NEVER "SEEN". A literal
//     path extractor cannot read 16 of the 91 — they build their path from a
//     variable or a helper — and a census that counted only what it read
//     literally would call that 75-of-75 and go green over a hole. Two of those
//     16 are the console's HIGHEST-privilege writes (fleetRolloutAction and
//     operatorConfirmBrake, the operator autoupdate brake). Worse, one of them
//     does not drop at all: submitActivateDecision builds
//     `"/v1/auth/device/" + decision` — a literal PREFIX with a variable last
//     segment, which a naive extractor ACCEPTS and mis-routes to
//     "/v1/auth/device/". Silent mis-routing beats silent dropping for damage,
//     so the extractor below REFUSES any path term that is neither a string
//     literal nor `encodeURIComponent(...)`, and every refusal must be answered
//     by a RESOLVERS row or the census exits 2.
//
// (c) canMintAnyAbility's AUTHORITY LIVES BELOW THE ROUTER. POST /v1/tokens is
//     `Auth.require_user` and nothing else — ANY member may mint a token — so
//     the row is NOT elevated. The owner/admin cap applies to the requested
//     ABILITY SET, in Accounts.pat_abilities_allowed?/2 (accounts.ex:865/873),
//     which no `auth_fn` can name. That is why `context_fn` is a first-class
//     slot in the schema and not a note: an auth_fn-only row here would either
//     red falsely (predicate present, gate says plain member) or assert the
//     flat untruth that any member may mint any ability.
//
// ── THE SCHEMA ──────────────────────────────────────────────────────────────
//
//   { fn, verb, route,                     // the key: fn|VERB route
//     elevated,                            // above plain team membership?
//     predicate,                           // the client fn gating it, or null
//     fence,                               // {band, read, decide} — or absent
//     auth_fn,                             // the router's Auth.* guard, or null
//     context_fn,                          // authority BELOW the router, or null
//     note }
//
// `fence` is the arm-(2i) triple, and it is what makes a row's PREDICATE claim
// losable instead of decorative (charter D540):
//
//   band   — the authority function whose answer decides the offer. Equal to
//            `predicate`; it is spelled again here because the accounting in
//            (2i-4) is keyed BY BAND, and a band with no fence row is simply
//            outside this arm rather than silently half-checked.
//   read   — the function (or functions) that CALL the band and thread its
//            answer to the render path. This console splits read from decision
//            on purpose (charter D530), so read is almost never the pinned `fn`.
//   decide — the function that turns the threaded answer into a rendered offer
//            or a withheld one. This is where the fence can be NEUTERED.
//
// A row with no `fence` is UNCHECKED BY (2i) and says so in the print. That is
// a hole, not a pass.
//
// ── HONEST LIMITS, stated, because an unstated limit is the same lie ─────────
//
//   LIMIT 1 — `elevated` AND `predicate` ARE PINNED JUDGEMENTS, NOT DERIVED.
//   The census DERIVES the call-site set and each site's route; it does not
//   re-derive the tier or re-trace the render path. So it cannot catch a
//   commit that keeps a call site in place while REMOVING the predicate around
//   it, nor one that raises a route's tier under an unchanged call site. Those
//   are the drift arm (deferred above). What it catches is GROWTH and LOSS of
//   the population — which is the shape the disease actually takes.
//
//   NARROWED, NOT LIFTED, by arm (2i) (charter D540): for a row that pins a
//   `fence`, removing the predicate around the call site IS now reachable —
//   deleting the band read, neutering the decision, or dropping the fence pin
//   itself each exit 2. The narrowing is exactly as wide as the fence pins go,
//   and today that is 10 bands over 41 of the 49 predicated rows. Every other
//   predicated row is still LIMIT 1.
//
//   LIMIT 1b — (2i-4)'s ACCOUNTING IS OVER READ SITES, NOT OVER ROWS. It walks
//   the band's live call sites and demands each enclosing function be claimed
//   by some row's `read`. Several rows legitimately share one read: on the
//   instance screen, loadInstance's single band read feeds the header, the
//   updates panel and the support card alike. So a row whose read is ALREADY
//   claimed by a sibling row is NOT auto-discovered by this arm — patchAutoupdate
//   and submitAddSupport were both found by hand, and dropping either row's
//   fence leaves the accounting green because rollbackInstance/attachDomain
//   still claim loadInstance. (2i) is ANTI-DECAY BOOKKEEPING WITH DERIVED
//   TEETH. It is not a discovery instrument, and reading it as one would put a
//   fresh false claim inside the arm that exists to remove them.
//
//   LIMIT 2 — THE EXTRACTOR MATCHES `api("VERB", …)` LITERALLY. A write issued
//   through a wrapper, or with the method in a variable, is invisible to it.
//   This raises the COST of the mistake; it does not make it impossible. A
//   ratchet, not a proof of absence.
//
//   LIMIT 3 — THE INLINE-COND OVERLAY IS CONTENT-MATCHED, NOT LINE-PINNED.
//   6 router routes refuse non-admins inside a `cond` rather than through an
//   `Auth.*` guard, so they are invisible to any guard grep. They are checked
//   by counting the exact `Accounts.team_admin?(conn.assigns.current_user,
//   conn.assigns.current_team)` form, so the check survives line drift — but it
//   cannot tell WHICH route grew a 7th. It tells you to go look.
//
//   The overlay also PRINTS a `router.ex:NNNN` per route, and those numbers
//   are DERIVED by the same two regexes at run time — nothing compares them to
//   anything, so they cannot red and cannot go stale. What IS pinned is the 6
//   ROUTE NAMES — and which name sits beside which number is DERIVED too
//   (cchi-w47-bl): overlayLabel() scans back from each site to its enclosing
//   route macro or def/defp and names the recorded row that encloser belongs
//   to. It used to pair name to line BY SOURCE ORDER, so a router that
//   REORDERS these 6 while keeping the count at 6 kept every line right and
//   slid every name one place, all green. A site whose encloser names no
//   recorded row prints UNLABELED with the encloser's own text. The lookup
//   chooses a label and nothing else: it is not a comparison and cannot red.
//
// Exit codes:
//   0 — the derived call-site set EQUALS the pin, and every invariant holds
//   1 — ADD and/or REMOVE: the set differs from the pin, both named
//       (in a fixture mode: the declared arms fired, exactly as declared)
//   2 — the instrument lost its footing: an unresolved path, a broken
//       discrimination control, a pin that no longer sums, a vanished
//       context_fn target, a changed inline-cond overlay — or a fixture whose
//       observations do not match what it declares about itself
//   3 — THE RATCHET (2j): a pin row is ELEVATED and UNPREDICATED and its key is
//       not on LEGACY_UNPREDICATED. Its own code, not 1 and not 2, and the
//       distinction is the point: nothing ARRIVED unpinned (that is 1) and
//       nothing ROTTED (that is 2). Someone wrote down, in the pin, that the
//       console grew one more affordance a plain member can see, click, and be
//       refused for. See THE RATCHET below for what it can and cannot do.
//
// Run: node cloud/priv/static/__binding_census.mjs
//      node cloud/priv/static/__binding_census.mjs <app.js> <router.ex> <accounts.ex> <authz.ex>
//   (the argv overrides exist so a mutation driver can point the census at a
//    patched COPY without writing inside this slice's fence)
//
//      node cloud/priv/static/__binding_census.mjs --add-check     <fixture.js>
//      node cloud/priv/static/__binding_census.mjs --remove-check  <fixture.js>
//      node cloud/priv/static/__binding_census.mjs --ratchet-check <fixture.js>
//   THE FIXTURE CONTROL (charter D452) — the committed proof that the arm which
//   actually GATES can lose. All three exit 1 when the fixture's declared arms
//   fire. See THE FIXTURE CONTROL below for why it is a fixture and not a mutant
//   of the live tree, and why its expectations live in the fixture files.

import fs from "node:fs";
import path from "node:path";
import { bootScenario, flush } from "./__preview__/smoke.mjs";
import { SCENARIOS, SCENARIO_NAMES, route } from "./__preview__/scenarios.mjs";
import { scanControls } from "./__preview__/member-authority-sweep.mjs";
// THE ROUTE -> FENCE TABLE IS NOT HERE ANY MORE (cch-w50-bl). The tier names,
// the inline-cond overlay and the derivation live in __route_fence.mjs, which
// member-authority-sweep.mjs imports too — the sweep used to keep a SECOND,
// typed fence column citing this file's PIN rows in prose. One table now, and
// (2n) below re-reads the PIN against it so the two cannot drift apart.
import {
  A_USER, A_TADMIN, A_PTADMIN, A_PTOWNER, A_OPERATOR, A_USER_OR_PAT, A_ABILITY, H_TEAM_ROLE,
  H_TEAM_ROLE_OWNER,
  INLINE_COND_ROUTES, INLINE_COND_EXCLUDED,
  ROUTE_TIERS, ELEVATED, fenceFor, overlayGapReport, routeKey,
} from "./__route_fence.mjs";

const here = path.dirname(new URL(import.meta.url).pathname);
// ── THE FIXTURE MODE FLAG IS RESOLVED HERE, AT THE `APP` BINDING ────────────
// Not downstream, and this placement is load-bearing rather than tidy. `src` is
// read at module scope, a few lines below, from whatever `APP` says — so a mode
// block placed after that read never runs: `--add-check` IS argv[2], and the
// process dies first with `ENOENT: no such file or directory, open
// '--add-check'`. __css_check.mjs's targeted modes sit far down its file and do
// not hit this, because each of them reads its own subject INSIDE the mode
// block; this census reads its subject once, at the top, for everything.
const FIXTURE_FLAGS = ["--add-check", "--remove-check", "--ratchet-check"];
const fixtureFlagAt = process.argv.findIndex((a) => FIXTURE_FLAGS.includes(a));
const FIXTURE_MODE = fixtureFlagAt === -1 ? null : process.argv[fixtureFlagAt];
const FIXTURE_FILE = FIXTURE_MODE ? process.argv[fixtureFlagAt + 1] : null;

// ── THE ONE REFUSAL VOCABULARY (cch-w63-bl) ─────────────────────────────────
// EVERY exit-2 path in this file ends with exactly ONE line, on STDERR:
//
//     !! BINDING CENSUS (exit 2): REFUSED TO MEASURE — <reason>
//
// It is the same shape __preview__/exit-vocabulary.mjs already emits for the
// browser instruments, so ONE reader covers the whole console fence. Before
// this, six of console-unit's nine exit-2 sites spoke a private vocabulary
// (BARE `console.error` lines with no prefix at all) that no `!!`-anchored capture could see — a gate that CAPTURES the
// refusing instrument's own summary line would have replaced a wrong sentence
// with NO sentence, in the wave about silence.
//
// THE READER IS scripts/console-refusal-capture.mjs, and its unit test
// ENUMERATES this file from source: a new exit-2 path that does not go through
// `refuse2` reds that test. Do not add one.
const REFUSAL_NAME = "BINDING CENSUS";
const refuse2 = (reason) => {
  process.stderr.write(`!! ${REFUSAL_NAME} (exit 2): REFUSED TO MEASURE — ${reason}\n`);
  process.exit(2);
};

if (FIXTURE_MODE && !FIXTURE_FILE) {
  console.error("  e.g. node cloud/priv/static/__binding_census.mjs --add-check cloud/priv/static/__binding_census.add.fixture.js");
  refuse2(`${FIXTURE_MODE} needs a fixture file argument.`);
}

const APP = FIXTURE_FILE || process.argv[2] || path.join(here, "app.js");
// In a fixture mode argv[3..5] are the flag's own operands, never the Elixir
// sources — bind the defaults so a stray path cannot be silently read. The
// four-source contract (app.js, router.ex, accounts.ex, authz.ex) is main's;
// the fixture mode only overrides which JS subject is walked.
const ROUTER = (FIXTURE_MODE ? null : process.argv[3]) || path.join(here, "../../lib/barkpark_cloud/web/router.ex");
const ACCOUNTS = (FIXTURE_MODE ? null : process.argv[4]) || path.join(here, "../../lib/barkpark_cloud/accounts.ex");
const AUTHZ = (FIXTURE_MODE ? null : process.argv[5]) || path.join(here, "../../lib/barkpark_cloud/accounts/authz.ex");
// A context_fn names authority BELOW the router, and that authority does not
// all live in one module: the rank-relative member writes decide in
// `Accounts.*` but the router re-derives the refusal ARM through `Authz.*`.
// So check (2e) resolves a context_fn through this module → source map rather
// than assuming accounts.ex. A module-qualified context_fn whose module is
// absent here is a FAILURE, not a skip — otherwise naming an unmapped module
// would be the way to buy silence from the check.
const ERASURE = path.join(here, "..", "..", "lib", "barkpark_cloud", "accounts", "erasure.ex");
const CONTEXT_SOURCES = { Accounts: ACCOUNTS, Authz: AUTHZ, Erasure: ERASURE };
const MODULE_QUALIFIED = /^([A-Z][A-Za-z0-9_]*)\.(.+)$/;
// Report against a stable repo-relative label so the output reads the same from
// any cwd; a mutant copy passed as argv[2] keeps its own path.
const LABEL = APP === path.join(here, "app.js") ? "cloud/priv/static/app.js" : APP;

const src = fs.readFileSync(APP, "utf8");

// ═══════════════════════════════════════════════════════════════════════════
// THE PIN — 91 write call sites, keyed by `fn|VERB route`.
//
// A PIN ROW CARRIES NO LINE NUMBER, and adding one back is a regression. Every
// `app.js:NNNN` this census prints is DERIVED from the live file at run time
// (`lineOf`, below) and looked up by KEY, so it is correct by construction. The
// rows used to carry a documentary `line:` beside it; measured, every one of
// them was stale (median drift 524, max 928, zero correct) and nothing read
// them —
// setting one to 999999 left the report BYTE-IDENTICAL at rc 0. A number no
// check can red and no reader can trust is not orientation, it is a second
// answer that disagrees with the first. Deleted (charter D528).
//
// Adding a row is a DECISION — it means "this affordance is honest, or its
// dishonesty is owned by a filed task". It is never a way to quiet the gate.
// ═══════════════════════════════════════════════════════════════════════════

// The A_* tier names are IMPORTED from __route_fence.mjs (see the header
// there): the sweep needs the same vocabulary to derive a fence, and two files
// spelling `Auth.require_user_or_pat` independently is how the strings drift.
// H_TEAM_ROLE rides with them: the shared derivation has to classify it as
// elevated, so it is the same string on both sides or neither.
const H_TEAM_SITE = 'with_team_site(conn, {:ability, "write"})';
const H_TEAM_SITE_M = "with_team_site(conn, fn)";
const H_PROXY = "proxy_instance_webhook/2";
const C_TEAM_ADMIN = "Accounts.team_admin?/2";
const C_PAT_ABILITIES = "Accounts.pat_abilities_allowed?/2";
// The two rank-relative member writes. `with_team_role(conn, "admin")` is the
// whole of their ROUTER authority and none of their real one: whether THIS
// admin may touch THIS member is decided below the router, against a strict
// rank ladder (team_membership.ex:48). PATCH decides in
// `Accounts.update_member_role_as/4` (no owner escape hatch) and the router
// re-runs `Authz.can_grant?/3` only to split the refusal into `outranked` vs
// `cannot_grant_higher_role`; DELETE decides in `Accounts.remove_member_as/3`
// (owner escape hatch present) and its cause is always `outranked`.
const C_MEMBER_ROLE = "Accounts.update_member_role_as/4 + Authz.can_grant?/3";
const C_MEMBER_REMOVE = "Accounts.remove_member_as/3";

// THE INSTANCE-ADMIN BAND's fence constructor. `read` may be one function or
// several: the lifecycle rail is offered by wireLifecycleActions and re-offered
// by repaintLifecycleAuthority, and both genuinely re-read the band for the
// SAME affordance. Listing both is honest bookkeeping; listing only one would
// leave the other an orphan that (2i-4) then has to be told to ignore, and an
// exemption is a hole where a claim would have been true.
const INSTANCE_BAND = "instanceAdminAuthority";
const F_INST = (read, decide) => ({ band: INSTANCE_BAND, read: read, decide: decide });

// THE LAUNCH-CHECKOUT BAND's fence constructor (cch-w48-bl, band 2 of the ten
// (2i) left unchecked). launchCheckoutAuthority(me) is three-valued —
// "unknown" / "owner" / "blocked" — and BOTH of its live read sites are the
// PIN rows themselves: renderLaunchPlan derives it from meCache at paint time,
// and renderNewPricing takes it as an argument and re-derives it from a LATE
// GET /v1/me when the caller passed none. Both then hand the answer to ONE
// decide helper, launchPlanGridHtml, whose `authority !== "blocked"` fork is
// what withholds the .new-plan CTA. So this band's (2i-4) accounting closes
// with READ_EXEMPT EMPTY — no reader is unclaimed, and no hole is asserted.
const LAUNCH_CHECKOUT_BAND = "launchCheckoutAuthority";
const F_LCO = (read) => ({ band: LAUNCH_CHECKOUT_BAND, read: read, decide: "launchPlanGridHtml" });

// THE LAUNCH BAND's fence constructor (cch-w48-bl, band 3). launchAuthority()
// is FIVE-valued — "loading"/"failed"/"stale"/"grant"/"refuse" — and it is the
// most-read band in the console: EIGHT live read sites. Only two of them stand
// in front of a write, and those two are the rows pinned below. The other five
// are NAVIGATION: they hide or omit a DOOR into the launch wizard (the scope
// menu row, the two header buttons, the palette action) or write the overview
// SUBTITLE. app.js names them itself at the launchFlow read — "the four OFFER
// sites ... branch on `=== \"refuse\"`". They cannot be claimed as a row's
// `read`, because this census pins rows at WRITE call sites and none of the
// five is one, so they are named in READ_EXEMPT with that reason. That is a
// hole with a stated reason, not a pass: if any of them stops reading the band
// the exemption goes stale and (2i-4) reds on it.
const LAUNCH_BAND = "launchAuthority";
const F_LAUNCH = (read, decide) => ({ band: LAUNCH_BAND, read: read, decide: decide });

// ── cch-r16-w11 — THE LAUNCH WIZARD'S WRITE BAND, and it is a NEW SIBLING of
// ── launchAuthority for the same reason launchAuthority is a new sibling of
// ── instanceAdminAuthority: the caller vocabularies differ. launchAuthority
// ── answers five values (grant/refuse/loading/failed/stale) and the launch
// ── step branches on all five by name; adminWriteControlHtml answers three
// ── (grant / refuse / unknown) and its refusal arm DROPS the mount hook.
// ── newWriteAuthority() is the narrowing — `launchAuthority()` mapped onto
// ── that vocabulary, failing CLOSED so loading/failed/stale can never read as
// ── a grant at a call site that never heard about them. It is a band in its
// ── own right here because (2i-2) checks that each pinned READ calls the band
// ── it names, and these three reads call the narrowing, not the source.
const NEW_WRITE_BAND = "newWriteAuthority";
const F_NEWWRITE = (read, decide) => ({ band: NEW_WRITE_BAND, read: read, decide: decide });

// ── cch-r17-w12 — THE PROVIDER BAND'S WRITE VOCABULARY, and it is the SAME
// ── narrowing shape NEW_WRITE_BAND is, for the same reason. providerCanWrite is
// ── a BOOLEAN band (`teamAuthorityState() === "grant"`) and every caller of it
// ── branches on truthiness; adminWriteControlHtml needs the three-valued
// ── grant/refuse/unknown vocabulary and its refusal arm drops the mount hook.
// ── providerWriteAuthority() is that narrowing — teamAuthorityState()'s five
// ── values mapped onto the helper's three, failing CLOSED — and it is a band in
// ── its own right here because (2i-2) checks that each pinned READ calls the
// ── band it names, and the credential sheet calls the narrowing, not the
// ── boolean. It is DELIBERATELY NOT the launch band: the route is POST
// ── /v1/providers (require_team_admin), and the launch wizard being this
// ── sheet's only door is reachability, not this row's predicate.
const PROVIDER_WRITE_BAND = "providerWriteAuthority";
const F_PROVWRITE = (read, decide) => ({ band: PROVIDER_WRITE_BAND, read: read, decide: decide });

// ── THE BOOLEAN BANDS (bands 4-7), pinnable only since (2i-3) grew its shape
// ── arm. Every one of them answers `someState() === "grant"`, so there is no
// ── vocabulary to derive and nothing for the string arm to compare; what each
// ── one has is a VALUE, which the row names so (2i-3) can prove the decide
// ── still binds it and still branches on it. The three cheap ones below have
// ── exactly ONE live read site each, so their (2i-4) accounting closes with
// ── READ_EXEMPT EMPTY — no hole is asserted because none exists.
//
// providerCanWrite has TWO affordance surfaces and therefore two fences: the
// providers page threads the answer into renderProviderPage as `canWrite` (the
// roster's Disconnect wiring and the whole Connect card hang off it), and the
// GitHub card threads it into githubCardHtml. renderProviderPage is BOTH a
// decide and a read — its own meState()-unknown Retry closure re-asks the band
// for the re-render — so it is listed in `read` as well, because the honest
// alternative is an exemption where a true claim was available.
const PROVIDER_BAND = "providerCanWrite";
const F_PROV = (read, decide, value) => ({ band: PROVIDER_BAND, read: read, decide: decide, value: value });

// notifCanManage: read and decide are ONE function on purpose. renderNotifications
// asks the band, and its own body is what withholds every write on the page —
// it returns before wiring the email/channel/matrix forms on the member arm and
// sets `#notif-test`.hidden from the same value. There is no pure helper to name
// for those five writes (notifPageHtml decides the page BODY, not the wiring),
// and inventing one would be a D530 split this console does not have.
const NOTIF_BAND = "notifCanManage";
const F_NOTIF = () => ({ band: NOTIF_BAND, read: "renderNotifications", decide: "renderNotifications", value: "canManage" });

// canManageOnboarding: the D530 split proper. paintOverviewState reads the band
// and threads it into overviewStateHtml's opts; runwayCardHtml emits the
// .runway-dismiss button only when `opts.canManage`, which is the affordance
// dismissRunway's POST /v1/onboarding hangs off.
const ONBOARDING_BAND = "canManageOnboarding";
const F_ONBOARD = () => ({ band: ONBOARDING_BAND, read: "paintOverviewState", decide: "runwayCardHtml", value: "opts.canManage" });

// operatorRouteAllowed: the `value`-less shape. loadOperator both asks and
// decides, in one `if (!operatorRouteAllowed(meCache))` that empties the body
// and bounces the hash — there is no threaded identifier to name, so the row
// omits `value` and (2i-3) consults the band CALL itself. Both operator write
// rows live behind that one bounce.
// githubInstallWriteAuthority: the GITHUB-INSTALL RETURN LEG's band (cch-w73-bl).
// The one row in this pin whose affordance is an ACT and not a control. GitHub
// redirects the browser back to the App's Setup URL after an install, and the
// console consumes that redirect at boot — there is no button to withhold, so
// adminWriteControlHtml has nothing to draw and the fence lives at the decision
// instead. The band is teamAuthorityState() narrowed the way newWriteAuthority()
// narrows launchAuthority() (#18136): "grant"/"refuse"/"unknown", so the two
// states this leg cannot read are folded into one rather than read as truthy.
// resolveGithubInstallReturn READS it (and re-asks once, because at boot /v1/me
// is still in flight and a first read is always "unknown" — deciding on that
// would be a fence that never fires); githubInstallDecision DECIDES, and only
// its `authority === "refuse"` arm withholds the write.
const GITHUB_INSTALL_BAND = "githubInstallWriteAuthority";
const F_GHINST = () => ({ band: GITHUB_INSTALL_BAND, read: "resolveGithubInstallReturn", decide: "githubInstallDecision" });

const OPERATOR_BAND = "operatorRouteAllowed";
const F_OPERATOR = () => ({ band: OPERATOR_BAND, read: "loadOperator", decide: "loadOperator" });

const PIN = [
  // ── account & session self-service — every one of these acts on the caller's
  // ── OWN account, so plain membership is the honest tier.
  { fn: "a2fWire", verb: "POST", route: "/v1/account/two-factor/enroll", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope: enrol your own 2FA" },
  { fn: "a2fWire", verb: "POST", route: "/v1/account/two-factor/confirm", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope" },
  { fn: "a2fWire", verb: "POST", route: "/v1/account/two-factor/recovery-codes", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope" },
  { fn: "run", verb: "DELETE", route: "/v1/account/two-factor", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope; `run` is the confirm-modal callback" },
  { fn: "run", verb: "DELETE", route: "/v1/account/sessions", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope: sign out your other sessions" },
  { fn: "openAccountModal", verb: "DELETE", route: "/v1/auth/logout", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope" },
  { fn: "paint", verb: "DELETE", route: "/v1/account/sessions/:*", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope; `paint` is loadSessions' repaint closure (sessions fold)" },
  { fn: "submitPasswordChange", verb: "PUT", route: "/v1/account/password", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope" },

  // ── instance lifecycle — resurrect stands up (and bills) a real box.
  { fn: "openResurrectModal", verb: "POST", route: "/v1/resurrect", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("loadArchives", "archiveRowHtml"), auth_fn: A_USER, context_fn: C_TEAM_ADMIN, note: "cch-w48-s4 re-pin: loadArchives reads the band and threads it into archivesModel; archiveRowHtml emits .archive-resurrect-btn ONLY on a grant — refuse/unknown draw the CLI chip alone, with no button to mount. Was pinned UNPREDICATED, which stopped being true when the offer-time answer shipped. resurrect/1 still refuses non-admins inside a cond, so the context_fn and the overlay stay" },

  // ── providers — THE DECISIVE PAIR. Same route, opposite verdicts.
  { fn: "submitProviderCred", verb: "POST", route: "/v1/providers", elevated: true, predicate: PROVIDER_WRITE_BAND, fence: F_PROVWRITE("openProviderCredential", "adminWriteControlHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-r17-w12: FENCED, and the row leaves the UNPREDICATED list on that fence and not on a re-worded note. The old note was right that the launch wizard's own fence does not count — it is THREE HOPS away, belongs to the LAUNCH band and guards POST /v1/launch, while this route's tier is require_team_admin. So the sheet now asks its OWN question: openProviderCredential reads providerWriteAuthority() (teamAuthorityState() narrowed to adminWriteControlHtml's three-valued vocabulary, failing closed) and draws the submit through adminWriteControlHtml(…, \"wizard-block\") — the refusal arm DROPS liveAttrs, so a refused principal gets no id=\"cred-submit\" and the wiring below binds nothing. MEASURED BOTH WAYS in the RENDERED BYTES of two committed scenarios, with the band read from each fixture's own /v1/me and only the OPENING gesture supplied: providers-member paints the disabled-and-explained arm with zero id=\"cred-submit\", providers-connected paints the live btn-primary btn-block button. The sheet's only forward door (.launch-connect-provider) sits inside a wizard launchFlow withholds from a member entirely, so no member fixture can reach it by clicking and minting one that could would be fiction — the same boundary member-authority-sweep.mjs declares for #new-vercel-claim" },
  { fn: "submitInlineProviderCred", verb: "POST", route: "/v1/providers", elevated: true, predicate: PROVIDER_BAND, fence: F_PROV(["loadProviders", "renderProviderPage"], "renderProviderPage", "canWrite"), auth_fn: A_TADMIN, context_fn: null, note: "renderConnectCard mounts only when providerCanWrite()" },
  { fn: "run", verb: "DELETE", route: "/v1/providers/:*", elevated: true, predicate: PROVIDER_BAND, fence: F_PROV(["loadProviders", "renderProviderPage"], "renderProviderPage", "canWrite"), auth_fn: A_TADMIN, context_fn: null, note: "wireProviderDisconnect runs only when providerCanWrite()" },

  // ── github (team-level installation)
  // cch-w48-s3, re-pinned here in review: the old note ("wired whenever an
  // installation exists") stopped being true the moment s3 landed —
  // githubCardHtml(g, canWrite) emits #github-disconnect only when
  // providerCanWrite() is true, and OMITS it otherwise. FENCE-PINNED since
  // (2i-3) grew its shape arm: providerCanWrite is a boolean, so there is no
  // vocabulary to derive — the row names `canWrite`, the value githubCardHtml
  // is handed, and the arm proves that helper still binds it and still branches.
  { fn: "disconnectGithub", verb: "DELETE", route: "/v1/github/installation", elevated: true, predicate: PROVIDER_BAND, fence: F_PROV("renderGithub", "githubCardHtml", "canWrite"), auth_fn: A_TADMIN, context_fn: null, note: "cch-w48-s3: githubCardHtml OMITs #github-disconnect unless providerCanWrite()" },
  // cch-w73-bl — THE INSTALL RETURN LEG, and the one row here whose affordance
  // is not drawn. ROUTER GROUND TRUTH, read off origin/main and pasted so the
  // tier is not a memory: `post "/v1/github/installations" do` is followed by
  // `conn = Auth.require_team_admin(conn, [])` — team admin, full stop, with the
  // rest of the handler a cond over configured?/valid-id. So the write IS
  // elevated and a plain member who lands on the App's Setup URL (bookmarkable,
  // replayable out of history) would have POSTed and collected a 403 that the
  // leg then rendered through its can't-confirm sentence — blaming the install
  // for a refusal about the reader. FENCED, not excused: githubInstallDecision
  // issues no write on a determinate refuse and says who can. The band's
  // "unknown" arm RECORDS, which is the one place this row departs from the
  // rendered bands' fail-closed habit, and the reason is in app.js beside
  // resolveGithubInstallReturn: the installation_id is spent and unrepeatable,
  // so a failed /v1/me must not be allowed to destroy a real admin's install.
  { fn: "recordGithubInstall", verb: "POST", route: "/v1/github/installations", elevated: true, predicate: GITHUB_INSTALL_BAND, fence: F_GHINST(), auth_fn: A_TADMIN, context_fn: null, note: "cch-w73-bl: githubInstallDecision withholds the POST on a determinate refuse and toasts the admin-only truth instead; resolveGithubInstallReturn is the read, and it re-asks ONCE because a boot-time first read is always unknown" },

  // ── notifications — every write is wired behind notifCanManage()
  { fn: "saveNotifEmail", verb: "PUT", route: "/v1/notifications/settings", elevated: true, predicate: NOTIF_BAND, fence: F_NOTIF(), auth_fn: A_TADMIN, context_fn: null, note: "loadNotifications returns before wiring when !canManage" },
  { fn: "next", verb: "PUT", route: "/v1/notifications/channels", elevated: true, predicate: NOTIF_BAND, fence: F_NOTIF(), auth_fn: A_TADMIN, context_fn: null, note: "chat-channel save; same wiring fence" },
  { fn: "onNotifCellToggle", verb: "PUT", route: "/v1/notifications/settings", elevated: true, predicate: NOTIF_BAND, fence: F_NOTIF(), auth_fn: A_TADMIN, context_fn: null, note: "matrix cell → settings axis" },
  { fn: "onNotifCellToggle", verb: "PUT", route: "/v1/notifications/events", elevated: true, predicate: NOTIF_BAND, fence: F_NOTIF(), auth_fn: A_TADMIN, context_fn: null, note: "matrix cell → per-event axis" },
  { fn: "sendChatTest", verb: "POST", route: "/v1/notifications/test", elevated: true, predicate: NOTIF_BAND, fence: F_NOTIF(), auth_fn: A_TADMIN, context_fn: null, note: "per-channel test send" },
  { fn: "sendTestNotification", verb: "POST", route: "/v1/notifications/test", elevated: true, predicate: NOTIF_BAND, fence: F_NOTIF(), auth_fn: A_TADMIN, context_fn: null, note: "#notif-test is hidden when !canManage" },

  // ── tokens — see ruling (c). NOT elevated; the cap is on the ability set.
  { fn: "submitToken", verb: "POST", route: "/v1/tokens", elevated: false, predicate: "canMintAnyAbility", auth_fn: A_USER, context_fn: C_PAT_ABILITIES, note: "any member may mint; the owner/admin cap is on the requested abilities, below the router" },
  { fn: "confirmRevokeToken", verb: "DELETE", route: "/v1/tokens/:*", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope: revoke your own token" },

  // ── unauthenticated auth flows — no principal exists yet to elevate
  { fn: "onSubmit", verb: "POST", route: "/v1/auth/two-factor-challenge", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "pre-session; the challenge token is the credential" },
  { fn: "requestPasswordReset", verb: "POST", route: "/v1/auth/request-reset", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "pre-session" },
  { fn: "submitReset", verb: "POST", route: "/v1/auth/reset", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "pre-session" },
  { fn: "submitAuth", verb: "POST", route: "/v1/auth/login|/v1/auth/register", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "pre-session; the path is a two-way branch on authMode" },

  // ── studio / onboarding
  { fn: "openStudio", verb: "POST", route: "/v1/barkparks/:*/studio-link", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "team-scoped member action" },
  { fn: "dismissRunway", verb: "POST", route: "/v1/onboarding", elevated: true, predicate: ONBOARDING_BAND, fence: F_ONBOARD(), auth_fn: A_PTADMIN, context_fn: null, note: "the runway renders with canManage: canManageOnboarding()" },
  { fn: "ackRunwayStep", verb: "POST", route: "/v1/onboarding", elevated: true, predicate: ONBOARDING_BAND, fence: F_ONBOARD(), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w55-bl: the published-doc step ack; same runway, same canManage gate as dismissRunway" },

  // ── instance detail — the console's densest unpredicated cluster
  { fn: "runDecommission", verb: "DELETE", route: "/v1/barkparks/:*", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["wireLifecycleActions", "repaintLifecycleAuthority"], "decommissionAction"), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w48-s4 re-pin: decommissionAction answers mode:\"disabled\" for refuse and for unknown, and the rail emits the LIVE arm's `data-life-name` companion only on that arm — the same disabled-ghost shape rows rollbackInstance/attachDomain are already pinned on (D428). cch-w46-bl RE-POINTED THE HOOK: the refused arm now carries the same `data-life-verb` as the live one (one verb, ONE identity, offered or refused), so bare `data-life-verb` stopped discriminating the two arms and the probe below moved to `data-life-verb=\"decommission\" data-life-name=`, which lifecycleActionHtml writes in the mode===\"live\" branch alone; paintLifecycleActions also binds only a non-disabled control now. Read twice, on purpose: the rail is mounted by wireLifecycleActions and re-offered by repaintLifecycleAuthority when /v1/me answers late" },
  { fn: "retryInstance", verb: "POST", route: "/v1/barkparks/:*/retry", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["loadInstance", "mountInstanceTimeline", "runVerifyNow"], "adminWriteControlHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-w38-s1 (criterion 3): TWO offer sites, both now drawn by adminWriteControlHtml — the timeline's docked [data-tl-retry] and the verify note's [data-vf-reprovision] — so the mount hook is withheld on refuse and on unknown. Read THREE times because the two sites have three entries: instanceOverviewHtml threads loadInstance's answer, the SSE repaint lands in mountInstanceTimeline, and the no_admin_token note is painted from runVerifyNow" },
  { fn: "removeInstance", verb: "DELETE", route: "/v1/barkparks/:*", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["loadInstance", "repaintInstanceAuthority"], "adminWriteControlHtml"), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w38-s1 (criterion 3): instanceHeaderHtml's removal-failed arm offers #inst-remove-retry only on a grant; refuse/unknown render the disabled control with no mount hook. Second call site on the same route as runDecommission's, and now fenced on the same band. cch-w46-rv: READ TWICE now — loadInstance decides at paint time and repaintInstanceAuthority re-decides from the SAME bp when a late /v1/me lands, so the control heals without a click on every tab (the runDecommission precedent, widened past #inst-lifecycle-actions to #inst-header-actions and #inst-update-actions)" },
  { fn: "updateInstance", verb: "POST", route: "/v1/barkparks/:*/self-update", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["loadInstance", "repaintInstanceAuthority"], "adminWriteControlHtml"), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w38-s1 (criterion 3): instanceHeaderHtml offers the behind-box CTA #inst-update only on a grant. The modal buttons behind it (#update-go, #update-force) are POST-offer and stay unfenced by design — the same shape as rollbackInstance's confirm. cch-w46-rv: READ TWICE now — loadInstance decides at paint time and repaintInstanceAuthority re-decides from the SAME bp when a late /v1/me lands, so the control heals without a click on every tab (the runDecommission precedent, widened past #inst-lifecycle-actions to #inst-header-actions and #inst-update-actions)" },
  { fn: "rollbackInstance", verb: "POST", route: "/v1/barkparks/:*/rollback", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["loadInstance", "repaintInstanceAuthority"], "adminWriteControlHtml"), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w45-s5: updatePanelHtml offers [data-rollback] only on a grant; refuse/unknown render the disabled control with no mount hook. cch-w48-s4 names the DECIDING function rather than the panel that hosts it: updatePanelHtml threads the answer through unchanged, and adminWriteControlHtml is where the data-rollback hook is withheld. cch-w46-rv: READ TWICE now — loadInstance decides at paint time and repaintInstanceAuthority re-decides from the SAME bp when a late /v1/me lands, so the control heals without a click on every tab (the runDecommission precedent, widened past #inst-lifecycle-actions to #inst-header-actions and #inst-update-actions)" },
  { fn: "attachDomain", verb: "POST", route: "/v1/barkparks/:*/domain", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["loadInstance", "repaintInstanceAuthority"], "adminWriteControlHtml"), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w45-s5: instanceHeaderHtml offers #inst-domain only on a grant; refuse/unknown render the disabled control with no mount hook — again by way of adminWriteControlHtml, which is the function that actually decides. cch-w46-rv: READ TWICE now — loadInstance decides at paint time and repaintInstanceAuthority re-decides from the SAME bp when a late /v1/me lands, so the control heals without a click on every tab (the runDecommission precedent, widened past #inst-lifecycle-actions to #inst-header-actions and #inst-update-actions)" },
  { fn: "submitAddSupport", verb: "POST", route: "/v1/fleet/supports", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("loadInstance", "fleetSupportCardHtml"), auth_fn: A_USER_OR_PAT, context_fn: C_TEAM_ADMIN, note: "cch-w48-s4 re-pin: fleetSupportCardHtml OMITS #fleet-add-support unless authority === \"grant\" (D514 rules this add OMITTED rather than disabled-and-explained). Found BY HAND, not by (2i-4): its read is loadInstance, which sibling rows already claim — see LIMIT 1b. POST /v1/fleet/supports still refuses non-admin sessions inside a cond, so the overlay stays" },
  { fn: "submitAgentKey", verb: "POST", route: "/v1/barkparks/:*/agent-key", elevated: true, predicate: null, auth_fn: A_USER_OR_PAT, context_fn: C_TEAM_ADMIN, note: "UNPREDICATED (PDF-D94, pdf-bl-console-key-custody): supportRowHtml renders the paste-a-key form + Deliver button on EVERY live support row — no authority threads into it, so a plain member sees the affordance and the route's inline cond refuses them with Auth.forbidden(required: admin, scope: team) (same disjunction as POST /v1/fleet/supports: PAT needs deploy, session needs team-admin). The instanceAdminAuthority band is already read one hop up (fleetSupportCardHtml takes `authority` for the ADD button) so the fence is one thread away — needs a row of its own; recording the truth here, not fixing it" },
  { fn: "mintAppToken", verb: "POST", route: "/v1/barkparks/:*/app-token", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "team-scoped member action" },
  { fn: "patchAutoupdate", verb: "PATCH", route: "/v1/barkparks/:*/autoupdate", elevated: true, predicate: INSTANCE_BAND, fence: F_INST(["loadInstance", "repaintInstanceAuthority"], "adminWriteControlHtml"), auth_fn: A_PTADMIN, context_fn: null, note: "cch-w48-s4 re-pin: all four autoupdate controls (pause/resume/pin/unpin) are drawn by adminWriteControlHtml, which emits the data-au hook only when the answer is neither refuse nor unknown. Found BY HAND, not by (2i-4) — same shared read as rollbackInstance, see LIMIT 1b. cch-w46-rv: READ TWICE now — loadInstance decides at paint time and repaintInstanceAuthority re-decides from the SAME bp when a late /v1/me lands, so the control heals without a click on every tab (the runDecommission precedent, widened past #inst-lifecycle-actions to #inst-header-actions and #inst-update-actions)" },

  // ── operator console — the console's highest-privilege writes, and both of
  // ── them build their path from a constant (ruling (b)).
  { fn: "fleetRolloutAction", verb: "POST", route: "/v1/operator/autoupdate/halt|/v1/operator/autoupdate/resume", elevated: true, predicate: OPERATOR_BAND, fence: F_OPERATOR(), auth_fn: A_OPERATOR, context_fn: null, note: "the operator route refuses to render at all unless operatorRouteAllowed(meCache)" },
  { fn: "operatorConfirmBrake", verb: "POST", route: "/v1/operator/autoupdate/halt", elevated: true, predicate: OPERATOR_BAND, fence: F_OPERATOR(), auth_fn: A_OPERATOR, context_fn: null, note: "same route fence" },
  { fn: "operatorConfirmDigestSend", verb: "POST", route: "/v1/operator/digest/send", elevated: true, predicate: OPERATOR_BAND, fence: F_OPERATOR(), auth_fn: A_OPERATOR, context_fn: null, note: "same route fence as the brake above, and the same authority exactly — require_platform_operator. gr-backlog-operator-digest-send: the button lives inside the Operator page, which does not render at all unless operatorRouteAllowed(meCache), so a plain member never sees it; the ROUTE is what actually refuses, and it 401s/403s/fails-closed-on-an-unconfigured-allowlist under test. This is the console's only write that mails strangers, which is why it also asks through a danger confirm the brake's tier already established" },

  // ── sites
  { fn: "openCreateSiteModal", verb: "POST", route: "/v1/sites", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "any member may create a site" },

  // ── webhook catalog proxy — TEAM ADMIN since task-8ccc571ab4d4e713 / #18480,
  //    and these rows said "member tier" until cch-r21-w16. Every verb below now
  //    carries `Auth.require_team_admin(conn, [])` AHEAD of
  //    proxy_instance_webhook/2 in router.ex (grep the route literals there); the
  //    proxy remains the team-scoped fail-closed layer behind it, which is why
  //    context_fn keeps H_PROXY. The tier did not move here — the ROWS caught up
  //    with a tier that moved under them. Only `webhook.list`/`webhook.show`
  //    stayed member, and neither is a write, so neither has a row.
  //
  //    The console fence is ONE band read, in mountWebhooksTab, threaded to the
  //    three pure builders (there are three DOM paint sites in this tab and three
  //    independent reads could disagree inside one visible tab). `decide` names
  //    the builder that OMITS each affordance on a determinate "refuse".
  { fn: "sendWebhookTest", verb: "POST", route: "/v1/barkparks/:*/api/webhooks/:*/test-send", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhookCardHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16: webhookCardHtml OMITS the whole action bar (Send test among it) unless authority !== \"refuse\"; D514 rules these OMITTED rather than disabled-and-explained, and one FORBIDDEN_ROLE_COPY.admin sentence replaces the bar" },
  { fn: "toggleWebhook", verb: "PUT", route: "/v1/barkparks/:*/api/webhooks/:*", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhookCardHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16: the enable/disable toggle IS the update PUT. Its two doors are both gated — the action-bar button (webhookCardHtml) and the auto-disable banner's Re-enable (webhookBannerHtml, which takes the same threaded answer)" },
  { fn: "rotateWebhook", verb: "POST", route: "/v1/barkparks/:*/api/webhooks/:*/rotate", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhookCardHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16: a CREDENTIAL verb (task-a0f4f8757ba28e76); the button is in the omitted action bar" },
  { fn: "submitEditWebhook", verb: "PUT", route: "/v1/barkparks/:*/api/webhooks/:*", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhookCardHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16: the Edit button is in the omitted action bar, so the modal has no door" },
  { fn: "submitCreateWebhook", verb: "POST", route: "/v1/barkparks/:*/api/webhooks", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhooksTabShellHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16: the New webhook CTA has TWO doors and both are gated — the toolbar (webhooksTabShellHtml) and the empty-state (loadWebhooks, which reads the same captured answer). The TAB is not removed: webhook.list is member-tier by the router's own written ruling, so the dataset picker and Load stay live" },
  { fn: "deleteWebhook", verb: "DELETE", route: "/v1/barkparks/:*/api/webhooks/:*", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhookCardHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16: the Delete button is in the omitted action bar" },
  { fn: "replayDelivery", verb: "POST", route: "/v1/barkparks/:*/api/webhooks/:*/deliveries/:*/replay", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("mountWebhooksTab", "webhookCardHtml"), auth_fn: A_TADMIN, context_fn: H_PROXY, note: "cch-r21-w16 — FENCED TRANSITIVELY, stated rather than overclaimed. deliveryRowHtml still renders Replay unconditionally; what gates it is that the ONLY door to the delivery log is the card's Deliveries button, which webhookCardHtml omits on a refusal (and GET .../deliveries is itself team-admin, so a member could not name an event_id anyway). A direct fence on deliveryRowHtml would be a second read of the same answer for an affordance that cannot be reached" },

  { fn: "runVerifyNow", verb: "POST", route: "/v1/barkparks/:*/verify", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "team-scoped member action" },

  // ── site writes — ruling (a): require_ability is a no-op for a session
  { fn: "loadSite", verb: "PATCH", route: "/v1/sites/:*", elevated: false, predicate: null, auth_fn: A_ABILITY, context_fn: H_TEAM_SITE, note: "ruling (a): a session carries [\"root\"]" },
  { fn: "openSiteEnvModal", verb: "POST", route: "/v1/sites/:*/env", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE_M, note: "team-scoped member action" },
  { fn: "runPromote", verb: "POST", route: "/v1/sites/:*/deployments/:*/promote", elevated: false, predicate: null, auth_fn: A_USER_OR_PAT + " + " + A_ABILITY, context_fn: null, note: "ruling (a): the promote/rollback pair are plain-member for a session" },
  { fn: "runCancel", verb: "POST", route: "/v1/sites/:*/deployments/:*/cancel", elevated: false, predicate: null, auth_fn: A_USER_OR_PAT + " + " + A_ABILITY, context_fn: null, note: "ruling (a), task-4187bcf6d0424cfc: the operator cancel is gated exactly like promote (user-or-PAT + write ability), with no role read" },
  { fn: "runSiteRollback", verb: "POST", route: "/v1/sites/:*/rollback", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "ruling (a)" },
  { fn: "putSiteForms", verb: "PUT", route: "/v1/sites/:*/forms", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "N-08 ruling (a): turning a site's form endpoint on/off is with_team_site(conn, {:ability, \"write\"}); no role read on the path" },
  { fn: "wireSiteForms", verb: "PATCH", route: "/v1/sites/:*/forms/submissions/:*", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "N-08 ruling (a): marking a submission seen/new/spam is the same team-scoped write tier" },
  { fn: "wireSiteForms", verb: "POST", route: "/v1/sites/:*/forms/export", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "N-08 ruling (a): export is gated on write (a bulk personal-data copy) but still team-scoped only, no role read" },
  { fn: "runSiteDelete", verb: "DELETE", route: "/v1/sites/:*", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "cch-w67 crown: the console's FIRST caller of DELETE /v1/sites/:id. NOT elevated, and the judgement is re-derivable rather than inherited: the route is with_team_site(conn, {:ability,\"write\"}), a browser session is assigned [\"root\"], and Registry.get_team_site filters on TENANCY only — no role read exists anywhere on the path. The INSTANCE Decommission on the same screen family is require_current_team_admin, a strictly higher tier; predicating this row on that band would withhold a control the server honours" },
  { fn: "createAndDeploy", verb: "POST", route: "/v1/sites/:*/deploy", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "ruling (a)" },
  { fn: "runDeploy", verb: "POST", route: "/v1/sites/:*/deploy", elevated: false, predicate: null, auth_fn: null, context_fn: H_TEAM_SITE, note: "ruling (a); second call site on the same route as :12059" },
  // cch-w48-s2, pinned here in review: BOTH of these routes are reached ONLY
  // through #site-github, and siteDetailHtml now emits that control only on the
  // literal "grant". The fence is pinned rather than merely noted because arm
  // (2i-4) below FOUND it — loadSite's new instanceAdminAuthority() read was an
  // orphan the moment s2 landed, which is precisely the FIX direction (2g) was
  // blind to. MERGE ORDER: this pin requires cch-w48-s2 in the tree first.
  { fn: "submitSiteGithub", verb: "POST", route: "/v1/sites/:*/github/connect", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("loadSite", "siteDetailHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-w48-s2: #site-github is emitted only on \"grant\"; a member gets a non-interactive chip (connected) or nothing (unconnected)" },
  { fn: "disconnectSiteGithub", verb: "DELETE", route: "/v1/sites/:*/github", elevated: true, predicate: INSTANCE_BAND, fence: F_INST("loadSite", "siteDetailHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-w48-s2: same door, same fence — disconnect is reached only from the connected arm of #site-github" },

  { fn: "submitInviteAccept", verb: "POST", route: "/v1/invitations/accept", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "the invitation token is the authority" },
  { fn: "sendInviteConfirmation", verb: "POST", route: "/v1/auth/resend-verification", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "task-0cf611238d4ad597 CQ6: re-sends the caller's OWN confirmation mail; any signed-in user may, and the route always answers 200" },
  { fn: "resumeStudioLogin", verb: "POST", route: "/v1/auth/studio-signin", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "the instance-INITIATED Studio entry: the console holds no id and no team here, only the public host the deep link arrived with, so the row is resolved server-side by host (custom_host OR the url origin) and the grant is read against the RESOLVED row's team — never conn.assigns.current_team, which falls back to the caller's primary team when no team header is sent. No client predicate is possible or wanted: the console cannot know whether a host is registered, and probing to find out would make the button an existence oracle. Replaced a second POST /v1/barkparks/:*/studio-link call site that matched the fleet client-side and was therefore wrong for a non-selected team and dead on every custom host" },
  { fn: "resumeStudioHandoff", verb: "POST", route: "/v1/auth/studio-handoff", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "an EXTERNAL Studio's sign-in (/studio-signin landing): any member of the team that owns the instance may sign in to a Studio a team admin allowlisted. The server resolves the instance by id, reads the membership row on ITS team, and checks return_to EXACTLY against the instance's callback allowlist; the console only navigates to the url the server answers. No client predicate is possible or wanted — the console holds no team context for the arriving instance" },

  // ── launch + billing
  { fn: "submitLaunchFlow", verb: "POST", route: "/v1/launch", elevated: true, predicate: "launchAuthority", fence: F_LAUNCH(["launchFlow", "repaintLaunchAuthority"], "launchFlow"), auth_fn: A_USER_OR_PAT, context_fn: C_TEAM_ADMIN, note: "cch-w47-s1, re-pinned cch-w48-s4: launchFlow withholds the WHOLE form unless launchAuthority() === \"grant\" — fail-closed on loading and on failed, so there is no submit to reach. cch-w48-bl DOES the read accounting the old note said this file could not back, and PINS the fence. READ AND DECIDE ARE THE SAME FUNCTION HERE, on purpose: launchFlow asks the band and immediately forks on the answer in its own body (refuse draws launchRefusalHtml and returns; loading/failed draw the one exit), so there is no threaded value and no pure helper to name — the D530 split is a shape this console uses where the read happens at a DOM mount, and this one does not. READ TWICE: repaintLaunchAuthority re-asks when a late /v1/me lands and re-enters launchFlow only on a MOVED answer. go_live/1 still refuses non-admin sessions inside a cond, so the overlay stays" },
  { fn: "renderLaunchPlan", verb: "POST", route: "/v1/billing/checkout", elevated: true, predicate: "launchCheckoutAuthority", fence: F_LCO("renderLaunchPlan"), auth_fn: A_PTOWNER, context_fn: null, note: "cch-w36-s1: the plan grid draws its CTA only for an owner authority. cch-w48-bl FENCE PIN: renderLaunchPlan is the read (`opts.authority || launchCheckoutAuthority(meCache)` — the || arm is a node-harness override seam, not a second policy), and launchPlanGridHtml is the decide: `withCta = authority !== \"blocked\"` is the single fork, and launchPlanTierHtml is handed `withCta && offered[t.plan]`, so a blocked principal gets the tier cards with NO .new-plan button to bind — the omit shape, not a disabled ghost (GR36)" },
  { fn: "openCancelPlanModal", verb: "POST", route: "/v1/billing/cancel", elevated: true, predicate: "billingIsOwner", auth_fn: A_PTOWNER, context_fn: null, note: "renderBilling returns read-only when !billingIsOwner()" },
  { fn: "openBillingPortal", verb: "POST", route: "/v1/billing/portal", elevated: true, predicate: "billingIsOwner", auth_fn: A_PTOWNER, context_fn: null, note: "same fence" },
  { fn: "subscribe", verb: "POST", route: "/v1/billing/checkout", elevated: true, predicate: "billingIsOwner", auth_fn: A_PTOWNER, context_fn: null, note: "same fence" },

  { fn: "mintSseTicket", verb: "POST", route: "/v1/auth/sse-ticket", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope" },
  { fn: "bootOAuth", verb: "POST", route: "/v1/auth/oauth/exchange", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "pre-session" },
  { fn: "bootEmailConfirm", verb: "POST", route: "/v1/auth/verify-email", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "cch-w53-bl-the-emailed-confirmation-link-has-no-client: pre-session by construction — the emailed single-use token IS the credential and the route takes no session, so a logged-out click must reach the same answer as a logged-in one. No predicate is possible or wanted: the console cannot know whether a token is live, and withholding the hop would recreate the dead flow this row closed" },

  // ── the /new flow (a second, parallel console surface)
  { fn: "newSubmitAuth", verb: "POST", route: "/v1/auth/login|/v1/auth/register", elevated: false, predicate: null, auth_fn: null, context_fn: null, note: "pre-session; two-way branch on newAuthMode" },
  // cch-w48-s1, re-pinned here in review. This row was DELIBERATELY left
  // unflipped when s4 was written — /new had its own renderer and it never
  // called launchAuthority(). s1 changed exactly that: renderNewLaunch now
  // takes launchAuthority()'s band through newLaunchOffer, which emits
  // #new-launch-btn only on "grant". NOT fence-pinned: the launch band's read
  // accounting is not done (cch-w48-bl-fence-pins-for-the-other-eight-bands).
  { fn: "newLaunch", verb: "POST", route: "/v1/launch", elevated: true, predicate: "launchAuthority", fence: F_LAUNCH("renderNewLaunch", "newLaunchOffer"), auth_fn: A_USER_OR_PAT, context_fn: C_TEAM_ADMIN, note: "cch-w48-s1: newLaunchOffer emits #new-launch-btn only on \"grant\"; refuse omits it, unknown withholds it and renders the one exit. cch-w48-bl FENCE PIN: renderNewLaunch is the read (`newLaunchOffer(launchAuthority(), tpl)`) and newLaunchOffer is the decide — the classic D530 split, the answer threaded as a value into a pure helper. renderNewLaunch also binds the submit ONLY on offer.mode === \"grant\", so a refused principal has no form to submit" },
  { fn: "renderNewPricing", verb: "POST", route: "/v1/billing/checkout", elevated: true, predicate: "launchCheckoutAuthority", fence: F_LCO("renderNewPricing"), auth_fn: A_PTOWNER, context_fn: null, note: "cch-w36-s1: the /new plan grid draws its CTA only for an owner authority. cch-w48-bl FENCE PIN: renderNewPricing READS the band itself — when its caller passed no authority it fires one GET /v1/me and calls launchCheckoutAuthority(r.data), repainting only if the answer is \"blocked\" and only while the pricing screen is still mounted. Same decide as its sibling: launchPlanGridHtml owns the omit fork" },
  { fn: "newVercelDeploy", verb: "POST", route: "/v1/barkparks/:*/vercel-deploy", elevated: true, predicate: NEW_WRITE_BAND, fence: F_NEWWRITE(["newReadyHtml", "newVercelDeploy"], "adminWriteControlHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-r16-w11: FENCED, and the row leaves the UNPREDICATED list on that fence and not on a re-worded note. newReadyHtml reads the band ONCE per paint through newWriteAuthority() (launchAuthority() narrowed to adminWriteControlHtml\'s three-valued vocabulary) and threads it into vercelClaimHtml -> vercelClaimInnerHtml, whose deploy/re-mint arm is drawn by adminWriteControlHtml(…, \"vercel\") — the refusal arm DROPS liveAttrs, so #new-vercel-claim and its mount hook are absent for a member. READ TWICE: newVercelDeploy re-asks for the in-place swap it paints after a successful POST, so a claim area repainted post-deploy cannot come back live under a band that has since moved. THE THEATER\'S OWN /v1/me: the resume path never loaded one, so newStartProgress kicks newAskTheaterAuthority (latched with the launch step\'s ask) and the answer repaints the mounted step. NOT OBSERVABLE FROM THE CORPUS (member-authority-sweep BLIND SPOT B6): the control renders only when GET /v1/barkparks/:id/bootstrap answers a vercel envelope and THAT read is itself require_team_admin, so no actor paints it; its bytes are pinned both ways in __app.test.mjs instead" },
  { fn: "newCreateRepo", verb: "POST", route: "/v1/github/repos", elevated: true, predicate: NEW_WRITE_BAND, fence: F_NEWWRITE("newReadyHtml", "adminWriteControlHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-r16-w11: FENCED, and the row leaves the UNPREDICATED list on that fence and not on a re-worded note. newReadyHtml reads the band once and threads it into newGithubHtml, whose Create-GitHub-repo control is drawn by adminWriteControlHtml(…, \"wizard\") — the refusal arm drops #new-gh-create, and the repo-name field beside it is disabled in the same arm. MEASURED BOTH WAYS in the rendered bytes: theater-ready-github paints 1, theater-ready-github-member paints 0 (member-authority-sweep WATCHED row #new-gh-create)" },
  { fn: "newSubmitSiteUrl", verb: "POST", route: "/v1/barkparks/:*/site-url", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "team-scoped member action" },
  { fn: "newRenderFailed", verb: "POST", route: "/v1/barkparks/:*/retry", elevated: true, predicate: NEW_WRITE_BAND, fence: F_NEWWRITE("newRenderFailed", "adminWriteControlHtml"), auth_fn: A_TADMIN, context_fn: null, note: "cch-r16-w11: FENCED, and the row leaves the UNPREDICATED list on that fence and not on a re-worded note. THE THIRD offer site of the verb #12996 fenced twice (instanceTimelineHtml\'s [data-tl-retry] and verifyNoteHtml\'s [data-vf-reprovision]) — on the launch wizard\'s own failure screen, which that PR never entered. newRenderFailed reads newWriteAuthority() once and draws Retry setup through adminWriteControlHtml(…, \"wizard-block\"); the refusal arm drops #new-retry, and the click wiring below it is guarded on the hook so a refused principal has nothing bound. MEASURED BOTH WAYS: theater-failed paints 1, theater-failed-member paints 0 (member-authority-sweep WATCHED row #new-retry)" },

  // ── team membership — every write behind assignableRoles(ctx.role)
  { fn: "submitInvite", verb: "POST", route: "/v1/teams/:*/invitations", elevated: true, predicate: "assignableRoles", auth_fn: H_TEAM_ROLE, context_fn: null, note: "canManage = assignableRoles(ctx.role).length > 0" },
  { fn: "openRoleModal", verb: "PATCH", route: "/v1/teams/:*/members/:*", elevated: true, predicate: "canChangeMemberRole", auth_fn: H_TEAM_ROLE, context_fn: C_MEMBER_ROLE, note: "RANK-RELATIVE below the router — the same admin is refused on a peer and allowed on a member. RE-PINNED off assignableRoles by the (2k) arm below: the crown (cch-w42-s3) shipped canChangeMemberRole(actorRole, targetRole, isSelf), which mirrors update_member_role_as/4 including its self? bypass and its ABSENT owner escape hatch. The old pin named the tier question, arity 1 over the ACTOR, in front of a relation — and every other arm in this file scored that PREDICATED" },
  { fn: "runEraseTeam", verb: "DELETE", route: "/v1/teams/:*", elevated: true, predicate: "teamDangerZoneHtml", auth_fn: H_TEAM_ROLE_OWNER, context_fn: "Erasure.delete_team/2", note: "TEAM ERASURE. The OWNER rung of with_team_role — the only route on it — so the affordance is owner-only client-side too: teamDangerZoneHtml returns \"\" for any ctx.role but \"owner\", and membersContext's fail-closed floor means an unresolved authority renders nothing rather than a destroy button. The SECOND refusal (409 instances_present) is deliberately NOT a client predicate: the count is the server's, measured under a lock, and a console that hid the button on a stale cache would hide it from an owner who had just decommissioned" },
  { fn: "runEraseAccount", verb: "DELETE", route: "/v1/account", elevated: false, predicate: null, auth_fn: A_USER, context_fn: "Erasure.delete_user/2", note: "ACCOUNT ERASURE, self-scope — the session IS the authority, exactly like its /v1/account siblings, so there is no role band to mirror and an unconditional affordance is the honest one. What the route adds on top is REAUTHENTICATION (the account password, in the confirm modal's body slot), which is an identity proof, not an authority tier: a member and an owner pass or fail it identically" },
  { fn: "runRemoveMember", verb: "DELETE", route: "/v1/teams/:*/members/:*", elevated: true, predicate: "canRemoveMember", auth_fn: H_TEAM_ROLE, context_fn: C_MEMBER_REMOVE, note: "RANK-RELATIVE below the router, with an owner escape hatch the PATCH path lacks. RE-PINNED off assignableRoles by the (2k) arm below: canRemoveMember(actorRole, targetRole, isSelf) mirrors remove_member_as/3, hatch included. A SEPARATE predicate from the PATCH row on purpose — the two laws disagree on owner-vs-owner, so one boolean cannot state both" },
  { fn: "confirmRevokeInvite", verb: "DELETE", route: "/v1/teams/:*/invitations/:*", elevated: true, predicate: "assignableRoles", auth_fn: H_TEAM_ROLE, context_fn: null, note: "same fence" },

  // ── device-link activation
  { fn: "activateInspect", verb: "POST", route: "/v1/auth/device/inspect", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope: inspect your own device code" },
  { fn: "submitActivateDecision", verb: "POST", route: "/v1/auth/device/approve|/v1/auth/device/deny", elevated: false, predicate: null, auth_fn: A_USER, context_fn: null, note: "self-scope; THE LITERAL-PREFIX TRAP — see ruling (b)" },
];

// ═══════════════════════════════════════════════════════════════════════════
// THE RESOLVERS — ruling (b). Every write whose path is not a pure
// literal/encodeURIComponent expression must be answered HERE, by its exact
// source expression, or the census exits 2 rather than guessing.
//
// Keying on the expression TEXT (not just the function) is deliberate: change
// what a helper is called with and the resolution is no longer proven, so the
// census makes you re-state it instead of inheriting a stale answer.
// ═══════════════════════════════════════════════════════════════════════════

const RESOLVERS = [
  { fn: "submitAuth", verb: "POST", expr: "path", route: "/v1/auth/login|/v1/auth/register", why: "authMode === 'login' ? '/v1/auth/login' : '/v1/auth/register'" },
  { fn: "newSubmitAuth", verb: "POST", expr: "path", route: "/v1/auth/login|/v1/auth/register", why: "newAuthMode branch, same two routes" },
  { fn: "fleetRolloutAction", verb: "POST", expr: "path", route: "/v1/operator/autoupdate/halt|/v1/operator/autoupdate/resume", why: "OPERATOR_AUTOUPDATE + (verb === 'halt' ? '/halt' : '/resume')" },
  { fn: "operatorConfirmBrake", verb: "POST", expr: 'OPERATOR_AUTOUPDATE + "/halt"', route: "/v1/operator/autoupdate/halt", why: "OPERATOR_AUTOUPDATE = '/v1/operator/autoupdate'" },
  { fn: "operatorConfirmDigestSend", verb: "POST", expr: "OPERATOR_DIGEST_SEND", route: "/v1/operator/digest/send", why: "OPERATOR_DIGEST_SEND = '/v1/operator/digest/send' — the operator send-now write (gr-backlog-operator-digest-send). A bare const, so it only needs a row because the census resolves LITERAL paths: it is the console's only write that mails strangers, and an unresolved site here would have hidden exactly the class the two autoupdate rows above exist for" },
  { fn: "sendWebhookTest", verb: "POST", expr: 'whPath(bp, "/" + encodeURIComponent(wh.id) + "/test-send", ds)', route: "/v1/barkparks/:*/api/webhooks/:*/test-send", why: "whPath/3 → /v1/barkparks/<id>/api/webhooks<suffix>?dataset=" },
  { fn: "toggleWebhook", verb: "PUT", expr: 'whPath(bp, "/" + encodeURIComponent(wh.id), ds)', route: "/v1/barkparks/:*/api/webhooks/:*", why: "whPath/3" },
  { fn: "rotateWebhook", verb: "POST", expr: 'whPath(bp, "/" + encodeURIComponent(wh.id) + "/rotate", ds)', route: "/v1/barkparks/:*/api/webhooks/:*/rotate", why: "whPath/3" },
  { fn: "submitEditWebhook", verb: "PUT", expr: 'whPath(bp, "/" + encodeURIComponent(wh.id), ds)', route: "/v1/barkparks/:*/api/webhooks/:*", why: "whPath/3" },
  { fn: "submitCreateWebhook", verb: "POST", expr: 'whPath(bp, "", ds)', route: "/v1/barkparks/:*/api/webhooks", why: "whPath/3 with an empty suffix" },
  { fn: "deleteWebhook", verb: "DELETE", expr: 'whPath(bp, "/" + encodeURIComponent(wh.id), ds)', route: "/v1/barkparks/:*/api/webhooks/:*", why: "whPath/3" },
  { fn: "replayDelivery", verb: "POST", expr: 'whPath(bp, "/" + encodeURIComponent(wh.id) + "/deliveries/" + encodeURIComponent(eventId) + "/replay", ds)', route: "/v1/barkparks/:*/api/webhooks/:*/deliveries/:*/replay", why: "whPath/3" },
  { fn: "runPromote", verb: "POST", expr: "promotePath(site.id, d.id)", route: "/v1/sites/:*/deployments/:*/promote", why: "promotePath/2, both ids encodeURIComponent'd" },
  { fn: "runCancel", verb: "POST", expr: "cancelPath(site.id, d.id)", route: "/v1/sites/:*/deployments/:*/cancel", why: "cancelPath/2, both ids encodeURIComponent'd (task-4187bcf6d0424cfc)" },
  { fn: "runSiteRollback", verb: "POST", expr: "siteRollbackPath(site.id)", route: "/v1/sites/:*/rollback", why: "siteRollbackPath/1" },
  // THE TRAP. A literal PREFIX with a variable last segment. A naive extractor
  // accepts it and mis-routes to "/v1/auth/device/" — a route that does not
  // exist. It is resolved here, by name, rather than silently believed.
  { fn: "submitActivateDecision", verb: "POST", expr: '"/v1/auth/device/" + decision', route: "/v1/auth/device/approve|/v1/auth/device/deny", why: "decision is 'approve' | 'deny' — both routes exist: grep -n 'post \"/v1/auth/device/' router.ex" },
];

// ═══════════════════════════════════════════════════════════════════════════
// THE INLINE-COND OVERLAY (charter D421) — MOVED, NOT DELETED (cch-w50-bl).
// The routes, the SIX-not-seven ruling, the excluded local-binding site and the
// never-pin-a-line-number ruling now live in __route_fence.mjs, imported at the
// top of this file and imported by member-authority-sweep.mjs too. The overlay
// is half of the route -> fence answer, and the answer is one table or it is
// two tables that disagree. (2f) below still checks it against router.ex, and
// (2n) checks the shared table against the PIN.
// ═══════════════════════════════════════════════════════════════════════════

// KEY ON THE TWO PRECISE FORMS, NEVER THE BARE STRING. `grep -n 'team_admin?'
// router.ex` returns MORE hits than the eight refusal-form sites and the one
// excluded local binding — the rest are DECOYS that are not call sites of this
// predicate at all. Re-derive them, do not trust a numeral: run that grep and
// you will find, among others,
//
//   · a DOC-COMMENT in the env-var route's `@doc`-style header, reading
//     "… Write-gated to owner/admin (Accounts.team_admin?/2)." — prose, not code
//   · `admin: Authz.team_admin?(user, team)` — a DIFFERENT MODULE's function,
//     inside a payload map, not a refusal
//
// (Their line numbers are deliberately not recorded here. This file writes down
// no line numbers at all — see the header — and two decoy numerals would be the
// first to rot, in a comment nothing can red.) A resolver keying on the bare
// string mis-splits by TWO: it reports eight refusals against six recorded
// routes and reds on prose. The two regexes below are exactly the forms check
// (2f) already counted, so deriving the lines changes nothing it tests.
const REFUSAL_FORM = /Accounts\.team_admin\?\(conn\.assigns\.current_user, conn\.assigns\.current_team\)/;
const LOCAL_FORM = /admin\?\s*=\s*Accounts\.team_admin\?\(user, team\)/;

// One entry PER OCCURRENCE (a line carrying the form twice yields it twice), so
// the derived array's LENGTH is exactly the occurrence count check (2f) tests —
// deriving the lines must not quietly change what the check counts.
// THE LABEL IS DERIVED FROM THE SITE, NOT FROM ITS INDEX (cchi-w47-bl).
// enclosingAnchor() walks back from a derived line to the nearest route macro
// (`get|post|put|patch|delete "/path"`) or `def`/`defp` head. overlayLabel()
// names the INLINE_COND_ROUTES row that anchor belongs to: a route macro by its
// normalised route key against the row's `VERB /route` parts, a def/defp by the
// row's `(name/arity)` gloss. No match returns null and the print says so with
// the encloser's own text. This is a label lookup, never a check — it adds no
// comparison, no exit path, and on the clean tree it names exactly what the
// old positional pairing named.
const ROUTE_MACRO = /^\s*(get|post|put|patch|delete)\s+"([^"]+)"/;
const DEF_HEAD = /^\s*defp?\s+([a-z_][A-Za-z0-9_]*[?!]?)/;
function enclosingAnchor(sourceLines, line) {
  for (let i = line - 1; i >= 0; i--) {
    const text = sourceLines[i];
    let m = ROUTE_MACRO.exec(text);
    if (m) return { line: i + 1, text: text.trim(), key: routeKey(m[1], m[2]) };
    m = DEF_HEAD.exec(text);
    if (m) return { line: i + 1, text: text.trim(), fn: m[1] };
  }
  return null;
}
const overlayRowKeys = (row) =>
  row
    .replace(/\s*\([^)]*\)\s*$/, "")
    .split("+")
    .map((part) => /^([A-Z]+)\s+(\/\S*)$/.exec(part.trim()))
    .filter(Boolean)
    .map((m) => routeKey(m[1], m[2]));
function overlayLabel(anchor) {
  if (!anchor) return null;
  const hit = anchor.fn
    ? (row) => new RegExp("\\(" + anchor.fn.replace(/[?!]/g, "\\$&") + "/\\d+\\)\\s*$").test(row)
    : (row) => overlayRowKeys(row).includes(anchor.key);
  return INLINE_COND_ROUTES.find(hit) ?? null;
}
// One printed row per derived site: its line, then the derived label — or,
// when the encloser names no recorded row, the encloser's own text.
function overlaySiteRow(sourceLines, l, indent) {
  const anchor = enclosingAnchor(sourceLines, l);
  const label = overlayLabel(anchor);
  return `${indent}router.ex:${pad(String(l), 8)}` + (label ??
    (anchor
      ? `UNLABELED — enclosed by \`${anchor.text}\` at router.ex:${anchor.line}, which names no recorded overlay route`
      : "UNLABELED — no enclosing route macro or def/defp above it"));
}

function siteLines(source, re) {
  const g = new RegExp(re.source, "g");
  const out = [];
  source.split("\n").forEach((text, i) => {
    const n = (text.match(g) || []).length;
    for (let k = 0; k < n; k++) out.push(i + 1);
  });
  return out;
}

// ═══════════════════════════════════════════════════════════════════════════
// THE EXTRACTOR
// ═══════════════════════════════════════════════════════════════════════════

// function index: name -> [start,end) by brace matching, string/comment aware.
function indexFunctions(s) {
  const out = [];
  const re = /\bfunction\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*\(/g;
  let m;
  while ((m = re.exec(s))) {
    const open = s.indexOf("{", re.lastIndex);
    if (open < 0) continue;
    let depth = 0, i = open, inS = null, esc = false;
    for (; i < s.length; i++) {
      const c = s[i];
      if (inS) {
        if (esc) { esc = false; continue; }
        if (c === "\\") { esc = true; continue; }
        if (c === inS) inS = null;
        continue;
      }
      if (c === '"' || c === "'" || c === "`") { inS = c; continue; }
      if (c === "/" && s[i + 1] === "/") { i = s.indexOf("\n", i); if (i < 0) break; continue; }
      if (c === "/" && s[i + 1] === "*") { i = s.indexOf("*/", i) + 1; continue; }
      if (c === "{") depth++;
      else if (c === "}") { depth--; if (depth === 0) { i++; break; } }
    }
    out.push({ name: m[1], start: m.index, end: i });
  }
  return out;
}

const fns = indexFunctions(src);
const innermost = (pos) => {
  let best = null;
  for (const f of fns) if (f.start <= pos && pos < f.end) if (!best || f.start > best.start) best = f;
  return best;
};
const lineOf = (i) => src.slice(0, i).split("\n").length;

// Comments and string bodies blanked, LENGTH PRESERVED, so every offset still
// maps to the same line in `src`. Blanking matters twice over: this file's own
// prose says "instanceAdminAuthority()" in half a dozen comments, and counting
// those as call sites would invent read sites that do not exist. Module-level
// because arms (2i) and (2o) both need it and two copies could drift.
const codeMask = (s) => {
  const out = s.split("");
  let inS = null, esc = false;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (inS) {
      if (esc) { esc = false; continue; }
      if (c === "\\") { esc = true; continue; }
      if (c === inS) inS = null;
      continue;
    }
    if (c === '"' || c === "'" || c === "`") { inS = c; continue; }
    if (c === "/" && s[i + 1] === "/") {
      const nl = s.indexOf("\n", i);
      const end = nl < 0 ? s.length : nl;
      for (let k = i; k < end; k++) out[k] = " ";
      i = end;
      continue;
    }
    if (c === "/" && s[i + 1] === "*") {
      const close = s.indexOf("*/", i + 2);
      const end = close < 0 ? s.length : close + 2;
      for (let k = i; k < end; k++) if (out[k] !== "\n") out[k] = " ";
      i = end - 1;
      continue;
    }
  }
  return out.join("");
};

// Read the FIRST argument expression after `api("VERB",` — up to the top-level
// comma (or the closing paren for a one-argument call), tracking nesting and
// string state so a comma inside `f(a, b)` or inside a literal cannot end it.
function readPathArg(s, from) {
  let depth = 0, inS = null, esc = false;
  for (let i = from; i < s.length; i++) {
    const c = s[i];
    if (inS) {
      if (esc) { esc = false; continue; }
      if (c === "\\") { esc = true; continue; }
      if (c === inS) inS = null;
      continue;
    }
    if (c === '"' || c === "'" || c === "`") { inS = c; continue; }
    if (c === "(" || c === "[" || c === "{") { depth++; continue; }
    if (c === ")" || c === "]" || c === "}") {
      if (depth === 0) return s.slice(from, i);
      depth--;
      continue;
    }
    if (c === "," && depth === 0) return s.slice(from, i);
  }
  return null;
}

// Split a `+`-joined expression at top level, then normalise whitespace.
function splitTerms(expr) {
  const terms = [];
  let depth = 0, inS = null, esc = false, start = 0;
  for (let i = 0; i < expr.length; i++) {
    const c = expr[i];
    if (inS) {
      if (esc) { esc = false; continue; }
      if (c === "\\") { esc = true; continue; }
      if (c === inS) inS = null;
      continue;
    }
    if (c === '"' || c === "'" || c === "`") { inS = c; continue; }
    if (c === "(" || c === "[" || c === "{") { depth++; continue; }
    if (c === ")" || c === "]" || c === "}") { depth--; continue; }
    if (c === "+" && depth === 0) { terms.push(expr.slice(start, i)); start = i + 1; }
  }
  terms.push(expr.slice(start));
  return terms.map((t) => t.trim()).filter((t) => t.length);
}

const squash = (s) => s.replace(/\s+/g, " ").trim();

// Resolve a path expression to a route, or return null to force a RESOLVERS
// answer. ACCEPTS ONLY string literals and encodeURIComponent(...) — see (b).
function resolveLiteral(expr) {
  const terms = splitTerms(expr);
  let route = "";
  for (const t of terms) {
    const lit = t.match(/^"([^"]*)"$/) || t.match(/^'([^']*)'$/);
    if (lit) { route += lit[1]; continue; }
    if (/^encodeURIComponent\s*\(/.test(t)) { route += ":*"; continue; }
    return null;
  }
  const q = route.indexOf("?");
  return q === -1 ? route : route.slice(0, q);
}

const sites = [];
const unresolved = [];
{
  const re = /\bapi\(\s*"(POST|PUT|PATCH|DELETE)"\s*,\s*/g;
  let m;
  while ((m = re.exec(src))) {
    const verb = m[1];
    const f = innermost(m.index);
    const fn = f ? f.name : "<top>";
    const line = lineOf(m.index);
    const raw = readPathArg(src, m.index + m[0].length);
    if (raw === null) { unresolved.push({ line, fn, verb, expr: "<unparseable>" }); continue; }
    const expr = squash(raw);
    let route = resolveLiteral(expr);
    let via = "literal";
    if (route === null) {
      const r = RESOLVERS.find((x) => x.fn === fn && x.verb === verb && squash(x.expr) === expr);
      if (!r) { unresolved.push({ line, fn, verb, expr }); continue; }
      route = r.route;
      via = "resolver";
    }
    sites.push({ line, fn, verb, route, expr, via });
  }
}

const keyOf = (r) => `${r.fn}|${r.verb} ${r.route}`;

// ═══════════════════════════════════════════════════════════════════════════
// THE REPORT
// ═══════════════════════════════════════════════════════════════════════════

const pinByKey = new Map(PIN.map((r) => [keyOf(r), r]));
const seenByKey = new Map();
for (const s of sites) if (!seenByKey.has(keyOf(s))) seenByKey.set(keyOf(s), s);

// The rule check (2d-ii) enforces, named here because THE FIXTURE CONTROL below
// must exercise the very same function the live check runs. A control that
// re-implements the rule it is proving has proven its own copy and nothing else.
//
// `!r.predicate`, NOT `r.predicate === null` — and that change is the whole of
// cch-bl-2d-ii-identical-predicate's clause. The `=== null` spelling made this
// rule disagree with the definition of "unpredicated" every other arm in this
// file uses: `isUnboundElevated` just below tests `!r.predicate`, and so does
// the classification summary's `pinnedUnpredicated`. A pair pinned
// `predicate: ""` on both rows was therefore BOTH UNPREDICATED to the ratchet
// and to the report, and PREDICATED to (2d-ii) — a flattening that the rule's
// own sentence ("the pair may not go BOTH unpredicated") forbids and its code
// could not see. One definition now, shared.
//
// THIS IS NOT A BAN ON THE PAIR SHARING A PREDICATE NAME. See THE RULING at
// (2d) below: two rows carrying the SAME non-empty predicate is the shape the
// fix this census exists to motivate produces, and it passes here on purpose.
const verdictContrastLost = (pair) => pair.length > 1 && pair.every((r) => !r.predicate);

// THE RATCHET'S RULE, named here for the same reason: the fixture control below
// and the live arm (2j) far down this file both call THIS function. A control
// that re-implements the rule it is proving has proven its own copy.
//
// `!r.predicate` rather than `r.predicate === null` on purpose — it is the
// identical test the classification summary uses for its UNPREDICATED count, and
// arm (2j) asserts the two agree. A row pinned `predicate: ""` must not be
// unpredicated to one and predicated to the other.
const isUnboundElevated = (r) => r.elevated === true && !r.predicate;

// Given a pin and a CEILING (a list of keys), split the pin three ways. `novel`
// is the only failing outcome; `healed` is the ceiling LOWERING, which is always
// green, and is what stops this arm becoming a guard that stays green only while
// the disease stays untreated (charter D452).
const ratchetVerdict = (pinRows, ceilingKeys) => {
  const ceiling = new Set(ceilingKeys);
  const byKey = new Map(pinRows.map((r) => [keyOf(r), r]));
  const novel = pinRows.filter((r) => isUnboundElevated(r) && !ceiling.has(keyOf(r))).map(keyOf);
  const healed = [];
  const held = [];
  for (const k of ceiling) {
    const r = byKey.get(k);
    if (!r) healed.push({ key: k, why: "the pin row is GONE — the call site was deleted" });
    else if (!r.elevated) healed.push({ key: k, why: "re-pinned BELOW plain-member elevation" });
    else if (r.predicate) healed.push({ key: k, why: `now PREDICATED on ${r.predicate}` });
    else held.push(k);
  }
  return { novel, healed, held };
};

// ═══════════════════════════════════════════════════════════════════════════
// THE FIXTURE CONTROL (charter D452) — `--add-check` / `--remove-check`.
//
// WHY IT EXISTS. (2d) below proves the census can SEE the decisive pair. It has
// never proven the arm that actually GATES can lose. The gate is the ADD/REMOVE
// set diff at the bottom of this file, and until this block landed there was no
// fixture, no self-test and no mutant showing either arm fire. A gate never
// observed losing is a gate being trusted, not one that has been measured.
//
// WHY IT SHORT-CIRCUITS HERE — after `seenByKey`, before every check below. A
// fixture is not app.js, and the checks are statements ABOUT app.js: (2b)'s
// EXPECT's live totals are nonsense against four hundred bytes of fixture, and
// (2e)/(2f) read Elixir the fixture has nothing to do with. Measured before this
// block existed: handing a fixture to the bare census resolves cleanly through
// (2a) and then dies at (2d) with `submitProviderCred → MISSING` — a red that
// says nothing about the fixture. Everything above this line — the extractor,
// `resolveLiteral`, RESOLVERS, `keyOf`, `seenByKey` — is the REAL machinery,
// unmodified, so the fixture is measured by the instrument, not beside it.
//
// THE FIXTURES DECLARE THEIR OWN EXPECTATIONS. `@must-flag <ARM> <key>` and
// `@must-clear <ARM> <key>` directives are read out of the fixture's own source
// text, so what a fixture is FOR lives in the bytes it is made of instead of in
// a table here that can drift away from them. The observed set must EQUAL the
// declared must-flag set: a control that fires for a reason other than the one
// it claims is not a control, so an unexplained observation exits 2 exactly
// like a missing one. And every must-clear key must be REAL — present in both
// the fixture's derived sites and FIXTURE_PIN — because a negative control
// naming a key that does not exist is the vacuous green this epic removes.
//
// ONE MODE RUNS ONE ARM, so the two fixtures CROSS-CHECK: the add fixture under
// `--remove-check` and the remove fixture under `--add-check` must both exit 0.
// That 2x2 is what separates "the control can shout" from "the control can tell
// things apart" — a mode that ran every arm would fire on either fixture and the
// pair would prove nothing about which arm saw what. console-harness.yml runs
// all four cells for exactly that reason.
//
// VERDICT-COLLAPSE RIDES `--add-check`, and the asymmetry is deliberate, not an
// oversight. That arm is PIN-side: it needs a `@pin-override` to drive it, so it
// needs exactly one driving fixture, and the fixture that drives it can no
// longer be silent under any mode that evaluates it. Parking it on one flag
// keeps the 2x2 above intact. Its silent side is not lost — the remove fixture
// declares `@must-clear VERDICT-COLLAPSE`, evaluated in the cross cell.
// ═══════════════════════════════════════════════════════════════════════════

if (FIXTURE_MODE) {
  // A pin small enough to read in one glance. It is NOT the real PIN and never
  // shares a row with it: this block is proving the ARMS, and a control keyed to
  // the live population would go stale on every honest console change — the
  // failure mode of cch-w38-bl, whose control needed a real defect to stay
  // unfixed forever. `fixtureBareProvider`/`fixtureGatedProvider` mirror the
  // POST /v1/providers pair's SHAPE (one route, two call sites, opposite
  // verdicts) so the verdict-contrast arm has something to lose on.
  //
  // `elevated` is carried here ONLY because the RATCHET arm reads it; no other
  // arm does, so these six flags cannot change what ADD, REMOVE or
  // VERDICT-COLLAPSE observe. Two rows are deliberately elevated-and-unbound —
  // `fixtureBareProvider` and `fixtureDepartedWrite` — because a ceiling with
  // nothing under it cannot be lowered, and the ratchet fixture's HEALED row
  // needs a legacy entry to heal.
  const FIXTURE_PIN = [
    { fn: "fixtureSelfWrite", verb: "POST", route: "/v1/fixture/self", elevated: false, predicate: null },
    { fn: "fixtureTeamWrite", verb: "DELETE", route: "/v1/fixture/team/:*", elevated: true, predicate: "fixtureCanManage" },
    { fn: "fixtureBareProvider", verb: "POST", route: "/v1/fixture/providers", elevated: true, predicate: null },
    { fn: "fixtureGatedProvider", verb: "POST", route: "/v1/fixture/providers", elevated: true, predicate: "fixtureCanWrite" },
    { fn: "fixtureDepartedWrite", verb: "POST", route: "/v1/fixture/departed", elevated: true, predicate: null },
    { fn: "fixtureDepartedTeam", verb: "DELETE", route: "/v1/fixture/departed/:*", elevated: true, predicate: "fixtureCanManage" },
  ];
  const ARMS = ["ADD", "REMOVE", "VERDICT-COLLAPSE", "RATCHET"];
  const IN_SCOPE = FIXTURE_MODE === "--add-check" ? ["ADD", "VERDICT-COLLAPSE"]
    : FIXTURE_MODE === "--remove-check" ? ["REMOVE"]
    : ["RATCHET"];
  const inScope = (row) => IN_SCOPE.includes(row.split(" ")[0]);

  const dieFixture = (lines) => {
    console.error("");
    console.error("FAIL(2): the fixture control lost its footing — " + LABEL);
    for (const l of lines) console.error(l);
    console.error("");
    console.error("  This is NOT the census failing on the console. It is the control that proves the");
    console.error("  census can fail failing to behave as its own fixture declares. Fix the fixture or");
    console.error("  the arm, never the declaration alone.");
    refuse2("the fixture control lost its footing — " + LABEL);
  };

  // ── the declarations, read from the fixture's own bytes ───────────────────
  const flags = [];
  const clears = [];
  const overrides = [];
  // The fixture's own CEILING, declared in its own bytes exactly like everything
  // else about it. A fixture that declares none is making no ratchet claim and
  // the arm stays out of its way — that is how the add and remove fixtures come
  // back silent (exit 0) under `--ratchet-check`, by measurement rather than by
  // an exemption keyed to their filenames. A fixture that declares a ceiling and
  // then cannot make the arm fire still dies, through the ordinary
  // DECLARED-BUT-SILENT path below, so this is not a way to buy quiet.
  const ceilingDecls = [];
  for (const m of src.matchAll(/^[ \t]*\/\/[ \t]*@(must-flag|must-clear|pin-override|legacy)[ \t]+(.+?)[ \t]*$/gm)) {
    const [, kind, rest] = m;
    if (kind === "legacy") {
      ceilingDecls.push(rest.trim());
      continue;
    }
    if (kind === "pin-override") {
      // `""` is a THIRD spelling on purpose, not typo-tolerance. The pin's
      // falsy-but-not-null predicate is the flattening (2d-ii) could not see
      // before cch-bl-2d-ii-identical-predicate, so the fixture has to be able
      // to WRITE one: a mutant the fixture language cannot express is a mutant
      // nobody can prove the rule against.
      const om = rest.match(/^(.+?)[ \t]+predicate=(null|""|[A-Za-z_$][A-Za-z0-9_$]*)$/);
      if (!om) dieFixture(["  unparseable @pin-override: " + JSON.stringify(rest),
        '  shape: @pin-override <fn>|<VERB> <route> predicate=<name|null|"">']);
      overrides.push({ key: om[1].trim(), predicate: om[2] === "null" ? null : om[2] === '""' ? "" : om[2] });
      continue;
    }
    const am = rest.match(/^([A-Z-]+)[ \t]+(.+)$/);
    if (!am || !ARMS.includes(am[1])) {
      dieFixture(["  unparseable @" + kind + ": " + JSON.stringify(rest),
        "  shape: @" + kind + " <" + ARMS.join("|") + "> <key>"]);
    }
    (kind === "must-flag" ? flags : clears).push(am[1] + " " + am[2].trim());
  }

  // D442's shape, enforced rather than hoped for: a one-row fixture proves the
  // wiring and nothing about discrimination, so the floor is TWO of each.
  if (flags.length < 2 || clears.length < 2) {
    dieFixture([`  declares ${flags.length} @must-flag and ${clears.length} @must-clear row(s); the floor is 2 and 2.`,
      "  One must-flag row proves the mode is wired. It does not prove the arm discriminates —",
      "  for that the same run has to leave known-good rows alone (charter D442)."]);
  }

  // ── the observations, computed from the fixture, never from the declarations ─
  // Only the arms this mode runs. A cross cell (the add fixture under
  // `--remove-check`) therefore observes nothing and exits 0 — that silence IS
  // the discrimination proof, and it is only available because the arms are
  // separable here.
  const fixturePinByKey = new Map(FIXTURE_PIN.map((r) => [keyOf(r), r]));
  const observed = new Set();
  if (IN_SCOPE.includes("ADD")) {
    for (const k of seenByKey.keys()) if (!fixturePinByKey.has(k)) observed.add("ADD " + k);
  }
  if (IN_SCOPE.includes("REMOVE")) {
    for (const k of fixturePinByKey.keys()) if (!seenByKey.has(k)) observed.add("REMOVE " + k);
  }

  // The verdict arm, over a COPY of FIXTURE_PIN with the fixture's declared
  // `@pin-override`s applied — a pin-side property no source file can express,
  // so the fixture drives it as a mutant. Same rule the live (2d-ii) runs.
  const overridden = FIXTURE_PIN.map((r) => {
    const o = overrides.find((x) => x.key === keyOf(r));
    return o ? { ...r, predicate: o.predicate } : r;
  });
  for (const o of overrides) {
    if (!fixturePinByKey.has(o.key)) dieFixture(["  @pin-override names a key FIXTURE_PIN does not carry: " + o.key]);
  }
  const pairGroups = new Map();
  for (const r of overridden) {
    const rk = `${r.verb} ${r.route}`;
    if (!pairGroups.has(rk)) pairGroups.set(rk, []);
    pairGroups.get(rk).push(r);
  }
  if (IN_SCOPE.includes("VERDICT-COLLAPSE")) {
    for (const [rk, group] of pairGroups) if (verdictContrastLost(group)) observed.add("VERDICT-COLLAPSE " + rk);
  }

  // The RATCHET arm — PIN-side like VERDICT-COLLAPSE, and driven the same way:
  // `@pin-override` nulls a predicate, which is how a fixture manufactures "a
  // new elevated write shipped unbound" without a live defect to anchor to.
  let ratchetHealed = [];
  let ratchetHeld = [];
  if (IN_SCOPE.includes("RATCHET") && ceilingDecls.length) {
    for (const k of ceilingDecls) {
      if (!fixturePinByKey.has(k)) dieFixture(["  @legacy names a key FIXTURE_PIN does not carry: " + k]);
    }
    if (new Set(ceilingDecls).size !== ceilingDecls.length) {
      dieFixture(["  @legacy declares the same key twice — a ceiling with a duplicate row is a ceiling nobody read."]);
    }
    const v = ratchetVerdict(overridden, ceilingDecls);
    ratchetHealed = v.healed;
    ratchetHeld = v.held;
    for (const k of v.novel) observed.add("RATCHET " + k);
  }

  // ── every must-clear key must be REAL, or the negative control is theatre ──
  const unreal = [];
  for (const c of clears.filter(inScope)) {
    const [arm, ...restParts] = c.split(" ");
    const key = restParts.join(" ");
    if (arm === "VERDICT-COLLAPSE") {
      if (!pairGroups.has(key) || pairGroups.get(key).length < 2) unreal.push(`  ${c} — no multi-site FIXTURE_PIN group on that route`);
    } else if (arm === "RATCHET" && !ceilingDecls.length) {
      unreal.push(`  ${c} — the fixture declares no @legacy ceiling, so the RATCHET arm never ran`);
    } else if (!fixturePinByKey.has(key)) {
      unreal.push(`  ${c} — FIXTURE_PIN carries no such row, so nothing could have cleared`);
    } else if (!seenByKey.has(key)) {
      unreal.push(`  ${c} — the fixture has no such call site, so nothing was exercised`);
    }
  }
  if (unreal.length) {
    dieFixture(["  a @must-clear row names something that does not exist:", ...unreal,
      "  A negative control over an absent subject is green by construction."]);
  }

  // ── the verdict ───────────────────────────────────────────────────────────
  const scopedFlags = flags.filter(inScope);
  const scopedClears = clears.filter(inScope);
  const flagSet = new Set(scopedFlags);
  const missing = scopedFlags.filter((f) => !observed.has(f));
  const unexpected = [...observed].filter((o) => !flagSet.has(o));
  const firedClear = scopedClears.filter((c) => observed.has(c));

  console.log("fixture          :", LABEL);
  console.log("mode             :", FIXTURE_MODE, "· arms in scope:", IN_SCOPE.join(", "),
    "(pin: " + FIXTURE_PIN.length + " rows · fixture sites: " + sites.length + ")");
  if (IN_SCOPE.includes("RATCHET")) {
    if (ceilingDecls.length) {
      const novelHere = [...observed].filter((o) => o.startsWith("RATCHET ")).length;
      console.log("ratchet ceiling  : legacy " + ceilingDecls.length + " · still unbound " + ratchetHeld.length +
        " · healed " + ratchetHealed.length + " · NOVEL " + novelHere);
      for (const h of ratchetHealed) console.log("    HEALED  " + h.key + "  — " + h.why);
    } else {
      console.log("ratchet ceiling  : none declared (@legacy) — the RATCHET arm makes no claim on this fixture");
    }
  }
  console.log("");
  console.log("  declared must-flag :" + (scopedFlags.length ? "" : " (none in scope — this is a CROSS cell)"));
  for (const f of scopedFlags) console.log("    " + (observed.has(f) ? "FIRED   " : "SILENT  ") + f);
  console.log("  declared must-clear:" + (scopedClears.length ? "" : " (none in scope)"));
  for (const c of scopedClears) console.log("    " + (observed.has(c) ? "FIRED   " : "clear   ") + c);
  const outOfScope = [...flags, ...clears].filter((r) => !inScope(r));
  if (outOfScope.length) console.log("  out of scope here  : " + outOfScope.length + " row(s) — " + IN_SCOPE.join("/") + " only");

  if (missing.length || unexpected.length || firedClear.length) {
    dieFixture([
      ...missing.map((f) => "  DECLARED BUT SILENT   " + f + "  — the arm did not fire on a case built to make it fire"),
      ...firedClear.map((c) => "  FIRED BUT MUST CLEAR  " + c + "  — the arm fires on a known-good row; it does not discriminate"),
      ...unexpected.map((o) => "  FIRED UNDECLARED      " + o + "  — the control fired for a reason it does not claim"),
    ]);
  }

  console.log("");
  if (observed.size) {
    console.log(`OK(1): all ${scopedFlags.length} declared arm(s) fired and all ${scopedClears.length} known-good row(s) stayed clear.`);
    console.log("       Exiting 1 — the same code the live ADD/REMOVE arm uses when it loses. 2 is reserved");
    console.log("       for an instrument that lost its footing, and a control that borrowed it would be");
    console.log("       indistinguishable from a broken one.");
    process.exit(1);
  }
  console.log(`OK(0): no ${IN_SCOPE.join("/")} observation on this fixture, and none was declared.`);
  console.log("       This is a CROSS cell of the 2x2: the fixture built to fire the OTHER arm leaves");
  console.log("       this one silent. Without that silence, exit 1 on the matching cell would only show");
  console.log("       the control shouting, never that it can tell the two arms apart.");
  process.exit(0);
}

const rows = sites
  .map((s) => ({ ...s, pin: pinByKey.get(keyOf(s)) || null }))
  .sort((a, b) => a.line - b.line);

// Column pad that NEVER lets a long cell fuse into its neighbour — the
// operator-autoupdate route is 60 chars and used to run straight into its tier.
const pad = (s, n) => (s.length >= n ? s + " " : s + " ".repeat(n - s.length));

console.log("file             :", LABEL);
console.log("write call sites :", sites.length, "seen,", sites.length, "RESOLVED TO A ROUTE (" +
  sites.filter((s) => s.via === "resolver").length + " via RESOLVERS, " + unresolved.length + " unresolved)");
console.log("");
console.log("  " + pad("call site", 34) + pad("verb", 7) + pad("route", 58) + pad("tier", 12) + "predicate");
console.log("  " + "-".repeat(34 + 7 + 58 + 12 + 20));
for (const r of rows) {
  const p = r.pin;
  const tier = !p ? "UNPINNED" : p.elevated ? (p.predicate ? "ELEVATED" : "ELEVATED!") : "member";
  const pred = !p ? "—" : p.predicate || (p.elevated ? "NONE — a member can click it" : "—");
  console.log("  " + pad(`${LABEL}:${r.line}`, 34) + pad(r.verb, 7) + pad(r.route, 58) + pad(tier, 12) + pred);
}

const pinnedElevated = PIN.filter((r) => r.elevated);
const pinnedPredicated = pinnedElevated.filter((r) => r.predicate);
const pinnedUnpredicated = pinnedElevated.filter((r) => !r.predicate);

// Ruling (a)'s counterfactual, DERIVED rather than typed. The rows a builder
// would wrongly promote are exactly the ones this pin marks NOT elevated whose
// only guard above membership is the router's ability check (or the
// with_team_site ability tuple), plus the rows whose cap lives in
// Accounts.pat_abilities_allowed?/2 below the router. Both sets are read off
// the pin, so the counterfactual moves when the pin does.
const abilityGuard = (r) => /require_ability/.test(r.auth_fn || "") || /\{:ability,/.test(r.context_fn || "");
const patAbilityGuard = (r) => /pat_abilities_allowed/.test(r.context_fn || "");
const pinnedAbilityOnly = PIN.filter((r) => !r.elevated && abilityGuard(r));
const pinnedPatAbility = PIN.filter((r) => !r.elevated && patAbilityGuard(r));
const naiveAbilityElevated = pinnedElevated.length + pinnedAbilityOnly.length + pinnedPatAbility.length;
const liveByKey = (r) => seenByKey.get(keyOf(r));

console.log("");
console.log(`classification   : ${PIN.length} call sites · ${pinnedElevated.length} ELEVATED above plain member · ` +
  `${pinnedPredicated.length} PREDICATED · ${pinnedUnpredicated.length} UNPREDICATED`);
console.log("                   (require_ability is NOT elevated for the console — a session carries [\"root\"];");
console.log("                    counting it would give " + naiveAbilityElevated + ", not " + pinnedElevated.length + ". See ruling (a) at the top of this file.)");
console.log("");
console.log(`THE ${pinnedUnpredicated.length} UNPREDICATED ELEVATED WRITES — an affordance a plain member can see, click, and be refused for.`);
console.log("This census does NOT fix them. cch-w38-s1 (criterion 3) took the THREE this list was named for —");
console.log("retryInstance, removeInstance and updateInstance — so cch-w38-bl-three-elevated-verbs-still-unpredicated");
console.log("is FIXED and no longer the owner of what is left; the rows below are unowned and need a row of their own.");
console.log("The population SHRINKS by re-pinning as well as by fixing: cch-w48-s4 moved five rows out of this list");
console.log("because the console had already fenced them and only the pin still said otherwise. A row leaves this");
console.log("list on a FENCE, never on a tidier note.");
for (const r of pinnedUnpredicated) {
  const live = liveByKey(r);
  console.log(`  ${pad(`${LABEL}:${live ? live.line : "gone"}`, 34)}${pad(r.verb, 7)}${pad(r.route, 58)}${r.auth_fn || r.context_fn}`);
}

// A context_fn may name more than one function (the router's refusal ARM and
// the function that actually decides it are not always the same), joined with
// " + " — the same form `auth_fn` already uses. Only the module-qualified parts
// are checkable targets; the unqualified ones (`with_team_role(conn, …)`,
// `proxy_instance_webhook/2`) are router-local labels, as they were before.
const contextParts = (name) => name.split(" + ").map((s) => s.trim());
const withContext = PIN.filter((r) => r.context_fn && contextParts(r.context_fn).some((p) => MODULE_QUALIFIED.test(p)));
console.log("");
console.log("context_fn bindings — authority that lives BELOW the router, which no auth_fn can name:");
for (const r of withContext) {
  const live = liveByKey(r);
  console.log(`  ${pad(`${LABEL}:${live ? live.line : "gone"}`, 34)}${pad(r.verb + " " + r.route, 52)}${pad(r.auth_fn || "—", 26)}→ ${r.context_fn}`);
}

// The inline-cond overlay PRINTS BELOW, behind check (2f) — see the note there.
// ═══════════════════════════════════════════════════════════════════════════
// THE CHECKS. Ordered so the most fundamental failure is reported first: an
// instrument that lost its footing (2) must never be read as a clean diff (1).
// ═══════════════════════════════════════════════════════════════════════════

const die2 = (lines) => {
  console.error("");
  for (const l of lines) console.error(l);
  refuse2(String(lines[0] || "the census lost its footing").replace(/^FAIL\(2\):\s*/, ""));
};

// ═══════════════════════════════════════════════════════════════════════════
// (2m) THE POPULATION SPLIT — the unpredicated column is THREE populations
// ═══════════════════════════════════════════════════════════════════════════
//
// THE DEFECT THIS ARM CLOSES (cchi-w46-bl-elevated-writes-column-conflates-
// three-populations). Everything above prints ONE number for the unpredicated
// elevated writes, under a sentence that reads "an affordance a plain member
// can see, click, and be refused for". That sentence is true of SOME of them
// and unprovable for the rest, and the column could not tell you which:
//
//   PROVEN-REACHABLE   a member-actor scenario RENDERS the offer. The console
//                      is handing a plain member a write the server refuses.
//                      This is the disease. It is the only population the
//                      one-number column's sentence was ever true of.
//   PROVEN-OMITTED     the corpus renders the offer, NO member-actor scenario
//                      does, and a member-actor scenario painted the very
//                      mount it renders into. The member stood on that surface
//                      and the offer was not there.
//   UNOBSERVABLE       nothing renders it at all, or the only mounts that do
//                      are mounts no member actor ever paints. The corpus
//                      cannot speak, so NO guard over the row — present or
//                      absent — can be proven by rendering it.
//
// An instrument that adds those three together and prints the sum is telling a
// merge something it cannot support: it counts a proven-omitted affordance as
// one a member can click, and it counts an unobservable one as a measurement.
//
// HOW IT MEASURES: the RENDERED BYTES, through smoke.mjs's own shim — the same
// renderer member-authority-sweep.mjs boots, and the same nesting-aware control
// scanner, imported rather than re-implemented. A source-text scan cannot do
// this job: the console's fencing idiom is hide-or-don't-wire the element, so
// the string is in app.js either way (charter D505). Nothing here is typed from
// a transcript — every scenario in the committed corpus is booted on this run.
//
// WHAT IT DOES NOT CLAIM. PROVEN-OMITTED is ABSENCE IN THE MEMBER'S BYTES, never
// a fence. A member fixture differs from a privileged one in DATA as well as in
// actor, and an offer that only renders per-row is absent from an empty roster
// for a reason that has nothing to do with authority. So a row leaves the
// unpredicated list on a FENCE, exactly as the block above says — never on this
// arm's verdict. This arm classifies; it does not absolve.
// The corpus-wide control floor. DERIVED by running this sweep and reading the
// number it PRINTED, then set well under it: the threat is a corpus that stopped
// painting, not one that grew. Every scenario's every mount contributes, so this
// is not a per-screen expectation and grows monotonically with the corpus.
const CONTROL_FLOOR = 1000;

const OFFERS = [
  // cch-r17-w12 REMOVED the submitProviderCred row that sat here. This list is a
  // PREDICATE OVER THE PIN — one entry per unpredicated row, both directions
  // checked — so a row that leaves the unpredicated population must leave this
  // list in the same commit or the arm reds as an offer spec for a row nobody
  // classifies. Its offer site did not disappear; it is FENCED, and #cred-submit
  // is now measured in the rendered bytes by smoke.mjs on BOTH bands
  // (providers-member refuses, providers-connected offers).
  {
    key: "submitAgentKey|POST /v1/barkparks/:*/agent-key",
    data: "data-agent-key-send",
    what: "supportRowHtml's Deliver-key button, one per LIVE support row",
  },
  // cch-r16-w11 REMOVED the three launch-wizard rows that sat here
  // (newVercelDeploy / newCreateRepo / newRenderFailed). This list is a
  // PREDICATE OVER THE PIN — one entry per unpredicated row, both directions
  // checked — so a row that leaves the unpredicated population must leave this
  // list in the same commit or the arm reds as an offer spec for a row nobody
  // classifies. Their offer sites did not disappear; they are FENCED, and the
  // three ids (#new-vercel-claim, #new-gh-create, #new-retry) are now measured
  // by member-authority-sweep.mjs's WATCHED arm and by __app.test.mjs instead.
];

// THE OFFER SET IS A PREDICATE OVER THE PIN, NOT A LIST BESIDE IT. A new
// unpredicated row with no offer spec would otherwise be silently classified by
// nobody and quietly drop out of the three counts — the same conflation one
// level down. Both directions red.
{
  const want = new Set(pinnedUnpredicated.map(keyOf));
  const have = new Set(OFFERS.map((o) => o.key));
  const missing = [...want].filter((k) => !have.has(k));
  const extra = [...have].filter((k) => !want.has(k));
  if (missing.length || extra.length) {
    die2([
      "FAIL(2m): the offer specs and the UNPREDICATED population do not describe the same rows.",
      ...missing.map((k) => `  NO OFFER SPEC  ${k}` +
        " — it is pinned unpredicated and this arm cannot say which population it is in."),
      ...extra.map((k) => `  ORPHAN SPEC    ${k}` +
        " — no unpredicated PIN row carries this key; the row was fixed or re-keyed and the spec did not follow."),
      "",
      "  Add or delete the spec in the same commit that moves the row. An offer spec names the",
      "  SELECTOR the console draws, so it is checkable against the shipped file; a stale one is not.",
    ]);
  }
}

// THE CONTROL, and it is load-bearing. Three of the five verdicts below are
// ZEROES, and an absence read off a broken instrument looks exactly like an
// absence read off a working one. So the same sweep, on the same run, probes a
// control that MUST be found — a plain member-reachable button drawn on a
// member-actor screen. If it comes back zero, or comes back with no member-actor
// render, the sweep did not see and every zero above it is manufactured.
const CONTROL_PROBE = {
  key: "CONTROL|#site-new-btn",
  id: "site-new-btn",
  what: "openCreateSiteModal's + New site — pinned MEMBER in this census, and drawn on a member-actor instance screen",
};

// THE FILING'S FIVE, RE-DERIVED BY SELECTOR. The row that ordered this arm named
// five ids as its unobservable population and pinned each to an app.js LINE. The
// lines rotted (D41) and two of the five are not unpredicated rows at all any
// more, so re-deriving the CLAIM means asking the corpus about the SELECTORS and
// letting the answer land where it lands. Each name is checked against the
// shipped file below, so a rotted id reds instead of answering "zero" forever.
const FILING_FIVE = [
  { key: "FILING|#github-disconnect", id: "github-disconnect" },
  { key: "FILING|#github-connect-go", id: "github-connect-go" },
  { key: "FILING|#github-disconnect-site", id: "github-disconnect-site" },
  { key: "FILING|#new-vercel-claim", id: "new-vercel-claim" },
  { key: "FILING|#new-gh-create", id: "new-gh-create" },
];
{
  const rotted = FILING_FIVE.filter((f) => src.indexOf('id="' + f.id + '"') === -1);
  if (rotted.length) {
    die2([
      "FAIL(2m): a selector this arm reports a ZERO for is no longer authored in the console.",
      ...rotted.map((f) => `  #${f.id}`),
      "",
      "  A zero-render verdict over a selector the file does not draw is vacuously true and says",
      "  NOTHING about the affordance. Re-derive the id from the shipped file, or delete the entry.",
    ]);
  }
}

const PROBES = [...OFFERS, CONTROL_PROBE, ...FILING_FIVE];
const probeMatches = (c, p) => {
  if (p.id && c.id !== p.id) return false;
  if (p.data && !c.data.includes(p.data)) return false;
  if (p.withoutData && c.data.includes(p.withoutData)) return false;
  return true;
};

// The actor axis is DERIVED, never typed: a scenario is a member-actor scenario
// when its own GET /v1/me answers role === "member". Same derivation
// member-authority-sweep.mjs uses, and for the same reason — a typed actor list
// dates the moment the corpus grows.
const meRole = (name) => {
  try {
    const r = route(name, "GET", "/v1/me", {});
    return r && r.body ? r.body.role || null : null;
  } catch (e) {
    return null;
  }
};

const renderHits = new Map(PROBES.map((p) => [p.key, []]));
const paintedMounts = new Map();
const bootFailures = [];
let controlsScanned = 0;
for (const name of SCENARIO_NAMES) {
  let boot;
  try {
    boot = bootScenario(name, {});
    await flush();
  } catch (e) {
    bootFailures.push(`  ${name} — ${e && e.message ? e.message : e}`);
    continue;
  }
  const painted = new Set();
  for (const [mountId, el] of boot.registry) {
    const html = el && typeof el.innerHTML === "string" ? el.innerHTML : "";
    if (!html) continue;
    painted.add(mountId);
    const { controls } = scanControls(html);
    controlsScanned += controls.length;
    for (const c of controls) {
      for (const p of PROBES) {
        if (probeMatches(c, p)) renderHits.get(p.key).push({ scenario: name, mount: mountId });
      }
    }
  }
  paintedMounts.set(name, painted);
}

const memberScenarios = SCENARIO_NAMES.filter((n) => meRole(n) === "member");
const memberMounts = new Set();
for (const n of memberScenarios) for (const m of paintedMounts.get(n) || []) memberMounts.add(m);

// (2m-i) THE SWEEP'S OWN FOOTING. Every one of these makes a zero MEAN something.
{
  const broken = [];
  if (bootFailures.length) {
    broken.push("  " + bootFailures.length + " scenario(s) failed to boot — a scenario that never rendered",
      "  cannot be counted as one that did not render the offer:", ...bootFailures);
  }
  if (!memberScenarios.length) {
    broken.push("  ZERO member-actor scenarios in the corpus. Without one, PROVEN-REACHABLE and",
      "  PROVEN-OMITTED are both unreachable verdicts and every row would classify UNOBSERVABLE",
      "  by construction — a uniform verdict, which is the signature of a broken instrument.");
  }
  if (controlsScanned < CONTROL_FLOOR) {
    broken.push(`  only ${controlsScanned} control(s) scanned across the whole corpus, under the floor of ` +
      `${CONTROL_FLOOR}. A corpus that painted almost nothing answers "absent" to everything.`);
  }
  const ctrl = renderHits.get(CONTROL_PROBE.key);
  const ctrlMember = ctrl.filter((h) => meRole(h.scenario) === "member");
  if (!ctrl.length) {
    broken.push("  the CONTROL probe #" + CONTROL_PROBE.id + " was found in ZERO scenarios. It is drawn by a",
      "  pinned member-tier writer on a screen this corpus renders, so a zero here is the SWEEP",
      "  failing to see — and every zero it reports is then manufactured, not measured.");
  } else if (!ctrlMember.length) {
    broken.push("  the CONTROL probe #" + CONTROL_PROBE.id + " renders in " + ctrl.length + " scenario(s) but in no",
      "  MEMBER-actor one. The member arm of this sweep is then unexercised, so \"no member-actor",
      "  scenario renders it\" is a sentence this run cannot earn about anything.");
  }
  if (broken.length) {
    die2(["FAIL(2m): the rendered-bytes sweep cannot support a verdict.", "", ...broken]);
  }
}

// (2m-ii) THE SPLIT.
const populations = OFFERS.map((o) => {
  const hits = renderHits.get(o.key);
  const memberHits = hits.filter((h) => meRole(h.scenario) === "member");
  const onMemberMount = hits.filter((h) => memberMounts.has(h.mount));
  const scenarios = [...new Set(hits.map((h) => h.scenario))];
  const mounts = [...new Set(hits.map((h) => h.mount))];
  let population, why;
  if (memberHits.length) {
    population = "PROVEN-REACHABLE";
    why = "rendered to a plain member in " + [...new Set(memberHits.map((h) => h.scenario))].join(", ");
  } else if (hits.length && onMemberMount.length) {
    population = "PROVEN-OMITTED";
    why = "renders in " + scenarios.length + " scenario(s) into #" + mounts.join(", #") +
      "; a member-actor scenario paints that mount and does NOT draw it";
  } else if (hits.length) {
    population = "UNOBSERVABLE";
    why = "renders only into #" + mounts.join(", #") + ", which NO member-actor scenario paints — the " +
      "member never reached the surface, so its absence measures REACH, not authority";
  } else {
    population = "UNOBSERVABLE";
    why = "renders in ZERO committed scenarios — nothing can be said, and no guard over it can be proven";
  }
  return { ...o, hits, scenarios, mounts, population, why };
});

const countOf = (p) => populations.filter((x) => x.population === p).length;
const POP = {
  reachable: countOf("PROVEN-REACHABLE"),
  omitted: countOf("PROVEN-OMITTED"),
  unobservable: countOf("UNOBSERVABLE"),
};

console.log("");
console.log(`population split : ${pinnedUnpredicated.length} UNPREDICATED = ${POP.reachable} PROVEN-REACHABLE · ` +
  `${POP.omitted} PROVEN-OMITTED · ${POP.unobservable} UNOBSERVABLE`);
console.log(`                   DERIVED this run from the rendered bytes of all ${SCENARIO_NAMES.length} committed scenario(s) ` +
  `(${memberScenarios.length} member-actor,`);
console.log(`                   ${controlsScanned} controls scanned). PROVEN-OMITTED is absence in the member's bytes, NEVER a fence:`);
console.log("                   a member fixture differs in DATA as well as in actor. A row leaves the list above");
console.log("                   on a FENCE, never on this verdict.");
for (const p of populations) {
  console.log("  " + pad(p.population, 18) + p.key);
  console.log("  " + " ".repeat(18) + p.why);
}
console.log("  " + pad("CONTROL", 18) + "#" + CONTROL_PROBE.id + " — " +
  renderHits.get(CONTROL_PROBE.key).length + " render(s), " +
  renderHits.get(CONTROL_PROBE.key).filter((h) => meRole(h.scenario) === "member").length +
  " of them member-actor. The sweep can SEE; the zeroes above are measurements.");

console.log("");
console.log("the filing's five ids, RE-DERIVED BY SELECTOR (its app.js line numbers had rotted, and two of");
console.log("the five are no longer unpredicated rows at all — the census owner column says which):");
for (const f of FILING_FIVE) {
  const hits = renderHits.get(f.key);
  const owner = OFFERS.find((o) => o.id === f.id);
  const scen = [...new Set(hits.map((h) => h.scenario))];
  console.log("  " + pad("#" + f.id, 26) +
    (hits.length ? `${hits.length} render(s) in ${scen.join(", ")}` : "ZERO renders in the committed corpus") +
    (owner ? `   [unpredicated PIN row ${owner.key}]` : "   [not an unpredicated PIN row]"));
}

// THE PIN ON THE SPLIT. Same doctrine as EXPECT below: the numbers are the
// receipt. Moving one means saying, in the commit message, WHICH direction the
// console moved — a row that becomes PROVEN-REACHABLE is a defect arriving, and
// one that leaves UNOBSERVABLE means the corpus grew a scenario that can finally
// see it. Neither should land silently.
// cch-r16-w11 moved UNOBSERVABLE 4 -> 1, and the direction is the GOOD one
// twice over: three rows left the unpredicated population entirely (they are
// FENCED now, not merely re-classified), and all three were unobservable rows,
// so what is left is the two this slice does not own. RE-DERIVED by RUNNING
// this census and reading the `found` line it PRINTED ("0 reachable · 1 omitted
// · 1 unobservable"), never by subtracting three.
// cch-r17-w12 moved UNOBSERVABLE 1 -> 0, and the direction is the GOOD one
// twice over: the row left the unpredicated population entirely (it is FENCED
// now, not merely re-classified), and it was the last UNOBSERVABLE one — what
// is left is the single PROVEN-OMITTED row this slice does not own. RE-DERIVED
// by RUNNING this census and reading the split line it PRINTED, never by
// subtracting one.
const EXPECT_POPULATIONS = { reachable: 0, omitted: 1, unobservable: 0 };
if (POP.reachable !== EXPECT_POPULATIONS.reachable ||
    POP.omitted !== EXPECT_POPULATIONS.omitted ||
    POP.unobservable !== EXPECT_POPULATIONS.unobservable) {
  die2([
    "FAIL(2m): the unpredicated population no longer splits the way this census documents.",
    `  expected  ${EXPECT_POPULATIONS.reachable} reachable · ${EXPECT_POPULATIONS.omitted} omitted · ${EXPECT_POPULATIONS.unobservable} unobservable`,
    `  found     ${POP.reachable} reachable · ${POP.omitted} omitted · ${POP.unobservable} unobservable`,
    "",
    "  REACHABLE GOING UP is the disease itself: the console has started drawing an elevated write",
    "  to a plain member. UNOBSERVABLE GOING DOWN is good news and still needs saying — the corpus",
    "  grew an actor or a state that can finally see the offer. Move the pin in the same commit.",
  ]);
}


// (2a) THE VACUITY FLOOR. Not "79 seen" — 79 RESOLVED TO A ROUTE.
if (unresolved.length) {
  die2([
    "FAIL(2): " + unresolved.length + " write call site(s) could not be RESOLVED TO A ROUTE.",
    "  A census that counted these as absent would report a clean population over a hole —",
    "  and two of the original thirteen were the operator autoupdate brake, the console's",
    "  highest-privilege writes. Add a RESOLVERS row naming the route, or refuse the site.",
    "",
    ...unresolved.map((u) => `  ${LABEL}:${u.line}  ${u.fn}  ${u.verb}  path expr: ${u.expr}`),
  ]);
}

// (2b) PIN SELF-CONSISTENCY. A pin that no longer sums to its own doctrine is a
//      pin someone edited without reading it.
// cch-w45-s5 MOVED THIS: predicated 22 → 24, unpredicated 18 → 16. The two
// member-REACHABLE elevated writes on the instance screen (attachDomain,
// rollbackInstance) are now decided at OFFER time by instanceAdminAuthority()
// — a refused caller is served a disabled control with no mount hook, so the
// call site is unreachable rather than a 403 waiting to happen. The population
// itself did not move (79 rows, 40 elevated); only where two of them sit.
// cch-w48-s4 MOVED IT AGAIN: predicated 24 → 29, unpredicated 16 → 11. FIVE
// rows were still pinned UNPREDICATED against a tree where their offer had
// already been fenced — openResurrectModal, runDecommission, submitAddSupport
// and patchAutoupdate on the instance-admin band, submitLaunchFlow on the
// launch band. Each is judged by the convention this pin ALREADY uses for
// rollbackInstance and attachDomain: an offer withheld, or rendered as a
// disabled control with no mount hook, is PREDICATED. The population did not
// move (79 rows, 40 elevated); five rows changed column because the console
// changed, and the pin had gone on describing the older tree. That decay is
// what arm (2i) below exists to make expensive.
//
// AND THEN WAVE 48'S OWN REVIEW MOVED IT ONCE MORE: 29 → 33, 11 → 7. These four
// are NOT re-pins of an older tree; they are THIS WAVE's three fences, which
// were built in sibling worktrees and so could not be seen from here when the
// row above was written. newLaunch (cch-w48-s1), disconnectGithub
// (cch-w48-s3), and submitSiteGithub + disconnectSiteGithub (cch-w48-s2).
// Leaving them at "UNPREDICATED" would have shipped the exact defect this epic
// is about — a scoreboard telling a reader something the console no longer
// supports — inside the slice that exists to stop that. The two site rows are
// FENCE-pinned; arm (2i-4) found them itself, going red on loadSite's new
// orphaned read, which is the first time this instrument has lost in the FIX
// direction on a fence it did not already know about. MERGE ORDER, therefore:
// cch-w48-s2 must be in the tree before this file, or (2i-2) reds on a
// loadSite that does not yet call the band.
// cch-w67 crown: 79 -> 80. ONE row moved — runSiteDelete, the console's first
// DELETE /v1/sites/:id caller. `elevated` DELIBERATELY UNMOVED at 40: that route
// is plain team membership (see the row's own note), so bumping it would be a
// false statement about the router AND would red arm (2b) at rc=2.
// PDF-D94 (pdf-bl-console-key-custody): 80 -> 81. submitAgentKey's POST
// /v1/barkparks/:*/agent-key is elevated by an inline-cond refusal (the overlay
// grew 6 -> 8 in the same commit) and ships UNPREDICATED — the paste form
// renders on every live support row regardless of authority — so elevated and
// unpredicated both move by one, honestly. See the row's own note.
// cch-w53-bl env-var Option A (ruled 2026-09-02): 81 -> 79. The team env-var
// feature is DELETED — its console writers submitEnvVar (POST /v1/env-vars) and
// confirmDeleteEnvVar (DELETE /v1/env-vars/:id) are gone with the three routes
// they called, so `total`, `elevated` and `predicated` each fall by exactly two
// (both rows were elevated AND predicated on assignableRoles). `unpredicated`
// does NOT move — neither row was in it.
// 79 → 80 (cch-w53-bl-the-emailed-confirmation-link-has-no-client): ONE new write
// call site, bootEmailConfirm → POST /v1/auth/verify-email. The other three
// numbers are UNCHANGED and that is the load-bearing part of this bump: the row
// is pre-session, so it adds nothing to `elevated` and therefore nothing to
// `predicated`/`unpredicated`. A bump that moved `unpredicated` would mean the
// console had grown an affordance the server can refuse — this one did not.
// predicated 34 → 37, unpredicated 5 → 2 (cch-r16-w11): newVercelDeploy,
// newCreateRepo and newRenderFailed — the three unowned rows on the
// UNPREDICATED list — are now fenced on the LAUNCH band through
// adminWriteControlHtml, so each moves from the unpredicated column into the
// predicated one. `total` and `elevated` are UNMOVED and that is the
// load-bearing part of this bump: no call site was added or removed and no
// route's tier changed — the same 39 elevated writes are simply decided by 37
// bands instead of 34. RE-DERIVED by RUNNING this census and reading the
// `found` line it PRINTED ("80 rows · 39 elevated · 37 predicated · 2
// unpredicated"), never by adding three and subtracting three.
// predicated 37 → 38, unpredicated 2 → 1 (cch-r17-w12): submitProviderCred, the
// FOURTH unowned row on the UNPREDICATED list, is now fenced on the PROVIDER
// band through adminWriteControlHtml, so it moves from the unpredicated column
// into the predicated one. `total` and `elevated` were UNMOVED by that bump.
//
// cch-w73-bl MOVES total AND elevated, which cch-r17-w12 deliberately did not:
// the console grew a NEW write call site (recordGithubInstall's POST
// /v1/github/installations, the GitHub App install return leg), on a route
// whose router tier is Auth.require_team_admin. So on top of w12's tree,
// total 80 -> 81, elevated 39 -> 40, predicated 38 -> 39, and `unpredicated`
// does NOT move — the site arrived WITH its fence, which is the only way a new
// elevated affordance is allowed to land. RE-DERIVED by RUNNING this census on
// the REBASED tree and reading the `found` line it PRINTED, never by arithmetic
// over two branches' numbers: this row was authored against 80/39/37/2 and the
// base has since moved twice.
// gr-backlog-operator-digest-send: the console grew ONE new write call site —
// operatorConfirmDigestSend's POST /v1/operator/digest/send, the Send-one-now
// button GR40 cut and this row's route restored. Its tier is the operator band,
// identical to the brake beside it (Auth.require_platform_operator), and it
// arrived WITH its fence, so total 81 -> 82, elevated 40 -> 41, predicated
// 39 -> 40, and `unpredicated` does NOT move — the only way a new elevated
// affordance is allowed to land. RE-DERIVED by RUNNING this census on this tree
// and reading the `found` line it PRINTED (82/41/40/1), never by arithmetic.
// cch-r21-w16 (task-e62943f720e80c70): NO ROW WAS ADDED AND NO TIER MOVED — the
// seven instance-webhook `:mutate` rows CAUGHT UP with a tier that had already
// moved under them. task-8ccc571ab4d4e713 / #18480 put
// `Auth.require_team_admin(conn, [])` in front of create, update, delete,
// rotate, deliveries, replay and test-send, while these rows still read
// `elevated: false, predicate: null` under a comment calling them "member tier".
// So the count moves by SEVEN in exactly two columns: elevated 42 -> 49,
// predicated 41 -> 48. `total` does NOT move (84 rows before and after — no new
// write call site), and `unpredicated` does NOT move: all seven arrived WITH a
// fence in the same commit, which is the only way an elevated affordance is
// allowed to sit here. The fence is one instanceAdminAuthority() read in
// mountWebhooksTab threaded to webhooksTabShellHtml / webhookCardHtml /
// webhookBannerHtml — and it is what (2i-4) refused on until this pin existed,
// which is the arm working exactly as designed. RE-DERIVED by RUNNING this
// census on this tree and reading the `found` line it PRINTED (84/49/48/1),
// never by arithmetic over two branches' numbers.
// task-71082f5541c13b53 (N-08): THREE MEMBER ROWS ADDED, no tier moved — the
// form inbox's PUT /v1/sites/:*/forms, PATCH /v1/sites/:*/forms/submissions/:*
// and POST /v1/sites/:*/forms/export (putSiteForms and wireSiteForms). Each route is
// `with_team_site(conn, {:ability, "write"}, …)`: a browser session carries
// ["root"] and Registry.get_team_site filters on TENANCY only, so there is no
// role read anywhere on the path and nothing for a predicate to agree with —
// ruling (a), the same judgement as PATCH /v1/sites/:* and DELETE /v1/sites/:*.
// So total 85 -> 88 and nothing else moves. RE-DERIVED by RUNNING this census
// on this tree and reading the `found` line it PRINTED, never by arithmetic.
// task-4187bcf6d0424cfc: ONE MEMBER ROW ADDED, no tier moved — runCancel,
// POST /v1/sites/:*/deployments/:*/cancel, gated like runPromote (ruling (a)).
// total 88 -> 89 and nothing else moves.
// task-0cf611238d4ad597 CQ6: ONE USER ROW ADDED, no tier moved —
// sendInviteConfirmation, POST /v1/auth/resend-verification, the invite
// landing's "confirm your email first" action. total 89 -> 90.
const EXPECT = { total: 91, elevated: 50, predicated: 49, unpredicated: 1 };
if (PIN.length !== EXPECT.total ||
    pinnedElevated.length !== EXPECT.elevated ||
    pinnedPredicated.length !== EXPECT.predicated ||
    pinnedUnpredicated.length !== EXPECT.unpredicated) {
  die2([
    "FAIL(2): the PIN no longer sums to the population this census documents.",
    `  expected  ${EXPECT.total} rows · ${EXPECT.elevated} elevated · ${EXPECT.predicated} predicated · ${EXPECT.unpredicated} unpredicated`,
    `  found     ${PIN.length} rows · ${pinnedElevated.length} elevated · ${pinnedPredicated.length} predicated · ${pinnedUnpredicated.length} unpredicated`,
    "  If the population genuinely moved, move EXPECT in the same commit and say why in the",
    "  message — the numbers are the doctrine's receipt, not a convenience.",
  ]);
}

// ═══════════════════════════════════════════════════════════════════════════
// (2p) THE ORIENTATION PROSE IS DERIVED-OR-DEAD (task-597f2ffeeb9a43d4)
// ═══════════════════════════════════════════════════════════════════════════
//
// THE DEFECT THIS ARM CLOSES. Everything above this line is checked. The
// paragraphs a reader starts from were not: they carried typed populations
// that no arm compared to anything, so they decayed silently while the gate
// itself stayed green — the same shape charter D528 removed from the pin rows
// and (2h) removed from the note strings, left standing one level up, in the
// sentences that TELL A READER WHAT THE INSTRUMENT MEASURES. Measured on the
// tree this arm landed against: five asserting sentences described a
// population five rows smaller than the pin sitting underneath them, and the
// counterfactual the summary PRINTS was smaller than the number it contrasted
// itself with.
//
// HOW IT WORKS. Every comment line in this file is flattened to one whitespace-
// normalised string, and each claim below names a regex whose captures ARE the
// numerals of one sentence, paired with the live quantity each must equal. A
// claim whose regex does not match EXACTLY ONCE is a FAILURE, never a skip:
// zero matches means the sentence was reworded out from under its own check
// (which is how a prose check goes quietly vacuous), and two mean the regex is
// no longer pointing at one sentence. The claim list may not be empty either.
//
// WHAT IS PINNED RATHER THAN DERIVED, said out loud. Numerals that record a
// PAST tree — what D528 deleted, what a wave moved — are not in this list, and
// they are not in the prose either: they were removed rather than pinned,
// because a number describing a tree that no longer exists is the decoy this
// census exists to delete, not orientation a reader can use.
{
  const selfSrc = fs.readFileSync(new URL(import.meta.url).pathname, "utf8");
  const prose = selfSrc
    .split("\n")
    .filter((l) => /^\s*\/\//.test(l))
    .map((l) => l.replace(/^\s*\/\/ ?/, ""))
    .join(" ")
    .replace(/\s+/g, " ");
  if (prose.length < 10000) {
    die2([
      "FAIL(2): (2p) could not read this file's own comment prose (" + prose.length + " chars).",
      "  The orientation check has no subject, which is indistinguishable from a passing check.",
    ]);
  }

  const total = PIN.length;
  const keys = PIN.map((r) => r.verb + " " + r.route);
  const keyCount = new Map();
  for (const k of keys) keyCount.set(k, (keyCount.get(k) || 0) + 1);
  const routeKeys = keyCount.size;
  const multiSiteKeys = [...keyCount.values()].filter((n) => n > 1).length;
  const resolverSites = sites.filter((s) => s.via === "resolver").length;
  const literalSites = sites.length - resolverSites;
  const fenceRows = PIN.filter((r) => r.fence);
  const fenceBands = new Set(fenceRows.map((r) => r.fence.band)).size;
  const inlineCond = INLINE_COND_ROUTES.length;

  const CLAIMS = [
    { id: "collapse",
      re: /The (\d+) write call sites collapse to (\d+) route keys; (\d+) of those keys are multi-site/g,
      want: [total, routeKeys, multiSiteKeys],
      names: ["pin rows", "distinct VERB+route keys", "keys with more than one call site"] },
    { id: "pin-banner",
      re: /THE PIN — (\d+) write call sites, keyed by/g,
      want: [total],
      names: ["pin rows"] },
    { id: "ruling-a-rows",
      re: /MEMBER here: (\d+) rows — loadSite/g,
      want: [pinnedAbilityOnly.length],
      names: ["non-elevated rows guarded only by the ability check"] },
    { id: "ruling-a-naive",
      re: /counts `require_ability` as elevated gets (\d+), not (\d+) — those (\d+) plus the (\d+) row whose whole authority lives below the router/g,
      want: [naiveAbilityElevated, pinnedElevated.length, pinnedAbilityOnly.length, pinnedPatAbility.length],
      names: ["the counterfactual total", "pinned elevated rows", "ability-guarded rows", "pat-ability rows"] },
    { id: "ruling-b-drop",
      re: /path extractor cannot read (\d+) of the (\d+) — they build their path/g,
      want: [resolverSites, sites.length],
      names: ["live sites resolved through RESOLVERS", "live write call sites"] },
    { id: "ruling-b-floor",
      re: /would call that (\d+)-of-(\d+) and go green over a hole\. Two of those (\d+) are/g,
      want: [literalSites, literalSites, resolverSites],
      names: ["literally-readable sites", "literally-readable sites", "resolver sites"] },
    { id: "limit1-fences",
      re: /as wide as the fence pins go, and today that is (\d+) bands over (\d+) of the (\d+) predicated rows/g,
      want: [fenceBands, fenceRows.length, pinnedPredicated.length],
      names: ["distinct fence bands", "fence-pinned rows", "predicated rows"] },
    { id: "limit3-count",
      re: /(\d+) router routes refuse non-admins inside a `cond` rather than through an/g,
      want: [inlineCond],
      names: ["inline-cond overlay routes"] },
    { id: "limit3-next",
      re: /cannot tell WHICH route grew a (\d+)th\./g,
      want: [inlineCond + 1],
      names: ["one more than the overlay count"] },
    { id: "limit3-names",
      re: /What IS pinned is the (\d+) ROUTE NAMES/g,
      want: [inlineCond],
      names: ["inline-cond overlay routes"] },
    { id: "limit3-reorder",
      re: /REORDERS these (\d+) while keeping the count at (\d+)/g,
      want: [inlineCond, inlineCond],
      names: ["inline-cond overlay routes", "inline-cond overlay routes"] },
  ];

  if (!CLAIMS.length) {
    die2(["FAIL(2): (2p) has no claims left to check — an empty claim list passes everything."]);
  }

  const lost = [];
  const wrong = [];
  for (const c of CLAIMS) {
    const hits = [...prose.matchAll(c.re)];
    if (hits.length !== 1) {
      lost.push("  " + c.id + "  — matched " + hits.length + " time(s) in this file's prose, needs exactly 1");
      continue;
    }
    const got = hits[0].slice(1).map(Number);
    got.forEach((n, i) => {
      if (n !== c.want[i]) {
        wrong.push("  " + c.id + "[" + i + "]  prose says " + n + ", live " + c.names[i] + " = " + c.want[i]);
      }
    });
  }
  if (lost.length) {
    die2([
      "FAIL(2): (2p) lost the sentence it checks. A prose claim with no subject is a check that cannot lose.",
      ...lost,
      "",
      "  Re-word the sentence back onto its regex, or move the regex onto the new wording —",
      "  but do not delete the claim to make this quiet.",
    ]);
  }
  if (wrong.length) {
    die2([
      "FAIL(2): the orientation prose at the top of this file states a population this tree does not have.",
      ...wrong,
      "",
      "  The prose is what a reader takes the instrument to measure. Correct the sentence in the",
      "  same commit that moves the population — the numbers are orientation, not decoration.",
    ]);
  }
  console.log("");
  console.log("(2p) orientation prose : " + CLAIMS.length + " claim(s), " +
    CLAIMS.reduce((n, c) => n + c.want.length, 0) + " numeral(s), each located exactly once and equal to the live derivation");
}

// ── (2j) THE RATCHET. LEGACY_UNPREDICATED is a CEILING, not a count. ────────
//
//      WHAT IT CLOSES. Everything above this arm is a SET DIFF over CALL SITES,
//      and that is the whole of its reach: (1) reds on a write affordance that
//      ARRIVED with no pin row. It has never had anything to say about a write
//      that arrives WITH one. `elevated` and `predicate` are pinned judgements
//      (LIMIT 1 at the top of this file) and EXPECT is this pin checked against
//      itself, so the sanctioned way to land a new affordance — add the call
//      site, add its row, move EXPECT in the same commit — is also the way to
//      land a new UNBOUND one. Measured, on a tree without this arm: a new
//      `DELETE /v1/github/installation` caller pinned `{elevated: true,
//      predicate: null}` with EXPECT moved by one exits 0, while the census's
//      own summary announces the unpredicated population growing. A brand-new
//      button a plain member can click and be refused for ships GREEN, and the
//      instrument narrates it happening.
//
//      WHAT IT DOES. The keys below are the elevated-and-unbound rows this pin
//      carried when the arm landed, named ONE BY ONE. An elevated row with no
//      predicate whose key is NOT among them exits 3. The population is free to
//      SHRINK without touching this list — a row that gains a predicate, gets
//      re-pinned below elevation, or loses its call site prints HEALED and stays
//      green. So the number can go down on its own and can only go UP through a
//      named edit to a list called LEGACY.
//
//      THE LIMIT, SAID OUT LOUD, BECAUSE AN UNSTATED LIMIT IS THE SAME LIE.
//      This list is SOURCE-EDITABLE, exactly like EXPECT. Anyone who can add a
//      pin row can add a key here in the same commit and be green again. This
//      arm therefore does NOT make it impossible for an unbound elevated write
//      to ship, and no evidence, PR body or comment may claim that it does. What
//      it changes is the SHAPE of the edit: an invisible `+1` inside an
//      eighty-row table becomes a new line in a list whose name is LEGACY and
//      whose failure text says, in this file's own words, that pinning the row
//      and moving EXPECT is not a fix. It is LOUD, not unbypassable.
//
//      THE SECOND LIMIT. The two HEALED directions are proven by editing PIN
//      JUDGEMENTS, not by putting a real client predicate in app.js, because
//      this census cannot see one (charter D430) — `predicate` is a hand-written
//      claim; (2g) only checks that the name it holds is declared somewhere and
//      (2k) only checks the SHAPE of what it names, never that a fence exists.
//      So the mutation evidence for this arm shows that the ceiling is FREE TO
//      LOWER; it does not show that a fence landing in the console is detected.
//      That is a different instrument (the unfiled DRIFT arm) and this one must
//      not be read as if it were that one.
//
//      WHY 3 AND NOT 1 OR 2. 1 means the pin stopped describing the tree. 2
//      means the instrument lost its footing. Neither happened here: the pin
//      describes the tree perfectly and the instrument is fine. The tree got
//      worse, on purpose, in a commit that said so. That deserves its own code.
const LEGACY_UNPREDICATED = [
  // Each key is `${fn}|${verb} ${route}` — the census's own keyOf, so a row is
  // named by the HANDLER that writes, never by a line number and never by a
  // position in a table. Re-derive with:
  //   node -e 'const s=require("fs").readFileSync("cloud/priv/static/__binding_census.mjs","utf8");
  //     for (const m of s.matchAll(/\{ fn: "([^"]+)", verb: "([^"]+)", route: "([^"]+)", elevated: true, predicate: null,/g))
  //       console.log(`"${m[1]}|${m[2]} ${m[3]}",`)'
  // …or simply read the "UNPREDICATED ELEVATED WRITES" block this file prints.
  "submitAgentKey|POST /v1/barkparks/:*/agent-key",
  // cch-r17-w12 RATCHETED THIS CEILING DOWN BY ONE MORE. submitProviderCred is
  // fenced through adminWriteControlHtml on the PROVIDER band, so it is no
  // longer an unpredicated row and may not sit on a list whose whole job is to
  // name what is still unfixed. Removing it is the ratchet TIGHTENING: the day
  // it regresses to predicate:null it reds as NOVEL rather than being absorbed
  // by a stale ceiling.
  // cch-r16-w11 RATCHETED THIS CEILING DOWN BY THREE. newVercelDeploy,
  // newCreateRepo and newRenderFailed are fenced through adminWriteControlHtml
  // on the launch band, so they are no longer unpredicated rows and may not sit
  // on a list whose whole job is to name what is still unfixed. Removing them
  // is the ratchet TIGHTENING: the day one of them regresses to predicate:null
  // it reds as NOVEL rather than being absorbed by a stale ceiling.
];
{
  if (new Set(LEGACY_UNPREDICATED).size !== LEGACY_UNPREDICATED.length) {
    die2(["FAIL(2): LEGACY_UNPREDICATED names the same key twice.",
      "  A ceiling with a duplicate row is a ceiling nobody read.",
      ...new Set(LEGACY_UNPREDICATED.filter((k, i, a) => a.indexOf(k) !== i)).values()].map(String));
  }
  const ratchet = ratchetVerdict(PIN, LEGACY_UNPREDICATED);

  // NON-VACUITY, tied to a number this file already prints. `held + novel` is
  // the same population the classification line calls UNPREDICATED. If the two
  // ever disagree the arm is reading a different pin than the summary is, and a
  // green from it would mean nothing — so that is a footing failure, not a pass.
  if (ratchet.held.length + ratchet.novel.length !== pinnedUnpredicated.length) {
    die2([
      "FAIL(2): the ratchet arm and the classification summary disagree about the pin.",
      `  arm sees ${ratchet.held.length} held + ${ratchet.novel.length} novel = ${ratchet.held.length + ratchet.novel.length};` +
      ` the summary counts ${pinnedUnpredicated.length} unpredicated elevated rows.`,
      "  One of the two is reading a field the other is not. Do not silence this by moving a",
      "  number — find which reader is wrong.",
    ]);
  }

  console.log("");
  console.log(`ratchet (2j)     : legacy ${LEGACY_UNPREDICATED.length} · still unpredicated ${ratchet.held.length} · ` +
    `healed ${ratchet.healed.length} · NOVEL ${ratchet.novel.length}`);
  for (const h of ratchet.healed) {
    console.log(`    HEALED  ${h.key}`);
    console.log(`            ${h.why} — the ceiling LOWERED. Trim it from LEGACY_UNPREDICATED when convenient;`);
    console.log("            the arm does not require it, because a ceiling that has to be edited to stay");
    console.log("            green is a ceiling that gets edited for the wrong reason too.");
  }

  if (ratchet.novel.length) {
    console.error("");
    console.error("FAIL(3): a NEW unpredicated elevated write is pinned, and it is not on the legacy ceiling.");
    console.error("");
    for (const k of ratchet.novel) {
      const r = pinByKey.get(k);
      const live = liveByKey(r);
      console.error(`  NOVEL     ${k}`);
      console.error(`            ${LABEL}:${live ? live.line : "gone"}  tier ${r.auth_fn || r.context_fn || "?"}`);
    }
    console.error("");
    console.error("  LEGACY_UNPREDICATED is a CEILING, not a count. It names the elevated writes this");
    console.error("  console already ships with no client predicate in front of them. It is allowed to");
    console.error("  shrink on its own and it is not allowed to grow quietly.");
    console.error("");
    console.error("  PINNING THE ROW AND MOVING EXPECT IS NOT A FIX. It is the move this arm exists to");
    console.error("  make visible: the pin would go on summing, the set diff would go on matching, and a");
    console.error("  plain member would go on seeing a button that answers 403. Put a CLIENT PREDICATE in");
    console.error("  front of the affordance — withhold the offer, or render it disabled with no mount");
    console.error("  hook, the way this pin's predicated rows already do — and pin THAT.");
    console.error("");
    console.error("  If the write genuinely belongs on the ceiling — it shipped unbound before this arm");
    console.error("  existed and you are only recording it — add its key below with the reason. That edit");
    console.error("  is legal and it is meant to be readable in review: a line added to a list named");
    console.error("  LEGACY is what this arm buys instead of an invisible increment.");
    process.exit(3);
  }
}

// (2c) DUPLICATE KEYS. Two pinned rows sharing a key would let one hide behind
//      the other, and the whole instrument rests on keys being call sites.
const dupes = [...pinByKey.keys()].length !== PIN.length
  ? PIN.map(keyOf).filter((k, i, a) => a.indexOf(k) !== i)
  : [];
if (dupes.length) {
  die2(["FAIL(2): duplicate PIN keys — a call site is hiding behind another:", ...new Set(dupes.map((d) => "  " + d))]);
}

// (2d) THE DISCRIMINATION CONTROL, IN TWO PARTS — and they are two, because the
//      single fused predicate this check shipped with FROZE A LIVE DEFECT
//      (charter D452). It read:
//
//        if (!bare || !gated || keyOf(bare) === keyOf(gated) || !bp || !gp ||
//            bp.predicate !== null || gp.predicate === null)
//
//      Both terms are DIRECTIONAL, but ONLY ONE OF THEM FREEZES THE DEFECT, and
//      the first draft of this split retired both — which silently dropped a
//      guard main was really running (measured at rescue time, see (2d-iii)).
//
//      `bp.predicate !== null` demands submitProviderCred stay UNPREDICATED
//      forever, so the fix this census exists to motivate — putting a client
//      predicate in front of the launch wizard's provider button — reds its own
//      instrument. Measured on main: predicating that PIN row AND moving EXPECT
//      in the same commit still exits 2. A guard that can only stay green while
//      the disease stays untreated is not a guard; it is the same failure mode
//      as a positive control anchored to a real defect (cch-w38-bl). That term
//      is RETIRED.
//
//      `gp.predicate === null` demands submitInlineProviderCred stay predicated.
//      That direction blocks NOTHING anyone wants to do: the fix touches the
//      bare row, and a commit that nulls the gated row's pin is de-fencing a
//      fence the tree still has. It is KEPT, as (2d-iii).
//
//      (2d-i) KEYING — permanent, and the reason the key is a call site at all.
//      (2d-ii) VERDICT CONTRAST — NON-directional, and the honest residue of the
//              RETIRED term: the pair may not go BOTH unpredicated.
//              submitInlineProviderCred IS fenced by providerCanWrite in the
//              tree, so a pin recording no predicate on either row has forgotten
//              a fence that exists — the pin has been flattened, not the tree
//              fixed. Predicating the bare row leaves one predicate standing and
//              passes; blanket-nulling the pair reds. THE FIXTURE CONTROL above
//              is what proves this arm can lose: the add fixture declares a
//              VERDICT-COLLAPSE must-flag row (its `@pin-override` nulls the
//              gated verdict), and the remove fixture — run through
//              `--add-check`, the 2x2's cross cell — declares the same key
//              must-clear. Measured firing AND measured staying silent.
//      (2d-iii) GATED ROW STAYS FENCED — the surviving directional term, carried
//              over from main verbatim in effect. Measured both ways at rescue
//              time: with only (2d-i)+(2d-ii), predicating the bare row AND
//              nulling the gated row's pin predicate in the same commit exits 0,
//              where main exits 2. (2d-ii) cannot see that pair because one
//              predicate is still standing. It is strictly the weaker rule, so
//              (2d-iii) subsumes it; (2d-ii) is kept for its message, which
//              names the flattening case a reader is most likely to hit.
//
//      ── THE RULING ON AN IDENTICAL PREDICATE ACROSS THE PAIR ──────────────
//      (cch-bl-2d-ii-identical-predicate.) The filing asks whether the pair
//      going to ONE SHARED PREDICATE NAME is a flattening (2d-ii) ought to
//      refuse. The answer is in two halves, and both are now mechanical.
//
//      HALF ONE — A SHARED NON-EMPTY PREDICATE IS PERMITTED, and that is a
//      ruling, not an omission. If someone puts `providerCanWrite()` in front
//      of the launch wizard's provider button, the bare row is honestly
//      re-pinned `providerCanWrite` and the pair reads the same name twice.
//      THAT IS THE FIX THIS CENSUS EXISTS TO MOTIVATE. Reding on it would
//      re-commit the exact error charter D452 retired: `bp.predicate !== null`
//      froze the defect by demanding the bare row stay unpredicated forever, and
//      "the pair may not share a name" would freeze it one step later, by
//      demanding the fix invent a second predicate for a single write law. One
//      predicate for one family is not a lost fence; it is one fence, correctly
//      named twice.
//
//      What a shared name COULD hide is a pin edit that copies the gated row's
//      predicate onto the bare row without touching app.js. That is a claim
//      about the TREE, and no pin-side rule can adjudicate it — (2d-ii) reads
//      only the pin, so it would be guessing. The arm that can ask the tree is
//      (2l), which renders an offer on `grant` and on `refuse` and reds on the
//      disagreement; the residue is already named there as its own LIMIT A, and
//      it belongs to that arm, not to this one. A rule that cannot tell the fix
//      from the forgery must not pretend to: it permits both and points at the
//      arm that measures.
//
//      HALF TWO — AN IDENTICAL FALSY PREDICATE IS REFUSED, and it was not
//      before. `verdictContrastLost` used to spell "unpredicated"
//      `predicate === null`, while `isUnboundElevated` and the classification
//      summary both spell it `!predicate`. So a pair pinned `predicate: ""` on
//      both rows was counted UNPREDICATED twice in the report and read as
//      PREDICATED here — the one identical-predicate shape that really IS the
//      pair going both unbound, sliding under the rule that names it. The two
//      spellings are one now.
//
//      THE FIXTURE DRIVES THE MIXED CASE ON PURPOSE. The add fixture's
//      `@pin-override` sets the gated row to `""` against a bare row pinned
//      `null`, so the pair is {null, ""} — a mutant no single-value equality
//      catches: `=== null` goes silent on it and `=== ""` goes silent on it, so
//      either regression reds that cell instead of passing it. A both-null
//      mutant proves strictly less, because it fires under the OLD spelling too.
//      The remove fixture carries the other half: its `@pin-override` flattens
//      the pair to `fixtureCanWrite` on BOTH rows and declares the arm must stay
//      silent, so HALF ONE's ruling reds this file the day someone turns it into
//      a name-sharing ban.
//
//      NAMED RESIDUE, so the next reader inherits it rather than rediscovering
//      it: (2d-iii) still spells its own test `gp.predicate === null`. For the
//      live pair that gap is closed by (2d-ii) — bare `null` plus gated `""` is
//      now a red, just with (2d-ii)'s message instead of (2d-iii)'s. It stays
//      open only for a pair whose BARE row is predicated and whose gated row is
//      `""`, which requires the fix to have landed first. Left alone
//      deliberately: widening it here would add a clause no fixture in this file
//      drives, and an unproven clause is what this whole control exists to
//      refuse.
{
  const bare = sites.find((s) => s.fn === "submitProviderCred" && s.route === "/v1/providers");
  const gated = sites.find((s) => s.fn === "submitInlineProviderCred" && s.route === "/v1/providers");
  const bp = bare && pinByKey.get(keyOf(bare));
  const gp = gated && pinByKey.get(keyOf(gated));
  const keyingLost = !bare || !gated || keyOf(bare) === keyOf(gated) || !bp || !gp;
  // (2d-iii) is evaluated only once keying holds — with no `gp` there is no
  // verdict to read, and (2d-i) already owns that failure with a better message.
  const gatedUnfenced = !keyingLost && gp.predicate === null;
  const failed = keyingLost ? "2d-i" : gatedUnfenced ? "2d-iii" : verdictContrastLost([bp, gp]) ? "2d-ii" : null;
  if (failed) {
    die2([
      "FAIL(2): the POST /v1/providers discrimination control is broken.",
      failed === "2d-i"
        ? "  (2d-i) KEYING: both call sites must be present as TWO distinct keys."
        : failed === "2d-iii"
        ? "  (2d-iii) GATED ROW UNFENCED: submitInlineProviderCred is pinned with NO predicate."
        : "  (2d-ii) VERDICT CONTRAST: the pair is pinned BOTH unpredicated. renderConnectCard",
      failed === "2d-i"
        ? "  Route-keyed, they collapse into one 'predicated' row and the one real defect on"
        : failed === "2d-iii"
        ? "  renderConnectCard mounts only when providerCanWrite(), so this row's fence is REAL."
        : "  mounts only when providerCanWrite(), so a pin with no predicate on either row has",
      failed === "2d-i"
        ? "  this route becomes invisible. This control is the proof they have not collapsed."
        : failed === "2d-iii"
        ? "  Either the console de-fenced it (that is the bug) or the pin was flattened. Note that\n  predicating the BARE row is the fix this census motivates and does NOT trip this arm."
        : "  forgotten a fence that exists. Predicating the BARE row is the fix and passes here.",
      `    submitProviderCred       → ${bare ? LABEL + ":" + bare.line : "MISSING"}${bp ? " predicate=" + bp.predicate : ""}`,
      `    submitInlineProviderCred → ${gated ? LABEL + ":" + gated.line : "MISSING"}${gp ? " predicate=" + gp.predicate : ""}`,
    ]);
  }
}

// (2e) THE context_fn TARGETS MUST EXIST. A context_fn naming a function that
//      has been renamed or deleted is exactly the class of lie this epic is for.
{
  const missing = [];
  const sourceCache = new Map();
  const readSource = (file) => {
    if (!sourceCache.has(file)) {
      sourceCache.set(file, fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null);
    }
    return sourceCache.get(file);
  };
  for (const target of new Set(withContext.flatMap((r) => contextParts(r.context_fn)))) {
    const m = MODULE_QUALIFIED.exec(target);
    if (!m) continue; // router-local label, not a module-qualified target
    const [, mod] = m;
    const file = CONTEXT_SOURCES[mod];
    if (!file) {
      missing.push("  " + target + " — module " + mod + " has no source file in CONTEXT_SOURCES");
      continue;
    }
    const source = readSource(file);
    if (source === null) {
      missing.push("  " + target + " — " + mod + " source not readable at " + file);
      continue;
    }
    const bare = m[2].replace(/\/\d+$/, "");
    if (!new RegExp("\\bdefp?\\s+" + bare.replace(/[?!]/g, "\\$&") + "\\(").test(source)) {
      missing.push("  " + target + " — no matching def/defp in " + file);
    }
  }
  if (missing.length) {
    die2([
      "FAIL(2): a context_fn binding names authority that no longer exists.",
      "  The whole reason context_fn is a first-class slot is that this authority is",
      "  invisible to the router. A dangling one is worse than none.",
      ...missing,
    ]);
  }
}

// (2f) THE INLINE-COND OVERLAY. Content-matched, not line-pinned (LIMIT 3).
{
  const router = fs.existsSync(ROUTER) ? fs.readFileSync(ROUTER, "utf8") : null;
  if (router === null) {
    die2(["FAIL(2): router.ex not readable at " + ROUTER + " — the inline-cond overlay cannot be checked."]);
  }
  const refusalLines = siteLines(router, REFUSAL_FORM);
  const localLines = siteLines(router, LOCAL_FORM);
  const routerLines = router.split("\n");
  const refusals = refusalLines.length;
  const locals = localLines.length;
  const paired = refusals === INLINE_COND_ROUTES.length;
  if (!paired || locals !== 1) {
    die2([
      "FAIL(2): the inline-cond overlay moved.",
      `  expected ${INLINE_COND_ROUTES.length} refusal-form sites and 1 excluded local-binding site`,
      `  found    ${refusals} refusal-form and ${locals} local-binding`,
      "",
      refusals > INLINE_COND_ROUTES.length
        ? "  A router route grew an inline non-admin refusal. That is an ELEVATION no `Auth.*` grep\n" +
          "  can see — so no console predicate is likely to have followed it. Find it, decide whether\n" +
          "  the console call site in front of it is predicated, and record the row."
        : refusals < INLINE_COND_ROUTES.length
          ? "  An inline refusal disappeared. Either a route was lowered to plain member (update the\n" +
            "  affected PIN rows' elevated/context_fn) or a refusal was LOST (that is the bug)."
          : "  The excluded local-binding site changed count. It is a self-scope narrowing, not a\n" +
            "  refusal — if a second one appeared, decide which it is before touching this overlay.",
      "",
      "  Recorded overlay ROUTES (the pinned half — line numbers are never recorded here):",
      ...INLINE_COND_ROUTES.map((r) => `    ${r}`),
      "",
      // TRAP (iii): pairing derived lines to route names POSITIONALLY mis-labels
      // every site the moment the count or the order changes — and a failure
      // message naming the wrong route is a NEW false statement, the exact
      // defect class this instrument exists to close. Each label is derived
      // from the site's own encloser instead, so it holds at any count; a
      // site whose encloser is not a recorded route prints UNLABELED.
      "  Derived refusal-form lines in router.ex, each labelled by its enclosing route or def/defp:",
      ...refusalLines.map((l) => overlaySiteRow(routerLines, l, "    ")),
      locals === 1
        ? `    EXCLUDED router.ex:${localLines[0]} — ${INLINE_COND_EXCLUDED.why}`
        : `    EXCLUDED local-binding form: ${locals} site(s)${locals ? " at router.ex:" + localLines.join(", router.ex:") : ""} — expected exactly 1, ${INLINE_COND_EXCLUDED.why}`,
    ]);
  }

  // THE DERIVED PRINT SITS HERE, BEHIND THE CHECK — never in front of it.
  // Reaching this line means the content-matched check already agreed on the
  // COUNT; it says nothing about ORDER, which is why each label is derived from
  // the site's encloser and never from its index. Put a drift check FIRST and a real elevation — a seventh
  // inline-cond refusal — gets reported as "line numbers are stale", which is
  // the misdiagnosis this ordering exists to prevent.
  console.log("");
  console.log("inline-cond overlay (charter D421): " + INLINE_COND_ROUTES.length + " router routes refuse non-admins inside a `cond`");
  console.log("  (every line below DERIVED from the live router.ex just now, labelled by its enclosing route or def/defp):");
  for (const l of refusalLines) console.log(overlaySiteRow(routerLines, l, "  "));
  console.log(`  EXCLUDED  router.ex:${localLines[0]} — ${INLINE_COND_EXCLUDED.why}`);
}

// (2n) THE SHARED ROUTE -> FENCE TABLE MUST AGREE WITH THIS PIN (cch-w50-bl).
// ((2m) is the population split that landed in #17269; this arm is the next letter.)
//
// __route_fence.mjs is the ONE route -> fence table, and member-authority-sweep.mjs
// derives every one of its hook fences from it. Before cch-w50-bl the sweep kept a
// SECOND, typed fence column whose only tie to this file was a prose citation
// ("census PIN: runPromote, ruling (a)") that nothing re-read — so the census
// could move and the sweep would keep answering the old tier, silently, forever.
//
// THE FAIL-OPEN THIS ARM EXISTS FOR. A require_*-only derivation is not merely
// incomplete, it is WRONG IN THE PERMISSIVE DIRECTION: POST /v1/fleet/supports is
// mounted under Auth.require_user_or_pat and derives to plain member, while its
// refusal of a non-admin session lives in a `cond` no `Auth.*` grep can see. The
// shipped derivation layers the inline-cond overlay on top, and the two halves of
// this arm make that losable from both ends:
//
//   · overlayGapReport() — a route typed `overlay_required` whose naive fence is
//     no longer raised (delete an overlay row and this fires, by route name), or
//     a route the overlay raises that nobody typed.
//   · the PIN cross-read — every table row names the PIN key it is proven against,
//     and this re-reads it: same tier string, and the derived fence's
//     elevated-ness equal to the row's own `elevated` verdict. Under-fence a route
//     in the shared table and the census's own pin refutes it here.
//
// A table row may decline to name a PIN key, but then it must say WHY and this
// prints the reason — the PIN covers WRITE call sites only, so a read route or a band
// label has nothing there to bind to. Bind or explain is a rule, not a list, which
// is why a third unbound row cannot appear quietly.
{
  const gap = overlayGapReport();
  if (!gap.ok) {
    die2([
      "FAIL(2): the shared route -> fence derivation lost the inline-cond overlay.",
      "  __route_fence.mjs derives a route's fence from its Auth.require_* tier and THEN raises it",
      "  with the overlay. Without the raise, a require_*-only answer is fail-open — it calls an",
      "  admin-fenced route member-reachable, and the console offers a write the server refuses.",
      "",
      ...gap.bad.map((b) => "  " + b),
    ]);
  }

  const bad = [];
  const unbound = [];
  for (const entry of ROUTE_TIERS) {
    const derived = fenceFor(entry);
    if (!entry.pin) {
      if (!entry.why_no_pin) {
        bad.push(entry.key + " names no PIN key and gives no reason. Bind it to a PIN row, or write why_no_pin.");
      } else {
        unbound.push(entry);
      }
      continue;
    }
    const rows = PIN.filter((r) => routeKey(r.verb, r.route) === routeKey(...entry.pin.split(/\s+(.+)/)));
    if (!rows.length) {
      bad.push(entry.key + " claims PIN key `" + entry.pin + "`, and the PIN has no row on that route any more. " +
        "Either the call site went away (drop the table row, or say why_no_pin) or the route was renamed.");
      continue;
    }
    for (const r of rows) {
      if ((r.auth_fn || null) !== (entry.auth_fn || null)) {
        bad.push(entry.key + ": the table says tier `" + entry.auth_fn + "`, PIN row " + r.fn + " says `" + r.auth_fn +
          "`. One of them is describing a router that no longer exists.");
      }
      if (ELEVATED.has(derived) !== !!r.elevated) {
        bad.push(entry.key + ": the shared derivation answers " + derived + " (elevated=" + ELEVATED.has(derived) +
          ") and PIN row " + r.fn + " scores elevated=" + !!r.elevated + ". A route cannot be above plain membership " +
          "for one instrument and at it for the other — that disagreement IS the defect class this table was extracted " +
          "to end.");
      }
    }
  }
  if (bad.length) {
    die2([
      "FAIL(2): the shared route -> fence table and this PIN disagree.",
      ...bad.map((b) => "  " + b),
    ]);
  }

  const gapKeys = gap.lines.length;
  console.log("");
  console.log("shared route->fence table (cch-w50-bl): " + ROUTE_TIERS.length + " route(s), " +
    (ROUTE_TIERS.length - unbound.length) + " bound to a PIN row and re-read just now");
  console.log("  a require_*-only derivation UNDER-FENCES " + gapKeys + " of them — the overlay is what catches these:");
  for (const l of gap.lines) console.log("    " + l);
  for (const u of unbound) {
    console.log("  NOT PIN-BOUND  " + u.key + " (" + fenceFor(u) + ")");
    console.log("                 " + u.why_no_pin);
  }
}

// (2g) EVERY PINNED PREDICATE MUST NAME A REAL DECLARATION IN app.js.
//
//      WHAT THIS IS: DECAY PROTECTION. Nothing else. `predicate` is a PINNED
//      JUDGEMENT (LIMIT 1 at the top of this file), so before this arm existed
//      a predicate could be renamed or deleted out from under its pin and the
//      census would keep printing the dead name as if it still guarded the
//      call site — mutation-proven: `zzzNotARealPredicate`, zero occurrences in
//      app.js, exited 0. This arm closes exactly that: a pin whose predicate no
//      longer resolves to a declaration is a pin that has rotted, and typos die
//      here too.
//
//      WHAT THIS IS NOT: it does NOT verify that the predicate FENCES the call
//      site, and it cannot be read as if it did. It never looks at what the
//      predicate asks. `function instanceAdminAuthority() { return true }` is
//      GREEN under this check. Both stronger variants were measured and both
//      are REFUTED, so do not "upgrade" this arm into them:
//        · span containment ("the predicate appears inside the enclosing
//          function") REDS 19 of the 22 true rows — the client predicate almost
//          always fences the RENDER/WIRE path, not the SUBMIT path; only
//          renderLaunchPlan, renderNewPricing and openRoleModal evaluate it in
//          the same function as the write.
//        · a call-graph hop walk has NO separating threshold: true rows reach at
//          0..6 hops (one UNREACHABLE at 8) while deliberately-wrong pairings
//          reach at 2..8, so threshold 4 certifies nonsense (disconnectGithub
//          "fenced" by operatorRouteAllowed). It can never work here, because
//          sendTestNotification's real fence is `testBtn.hidden = !canManage` —
//          a DOM VISIBILITY relation. This console fences by hiding elements,
//          and a call graph is blind to that by category.
{
  const declaresFn = (name) => {
    const n = name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    return new RegExp("\\bfunction\\s+" + n + "\\s*\\(").test(src) ||
      new RegExp("\\b(?:const|let|var)\\s+" + n +
        "\\s*=\\s*(?:async\\s+)?(?:function\\b|\\(|[A-Za-z_$][\\w$]*\\s*=>)").test(src);
  };
  const undeclared = PIN
    .filter((r) => r.predicate && !declaresFn(r.predicate))
    .map((r) => `  ${keyOf(r)} -> predicate ${r.predicate}`);
  if (undeclared.length) {
    die2([
      "FAIL(2): a pinned predicate names a function that app.js does not declare.",
      "  `predicate` is a pinned judgement, so a rename or deletion cannot reach it on its",
      "  own — the pin just keeps printing a dead name as if the affordance were still",
      "  fenced. Either restore the declaration or re-pin the row (and if the fence really",
      "  is gone, the row is now UNPREDICATED and EXPECT moves with it).",
      "",
      ...undeclared,
    ]);
  }
}

// (2k) RELATION ARITY. A PREDICATE CANNOT ANSWER A QUESTION IT NEVER RECEIVES.
//
//      THE CLASS, AND IT IS NOT DRIFT. (2g) above proves a pinned predicate
//      NAMES something app.js declares. It never asks what that something is
//      GIVEN. A gate whose authority is a RELATION over (actor, target) can
//      therefore sit behind a console predicate that only ever receives the
//      ACTOR — and on the actor axis the two genuinely AGREE, which is why
//      charter D409's 6-for-6 label measurement was right and still could not
//      see this. It is ARITY, not disagreement. Both member writes shipped for
//      four waves pinned `assignableRoles`, a one-parameter question, in front
//      of a server law that refuses the same admin on a peer and allows them on
//      a member — and every other arm in this file scored them PREDICATED.
//
//      BOTH SIDES ARE DERIVED, AND THAT IS THE WHOLE DESIGN. No hand-written
//      list of "the rank-relative routes" appears here and no pinned judgement
//      field carries the verdict: charter D460 mutation-proved that shape ships
//      rc 0 while announcing its own growth.
//        · SERVER: walk every .ex/.exs under the cloud lib root, mask comments,
//          strings, heredocs and sigils, find every CALL of the rank ladder's
//          strict comparator (module-qualified, or bare inside the module that
//          DEFINES it), resolve the ENCLOSING def/defp head and its arity by
//          counting top-level commas in its parameter parens. TREE-WIDE on
//          purpose — a future rank decision in a third module must not go
//          silently green because this arm was only told about two files.
//        · CONSOLE: resolve the row's pinned predicate to its `function`
//          declaration in app.js and read its PARAMETER LIST and body.
//
//      THE JOIN RUNS BOTH WAYS. Forward: a PIN row whose context_fn names a
//      derived rank-relative function must name a target-consulting predicate.
//      Inverse: a derived rank-relative function that NO row's context_fn names
//      is a FAILURE — otherwise DELETING a context_fn buys silence. That is the
//      same hole (2e) already refuses to leave open for an unmapped module.
//
//      A ` + `-JOINED context_fn IS RANK-RELATIVE IF **ANY** PART MATCHES. The
//      PATCH row reads `<update law> + <grant law>`, and the grant law does not
//      call the comparator at all (zero mentions in the authz module). An
//      all-parts rule would drop that row entirely — the louder half of the
//      defect, since PATCH is the law with no owner escape hatch.
//
//      TWO PARAMETERS IS NOT ENOUGH: THE SECOND MUST BE READ IN THE BODY. A
//      sham `f(actorRole, targetRole) { return assignableRoles(actorRole).length > 0 }`
//      declares a target and is decoration. And two rows naming DIFFERENT
//      derived server laws may not collapse onto ONE predicate: one boolean
//      cannot state two different laws — the remove law has an owner escape
//      hatch that the re-role law lacks, so they disagree on owner-vs-owner.
//
//      THE HONEST LIMIT, SAID HERE BECAUSE AN UNSTATED LIMIT IS THE SAME LIE.
//      This proves the predicate's SHAPE, not that the affordance CALLS it with
//      a target. A predicate correctly declared `(actorRole, targetRole)` but
//      invoked as `f(ctx.role)` passes this arm. The renderer that emits these
//      buttons cannot enter this census's population by construction — the
//      extractor keys on `api("VERB", …)` write CALL SITES, and a pure renderer
//      has none — so the call-side half is covered by the behavioural unit pin
//      in the console unit suite, not here. Do NOT read this arm as covering
//      the render path.
{
  const LADDER_FN = "outranks?";
  const LIB_ROOT = path.join(here, "../../lib");
  const rel = (f) => path.relative(LIB_ROOT, f);
  const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

  const exFiles = [];
  (function walk(dir) {
    let entries;
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of [...entries].sort((a, b) => (a.name < b.name ? -1 : 1))) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (/\.exs?$/.test(e.name)) exFiles.push(p);
    }
  })(LIB_ROOT);
  if (exFiles.length === 0) {
    die2([
      "FAIL(2k): no Elixir source found under the cloud lib root.",
      "  This arm derives the rank-relative server set from that tree. An empty walk is a",
      "  FOOTING failure, never an empty answer — read the root, not the verdict:",
      "    " + LIB_ROOT,
    ]);
  }

  // Blank out everything a `#`, a string, a heredoc or a sigil owns, keeping
  // every offset and newline so a match index still points into the original.
  // Without this the two prose mentions of the comparator that already live in
  // this module's @doc heredoc and in a `#` comment would each derive a phantom
  // rank-relative function, and the arm would red on its own reading.
  const SIGIL_CLOSE = { "(": ")", "[": "]", "{": "}", "<": ">" };
  const maskElixir = (s) => {
    const out = s.split("");
    const blank = (from, to) => {
      for (let i = from; i < to && i < s.length; i++) if (out[i] !== "\n") out[i] = " ";
    };
    for (let i = 0; i < s.length; i++) {
      const c = s[i];
      // `?#` / `?"` char literal. Only when `?` does not close an identifier —
      // `outranks?(` must never be read as a character.
      if (c === "?" && !/[A-Za-z0-9_]/.test(s[i - 1] || " ") && i + 1 < s.length && !/\s/.test(s[i + 1])) {
        blank(i, i + 2); i++; continue;
      }
      if (c === "#") {
        const nl = s.indexOf("\n", i);
        const end = nl < 0 ? s.length : nl;
        blank(i, end); i = end; continue;
      }
      if (s.startsWith('"""', i) || s.startsWith("'''", i)) {
        const q = s.slice(i, i + 3);
        const end = s.indexOf(q, i + 3);
        const stop = end < 0 ? s.length : end + 3;
        blank(i, stop); i = stop - 1; continue;
      }
      if (c === '"' || c === "'") {
        let j = i + 1;
        for (; j < s.length; j++) {
          if (s[j] === "\\") { j++; continue; }
          if (s[j] === c || s[j] === "\n") break;
        }
        blank(i, j + 1); i = j; continue;
      }
      if (c === "~" && /[a-zA-Z]/.test(s[i + 1] || "")) {
        let k = i + 1;
        while (k < s.length && /[a-zA-Z]/.test(s[k])) k++;
        const open = s[k];
        if (open !== undefined && (SIGIL_CLOSE[open] || open === '"' || open === "'" || open === "/" || open === "|")) {
          if (s.startsWith(open + open + open, k)) {
            const end = s.indexOf(open + open + open, k + 3);
            const stop = end < 0 ? s.length : end + 3;
            blank(i, stop); i = stop - 1; continue;
          }
          const close = SIGIL_CLOSE[open] || open;
          let j = k + 1;
          for (; j < s.length; j++) {
            if (s[j] === "\\") { j++; continue; }
            if (s[j] === close) break;
          }
          blank(i, j + 1); i = j; continue;
        }
      }
    }
    return out.join("");
  };

  // Arity by TOP-LEVEL COMMAS in the parameter parens, bracket-aware, so that
  // `%User{} = actor` is one parameter and a `when` guard on the next line is
  // outside the count. No parens at all is arity 0.
  const arityAt = (s, afterName) => {
    let i = afterName;
    while (i < s.length && /[ \t]/.test(s[i])) i++;
    if (s[i] !== "(") return 0;
    let depth = 0, commas = 0, seen = "";
    for (; i < s.length; i++) {
      const c = s[i];
      if (c === "(" || c === "[" || c === "{") { depth++; if (depth === 1) continue; }
      else if (c === ")" || c === "]" || c === "}") { depth--; if (depth === 0) break; }
      else if (c === "," && depth === 1) { commas++; continue; }
      if (depth >= 1) seen += c;
    }
    return seen.trim() === "" ? 0 : commas + 1;
  };

  const DEF_HEAD = new RegExp("^[ \\t]*(defp?)[ \\t]+([a-z_][A-Za-z0-9_]*[?!]?)", "gm");
  const DEFMODULE = /^[ \t]*defmodule[ \t]+([A-Za-z0-9_.]+)/gm;
  const CALL = new RegExp("(?:\\b[A-Z][A-Za-z0-9_]*(?:\\.[A-Za-z0-9_]+)*\\.)?\\b" + esc(LADDER_FN) + "[ \\t]*\\(", "g");
  const LADDER_SHAPE = new RegExp(
    "^[ \\t]*defp?[ \\t]+([a-z_][A-Za-z0-9_]*[?!]?)\\([^)\\n]*,[^)\\n]*\\)[ \\t]*,[ \\t]*do:[^\\n]*\\brank\\([^\\n]*[<>][^\\n]*\\brank\\(", "gm");

  const derived = new Map();
  const definesLadderIn = [];
  const renameCandidates = [];
  for (const file of exFiles) {
    const masked = maskElixir(fs.readFileSync(file, "utf8"));
    const heads = [];
    DEF_HEAD.lastIndex = 0;
    for (let d; (d = DEF_HEAD.exec(masked));) {
      heads.push({ index: d.index, kind: d[1], name: d[2], after: d.index + d[0].length });
    }
    const mods = [];
    DEFMODULE.lastIndex = 0;
    for (let d; (d = DEFMODULE.exec(masked));) mods.push({ index: d.index, name: d[1] });
    const definesLadder = heads.some((h) => h.name === LADDER_FN);
    if (definesLadder) definesLadderIn.push(file);
    LADDER_SHAPE.lastIndex = 0;
    for (let d; (d = LADDER_SHAPE.exec(masked));) renameCandidates.push(`${rel(file)}  def ${d[1]}/2`);
    CALL.lastIndex = 0;
    for (let c; (c = CALL.exec(masked));) {
      // A BARE call only counts inside the module that defines the comparator.
      // Elsewhere a bare name is a different function that happens to share it.
      if (!/\./.test(c[0]) && !definesLadder) continue;
      const owner = heads.filter((h) => h.index < c.index).pop();
      if (!owner) continue;
      if (owner.name === LADDER_FN) continue; // the comparator's own body
      const mod = mods.filter((x) => x.index < owner.index).pop();
      const short = mod ? mod.name.split(".").pop() : "?";
      const key = `${short}.${owner.name}/${arityAt(masked, owner.after)}`;
      if (!derived.has(key)) derived.set(key, { file, kind: owner.kind, calls: 0 });
      derived.get(key).calls++;
    }
  }
  const derivedKeys = [...derived.keys()].sort();

  // THE VACUITY FLOOR, FIRST. An empty derived set means zero rows to check and
  // an arm with nothing to say — which is D383/D409's failure mode exactly, and
  // it would re-open the very blindness this arm closes. It is never a green.
  if (derivedKeys.length === 0) {
    const stillThere = definesLadderIn.length > 0;
    die2([
      "FAIL(2k): the rank-relative server set derived EMPTY.",
      stillThere
        ? "  The ladder comparator is still DEFINED in the tree and NOTHING calls it — either the"
        : "  The ladder comparator is GONE from the tree under the name this arm derives from — it",
      stillThere
        ? "  callers were renamed or removed, or this arm's call form stopped matching them."
        : "  was almost certainly RENAMED, because a rank relation does not simply stop existing.",
      "",
      "  A silent empty set here is the D383/D409 failure mode: zero derived functions means",
      "  zero rows to join, and the arm would pass by having nothing to say. Footing failure.",
      "",
      "  comparator this arm derives from : " + LADDER_FN,
      "  lib root walked                  : " + LIB_ROOT + `  (${exFiles.length} .ex/.exs files)`,
      ...definesLadderIn.map((f) => "  still defined in                 : " + rel(f)),
      "",
      "  LIKELY RENAME — every 2-parameter def in the tree whose one-line body compares two",
      "  rank/1 reads with a strict inequality:",
      ...(renameCandidates.length
        ? [...new Set(renameCandidates)].map((c) => "    " + c)
        : ["    (none matched that shape — find the strict rank relation by hand and re-point LADDER_FN)"]),
    ]);
  }

  // THE DERIVED PRINT SITS BEHIND THE FLOOR AND IN FRONT OF THE JOINS, so a red
  // below is read against the same list a green prints.
  console.log("");
  console.log(`relation arity (2k): rank-relative server authority DERIVED tree-wide over ${exFiles.length} .ex/.exs ` +
    `file(s), from the enclosing defs of every ${LADDER_FN} caller:`);
  for (const k of derivedKeys) {
    const d = derived.get(k);
    console.log(`  ${pad(k, 40)}${d.calls} call site(s) in ${rel(d.file)}`);
  }

  const declOf = (name) => {
    const f = fns.find((x) => x.name === name);
    if (!f) return null;
    const open = src.indexOf("(", f.start);
    if (open < 0) return null;
    let depth = 0, close = -1;
    for (let i = open; i < src.length; i++) {
      const c = src[i];
      if (c === "(") depth++;
      else if (c === ")") { depth--; if (depth === 0) { close = i; break; } }
    }
    if (close < 0) return null;
    const params = src.slice(open + 1, close).split(",").map((s) => s.trim()).filter(Boolean)
      .map((s) => (/^[A-Za-z_$][\w$]*/.exec(s) || [s])[0]);
    const bodyOpen = src.indexOf("{", close);
    return { params, body: bodyOpen < 0 || bodyOpen >= f.end ? "" : src.slice(bodyOpen + 1, f.end) };
  };
  // Comment- and string-blind identifier read: a parameter named in a comment
  // or inside a message string is not a parameter the predicate CONSULTS.
  const stripJs = (s) => {
    let out = "", inS = null, escd = false;
    for (let i = 0; i < s.length; i++) {
      const c = s[i];
      if (inS) {
        if (escd) { escd = false; out += " "; continue; }
        if (c === "\\") { escd = true; out += " "; continue; }
        if (c === inS) inS = null;
        out += c === "\n" ? "\n" : " ";
        continue;
      }
      if (c === '"' || c === "'" || c === "`") { inS = c; out += " "; continue; }
      if (c === "/" && s[i + 1] === "/") {
        const nl = s.indexOf("\n", i);
        const stop = nl < 0 ? s.length : nl;
        out += " ".repeat(stop - i); i = stop - 1; continue;
      }
      if (c === "/" && s[i + 1] === "*") {
        const e = s.indexOf("*/", i);
        const stop = e < 0 ? s.length : e + 2;
        out += s.slice(i, stop).replace(/[^\n]/g, " "); i = stop - 1; continue;
      }
      out += c;
    }
    return out;
  };
  const reads = (body, ident) => new RegExp("\\b" + esc(ident) + "\\b").test(stripJs(body));

  const lawsOf = (r) => (r.context_fn ? contextParts(r.context_fn) : []).filter((p) => derived.has(p));
  const rankRows = PIN.filter((r) => lawsOf(r).length);
  const problems = [];
  const shown = new Map();

  for (const r of rankRows) {
    const key = keyOf(r);
    const laws = lawsOf(r).join(" + ");
    if (!r.predicate) {
      problems.push(`  ${key}`, `      law ${laws} is RANK-RELATIVE and this row is pinned UNPREDICATED —`,
        "      there is no console predicate at all, so none can consult the target.");
      continue;
    }
    const decl = declOf(r.predicate);
    if (!decl) {
      problems.push(`  ${key}`,
        `      predicate ${r.predicate} is not a \`function\` DECLARATION in app.js, so this arm cannot`,
        "      read its parameter list. (2g) only proves the name resolves. Give the predicate a",
        "      `function` declaration, or extend this arm to read the other binding form.");
      continue;
    }
    shown.set(key, decl);
    if (decl.params.length < 2) {
      problems.push(`  ${key}`,
        `      law ${laws} is a RELATION over (actor, target); predicate ` +
        `${r.predicate}(${decl.params.join(", ")}) declares ${decl.params.length} parameter(s).`,
        "      The target NEVER REACHES the predicate, so on the target axis the console cannot",
        "      be answering the server's question — it is answering a coarser one and agreeing");
      problems.push("      with the server only on the actor axis, which is why every other arm scores it green.");
      continue;
    }
    if (!reads(decl.body, decl.params[1])) {
      problems.push(`  ${key}`,
        `      predicate ${r.predicate} declares ${decl.params[1]} and never reads it; the target`,
        "      parameter is decoration. Arity alone is not consultation.");
      continue;
    }
  }

  // TWO ROWS, TWO DIFFERENT SERVER LAWS, ONE PREDICATE. One boolean cannot say
  // both: the remove law carries an owner escape hatch the re-role law lacks,
  // so they answer differently on owner-vs-owner. Collapsing them onto a single
  // console sibling ships one of the two answers wrong, by construction.
  const byPred = new Map();
  for (const r of rankRows) {
    if (!r.predicate) continue;
    const laws = lawsOf(r).slice().sort().join(" + ");
    if (!byPred.has(r.predicate)) byPred.set(r.predicate, []);
    byPred.get(r.predicate).push({ key: keyOf(r), laws });
  }
  for (const [pred, rows] of byPred) {
    const distinct = [...new Set(rows.map((x) => x.laws))];
    if (distinct.length > 1) {
      problems.push(`  PREDICATE COLLAPSE: ${pred} is pinned in front of ${distinct.length} DIFFERENT derived server laws:`);
      for (const x of rows) problems.push(`      ${pad(x.key, 44)}${x.laws}`);
      problems.push("      One boolean cannot state two different laws. Ship one console sibling per law.");
    }
  }

  // THE INVERSE JOIN. Without it, DELETING a context_fn is how you buy silence:
  // the row drops out of `rankRows` and the forward join has nothing to say.
  const namedByPin = new Set(PIN.flatMap((r) => (r.context_fn ? contextParts(r.context_fn) : [])));
  const orphans = derivedKeys.filter((k) => !namedByPin.has(k));
  for (const k of orphans) {
    problems.push(`  ORPHANED SERVER LAW: ${k} is rank-relative and NO pin row's context_fn names it.`,
      `      ${derived.get(k).calls} call site(s) in ${rel(derived.get(k).file)}. Either the console has a write`,
      "      call site in front of it that is not pinned with this context_fn, or a context_fn was",
      "      deleted. (2e) already refuses to skip an unmapped module; this refuses to skip an",
      "      unmapped LAW, for the same reason — a skip is where a claim would have been.");
  }

  if (problems.length) {
    die2([
      "FAIL(2k): a rank-relative server law is not matched by a target-consulting console predicate.",
      "",
      "  The server decides these against a strict rank ladder: whether THIS actor may act on",
      "  THIS target. That is a RELATION. A console predicate that never receives the target",
      "  cannot be evaluating it — and it will agree with the server on every actor-axis test",
      "  you write, which is exactly how this class survived a 6-for-6 agreement measurement.",
      "",
      "  This arm proves the predicate's SHAPE, not that the affordance CALLS it with a target.",
      "  Fixing the shape is necessary and not sufficient; the call side is the unit pin's.",
      "",
      ...problems,
      "",
      "  DERIVED server set (never a hand-written list):",
      ...derivedKeys.map((k) => `    ${k}`),
    ]);
  }

  console.log(`  ${rankRows.length} PIN row(s) sit in front of rank-relative authority; each names a target-consulting predicate.`);
  for (const r of rankRows) {
    const d = shown.get(keyOf(r));
    console.log(`    ${pad(keyOf(r), 44)}${r.predicate}(${d ? d.params.join(", ") : "?"})  →  ${lawsOf(r).join(" + ")}`);
  }
}

// (2i) THE FENCE PINS, MADE LOSABLE IN THE FIX DIRECTION (charter D540).
//
//      WHAT (2g) LEFT OPEN. (2g) drops every row whose `predicate` is null
//      BEFORE it checks anything, so it can only ever lose in the DELETE
//      direction: rename a live predicate and it reds; ship a REAL fence for an
//      unpinned row and the census stays byte-identical at rc 0. This wave
//      measured exactly that — a genuine providerCanWrite() fence for
//      #github-disconnect moved nothing — and the same asymmetry let SIX rows
//      go on printing "NONE — a member can click it" over a console that had
//      already fenced them. A number that cannot move when the disease is CURED
//      is not an instrument, it is a slogan.
//
//      WHAT IS PINNED, AND WHY IT IS A TRIPLE. A row that claims a fence pins
//      {band, read, decide} — the authority function, the function that reads
//      it, and the function that turns the answer into an offer. It is three
//      names and not one because this console SPLITS them on purpose (charter
//      D530): the band is read at the DOM mount and threaded, as a value, into
//      a pure helper that decides. A row is checked HERE because it pinned a
//      fence — never because it happens to carry a predicate string.
//
//      TWO SHAPES ARE REFUTED. Do not "upgrade" this arm into either.
//        · A CALL GRAPH. Charter D517 refuted it BY BUILDING IT: fail-green on
//          the clean tree, and six of seven "fences" resolving through
//          operatorRouteAllowed graph noise. There is no separating hop
//          threshold, and this console fences by HIDING ELEMENTS, which a call
//          graph is blind to by category. No hops are walked below.
//        · A BODY SCOPE over the pinned `fn`. Refuted by measurement:
//          openResurrectModal's own body contains ZERO occurrences of its band
//          — the read lives thousands of lines away in loadArchives. Span
//          containment reds 19 of the 22 true rows.
//
//      WHAT IT DOES INSTEAD — three pinned sub-checks and ONE DERIVED one:
//        (2i-1) band, every read, and decide are DECLARED in app.js, and the
//               row's `predicate` names the same band.
//        (2i-2) each read's body still CALLS the band.
//        (2i-3) decide's body still CONSULTS what the band answers, where the
//               band's SHAPE is DERIVED from its own returns, not typed here:
//               a STRING band must still be compared against one of its derived
//               values; an ARRAY band must still be asked whether it is EMPTY
//               (its members are a list, never a branch vocabulary); a BOOLEAN
//               band — seven of this console's nine — has no vocabulary at all,
//               so the row names the `value` the decide is given and the arm
//               proves the decide still BINDS it and still branches on it.
//        (2i-4) DERIVED ACCOUNTING over every live call site of every pinned
//               band: each enclosing function must be claimed by some row's
//               `read`. This is what reds when a row quietly reverts to no
//               fence, with no graph and no hop walk.
{
  // codeMask is module-level (see its own note): comments and string bodies
  // blanked, LENGTH PRESERVED, so every offset still maps to the same line.
  const code = codeMask(src);

  const declsOf = (name) => fns.filter((f) => f.name === name);
  const bodyOf = (f) => code.slice(f.start, f.end);
  const esc0 = (n) => n.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const readsOf = (r) => (Array.isArray(r.fence.read) ? r.fence.read : [r.fence.read]);

  const FENCED = PIN.filter((r) => r.fence);
  const BANDS = [...new Set(FENCED.map((r) => r.fence.band))];

  // A named hole, and every name on it must still be a live read site — a
  // stale exemption is a hole that has stopped even being honest about what it
  // covers, so it reds. Empty is the goal state, and for the instance-admin
  // band it is the ACTUAL state: all four of its read sites are claimed.
  const READ_EXEMPT = {
    // band: [{ fn: "<enclosing fn>", why: "<a stated reason, because a hole nobody named is a lie>" }]
    //
    // cch-w48-bl. The launch band is read by EIGHT functions and only two of
    // them stand in front of a write; the five below gate a DOOR into the
    // launch wizard, or a sentence about it, and this census pins rows at
    // WRITE call sites, so no row can honestly claim them. Each is a hole with
    // a reason. Note what the exemption does NOT excuse: the arm still demands
    // every name here be a LIVE read of the band, so deleting the read out of
    // any of the five reds (2i-4) as a stale exemption.
    launchAuthority: [
      { fn: "renderScopeMenu", why: "NAV, not a write: it omits the #scope-launch row from the scope menu on a determinate \"refuse\". The menu re-renders on every open, so it re-asks the band itself and has no repaint seam a row could claim" },
      { fn: "setHeaderLaunchHidden", why: "NAV, not a write: it sets `.hidden` on #overview-launch / #fleet-launch — the two header DOORS into the wizard. It is a one-line DOM setter shared by both buttons and by refreshLaunchOffers; the write it fronts is submitLaunchFlow, whose own fence (launchFlow) withholds the form behind these doors" },
      { fn: "refreshLaunchOffers", why: "NAV, not a write: it drives setHeaderLaunchHidden for those same two header doors after a fleet load, because that path never re-enters the wizard. Same affordance as setHeaderLaunchHidden, one hop up" },
      { fn: "paintOverviewHead", why: "COPY, not an affordance at all: the only thing this read changes is the text of #overview-sub — launchRefusalCopy().title on a determinate refusal, the shipped line otherwise. There is no control here to withhold, so there is nothing for a row to pin" },
      { fn: "paletteActionItems", why: "NAV, not a write: it filters the act-launch entry out of the palette on a determinate \"refuse\". The palette re-emits on every open and, like the scope menu, keeps the row on \"loading\"/\"failed\" rather than deleting an owner's action over a slow /v1/me" },
      // cch-r16-w11 — the SIXTH reader of the launch band, and the only one that
      // is neither a write nor a door: newWriteAuthority() is the NARROWING that
      // maps launchAuthority()'s five values onto adminWriteControlHtml's three.
      // It decides nothing itself and fronts no control; the three rows that DO
      // front a control (newVercelDeploy, newCreateRepo, newRenderFailed) claim
      // `newWriteAuthority` as their band and their own render functions as the
      // read, which is where (2i-2) checks the question is actually asked. A row
      // claiming THIS function as its launchAuthority read would be pinning the
      // adapter instead of the affordance.
      { fn: "newWriteAuthority", why: "NARROWING, not a write and not a door: it maps launchAuthority()'s five-valued band onto adminWriteControlHtml's three-valued one, failing closed (loading/failed/stale -> \"unknown\"). It fronts no control of its own — the three launch-wizard write rows pin the NEW_WRITE_BAND it produces, and their reads are the render functions that call it" },
    ],
  };

  if (!FENCED.length) {
    die2([
      "FAIL(2i): no PIN row pins a fence any more.",
      "  Arm (2i) is the only thing in this census that can red when a fence is SHIPPED or",
      "  NEUTERED. Emptying it silently would restore the exact one-directional blindness it",
      "  was built to remove, and every check below would pass over nothing.",
    ]);
  }

  // ── (2i-1) band, reads and decide DECLARED; predicate agrees with band ────
  {
    const bad = [];
    for (const r of FENCED) {
      const slots = [["band", r.fence.band], ["decide", r.fence.decide]]
        .concat(readsOf(r).map((n) => ["read", n]));
      for (const [slot, name] of slots) {
        if (!name) bad.push(`  ${keyOf(r)} -> ${slot} is empty`);
        else if (!declsOf(name).length) bad.push(`  ${keyOf(r)} -> ${slot} ${name} — no \`function ${name}(\` in app.js`);
      }
      if (r.predicate !== r.fence.band) {
        bad.push(`  ${keyOf(r)} -> predicate ${r.predicate === null ? "null" : r.predicate} but fence.band ${r.fence.band}`);
      }
    }
    if (bad.length) {
      die2([
        "FAIL(2i-1): a pinned fence names something app.js does not declare, or disagrees with its own row.",
        "  A fence is three names and they must all still be there: the band that answers, the",
        "  function that reads it, the function that decides the offer. This arm needs the BODIES,",
        "  so it wants a `function NAME(` declaration — converting one to a const arrow is a re-pin,",
        "  not a silent pass. And `predicate` must name the same band the fence does, or the printed",
        "  column and the checked fence are two different claims about one row.",
        "",
        ...bad,
      ]);
    }
  }

  // ── (2i-2) each READ still CALLS the band ────────────────────────────────
  //     This is the direction charter D430 proved live: delete the band read
  //     out of the render path and the shipped census did not move a byte.
  {
    const bad = [];
    for (const r of FENCED) {
      const call = new RegExp("\\b" + esc0(r.fence.band) + "\\s*\\(");
      for (const name of readsOf(r)) {
        const hit = declsOf(name).some((f) => call.test(bodyOf(f)));
        if (!hit) bad.push(`  ${keyOf(r)} -> read ${name} no longer calls ${r.fence.band}()`);
      }
    }
    if (bad.length) {
      die2([
        "FAIL(2i-2): a pinned read no longer reads its band.",
        "  The row still claims an offer-time fence, but the function that was supposed to ASK",
        "  the authority question does not ask it any more — so whatever the decide helper is",
        "  branching on, it is not this band's answer. Either restore the read, or drop the",
        "  fence and move the row back to UNPREDICATED (and move EXPECT with it).",
        "",
        ...bad,
      ]);
    }
  }

  // ── (2i-3) DECIDE still CONSULTS WHAT THE BAND ANSWERS ───────────────────
  //     The band's SHAPE is DERIVED from its own `return` statements, never
  //     typed here, and the shape picks which of three checks runs.
  //
  //       STRING  — some return carries a literal the band ANSWERS with.
  //                 Literals on the RIGHT of a comparison are blanked first:
  //                 `meCache.role === "owner"` is an INPUT the band reads, not
  //                 a value it can answer with, and counting it would widen the
  //                 vocabulary to the role names. The decide must compare
  //                 against one of the answered values. This is the shipped
  //                 arm, unchanged.
  //       ARRAY   — some return is an array literal. Its member strings are NOT
  //                 a branch vocabulary: assignableRoles answers
  //                 ["owner", "admin", "member"] and every consumer branches on
  //                 `.length`, never on a member, so a decide matching a member
  //                 literal would have passed BY ACCIDENT. The array arm demands
  //                 the EMPTINESS consult and accepts nothing else.
  //       BOOLEAN — no answered literal and no array literal. SEVEN of this
  //                 console's bands are `return someState() === "grant"`, so the
  //                 derived vocabulary is EMPTY. That emptiness used to die at
  //                 band level ("returns no string vocabulary at all"), which is
  //                 why the shipped arm could pin two bands and not nine: the
  //                 bands were not unpinnable, the ARM was string-only. A
  //                 boolean band has no vocabulary to enumerate; what it has is
  //                 a VALUE, and the decide must still consult it.
  //
  //     WHAT A BOOLEAN/ARRAY ROW DECLARES, and why this is still not a call
  //     graph (D517) or a body scope (D530): the row names `value` — the
  //     identifier the decide is GIVEN (`canWrite`, `opts.canManage`). No hop
  //     is walked and no span is contained; two regex teeth over the decide's
  //     own body, both the SAME mutation direction, "the decide stops
  //     consulting the value at all":
  //       · it must still BIND that name — a parameter of the decide, or a
  //         local it declares; and
  //       · its body must still use the name in a BRANCH position: `!v`,
  //         `if (v)`, `v ?`, `v &&`, `v ||`, `v === …`, `v.length`.
  //     Passing the value onward as a plain call argument is NOT a branch and
  //     does not satisfy this arm. A row whose decide is ALSO one of its own
  //     reads may omit `value`; then the consulted expression is the band CALL
  //     itself, which is the shape loadOperator ships and the only shape where
  //     there is no threaded identifier to name.
  //
  //     THE LIMIT THIS ARM STILL HAS, for the STRING shape, is PRINTED BY NAME
  //     beside every string band in the accounting below rather than left for
  //     the next reader to rediscover: it is an EXISTENCE check over the whole
  //     vocabulary, so neutering ONE arm of a multi-valued decide while another
  //     comparison survives is invisible here. That was measured, not feared —
  //     replacing only newLaunchOffer's `=== "grant"` and `=== "refuse"` forks
  //     left the census at exit 0 because its residual `=== "failed"` arm still
  //     satisfied "branches on SOME value". The print now names, per band and
  //     per decide, which values ARE compared and which are not, so the hole is
  //     stated in the census's own output on every clean run.
  const vocabOf = {};
  const shapeOf = {};
  const consultOf = {};   // row key -> what (2i-3) proved a boolean/array decide consults
  const comparedOf = {};  // string band -> decide -> the values it actually compares
  {
    const bad = [];
    for (const band of BANDS) {
      const body = declsOf(band).map(bodyOf).join("\n");
      const rets = [];
      const ret = /\breturn\b([^;]*)/g;
      let m;
      while ((m = ret.exec(body))) rets.push(m[1]);
      const vocab = new Set();
      for (const raw of rets) {
        const answered = raw.replace(/(===|!==|==|!=)\s*(?:"[^"\\]*"|'[^'\\]*')/g, "$1 0");
        const lits = answered.match(/"([^"\\]*)"|'([^'\\]*)'/g) || [];
        for (const l of lits) vocab.add(l.slice(1, -1));
      }
      vocabOf[band] = [...vocab];
      // An array LITERAL in answer position, never an index: `return roles[0]`
      // has a `[` too, and it answers a member, not a list. The literal is only
      // recognised where a VALUE may start — at the head of the return, or after
      // a ternary arm / an opening bracket / a comma / a logical operator.
      const ARRAY_LITERAL = /(^|[?:(,=]|&&|\|\|)\s*\[/;
      // SHAPE, in this order and for this reason: an array literal is checked
      // FIRST because its members survive the comparison blanking and would
      // otherwise be read as an answered vocabulary; BOOLEAN is the residual,
      // but a POSITIVE residual — a band that answers nothing, or answers an
      // object, is not silently treated as a boolean, it dies below.
      const exprs = rets.map((r) => r.trim()).filter((r) => r.length);
      if (!exprs.length) {
        shapeOf[band] = null;
        bad.push(`  band ${band} has no value-bearing \`return\` at all — it answers nothing, so no decide can be consulting it`);
      } else if (exprs.some((e) => ARRAY_LITERAL.test(e))) {
        shapeOf[band] = "array";
      } else if (vocabOf[band].length) {
        shapeOf[band] = "string";
      } else if (exprs.every((e) => !e.startsWith("{"))) {
        shapeOf[band] = "boolean";
      } else {
        shapeOf[band] = null;
        bad.push(`  band ${band} answers an OBJECT — (2i-3) classifies string, array and boolean bands and refuses to guess at this one`);
      }
    }

    // A dotted `value` is matched as a path with whitespace tolerated around
    // the dot, so `opts.canManage` and `opts . canManage` are the same claim.
    const pathRe = (v) => v.split(".").map(esc0).join("\\s*\\.\\s*");
    const BRANCH = (t) => [
      ["negation", new RegExp("!\\s*" + t)],
      ["if-test", new RegExp("\\bif\\s*\\(\\s*" + t + "\\s*\\)")],
      ["ternary", new RegExp(t + "\\s*\\?")],
      ["short-circuit", new RegExp(t + "\\s*(&&|\\|\\|)")],
      ["comparison", new RegExp(t + "\\s*(===|!==|==|!=)")],
      ["emptiness", new RegExp(t + "\\s*\\.\\s*length")],
    ];

    for (const r of FENCED) {
      const band = r.fence.band;
      const shape = shapeOf[band];
      if (!shape) continue; // the band-level die above already owns every row on it

      const body = declsOf(r.fence.decide).map(bodyOf).join("\n");

      if (shape === "string") {
        const vocab = vocabOf[band];
        const hit = vocab.filter((v) => new RegExp("(===|!==)\\s*[\"']" + esc0(v) + "[\"']").test(body));
        comparedOf[band] = comparedOf[band] || {};
        comparedOf[band][r.fence.decide] = hit;
        if (!hit.length) {
          bad.push(`  ${keyOf(r)} -> decide ${r.fence.decide} branches on none of ${band}'s values [${vocab.join(", ")}]`);
        }
        continue;
      }

      const named = r.fence.value || null;
      if (!named && !readsOf(r).includes(r.fence.decide)) {
        bad.push(`  ${keyOf(r)} -> ${band} is ${shape.toUpperCase()}-valued, so the row must name the \`value\` its decide ${r.fence.decide} is given — only a decide that is ALSO one of its own reads may omit it and consult the band call directly`);
        continue;
      }
      const token = named ? pathRe(named) : esc0(band) + "\\s*\\([^)]*\\)";
      const label = named || band + "()";

      if (named) {
        const root = named.split(".")[0];
        const header = /function\s+[A-Za-z_$][A-Za-z0-9_$]*\s*\(([^)]*)\)/.exec(body);
        const params = header ? header[1].split(",").map((p) => p.trim()) : [];
        const bound = params.includes(root) || new RegExp("\\b(var|let|const)\\s+" + esc0(root) + "\\b").test(body);
        if (!bound) {
          bad.push(`  ${keyOf(r)} -> decide ${r.fence.decide} no longer BINDS ${root}: the value this fence threads into it is neither a parameter nor a local, so whatever it renders, it is not the band's answer`);
          continue;
        }
      }

      const shapes = BRANCH(token).filter(([n]) => shape !== "array" || n === "emptiness");
      const hit = shapes.filter(([, re]) => re.test(body)).map(([n]) => n);
      consultOf[keyOf(r)] = { decide: r.fence.decide, label: label, shapes: hit };
      if (!hit.length) {
        bad.push(shape === "array"
          ? `  ${keyOf(r)} -> decide ${r.fence.decide} never asks whether ${label} is EMPTY — ${band} answers a LIST, whose members are not a branch vocabulary, so \`.length\` is the only consult that means anything here`
          : `  ${keyOf(r)} -> decide ${r.fence.decide} does not consult ${label} in any branch position — ${band} is BOOLEAN-valued, and a decide that never tests the value renders the same offer whatever the band answers`);
      }
    }

    if (bad.length) {
      die2([
        "FAIL(2i-3): a fence is still wired and no longer decides anything.",
        "  The read still asks the question and the answer still arrives — and then the decide",
        "  helper renders the same offer whatever it says. That is the NEUTERED fence: every",
        "  other arm of this census goes green over it, and a plain member gets the button back.",
        "  On a STRING band this check is a ratchet, not a proof: it asserts the comparison is",
        "  still THERE, not that its two arms are still right, and the accounting print names",
        "  which values each decide compares so the gap is never silent. On a BOOLEAN or ARRAY",
        "  band there is no vocabulary to compare against, so the claim is narrower and exact:",
        "  the decide BINDS the value the fence threads into it and still uses it in a branch.",
        "",
        ...bad,
      ]);
    }
  }

  // ── (2i-4) DERIVED ACCOUNTING over every live band call site ─────────────
  //     No graph, no hops: find where the band is actually CALLED, take the
  //     enclosing function, and demand some row claim it as a read.
  const accounting = [];
  {
    const orphans = [];
    const stale = [];
    for (const band of BANDS) {
      const claimed = new Set(FENCED.filter((r) => r.fence.band === band).flatMap(readsOf));
      const exempt = READ_EXEMPT[band] || [];
      const re = new RegExp("\\b" + esc0(band) + "\\s*\\(", "g");
      const seen = new Map(); // enclosing fn -> [lines]
      let m;
      while ((m = re.exec(code))) {
        // The band's own declaration is not a read of it.
        if (/\bfunction\s+$/.test(code.slice(Math.max(0, m.index - 40), m.index))) continue;
        const f = innermost(m.index);
        const name = f ? f.name : "(top level)";
        if (!seen.has(name)) seen.set(name, []);
        seen.get(name).push(lineOf(m.index));
      }
      if (!seen.size) {
        die2([
          "FAIL(2i-4): a pinned band is never called in app.js.",
          `  ${band} is pinned as the fence for ${claimed.size} read site(s) and the live file calls it`,
          "  nowhere. A fence nothing reads is not a fence; the rows that claim it are unpredicated.",
        ]);
      }
      for (const [name, lines] of seen) {
        const ex = exempt.find((e) => e.fn === name);
        if (!claimed.has(name) && !ex) {
          for (const l of lines) orphans.push(`  ${LABEL}:${l}  ${band}() is read in ${name}, which NO row claims as a fence read`);
        }
      }
      for (const e of exempt) {
        if (!seen.has(e.fn)) stale.push(`  READ_EXEMPT[${band}] holds ${e.fn}, which no longer reads the band at all`);
      }
      accounting.push({
        band: band,
        sites: [...seen.values()].reduce((n, l) => n + l.length, 0),
        readers: [...seen.keys()],
        claimed: [...claimed],
        exempt: exempt.map((e) => e.fn),
      });
    }
    if (orphans.length || stale.length) {
      die2([
        "FAIL(2i-4): an authority band is read somewhere no PIN row accounts for.",
        "  Every function that CALLS a pinned band is offering something on that band's answer.",
        "  If no row claims it as a `read`, either an affordance was fenced and never pinned, or a",
        "  row that used to pin this fence has quietly gone back to claiming nothing. Both are the",
        "  pin decaying away from the tree, which is the whole disease.",
        "",
        "  THE HONEST LIMIT, stated here because a gate that overstates its reach is the same lie",
        "  it is checking for: THIS ACCOUNTING IS OVER READ SITES, NOT OVER ROWS. Rows share reads —",
        "  on the instance screen a single read in loadInstance feeds the header, the updates panel",
        "  and the support card. So patchAutoupdate and submitAddSupport were found BY HAND, and",
        "  dropping either row's fence would leave this check green, because sibling rows still",
        "  claim the same read. This arm is anti-decay bookkeeping with derived teeth. It is NOT a",
        "  discovery instrument, and it cannot tell you which unpinned affordance to fence next.",
        "",
        ...orphans,
        ...stale,
        "",
        "  Fix it by PINNING (add the fence to the row that owns the affordance) or by naming the",
        "  hole in READ_EXEMPT with a reason. An unexplained exemption is worse than a red.",
      ]);
    }
  }

  // THE PRINT SITS BEHIND THE CHECKS, never in front of them — the overlay's
  // rule, for the overlay's reason: a summary printed ahead of its own gate
  // gets read as the verdict.
  console.log("");
  console.log(`fence accounting (charter D540): ${FENCED.length} of ${pinnedPredicated.length} predicated rows pin a {band, read, decide} triple`);
  for (const a of accounting) {
    console.log(`  ${a.band}  —  ${a.sites} live read site(s) in ${a.readers.length} function(s), ${a.claimed.length} claimed by rows` +
      (a.exempt.length ? `, ${a.exempt.length} exempt` : ", READ_EXEMPT empty") + ", 0 orphaned");
    const shape = shapeOf[a.band];
    if (shape === "string") {
      console.log(`    STRING-valued; vocabulary DERIVED from its returns: ${vocabOf[a.band].map((v) => '"' + v + '"').join(" · ")}`);
      // THE (2i-3) HOLE, PRINTED RATHER THAN REMEMBERED. This arm asks whether
      // SOME value is still compared, so a decide that compares two of five is
      // a decide whose other three arms can be neutered in silence. Naming the
      // uncompared values here costs nothing and stops the next reader having
      // to re-measure it on a mutant, which is how it was found.
      for (const [decide, hitv] of Object.entries(comparedOf[a.band] || {})) {
        const missed = vocabOf[a.band].filter((v) => !hitv.includes(v));
        console.log(`    (2i-3) is an EXISTENCE check: decide ${decide} compares ${hitv.length} of ` +
          `${vocabOf[a.band].length} — [${hitv.join(", ")}]` +
          (missed.length
            ? `; neutering ONLY the arm(s) for [${missed.join(", ")}] is INVISIBLE to this arm`
            : `; every value the band answers is compared, so no per-arm neuter hides behind this decide`));
      }
    } else {
      console.log(`    ${shape === "array" ? "ARRAY" : "BOOLEAN"}-valued — no branch vocabulary to derive, so (2i-3) checks the SHAPE instead` +
        (shape === "array" ? `: members [${vocabOf[a.band].join(", ")}] are a LIST, never a vocabulary, and only an emptiness consult counts` : ""));
      const said = new Set();
      for (const r of FENCED.filter((x) => x.fence.band === a.band)) {
        const c = consultOf[keyOf(r)];
        if (!c) continue;
        const line = `    (2i-3) decide ${c.decide} BINDS and consults ${c.label} — ${c.shapes.join(", ")}`;
        if (!said.has(line)) { said.add(line); console.log(line); }
      }
    }
    console.log(`    read sites: ${a.readers.join(", ")}`);
  }
  const unfenced = pinnedPredicated.filter((r) => !r.fence);
  const byBand = new Map();
  for (const r of unfenced) byBand.set(r.predicate, (byBand.get(r.predicate) || 0) + 1);
  console.log(`  NOT fence-pinned, so still LIMIT 1 and unchecked by (2i): ${unfenced.length} predicated row(s) across ` +
    `${byBand.size} band(s) — ` + [...byBand].map(([b, n]) => `${b} ×${n}`).join(", "));
  console.log("  The accounting is over READ SITES, not rows: rows share reads, so a row whose read a");
  console.log("  sibling already claims is NOT discovered here. Anti-decay bookkeeping, never discovery.");
}

// (2o) A PAINT-TIME BAND READ ON A VIEW loadMe CANNOT RE-ENTER (cch-w48-bl).
//
//      THE DEFECT, MEASURED TWICE IN ONE WAVE, ON TWO INDEPENDENTLY-BUILT
//      SLICES. cch-w48-s2 fenced #site-github on instanceAdminAuthority(), read
//      INLINE in loadSite. cch-w48-s3 fenced the GitHub card's Disconnect and
//      its Connect anchor on providerCanWrite(), read off loadGithub's mount.
//      Both read the band ONCE, at paint time, on a surface loadMe had no
//      repaint seam for — so a real ADMIN who deep-links before /v1/me answers
//      takes the CLOSED arm and keeps it for the whole page life. That is
//      charter D521's stranding shape, reproduced on two new surfaces BY THE
//      VERY FENCES meant to make this console honest. Both were caught BY HAND
//      in review, which does not scale: loadMe's success arm now carries eight
//      such seams and, until this arm, nothing derived the set.
//
//      WHAT IS DERIVED, AND OUT OF WHAT. Nothing below is a typed list except
//      the two named holes, and both of those are checked for staleness.
//        · THE BANDS — every distinct non-null `predicate` in the PIN that
//          app.js declares as a function. Not typed here: it grows the day a
//          row pins a new band, and shrinks when one is retired.
//        · THE applyRoute-ENTERED SET — read out of applyRoute's OWN DISPATCH
//          LITERAL: the `if (r.view === "…") …` chain, consequent by
//          consequent, brace-matched. IT IS NOT A CALL GRAPH, and it must never
//          become one. Charter D517 refuted that shape BY BUILDING IT: no hop
//          threshold separated a real fence from operatorRouteAllowed graph
//          noise, and this console fences by HIDING ELEMENTS, which a call
//          graph is blind to by category. ZERO hops are walked below.
//        · THE READERS — the enclosing function of every live call of every
//          band. The (2i-4) machinery exactly: codeMask so this file's own
//          prose cannot invent a read site, innermost() for the enclosure.
//        · THE SEAMS — the calls inside loadMe's SUCCESS arm, brace-matched
//          from `if (r.ok && r.data) {`. The failed arm answers a different
//          question (it is terminal) and is not read here.
//
//      THE RULE, and why it is over the WHOLE entry list. A view whose
//      dispatch entry reads a band is decided by that band at paint time. What
//      it means to PAINT that view is the entry list the literal names for it —
//      that list IS the definition — so every entry of such a view must be
//      re-enterable when the answer finally lands: loadMe's success arm calls
//      it, or calls a NAMED ALTERNATE that re-reads the same band, or the entry
//      is named in VIEW_SEAM_EXEMPT with a stated reason.
{
  const code = codeMask(src);
  const declsOf = (name) => fns.filter((f) => f.name === name);
  const esc0 = (n) => n.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const KEYWORDS = new Set(["if", "for", "while", "switch", "catch", "return", "function", "typeof", "new", "do", "else"]);
  const declared = new Set(fns.map((f) => f.name));
  // Only names app.js DECLARES count as calls: `history.replaceState(` and
  // `location.assign(` are in these consequents too, and counting them would
  // demand a loadMe seam for a browser API.
  const callsIn = (s) => [...new Set(
    [...s.matchAll(/\b([A-Za-z_$][\w$]*)\s*\(/g)]
      .map((m) => m[1])
      .filter((n) => !KEYWORDS.has(n) && declared.has(n)))];
  const braceSpan = (s, from) => {
    let d = 0, j = from;
    for (; j < s.length; j++) {
      if (s[j] === "{") d++;
      else if (s[j] === "}") { d--; if (!d) { j++; break; } }
    }
    return j;
  };

  // ── THE BANDS, derived from the PIN's own predicate column ───────────────
  const BANDS2O = [...new Set(PIN.map((r) => r.predicate).filter((p) => p && declsOf(p).length))].sort();
  if (!BANDS2O.length) {
    die2([
      "FAIL(2o): no PIN row names an authority band app.js declares.",
      "  This arm derives its band list from the `predicate` column. An empty list would make",
      "  every check below pass over nothing, which is the one failure mode a fail-closed gate",
      "  may not have.",
    ]);
  }

  // ── THE DISPATCH LITERAL ─────────────────────────────────────────────────
  const arDecls = declsOf("applyRoute");
  if (arDecls.length !== 1) {
    die2([
      "FAIL(2o): applyRoute is not a single `function applyRoute(` declaration in app.js.",
      `  Found ${arDecls.length}. The applyRoute-entered set is read out of this function's own`,
      "  dispatch literal; with no unique declaration there is nothing to read, and this arm",
      "  refuses rather than guessing. Re-point it — do NOT replace it with a call graph (D517).",
    ]);
  }
  const ar = arDecls[0];
  const arBody = code.slice(ar.start, ar.end);
  const DISPATCH = [];
  {
    const byView = new Map();
    const re = /if\s*\(\s*r\.view\s*===\s*"([A-Za-z0-9_-]+)"/g;
    let m;
    while ((m = re.exec(arBody))) {
      const close = arBody.indexOf(")", m.index + m[0].length);
      if (close < 0) continue;
      let i = close + 1;
      while (i < arBody.length && /\s/.test(arBody[i])) i++;
      const end = arBody[i] === "{" ? braceSpan(arBody, i)
        : (arBody.indexOf(";", i) < 0 ? arBody.length : arBody.indexOf(";", i) + 1);
      const row = byView.get(m[1]) || { view: m[1], line: lineOf(ar.start + m.index), entries: [] };
      row.entries = [...new Set(row.entries.concat(callsIn(arBody.slice(i, end))))];
      if (!byView.has(m[1])) { byView.set(m[1], row); DISPATCH.push(row); }
    }
  }
  if (!DISPATCH.length) {
    die2([
      "FAIL(2o): applyRoute no longer carries an `if (r.view === \"…\")` dispatch literal.",
      "  The router may have been refactored into a table object or a switch — both are fine",
      "  shapes, and both need THIS reader re-pointed at the new literal. What is NOT fine is",
      "  falling back to a call graph to find the view loaders (charter D517).",
    ]);
  }

  // ── THE READERS (the (2i-4) machinery, over every derived band) ──────────
  const readers2O = new Map(); // enclosing fn -> Set(band)
  for (const band of BANDS2O) {
    const re = new RegExp("\\b" + esc0(band) + "\\s*\\(", "g");
    let m;
    while ((m = re.exec(code))) {
      if (/\bfunction\s+$/.test(code.slice(Math.max(0, m.index - 40), m.index))) continue;
      const f = innermost(m.index);
      const name = f ? f.name : "(top level)";
      if (!readers2O.has(name)) readers2O.set(name, new Set());
      readers2O.get(name).add(band);
    }
  }
  const bandsRead = (fn) => readers2O.get(fn) || new Set();

  // ── loadMe's SUCCESS ARM ─────────────────────────────────────────────────
  const lmDecls = declsOf("loadMe");
  if (lmDecls.length !== 1) {
    die2([
      "FAIL(2o): loadMe is not a single `function loadMe(` declaration in app.js.",
      `  Found ${lmDecls.length}. Every re-entry seam this arm checks lives in loadMe's success`,
      "  arm; with no unique declaration the seam set would read EMPTY and this arm would red on",
      "  every view at once, which is a broken instrument, not a finding.",
    ]);
  }
  const lmBody = code.slice(lmDecls[0].start, lmDecls[0].end);
  const okAt = lmBody.search(/if\s*\(\s*r\.ok\s*&&\s*r\.data\s*\)\s*\{/);
  if (okAt < 0) {
    die2([
      "FAIL(2o): loadMe no longer opens its success arm with `if (r.ok && r.data) {`.",
      "  That brace-matched span IS the seam set. Re-point this reader at the new shape; do not",
      "  widen it to the whole function, because the FAILED arm's re-entries are a different",
      "  claim (a failed /v1/me is terminal and re-enters to paint the fault, not the grant).",
    ]);
  }
  const successArm = lmBody.slice(lmBody.indexOf("{", okAt), braceSpan(lmBody, lmBody.indexOf("{", okAt)));
  const SEAMS = new Set(callsIn(successArm));

  // ── THE TWO NAMED HOLES ──────────────────────────────────────────────────
  //
  // An ALTERNATE seam: loadMe re-enters something OTHER than the dispatch
  // entry, on purpose. It is not an exemption — the alternate is still demanded
  // by name, and it must still READ the band, or it is a repaint that never
  // re-asks the question and this arm says so.
  const SEAM_ALIAS = {
    loadInstance: {
      seam: "repaintInstanceAuthority",
      why: "cch-w46-s3/cch-w46-rv decided AGAINST re-entering the loader: reloadInstanceView() hard-returns on the usage and webhooks tabs, so re-entering would fix Overview and leave those two stranded — the exact bug the seam exists to close. repaintInstanceAuthority re-reads instanceAdminAuthority() and re-offers the rail, the header strip and the Updates panel on every tab",
    },
  };
  // A true EXEMPTION: an entry of a band-decided view that needs no seam at
  // all. Every entry states its reason, and a name here that has stopped being
  // a dispatch entry of a band-decided view reds below rather than passing.
  const VIEW_SEAM_EXEMPT = {
    loadCapabilityMatrix: {
      why: "READ-ONLY COPY, not an affordance: it paints #provider-matrix from GET /v1/providers/capabilities and offers no control at all — no write, no door, nothing an authority answer could withhold. There is no arm for a late /v1/me to flip, so a seam would re-issue a request to redraw identical bytes",
    },
  };

  const decided = DISPATCH.filter((d) => d.entries.some((e) => readers2O.has(e)));
  const decidedEntries = new Set(decided.flatMap((d) => d.entries));

  const missing = [];
  const stale = new Set();

  for (const [fn, ex] of Object.entries(VIEW_SEAM_EXEMPT)) {
    if (!ex.why || ex.why.length < 40) {
      stale.add(`  VIEW_SEAM_EXEMPT[${fn}] carries no stated reason. A hole nobody named is a lie.`);
    }
    if (!decidedEntries.has(fn)) {
      stale.add(`  VIEW_SEAM_EXEMPT[${fn}] is stale: ${fn} is no longer an entry of any band-decided view in ` +
        "applyRoute's dispatch literal, so the hole it excuses does not exist any more.");
    }
  }
  for (const [fn, al] of Object.entries(SEAM_ALIAS)) {
    if (!al.why || al.why.length < 40) {
      stale.add(`  SEAM_ALIAS[${fn}] carries no stated reason for re-entering ${al.seam} instead of ${fn}.`);
    }
    if (!decidedEntries.has(fn)) {
      stale.add(`  SEAM_ALIAS[${fn}] is stale: ${fn} is no longer an entry of any band-decided view in ` +
        "applyRoute's dispatch literal.");
    }
    if (!declsOf(al.seam).length) {
      stale.add(`  SEAM_ALIAS[${fn}] names ${al.seam}, which app.js does not declare.`);
    }
  }

  for (const d of decided) {
    const via = d.entries.filter((e) => readers2O.has(e));
    const viaBands = [...new Set(via.flatMap((e) => [...bandsRead(e)]))];
    for (const e of d.entries) {
      if (VIEW_SEAM_EXEMPT[e]) continue;
      const al = SEAM_ALIAS[e];
      const need = al ? al.seam : e;
      if (al && !viaBands.some((b) => bandsRead(al.seam).has(b))) {
        stale.add(`  SEAM_ALIAS[${e}] names ${al.seam} as the alternate seam for #${d.view}, but ${al.seam} no ` +
          `longer reads any of that view's bands [${viaBands.join(", ")}] — it repaints without re-asking, so it ` +
          "cannot heal a surface that was painted on the unknown answer.");
      }
      if (!SEAMS.has(need)) {
        missing.push(`  ${LABEL}:${d.line}  #${d.view} is decided at paint time by ${viaBands.join(", ")} ` +
          `(read in ${via.join(", ")}); applyRoute enters ${e} to paint it; loadMe's success arm never re-enters ` +
          (al ? `${need} — ${e}'s pinned alternate seam.` : `${e}.`) +
          `  STRANDED SURFACE: ${e}. A deep link paints it before /v1/me answers, the fence takes its ` +
          "closed arm, and nothing re-decides for the rest of the page life.");
      }
    }
  }

  if (missing.length || stale.size) {
    die2([
      "FAIL(2o): a view is fenced on an authority band it reads ONCE, at paint time, with no loadMe re-entry.",
      "  This is charter D521's stranding shape. The band answers /v1/me; a deep link paints the view",
      "  BEFORE that answer arrives; the fence reads the band once and fails closed; and nothing on the",
      "  page ever asks again. The user is a real admin looking at the member surface until they reload.",
      "",
      "  THE HONEST LIMIT, written here because a gate that overstates its reach is the same lie it is",
      "  checking for: THIS ARM CLASSIFIES A VIEW ONLY WHEN A DISPATCH ENTRY ITSELF READS A BAND. A view",
      "  whose band read lives one mount deeper is INVISIBLE to it — loadNotifications paints",
      "  renderNotifications, which reads notifCanManage; loadMembers paints memberRowHtml, which reads",
      "  canRemoveMember — and neither view is classified here. That blindness is DELIBERATE: the only",
      "  way to see through the mount is a call graph, and charter D517 refuted that shape by building",
      "  it (no hop threshold separates a fence from operatorRouteAllowed noise, and this console fences",
      "  by HIDING ELEMENTS, which a graph cannot see at all). Note what that costs: loadGithub — one of",
      "  the two specimens this arm was built for — is caught ONLY because its SIBLING entry loadProviders",
      "  reads a band and the literal names both under #providers. Had #providers entered loadGithub",
      "  alone, this arm would have missed the very defect it exists for. It is anti-decay bookkeeping",
      "  over the entries the literal names, NEVER a discovery instrument for the reads below them.",
      "",
      ...missing,
      ...[...stale],
      "",
      "  Fix it by adding the re-entry to loadMe's SUCCESS arm (the eight seams already there are the",
      "  pattern), or by naming the hole in VIEW_SEAM_EXEMPT with a reason, or — when loadMe deliberately",
      "  re-enters something else — by pinning that in SEAM_ALIAS. An unexplained exemption is worse",
      "  than a red.",
    ]);
  }

  // The print sits BEHIND the checks, never in front of them.
  console.log("");
  console.log(`loadMe re-entry accounting (cch-w48-bl): applyRoute's DISPATCH LITERAL names ${DISPATCH.length} views ` +
    `(no call graph — D517); ${decided.length} of them are decided at paint time by a band a dispatch entry reads`);
  console.log(`  bands DERIVED from the PIN's predicate column: ${BANDS2O.join(" · ")}`);
  console.log("  the literal, verbatim (view -> the functions applyRoute enters to paint it):");
  for (const d of DISPATCH) {
    console.log(`    ${LABEL}:${d.line}  ${d.view} -> ${d.entries.join(", ") || "(nothing app.js declares)"}` +
      (decided.includes(d) ? "   [BAND-DECIDED]" : ""));
  }
  for (const d of decided) {
    const via = d.entries.filter((e) => readers2O.has(e));
    const viaBands = [...new Set(via.flatMap((e) => [...bandsRead(e)]))];
    console.log(`  ${d.view}  —  ${viaBands.join(", ")} read in ${via.join(", ")}`);
    for (const e of d.entries) {
      const al = SEAM_ALIAS[e];
      console.log(`    ${e}: ` + (VIEW_SEAM_EXEMPT[e] ? "EXEMPT — " + VIEW_SEAM_EXEMPT[e].why.slice(0, 96) + "…"
        : al ? `re-entered as ${al.seam} (alias), which re-reads ${[...bandsRead(al.seam)].join(", ")}`
        : "re-entered by loadMe's success arm"));
    }
  }
  console.log(`  loadMe success-arm seams, DERIVED: ${[...SEAMS].join(", ")}`);
  console.log("  A view is classified only when a DISPATCH ENTRY reads the band itself. A read one mount");
  console.log("  deeper (renderNotifications, memberRowHtml) is invisible here, on purpose — D517.");
}

// (2l) THE NULL-PIN DECAY ARM — PLUMBING DERIVED BY EXECUTION (charter D428).
//
//      THE STRUCTURAL DEFECT IT CLOSES. (2g) is a filter over
//      `PIN.filter((r) => r.predicate && !declaresFn(r.predicate))` — the
//      `r.predicate &&` drops every `predicate: null` row BEFORE the check
//      runs. So its decay is ONE-DIRECTIONAL BY CONSTRUCTION: a non-null pin
//      that rots is caught, and a null pin that becomes FALSE — i.e. SOMEBODY
//      SHIPS A GUARD, which is this epic's entire purpose — is invisible to it
//      and to every other arm that keys on `predicate` being truthy. Every
//      slice this epic merges made the census a little more false, silently.
//      (2i) closed that in the fix direction for rows that pin a `fence`; this
//      arm closes it for D428's seven WITHOUT trusting the pin at all, by
//      going and asking the shipped code.
//
//      THE DERIVATION IS AN EXECUTION, NOT A GREP. app.js is booted in a vm
//      exactly as __app.test.mjs boots it (document.readyState "loading", so
//      init() never binds), its pure models are taken off __bpTestHook, and
//      each of D428's seven verbs is rendered TWICE — once with the authority
//      answer "grant" and once with "refuse". The row's own MOUNT HOOK (the
//      attribute or id the wiring binds on) must be PRESENT on grant and
//      WITHHELD on refuse. That answer is `derived_plumbed`, and the arm
//      requires
//
//          derived_plumbed === (pin.predicate !== null)
//
//      in BOTH directions. It is the DISAGREEMENT that reds, never a column
//      reaching N (charter D430).
//
//      THE FILING'S OWN MECHANISM WAS RE-DERIVED, AND HALF OF IT WAS FALSE.
//      The row prescribed "check arity >= 3 and that it echoes `authority`".
//      That holds for exactly one of the three models — lifecycleActionsModel
//      takes (capPayload, bp, authority, authorityState) and echoes the answer
//      back on the model. instanceHeaderHtml and updatePanelHtml both take
//      (bp, authority): arity 2, authority plumbed as the LAST parameter, and
//      neither echoes it as a field. An arity test would have manufactured six
//      false reds against a console that is correctly fenced. Rendering the
//      offer and reading the hook is the shape that survives contact, and it
//      is strictly stronger: it measures whether the answer CHANGES THE OFFER.
//
//      THE ROW'S CITED LIVE RED IS ALSO STALE, AND SAYING SO IS THE POINT. It
//      quotes a census printing `DELETE /v1/barkparks/:*  ELEVATED! NONE — a
//      member can click it` for runDecommission. That row now pins the
//      instanceAdminAuthority band with a fence, and the derivation agrees
//      with it. So this arm is GREEN on arrival, as an anti-decay ratchet
//      should be — its losability is proven by MUTATION in both directions
//      (see the two mutations named in the slice's PR), not by a standing red.
//
//      ── LIMITS OF THIS ARM. TWO, AND THE NEXT READER INHERITS THEM ────────
//
//      LIMIT A — IT IS A RATCHET UNDER REVIEW DISCIPLINE, NOT A PROOF. A
//      builder can still green it by writing `predicate: null` back onto a
//      corrected row. That edit is self-incriminating — it declares a shipped
//      guard gone — but it IS a string edit, and nothing here can stop it.
//
//      LIMIT B — IT DERIVES FROM THE MODEL ONLY AND CANNOT SEE A SEVERED
//      MOUNT. A mount that passes a literal "grant" into the model renders the
//      hook, passes this arm, and passes __app.test.mjs. Only smoke's
//      panel-overview-member scenario — a real member actor, rendering the
//      real page — catches that class. THE MEMBER-ACTOR SCENARIO STAYS THE
//      FENCE for it; this arm is anti-decay bookkeeping beside it, never
//      instead of it.
//
//      NOT RUN IN A FIXTURE MODE. The fixture files are hand-written call-site
//      shapes, not a bootable console — executing one would prove nothing and
//      throw. The argv override is honoured, so a mutation driver can still
//      point this arm at a patched COPY of app.js.
if (!FIXTURE_MODE) {
  // The seven D428 names, and for each the model that decides its offer plus
  // the mount hook the wiring binds on. `bp` is the smallest instance shape
  // that reaches the offer at all — a fixture that does not reach it would
  // report "withheld" for grant AND refuse, which is indistinguishable from a
  // fence, so each probe is checked for reaching its own hook on grant first.
  const LIVE_BOX = { id: "bp-1", name: "acme", host: "acme.example.com", provider: "hetzner", slug: "acme" };
  const withBox = (over) => Object.assign({}, LIVE_BOX, over);

  const D428_PROBES = [
    // cch-w46-bl: the LIVE arm's own bytes, not the shared identity. See the
    // pin's note above — a bare `data-life-verb` is now emitted by BOTH arms,
    // so probing it would have reported a refused, disabled ghost as an offer.
    { fn: "runDecommission", hook: 'data-life-verb="decommission" data-life-name=',
      render: (h, a) => h.lifecycleActionRowHtml(h.lifecycleActionsModel(undefined, LIVE_BOX, a)),
      needs: ["lifecycleActionRowHtml", "lifecycleActionsModel"] },
    { fn: "removeInstance", hook: "inst-remove-retry",
      render: (h, a) => h.instanceHeaderHtml(withBox({ deprovision_status: "failed" }), a),
      needs: ["instanceHeaderHtml"] },
    { fn: "updateInstance", hook: "inst-update",
      render: (h, a) => h.instanceHeaderHtml(withBox({ update_state: "behind", update_latest_release: "1.2.3" }), a),
      needs: ["instanceHeaderHtml"] },
    { fn: "attachDomain", hook: "inst-domain",
      render: (h, a) => h.instanceHeaderHtml(LIVE_BOX, a),
      needs: ["instanceHeaderHtml"] },
    { fn: "rollbackInstance", hook: "data-rollback",
      render: (h, a) => h.updatePanelHtml(LIVE_BOX, a),
      needs: ["updatePanelHtml"] },
    { fn: "patchAutoupdate", hook: "data-au",
      render: (h, a) => h.updatePanelHtml(withBox({ channel: "stable" }), a),
      needs: ["updatePanelHtml"] },
  ];

  // THE SHORTER LIST, NOT THE LONGER ONE. D428 names SEVEN and this arm derives
  // six. The seventh is named here with its reason rather than quietly absent,
  // because an unexplained gap in a seven-row law is the same fail-open shape
  // (2g) had. It is a RATCHET IN BOTH DIRECTIONS: adding an entry reds, and so
  // does an entry that becomes derivable — export its model and this list must
  // shrink in the same commit.
  const D428_UNDERIVABLE = [
    { fn: "retryInstance",
      why: "its two offer sites are the timeline's docked retry and the verify note's reprovision " +
           "control. Both are drawn by adminWriteControlHtml from inside DOM mounts that READ the " +
           "band themselves rather than taking the answer as a parameter, so there is no authority " +
           "argument to vary and nothing to render twice. adminWriteControlHtml — the function that " +
           "actually withholds the hook — is the one that would make this derivable, and it is not " +
           "on the hook. Export it and this entry moves into D428_PROBES.",
      // The name whose ABSENCE from the hook is the reason. The two mounts ARE
      // exported and deliberately not listed: exporting a mount changes nothing
      // here, because a mount that reads the band internally still takes no
      // answer to vary. It is the DECIDE function that unblocks this row.
      absent_hooks: ["adminWriteControlHtml"] },
  ];

  const D428_SEVEN = D428_PROBES.map((p) => p.fn).concat(D428_UNDERIVABLE.map((p) => p.fn));
  if (D428_SEVEN.length !== 7) {
    die2([
      "FAIL(2l): D428 names seven elevated lifecycle verbs and this arm accounts for " + D428_SEVEN.length + ".",
      "  Derived and underivable together must sum to the charter's seven. A verb that left the",
      "  charter leaves this arm in the same commit, with the charter row that removed it named.",
    ]);
  }

  // Boot app.js the way __app.test.mjs does: `readyState: "loading"` keeps
  // DOMContentLoaded from ever firing, so init() never binds and nothing here
  // touches the network or a timer.
  const hooks = {};
  let bootError = null;
  try {
    const vm = (await import("node:vm")).default;
    const noop = () => {};
    const inertEl = {
      addEventListener: noop, removeEventListener: noop, setAttribute: noop, removeAttribute: noop,
      classList: { add: noop, remove: noop, toggle: noop, contains: () => false },
      style: {}, hidden: false, value: "", innerHTML: "", textContent: "",
      querySelector: () => null, querySelectorAll: () => [],
    };
    const storage = { getItem: () => null, setItem: noop, removeItem: noop };
    const sandbox = {
      __bpTestHook(h) { Object.assign(hooks, h); },
      document: {
        readyState: "loading",
        addEventListener: noop, removeEventListener: noop,
        querySelector: () => null, querySelectorAll: () => [], getElementById: () => null,
        createElement: () => ({ ...inertEl }),
        documentElement: { ...inertEl, getAttribute: () => null },
        body: { ...inertEl, appendChild: noop },
      },
      window: { addEventListener: noop, removeEventListener: noop, open: () => null,
        matchMedia: () => ({ matches: false, addEventListener: noop }) },
      location: { hash: "", pathname: "/", search: "", origin: "http://localhost" },
      localStorage: storage, sessionStorage: storage, navigator: {},
      URL: URL, URLSearchParams: URLSearchParams,
      fetch: () => Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({}) }),
      EventSource: function () { return { addEventListener: noop, close: noop }; },
      setTimeout: noop, clearTimeout: noop, setInterval: () => 1, clearInterval: noop,
      console,
    };
    sandbox.globalThis = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(src, sandbox);
  } catch (e) {
    bootError = e;
  }

  if (bootError || !Object.keys(hooks).length) {
    die2([
      "FAIL(2l): app.js could not be executed, so authority plumbing cannot be DERIVED.",
      "  This arm is the only thing in this census that asks the shipped code a question instead",
      "  of reading a pin. A boot that throws is not a pass — it is the arm going blind, which is",
      "  exactly the fail-open shape it exists to remove.",
      "",
      "  " + (bootError ? String(bootError.message).slice(0, 200) : "__bpTestHook was never called"),
    ]);
  }

  const complaints = [];

  for (const probe of D428_PROBES) {
    const pin = PIN.filter((r) => r.fn === probe.fn)[0];
    if (!pin) {
      complaints.push(`  ${probe.fn} — D428 names this verb and no PIN row carries it.`);
      continue;
    }
    const missing = probe.needs.filter((n) => typeof hooks[n] !== "function");
    if (missing.length) {
      complaints.push(
        `  ${probe.fn} — its model(s) left __bpTestHook: ${missing.join(", ")}. The plumbing can no ` +
        "longer be derived, so this arm cannot vouch for the row either way. Re-export, or move the " +
        "row to D428_UNDERIVABLE with the reason.");
      continue;
    }

    let onGrant, onRefuse, renderError = null;
    try {
      onGrant = String(probe.render(hooks, "grant"));
      onRefuse = String(probe.render(hooks, "refuse"));
    } catch (e) {
      renderError = e;
    }
    if (renderError) {
      complaints.push(`  ${probe.fn} — rendering its offer threw: ${String(renderError.message).slice(0, 160)}`);
      continue;
    }

    // NON-VACUITY, FIRST. A fixture that no longer reaches the offer renders
    // the hook on NEITHER answer, which reads exactly like a fence. Without
    // this the whole arm could go quietly green on a shape change.
    if (!onGrant.includes(probe.hook)) {
      complaints.push(
        `  ${probe.fn} — the probe never reached its own offer: the mount hook \`${probe.hook}\` is ` +
        "absent even on `grant`. A probe that cannot render the control cannot tell a fence from a " +
        "shape change, so this reds rather than passing. Fix the probe's instance fixture, or rename " +
        "the hook here in the same commit the console renamed it.");
      continue;
    }

    const derived_plumbed = !onRefuse.includes(probe.hook);
    const pinned_predicated = pin.predicate !== null && pin.predicate !== undefined;

    if (derived_plumbed !== pinned_predicated) {
      complaints.push(
        `  ${probe.fn} — DERIVED plumbed: ${derived_plumbed}, PIN predicated: ${pinned_predicated}. ` +
        (derived_plumbed
          ? `The console WITHHOLDS \`${probe.hook}\` on a refusal — the guard is SHIPPED — and the pin ` +
            "still says this row has no predicate. This is the direction (2g) could never see: the " +
            "row reads as an unguarded affordance over a console that guards it. Re-pin the row."
          : `The console still emits \`${probe.hook}\` on a refusal — a refused member gets the mount ` +
            "hook — and the pin claims a predicate. Either the fence was severed or the pin was " +
            "always wishful. Restore the fence, or set the row's predicate to null and say why."));
    }
  }

  for (const row of D428_UNDERIVABLE) {
    const nowPresent = row.absent_hooks.filter((n) => typeof hooks[n] === "function");
    if (nowPresent.length) {
      complaints.push(
        `  ${row.fn} — listed as UNDERIVABLE, but ${nowPresent.join(", ")} is on __bpTestHook now. The ` +
        "reason this row was excused has stopped being true. Move it into D428_PROBES with a hook and " +
        "a fixture; the excused list only ever gets SHORTER.");
    }
  }

  if (complaints.length) {
    die2([
      "FAIL(2l): derived authority plumbing disagrees with the pin.",
      "  Each line below is a DISAGREEMENT between what app.js does when it is handed a refusal and",
      "  what the PIN row says about it. Neither side is privileged — read the console, then fix",
      "  whichever half is lying.",
      "",
      ...complaints,
    ]);
  }

  console.log("");
  console.log(`(2l) authority plumbing DERIVED BY EXECUTION for ${D428_PROBES.length} of D428's seven: ` +
    "each offer rendered on `grant` and on `refuse`, and the mount hook's presence agrees with the pin.");
  console.log(`     ${D428_UNDERIVABLE.length} excused and named (${D428_UNDERIVABLE.map((r) => r.fn).join(", ")}) — that list only shrinks.`);
  console.log("     LIMIT: the model only. A severed MOUNT passing a literal \"grant\" renders the hook and");
  console.log("     passes here — smoke's member-actor scenario stays the fence for that class.");
}

// (2h) THE HEADER'S OWN CLAIM, MADE LOSABLE (cch-w47-rv).
//
//      The header at the top of this file asserts, flatly, that NO LINE NUMBER
//      IS WRITTEN DOWN HERE. Charter D528 made that true of the PIN rows and
//      of the printed router lines — and left SEVEN behind in prose that
//      nothing read and nothing could red: five `note:` strings naming
//      router.ex lines for the inline-cond sites, the excluded local-binding
//      site, and the two /v1/auth/device routes. Every one of them was already
//      stale (the notes said 2058/4302/4360/8082/8290 against a router that
//      derives 2140/4396/4458/8312/8525), which is precisely the defect class
//      the D528 half-A deletion existed to remove — a claim of derivation with
//      typed decoys underneath it.
//
//      So the claim is now a CHECK. This arm reads THIS file's own bytes and
//      refuses any `<source file>:<digits>` literal. The derived prints are
//      untouched by it: they are built at run time from template literals
//      (`router.ex:${...}`, `${LABEL}:${s.line}`), so the SOURCE carries no
//      digits for this regex to find. It fails LOUD rather than silently
//      tolerating the next one somebody types into a comment.
{
  const selfSrc = fs.readFileSync(new URL(import.meta.url), "utf8");
  const written = [];
  selfSrc.split("\n").forEach((text, i) => {
    const m = /\b(app\.js|router\.ex|index\.html|app\.css|[A-Za-z0-9_-]+\.mjs):\d+/.exec(text);
    if (m) written.push(`  __binding_census.mjs:${i + 1}  ${m[0]}   ${text.trim().slice(0, 96)}`);
  });
  if (written.length) {
    die2([
      "FAIL(2h): a line number is written down in this file.",
      "",
      "  The header of this file claims that every line number it prints is DERIVED and that",
      "  none is recorded here. A typed `file:NNNN` breaks that claim the moment a sibling",
      "  shifts — and nothing else in this census can red on it, which is how the previous",
      "  seven survived, all seven of them stale.",
      "",
      "  Name the CONTENT instead (a function name, a route, the grep that finds it), or let",
      "  the derived print own the numeral. Never restate a numeral this file cannot check.",
      "",
      ...written,
    ]);
  }
}

// ── (1) THE SET DIFF. ADD and REMOVE. Never a count. ────────────────────────
const liveKeys = [...seenByKey.keys()];
const pinKeys = [...pinByKey.keys()];
const arrivals = liveKeys.filter((k) => !pinByKey.has(k));
const departures = pinKeys.filter((k) => !seenByKey.has(k));

if (arrivals.length || departures.length) {
  console.error("");
  console.error("FAIL(1): the console's write call-site set does not match the pin.");
  console.error("");
  for (const k of arrivals) {
    const s = seenByKey.get(k);
    console.error(`  ADDED     ${LABEL}:${s.line}  ${s.verb} ${s.route}  (in ${s.fn})`);
    console.error("            A write affordance nothing predicts. If the route is above plain team");
    console.error("            membership, a member will see this button and be refused — put a client");
    console.error("            predicate in front of it. Then pin the row, with its tier and predicate.");
  }
  for (const k of departures) {
    const r = pinByKey.get(k);
    // No line number here, and that is not an omission: the site is GONE from
    // the live file, so there is nothing to derive it from. `${r.fn}` is the
    // key's own half and stays true. Printing a remembered line would be the
    // one number in this report that no live file backs.
    console.error(`  REMOVED   ${r.verb} ${r.route}  (in ${r.fn}, no longer present in ${LABEL})`);
    console.error("            Its PIN row now describes a tree that no longer exists. Delete the row in");
    console.error("            the same commit that removed the call site, so the pin stays a description.");
  }
  console.error("");
  console.error(`  pinned (${pinKeys.length}) · live (${liveKeys.length})`);
  console.error("  NOTE: the population SIZE is not the gate. A commit that predicates one affordance and");
  console.error("  ships another unpredicated keeps it identical — which is why this is a SET DIFF (D383).");
  process.exit(1);
}

console.log("");
console.log(`OK: all ${sites.length} console write call sites resolve to a route and match the ${PIN.length}-row pin.`);
console.log(`    ${pinnedElevated.length} are elevated above plain member; ${pinnedUnpredicated.length} of those are still unpredicated (owned, not fixed here).`);
process.exit(0);
