package cli

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/FRIKKern/barkpark/internal/apiclient"
	"github.com/FRIKKern/barkpark/internal/httpx"
	"github.com/FRIKKern/barkpark/internal/manifest"
	"github.com/FRIKKern/barkpark/internal/textcut"
	"github.com/mattn/go-isatty"
)

// cliVersion is the binary's CLI version, surfaced by `barkpark version` and
// compared against the manifest's advertised min_cli floor by minCLICheck
// (min_cli_gate.go) — an ADVISORY report on `bp capabilities`, never a refusal.
// This comment previously claimed a "min_cli gate"; there was none, at any call
// site, which is exactly how an inert guard reads as a working one.
// Injected at release time via -ldflags -X (see Makefile LDFLAGS); "dev" for
// plain `go build` builds, which makes untagged binaries self-evident in bug
// reports — and which minCLICheck treats as UNKNOWN, never as satisfied.
var cliVersion = "dev"

// cliCommit and cliDate are release-build provenance, injected alongside
// cliVersion. Empty on dev builds; surfaced only in `bp version -o json` so the
// human output shape stays `barkpark <version>`.
var (
	cliCommit = ""
	cliDate   = ""
)

// manifestRequest is the fully resolved HTTP request for one manifest command:
// method + absolute URL + headers + the body (or a streaming reader for a
// multipart media upload). It is what buildManifestRequest produces and
// sendManifestRequest consumes — the seam between "resolve the request" and
// "send it" that lets both the CLI render path and the headless MCP dispatch
// path share one build+send pipeline without either writing to stdout.
type manifestRequest struct {
	method  string
	url     string
	headers map[string]string
	body    []byte
	stream  io.Reader // non-nil only for a streamed multipart media upload

	// warnings are non-fatal notices the caller must surface on stderr before
	// the request goes out. buildManifestRequest is writer-less (it is shared
	// with the headless MCP dispatch), so a notice it discovers rides out here
	// rather than being printed in place. Today's only producer is
	// unusedStdinNotice.
	warnings []string

	// ledger, when non-nil, is the retry + re-read-before-retry policy for a
	// TASK LEDGER WRITE (claim/next/close/stamp/pulse/release — see
	// tasks_write_retry.go). It is attached HERE, on the shared request, rather
	// than in runCommand, because this struct is the ONE seam both the CLI
	// dispatch and the headless MCP dispatch pass through: attaching it here is
	// what makes the MCP task_* write tools inherit the policy with zero
	// per-tool code. nil for every other command, which then takes the
	// untouched single-shot send.
	ledger *ledgerWrite

	// timeout, when longer than dispatchClientTimeout, is the wall-clock budget
	// the command declares in its manifest (Command.TimeoutSeconds). Zero keeps
	// the default client. task-597c98acab512fbf: a 50-file media delete-many
	// ran 172.7 s on the server while bp gave up at 30 s and printed nothing.
	timeout time.Duration
}

// dispatchError is a build-stage failure (bad args / URL / body) surfaced by
// buildManifestRequest. withUsage records whether the CLI human path should also
// print the per-command usage block (splitArgs/bindArgs do; BuildURL/buildBody
// don't), so runCommand reproduces the exact rendering of the old inline path.
// It satisfies error so execManifestCommand can return it verbatim to headless
// callers, which surface only the message.
type dispatchError struct {
	msg       string
	withUsage bool
	// code overrides the envelope error code. Empty means "usage" — the code
	// every build-stage failure carried before the manifest-drift refusal.
	code string
	// exit overrides the process exit code. Zero means exitUsage — what every
	// build-stage failure returned before the refused-credential refusal, which
	// is an auth failure (exitAuth) and must not be spelled as a typo.
	exit int
}

// envelopeCode is the error code this failure renders under.
func (e *dispatchError) envelopeCode() string {
	if e.code != "" {
		return e.code
	}
	return "usage"
}

// exitCode is the process exit status this failure returns.
func (e *dispatchError) exitCode() int {
	if e.exit != 0 {
		return e.exit
	}
	return exitUsage
}

func (e *dispatchError) Error() string { return e.msg }

// buildManifestRequest resolves tail into a ready-to-send manifestRequest:
// splitArgs → bindArgs → BuildURL → applyQuery → buildBody → authHeaders. It
// writes NOTHING to stdout; every failure comes back as a *dispatchError so the
// caller owns rendering. This is the build half of the dispatch seam — a pure
// resolution step with one caveat: buildBody may consume os.Stdin for --file -,
// so it must run exactly once per invocation.
func buildManifestRequest(g globals, ctx manifest.Context, m *manifest.Manifest, cmd manifest.Command, tail []string, ownsProcessStdin bool) (*manifestRequest, *dispatchError) {
	// Split tail into positional args and command-local flags.
	posArgs, cmdFlags, err := splitArgsWithManifest(m, cmd, tail)
	if err != nil {
		// A manifest/parser DRIFT refusal is not a typo: it names the stale
		// install and the one command that fixes it, so the per-command usage
		// dump (which would invite retyping the flag away) is suppressed and
		// the envelope carries its own named code. See manifest_flag_drift.go.
		var drift *flagDriftError
		if errors.As(err, &drift) {
			return nil, &dispatchError{msg: err.Error(), withUsage: false, code: manifestFlagDriftCode}
		}
		return nil, &dispatchError{msg: err.Error(), withUsage: true}
	}

	// Bind positional args to the command's declared arg names.
	argMap, err := bindArgs(cmd, posArgs)
	if err != nil {
		return nil, &dispatchError{msg: err.Error(), withUsage: true}
	}

	// A CONFIGURED credential the server has already refused is an error, not a
	// licence to read anonymously (refused_credential.go). Checked before any
	// I/O and before buildBody can consume stdin, so a refused invocation sends
	// nothing and reads nothing.
	if msg := refusedCredentialRefusal(g, ctx, m); msg != "" {
		return nil, &dispatchError{msg: msg, withUsage: false, code: refusedCredentialCode, exit: exitAuth}
	}

	// A secret arg given as "-" reads stdin, so the value never sits in argv.
	// After the refused-credential check, so a refused invocation reads nothing.
	if err := readSecretArgsFromStdin(cmd, argMap, cmdFlags, ownsProcessStdin); err != nil {
		return nil, &dispatchError{msg: err.Error(), withUsage: false}
	}

	needsPerspectiveAuth := nonPublishedPerspectiveRequiresAuth(cmd, cmdFlags)
	needsDraftIDAuth := draftIDRequiresAuth(cmd, argMap)
	if needsPerspectiveAuth && ctx.Token == "" {
		perspective := cmdFlags["perspective"][len(cmdFlags["perspective"])-1]
		return nil, &dispatchError{
			msg:       fmt.Sprintf("--perspective %s requires an API token", perspective),
			withUsage: false,
		}
	}
	if needsDraftIDAuth && ctx.Token == "" {
		return nil, &dispatchError{
			msg:       "a " + draftIDPrefix + " document id requires an API token — an unpublished document is invisible to an anonymous read, which can only ever answer not_found",
			withUsage: false,
		}
	}

	// A stated -w/-p this command's URL can neither carry nor mirror is refused
	// BEFORE any I/O — the alternative is a successful answer about the wrong
	// workspace (scope_honesty.go).
	if msg := refuseUnrepresentableScope(cmd, ctx, m.Commands); msg != "" {
		return nil, &dispatchError{msg: msg, withUsage: true}
	}

	// Build the absolute URL (fills :placeholders + prepends scoped_prefix).
	rawURL, err := m.BuildURL(cmd, ctx, argMap)
	if err != nil {
		return nil, &dispatchError{msg: err.Error(), withUsage: false}
	}

	// Apply query-string params: pagination, manifest-declared query flags, and
	// any declared arg whose location is query (a non-path arg on a read).
	rawURL = applyQuery(rawURL, g, cmd, cmdFlags, argMap)

	// Build the request body for writes. Declared non-path args seed the JSON
	// object; --set merges over them; mutation commands merge a --file JSON
	// object before --set, while other commands use --file as the whole body; a
	// a POST-bound, declared file-typed arg is sent as multipart/form-data
	// instead (whatever the route is spelled).
	body, stream, contentType, err := buildBodyWithStdinOwnership(cmd, cmdFlags, argMap, ownsProcessStdin)
	if err != nil {
		return nil, &dispatchError{msg: err.Error(), withUsage: false}
	}

	// A redirected stdin this invocation will not read is REPORTED, never
	// refused (see unusedStdinNotice for the contract). Computed after the body
	// so --file - has already claimed stdin when it was going to.
	var warnings []string
	if ownsProcessStdin {
		if n := unusedStdinNotice(cmd, cmdFlags, argMap); n != "" {
			warnings = append(warnings, n)
		}
	}

	// Tier-appropriate credential.
	headers := authHeaders(cmd, ctx)
	// THE SESSION DISCRIMINATOR (task-f79e39f4992749a5). Rides EVERY manifest
	// request, not only the claim: a pulse, a stamp and a close are the writes
	// a woken predecessor of the same lane makes, and they were the ones the
	// ledger could not attribute. The server HMACs this and stores the result
	// on `claim.session`; it never stores the key itself. A caller with no key
	// sends no header and the row stays byte-identical to a pre-session write.
	if key := sessionKey(); key != "" {
		headers[sessionHeader] = key
	}
	// THE SESSION-DOC POINTER (task-9002f2b301329f1f). A SEPARATE header from
	// the secret key above and never a replacement for it: that one identifies
	// the claim session, this one names the type:session DOCUMENT the server
	// appends a task-closed / paper-published event to. Only the two doors the
	// server arms carry it (session_doc_header.go says why).
	if slug := sessionDocFor(g, ctx, cmd); slug != "" {
		headers[sessionDocHeader] = slug
	}
	if needsPerspectiveAuth || needsDraftIDAuth {
		// doc get/ls/query are public at their default published perspective,
		// so their manifest tier must remain `none`. Drafts and raw are
		// identity-sensitive, however: OptionalToken intentionally pins an
		// anonymous request back to published. Attach the already-resolved bearer
		// only for those explicit perspectives so the flag cannot be silently
		// downgraded while the public published request stays byte-for-byte public.
		headers["Authorization"] = "Bearer " + ctx.Token
	}
	if contentType != "" {
		headers["Content-Type"] = contentType
	}

	return &manifestRequest{
		method:   cmd.HTTP.Method,
		url:      rawURL,
		headers:  headers,
		body:     body,
		stream:   stream,
		warnings: warnings,
		// Resolved from the SAME argMap/cmdFlags the body was built from, so the
		// row a read-back targets can never drift from the row the POST carries.
		ledger:  ledgerWriteFor(ctx, m, cmd, argMap, cmdFlags, headers),
		timeout: declaredTimeout(cmd),
	}, nil
}

// declaredTimeout is the command's manifest-declared wait, or zero when it
// declares none or one no longer than the default dispatch budget.
func declaredTimeout(cmd manifest.Command) time.Duration {
	d := time.Duration(cmd.TimeoutSeconds) * time.Second
	if d <= dispatchClientTimeout {
		return 0
	}
	return d
}

// nonPublishedPerspectiveRequiresAuth reports whether this invocation is a
// PUBLIC-tier read asking for an identity-sensitive perspective — the one case
// where a tier-`none` command must still carry the bearer (buildManifestRequest
// attaches it; with no token it refuses instead of sending).
//
// The gate is keyed on what the MANIFEST DECLARES: `auth_tier: "none"` plus a
// DECLARED `perspective` flag. It used to be keyed on a literal id set —
// `switch cmd.ID { case "doc.get", "doc.ls", "doc.query" }` — which stood in
// for exactly those two structural facts and got the census wrong: the live
// server declares FOUR such commands, not three. search.query (auth_tier
// "none", GET /v1/data/search/:dataset, `perspective: published | drafts |
// raw`) fell out of the switch, so `bp search query x --perspective drafts`
// went out tokenless — authHeaders sends no credential for tier "none" — and
// BarkparkWeb.AnonPerspective.resolve/2 pins a tokenless caller to `:published`
// SILENTLY. The caller read the published corpus at exit 0 believing they had
// read drafts, and a caller who DID hold a token was affected identically
// because the bearer was never attached. Its doc.* siblings, one switch case
// away, either attached the bearer or refused loudly.
//
// Declaration-keyed, the guard also reaches a class the id list could never
// admit: a PLUGIN's own public read that declares the flag. The flag name is
// the identity here and that is legitimate — splitArgs only ever populates
// flags["perspective"] for a command that declares it — but the ID was never
// load-bearing beyond restating the declaration.
func nonPublishedPerspectiveRequiresAuth(cmd manifest.Command, flags map[string][]string) bool {
	if cmd.AuthTier != "none" {
		return false
	}
	if !commandDeclaresFlag(cmd, "perspective") {
		return false
	}

	values := flags["perspective"]
	if len(values) == 0 {
		return false
	}
	switch values[len(values)-1] {
	case "drafts", "raw":
		return true
	default:
		return false
	}
}

// draftIDPrefix is the id prefix every unpublished (draft) row carries. Named
// here rather than spelled inline so the guard, its refusal message and any
// future caller cannot drift apart. (internal/taskboard has its own unexported
// `draftsPrefix` for the same string; it is not importable from this package,
// and exporting it would widen a taskboard-private detail into an API.)
const draftIDPrefix = "drafts."

// draftIDRequiresAuth reports whether this invocation is a PUBLIC-tier read
// ADDRESSING a `drafts.`-prefixed document id — the second way a tier-`none`
// command becomes identity-sensitive, and the one
// nonPublishedPerspectiveRequiresAuth structurally cannot see, because the
// caller names the draft in the ID rather than in a flag.
//
// Measured against guerrilla on 2026-09-01, same id, same server, seconds apart:
//
//	bp doc get paper drafts.l5goc-draft-probe-2
//	  -> {"error":{"code":"not_found","message":"not found: document not found"},"ok":false}
//	bp doc get paper drafts.l5goc-draft-probe-2 --perspective drafts
//	  -> the full document, all 120 content blocks
//
// The document existed for both calls. The only difference was whether the
// bearer went out: the live manifest declares `doc get` at `auth_tier: "none"`,
// authHeaders sends no credential for that tier (correct, and it stays), and
// server-side BarkparkWeb.QueryController.show/2 answers `{:error, :not_found}`
// for an anonymous caller naming a `drafts.` id — the
// `AnonPerspective.anon_pinned?(conn) and String.starts_with?(doc_id, "drafts.")`
// clause (api/lib/barkpark_web/controllers/query_controller.ex). That 404 is
// correct existence-hiding for a caller with no identity, and it is the WRONG
// answer to give a caller who was holding a token the CLI declined to send. The
// CLI turned "you sent no credential" into "the document does not exist" — a
// reader that fails silently at exit 0's cousin, a confident not_found.
//
// Like its sibling the gate is keyed on what the MANIFEST DECLARES, never on a
// literal command-id set: `auth_tier: "none"` plus a declared arg whose bound
// value carries the prefix. An id list would have to re-enumerate every public
// read that takes a document id — including a plugin's own — and would get the
// census wrong the same way the `switch cmd.ID` before it did.
//
// This never widens a published read. A `drafts.`-prefixed id can only ever
// address an unpublished row (publish is the act that produces the bare id), so
// attaching the bearer changes no request that a published id could have made:
// the public path stays byte-for-byte public, and the only requests that gain a
// credential are the ones that could otherwise only have returned not_found.
func draftIDRequiresAuth(cmd manifest.Command, argMap map[string]string) bool {
	if cmd.AuthTier != "none" {
		// Every other tier already attaches the bearer in authHeaders.
		return false
	}
	for _, arg := range cmd.Args {
		if strings.HasPrefix(argMap[arg.Name], draftIDPrefix) {
			return true
		}
	}
	return false
}

// sendManifestRequest is the send half of the dispatch seam: it performs the
// HTTP call for an already-built manifestRequest and returns the raw status +
// body, never rendering. A multipart upload rides the streaming transfer client
// (no wall-clock Timeout — a large/slow media body must not be killed at 30s);
// every other request keeps the 30s doRequest client, byte-identical.
func sendManifestRequest(req *manifestRequest) (int, []byte, string, error) {
	if req.stream != nil {
		return doRequestStreamCT(req.method, req.url, req.headers, req.stream, -1)
	}
	// A TASK LEDGER WRITE takes the retrying send: a 5xx or a dropped
	// connection is retried, and the store is RE-READ before every retry so a
	// write that already landed is never re-sent (tasks_write_retry.go). Every
	// other request keeps the single-shot path, byte-identical.
	if req.ledger != nil {
		return sendLedgerWrite(req)
	}
	// A command that declares a longer wait gets a client with that budget and
	// the same retry policy. Only GET and HEAD are ever retried.
	if req.timeout > 0 {
		status, respBody, ct, _, err := doRequestUsing(dispatchClientWithTimeout(req.timeout), req.method, req.url, req.headers, req.body)
		return status, respBody, ct, err
	}
	return doRequestCT(req.method, req.url, req.headers, req.body)
}

// execManifestCommand is the headless dispatch primitive: it resolves tail into
// a request and sends it, returning the raw HTTP status + response body with no
// dry-run, no prod write-guard, no --all pagination loop, and no rendering. It
// writes NOTHING to stdout. The CLI render path (runCommand) layers the guards
// and the renderer on top; the MCP tool handlers call this directly and turn the
// raw body into a tool result. Headless callers must set g.yes so the prod guard
// (which lives in runCommand, not here) never blocks them.
func execManifestCommand(g globals, ctx manifest.Context, m *manifest.Manifest, cmd manifest.Command, tail []string) (int, []byte, error) {
	req, derr := buildManifestRequest(g, ctx, m, cmd, tail, false)
	if derr != nil {
		return 0, nil, derr
	}
	status, respBody, _, err := sendManifestRequest(req)
	return status, respBody, err
}

// runCommand executes one manifest command for the CLI: it resolves the request
// via buildManifestRequest, applies the CLI-only guards (--dry-run, the prod
// write-guard, and the --all pagination loop), sends via sendManifestRequest,
// then renders the result or maps the error envelope to an exit code. The
// build+send machinery is the dispatch seam (buildManifestRequest /
// sendManifestRequest / execManifestCommand) so the MCP server can drive the
// same pipeline headlessly. buildManifestRequest runs exactly once here — the
// guards that need the resolved request (--dry-run, --all) read it in place, so
// os.Stdin (--file -) is never consumed twice.
func runCommand(out *writer, g globals, ctx manifest.Context, m *manifest.Manifest, cmd manifest.Command, tail []string) int {
	out.resolveOutputForCommand(g, cmd.DefaultOutput)

	// THE NON-EVALUATING PROSE DOOR, for every MANIFEST command that declares a
	// `--description` or `--title` flag (prose_text_file.go). `--description-file
	// <path>` / `--title-file <path>` are rewritten into the ordinary inline
	// spelling here, before splitArgs — which would otherwise refuse them as
	// unknown command-local flags, exactly like `--criterion-text-file` and
	// `task ls --match`. Scoped by proseFileScopeForCommand to the fields the
	// command actually declares, so a command with no `--title` does not grow a
	// `--title-file`. The same pass screens an implausible INLINE payload.
	if scope := proseFileScopeForCommand(cmd); scope != nil {
		resolved, perr := resolveProseTextFilesFor(tail, scope, manifestValueFlags(cmd), out.errf)
		if perr != nil {
			return useError(out, proseTextSourceCode, perr.Error(), exitValidation)
		}
		tail = resolved
	}

	// webhook test-send verdict-aware exit (task-60887badc1d2900f decision
	// (a)): the ONE additive, opt-in flag this command understands that the
	// manifest never declares, so it must be stripped out of tail before
	// buildManifestRequest ever reaches splitArgs — which would otherwise
	// refuse it as an unknown command-local flag. Scoped to cmd.ID, not parsed
	// for any other command, so `bp webhook create --fail-on-failed-delivery`
	// still refuses exactly as before.
	var failOnFailedDelivery bool
	if cmd.ID == "webhook.test-send" {
		failOnFailedDelivery, tail = extractFailOnFailedDeliveryFlag(tail)
	}

	// `bp doc discard-draft --delete-unpublished`: the SECOND additive, opt-in
	// flag the manifest never declares, stripped here for the same reason — it
	// must never reach splitArgs. See discard_draft_guard.go for what it opts
	// into; the guard itself runs below, beside the other write gates.
	var discardDeleteUnpublished bool
	if cmd.ID == discardDraftCommandID {
		discardDeleteUnpublished, tail = extractDiscardDraftDeleteFlag(tail)
	}

	// `bp doc patch --edit-claimed-draft`: the FOURTH additive, opt-in flag the
	// manifest never declares, stripped here for the same reason as the ones
	// above — it must never reach splitArgs. See claimed_draft_patch_guard.go
	// for what it opts into; the guard itself runs below, beside the other
	// write gates.
	var editClaimedDraft bool
	if cmd.ID == docPatchCommandID {
		editClaimedDraft, tail = extractClaimedDraftPatchFlag(tail)
	}

	// `bp doc restore-revision --restore-onto-claimed`: the FIFTH additive,
	// opt-in flag the manifest never declares, stripped here for the same reason
	// as the ones above — it must never reach splitArgs. See
	// claimed_restore_revision_guard.go for what it opts into; the guard itself
	// runs below, beside the other write gates.
	var restoreOntoClaimed bool
	if cmd.ID == docRestoreRevisionCommandID {
		restoreOntoClaimed, tail = extractClaimedRestoreRevisionFlag(tail)
	}

	// `--write-claimed-draft`: the SIXTH additive, opt-in flag the manifest
	// never declares, stripped here for the same reason as the ones above. It
	// is the FIRST one that is not scoped to a single cmd.ID, because the gate
	// it opts into is not scoped to one either: guardClaimedDraftMutation reads
	// the RESOLVED REQUEST BODY, so every verb that lands draft bytes through
	// POST /v1/data/mutate reaches it — including `doc mutate`, which declares
	// no positional arguments at all. The strip is keyed on the same shape the
	// gate is (a write command), and stands down for any command whose manifest
	// already declares a flag of this name, so it can never shadow a real one.
	// See claimed_draft_mutation_guard.go.
	var writeClaimedDraft bool
	if claimedDraftMutationFlagApplies(cmd) {
		writeClaimedDraft, tail = extractClaimedDraftMutationFlag(tail)
	}

	// `--store-unread`: the additive, opt-in flag that lets a secret write land
	// under a name nothing on the instance reads back (secret_unread_name_guard.go).
	// Stripped here for the same reason as the ones above — the manifest never
	// declares it, so splitArgs would refuse it.
	var storeUnreadSecret bool
	if storeUnreadSecretFlagApplies(cmd) {
		storeUnreadSecret, tail = extractStoreUnreadSecretFlag(tail)
	}

	// `bp task stage --keep-rerun`: the SEVENTH additive, opt-in flag the
	// manifest never declares, stripped here for the same reason as the ones
	// above — it must never reach splitArgs. See tasks_stage_rerun_guard.go for
	// what it opts into (superseding a disposition_reason while KEEPING the
	// disposition_rerun already on the row); the guard itself runs below, beside
	// the other write gates.
	var stageKeepRerun bool
	if stageKeepRerunFlagApplies(cmd) {
		stageKeepRerun, tail = extractStageKeepRerunFlag(tail)
	}

	// `bp task ls --match <substring>`: the THIRD additive, opt-in flag the
	// manifest never declares, stripped here for the same reason as the two
	// above — GET /v1/tasks accepts no substring filter (its filter container is
	// fail-closed on an unknown key), so the flag can only ever be honoured
	// client-side and splitArgs would refuse it. See tasks_match.go for what it
	// buys and why the server could not.
	var taskMatch string
	if cmd.ID == taskLsCommandID {
		var merr error
		taskMatch, tail, merr = extractTaskMatchFlag(tail)
		if merr != nil {
			if !renderErrorEnvelope(out, "usage", merr.Error(), "", "") {
				out.userErr("%v", merr)
				humanErrorCode(out, "usage")
				usageCommand(out, cmd)
			}
			return exitUsage
		}
		// A filtered listing is only honest if it saw every page: a `--match`
		// that silently searched page one would answer "no such task" about a
		// ledger it never read. So --match IMPLIES --all, whether or not the
		// caller typed it.
		if taskMatch != "" {
			g.all = true
		}
	}

	// `bp task ls --status/--assignee/--claimed/--claimed-by`: the FOURTH
	// additive, opt-in flag group the manifest never declares, stripped here for
	// the same reason as the three above. Unlike --match this group is SPLIT —
	// --status is pushed onto the URL as filter[lifecycle_status] (a filter
	// GET /v1/tasks really has), while the claim-holder axes have no server
	// filter at all and can only be honoured over walked rows. See
	// tasks_scan.go for the full contract and why the split is stated out loud.
	var taskScan taskScanOpts
	if cmd.ID == taskLsCommandID {
		var serr error
		taskScan, tail, serr = extractTaskScanFlags(tail)
		if serr != nil {
			if !renderErrorEnvelope(out, "usage", serr.Error(), "", "") {
				out.userErr("%v", serr)
				humanErrorCode(out, "usage")
				usageCommand(out, cmd)
			}
			return exitUsage
		}
		// A client-side filter that read one page would answer "no foreign
		// claims" about a ledger it never walked — the exact silence this flag
		// group exists to end. So the claim-holder axes IMPLY --all, whether or
		// not the caller typed it, and say so.
		if taskScan.clientSide() {
			g.all = true
		}
	}

	// Resolve the request-side view HERE, with the writer in hand — never
	// inside buildManifestRequest, which is pure/writer-less and shared by the
	// headless MCP dispatch (the MCP handlers set g.view themselves).
	g.view = resolveView(out, g, cmd)

	// REFUSE when a pagination knob cannot leave the client for this command.
	// applyQuery is writer-less (it is shared with the headless MCP dispatch),
	// so the check belongs here — the same seam resolveView uses above — and
	// it runs BEFORE buildManifestRequest, so a refused invocation sends
	// nothing and reads nothing.
	if code, refused := refuseDroppedKnobs(out, g, cmd); refused {
		return code
	}

	// `bp media delete asset-<id>`: the upload receipt's asset document id is
	// turned into the media file id the delete route takes, before the request
	// is built, so --dry-run and the confirmations show the id that is sent.
	// See media_delete_asset_id.go.
	tail = resolveMediaDeleteID(out, g, ctx, m, cmd, tail)

	req, derr := buildManifestRequest(g, ctx, m, cmd, tail, true)
	if derr != nil {
		if !renderErrorEnvelope(out, derr.envelopeCode(), derr.msg, "", "") {
			out.userErr("%v", derr)
			humanErrorCode(out, derr.envelopeCode())
			if derr.withUsage {
				usageCommand(out, cmd)
			}
		}
		return derr.exitCode()
	}

	// --status rides the RESOLVED url, so it is visible to --dry-run, to the
	// single-page send, and to every page of the --all walk alike (all three
	// read req.url). Stamped only when --status was given, so no existing
	// caller's URL changes shape by a byte.
	if taskScan.status != "" {
		stamped, serr := appendTaskStatusFilter(req.url, taskScan.status)
		if serr != nil {
			if !renderErrorEnvelope(out, "usage", serr.Error(), "", "") {
				out.userErr("%v", serr)
				humanErrorCode(out, "usage")
			}
			return exitUsage
		}
		req.url = stamped
	}

	// `--keep-rerun` back ONTO the wire (task-4d5a2dde8a02d057). The strip above
	// keeps it away from splitArgs, which would refuse an undeclared flag; but
	// since PR #18817 the SERVER refuses this same shape too (409
	// rerun_would_orphan) and honours `keep_rerun` as one of its three ways
	// through. A stripped-and-never-forwarded flag sent a BARE supersede, so the
	// one flag an operator reaches for to get past the refusal was the one flag
	// that could not reach the door that honours it. Stamped on the RESOLVED
	// body — see stampStageKeepRerun for why not the manifest and not tail — and
	// before the dry-run branch, so `--dry-run` previews what the server reads.
	if stageKeepRerun {
		if err := stampStageKeepRerun(req); err != nil {
			if !renderErrorEnvelope(out, "usage", err.Error(), "", "") {
				out.userErr("%v", err)
				humanErrorCode(out, "usage")
			}
			return exitUsage
		}
	}

	// Non-fatal notices from the writer-less build half (today: an unused
	// redirected stdin). stderr, never stdout, so -o json stays one parseable
	// document; before the dry-run branch, because --dry-run is exactly where a
	// user is looking for what bp resolved.
	for _, warning := range req.warnings {
		out.errf("bp: warning: %s", warning)
	}

	// Whether this dispatch actually carries a credential — read off the
	// RESOLVED headers, not re-derived from config, so it is true exactly when
	// the server saw a bearer. A 401 refusal reads it (renderError → hint) to
	// avoid naming a remedy the caller already applied. Set before both the
	// paginated walk and the single send, so every refusal path sees it.
	out.credentialSent = req.headers["Authorization"] != ""

	// The caller's explicit column projection, read off the RESOLVED url (the
	// only place that knows whether `--fields` actually reached the server).
	// The table renderer honours it so a named column renders as empty cells
	// instead of vanishing when no row on the page carries a value; an
	// inferred column is unaffected. Set here, with the writer in hand, rather
	// than inside the writer-less buildManifestRequest, and before both the
	// single send and the --all walk so every page renders the same columns.
	out.requestedColumns = requestedColumnsFromURL(cmd, req.url)

	// --dry-run: print the resolved request and exit 0 WITHOUT sending (A1).
	if g.dryRun {
		return dryRun(out, cmd, req.url, req.headers, req.body)
	}

	// Prod write-guard: a write against a prod-looking target needs confirmation
	// unless --yes, or unless the server itself advertises production:false on
	// /v1/meta (absence of the field falls back fail-closed). (scoped_admin still
	// attempts — the guard is local UX, not the client preflight-refuse that
	// rule #2 forbids.)
	if cmd.Writes && isProd(ctx, m) && !g.yes && !serverDeclaredNonProd(ctx.Server) {
		if !confirmProdWrite(out, cmd, ctx) {
			out.errf("aborted: prod write not confirmed")
			return exitUsage
		}
	}

	// Destroy-tier guard (destroy_confirm.go): a credential/seat destroy names
	// its victim and needs --yes, on EVERY server. The prod guard above cannot
	// cover this — it is keyed on the target being prod, so `bp token revoke`
	// against a local or production:false instance skipped confirmation
	// entirely, and when it did fire it named only the verb and the server.
	// Runs after it (a prod destroy answers both) and before the send.
	if destroyArgs, gated := destroyRefArgs(cmd, tail); gated {
		if !confirmDestroy(out, g, ctx, m, cmd, destroyArgs) {
			out.errf("aborted: destroy not confirmed")
			return exitUsage
		}
	}

	// Published-twin guard (discard_draft_guard.go): `bp doc discard-draft` on a
	// document that was NEVER published is a delete, not a revert — the server
	// deletes the draft row unconditionally and there is nothing to fall back
	// to. Neither gate above can catch it: the prod guard is keyed on the target
	// being prod, and the destroy registry is keyed on the OPERATION alone,
	// while this one is only destructive for SOME documents. So it probes, and
	// refuses only when it has to. Runs last, immediately before the send.
	if code, refused := guardDiscardDraft(out, g, ctx, m, cmd, tail, discardDeleteUnpublished); refused {
		return code
	}

	// Claim-wall pre-flight (claimed_draft_patch_guard.go): `bp doc patch task
	// drafts.<id>` on a row whose PUBLISHED twin is claimed mints a draft the
	// publish wall will refuse forever, and the receipt prints that doomed
	// publish as the remedy. Gate it here, beside the other write gates and
	// immediately before the send, so the refusal arrives BEFORE the unlandable
	// write rather than one command later.
	if code, refused := guardClaimedDraftPatch(out, g, ctx, m, cmd, tail, editClaimedDraft); refused {
		return code
	}

	// Claim-wall pre-flight, SECOND DOOR (claimed_restore_revision_guard.go):
	// `bp doc restore-revision <rev_id> task` reaches the SAME trap the gate
	// above closes — it writes the same unpublishable twin and answers a bare
	// `ok`. It asks the same claim question through the same probe; all it adds
	// is one hop turning the revision id into the document id. Gated here,
	// immediately before the send, so the refusal arrives BEFORE the write
	// rather than one failed publish later.
	if code, refused := guardClaimedRestoreRevision(out, g, ctx, m, cmd, tail, restoreOntoClaimed); refused {
		return code
	}

	// Claim-wall pre-flight, THE CHOKE POINT (claimed_draft_mutation_guard.go).
	// The two gates above are keyed on POSITIONAL ARGUMENTS, and four more doors
	// reach the same trap — `doc create`, `doc create-or-replace`,
	// `doc create-if-not-exists` and `doc mutate`, all reproduced live on
	// guerrilla 2026-09-16. `doc mutate` declares no positionals at all: its
	// whole payload is a `--file` batch that can carry every other door's op in
	// one request, so no argument-keyed guard can ever see it.
	//
	// So this one is keyed on the RESOLVED REQUEST instead — `req`, the single
	// object every dispatch passes through — and refuses when the mutation batch
	// would land bytes on the `drafts.` twin of a CLAIMED task row. It asks the
	// same claim question through the same probePublishedClaim, adds no second
	// definition of "claimed", and covers a seventh verb on this route the day
	// it ships. Runs LAST so each argument-keyed gate keeps its verb-specific
	// wording, and is the backstop underneath both if a call site is ever
	// dropped. Still before the send: the refusal arrives BEFORE the write.
	if code, refused := guardClaimedDraftMutation(out, g, ctx, m, cmd, req, writeClaimedDraft || editClaimedDraft || restoreOntoClaimed); refused {
		return code
	}

	// Unread-secret-name pre-flight (secret_unread_name_guard.go): a
	// `PUT …/secrets/<name>` whose name the instance reads from its ENVIRONMENT
	// stores an encrypted row nothing resolves — `bp secret set anthropic_api_key`
	// returned 200 and left Studio chat titles and the task judge exactly as
	// keyless as before (task-512394bf1706afde). Keyed on the resolved request,
	// so `secret set` and `secret scoped-set` are one check. Refuses naming the
	// env var, the env file and the slot restart, unless --store-unread was given.
	if code, refused := guardUnreadSecretName(out, req, storeUnreadSecret); refused {
		return code
	}

	// Orphaned-rerun pre-flight (tasks_stage_rerun_guard.go): `bp task stage
	// --note <different> --supersede` on a row carrying a content.disposition_rerun
	// replaces the reason and leaves the PROBE byte-identical, so the row then
	// presents a green, symbol-specific check for a claim it no longer makes —
	// 136 such rows measured across the ledger, 125 minted by this exact call
	// shape (task-5509618e1868d9f2). None of the gates above can see it: they are
	// keyed on drafts and claims, and this one is keyed on two OPTIONAL FLAGS
	// that were never bound to each other. Gated here, immediately before the
	// send, so the refusal arrives BEFORE the write rather than one audit later.
	if code, refused := guardStageRerunOrphan(out, g, ctx, m, cmd, tail, stageKeepRerun); refused {
		return code
	}

	// Stale-cite advisory (publish_cites_guard.go), PRE-WRITE half: read the
	// DRAFT's prose now, because a successful publish removes the drafts.<id>
	// twin this text lives on. Candidate ids only — the status lookups and the
	// printing happen after the 2xx, so this cannot delay or influence the
	// write. Silent, and does no network work at all, for every command that is
	// not `doc publish` on a task.
	var publishCites []publishCite
	if typeName, bareID, ok := publishCitesArgs(cmd, tail); ok {
		publishCites = readDraftCites(g, ctx, m, typeName, bareID)
	}

	// Paginated reads with --all loop over offset pages. A non-empty --match
	// hands the walk a row filter; every other caller passes nil and the walk
	// behaves exactly as it always has.
	if cmd.Paginated && g.all && !cmd.Writes {
		var opts paginatedAllOpts
		var matchFilter func(json.RawMessage) bool
		if taskMatch != "" {
			matchFilter = taskRowMatcher(taskMatch)
			opts.pageSize = taskWalkPageSize
		}
		// --match and the scan's claim-holder axes compose with AND: they narrow
		// ONE question, they do not ask two. andRowFilters returns nil when both
		// are absent, so every pre-existing caller keeps the unfiltered walk.
		opts.filter = andRowFilters(matchFilter, taskScanRowMatcher(taskScan))
		if taskScan.clientSide() {
			// The big window for the same reason --match takes it: this walk
			// reads the whole ledger, and 100-row pages pay ~9x the round-trips
			// on the one command whose premise is that the old remedy cost too
			// much.
			opts.pageSize = taskWalkPageSize
			out.errf("bp: %s", taskScanClientSideNotice(taskScan))
		}
		if opts.pageSize == 0 {
			opts.pageSize = walkPageSizeFor(cmd)
		}
		return runPaginatedAll(out, cmd, req.url, req.headers, opts)
	}

	status, respBody, respCT, err := sendManifestRequest(req)
	status, respBody, respCT, err = awaitDatasetDelete(out, cmd, req, status, respBody, respCT, err)
	if err != nil {
		if !renderErrorEnvelope(out, "request_failed", "request failed: "+err.Error(), "", "") {
			out.userErr("request failed: %v", err)
			humanErrorCode(out, "request_failed")
		}
		return exitGeneric
	}
	if status >= 200 && status < 300 {
		if code, refused := refuseUnreadableDefaultPage(out, cmd, status, respBody); refused {
			return code
		}
		if code, handled := screenWriteReceipt(out, cmd, status, respBody); handled {
			return code
		}
		if code, handled := screenUnpaginatedRead(out, cmd, status, respBody, respCT); handled {
			return code
		}
		warnIfDefaultPageMayBeTruncated(out, g, cmd, respBody)
		// A zero-row page under a filter is indistinguishable from a filter
		// naming a field that does not exist; the probe establishes the
		// denominator rather than letting the caller assume one
		// (zero_row_denominator.go).
		warnIfZeroRowsUnderFilter(out, cmd, req.url, respBody, func(bare string) ([]byte, bool) {
			st, body, _, perr := doRequestCT("GET", bare, req.headers, nil)
			if perr != nil || st < 200 || st >= 300 {
				return nil, false
			}
			return body, true
		})
		emitMovementDoctrine(out, cmd)
		emitHelpHints(out, respBody)
		// The lease a claim/next/pulse just granted or renewed — one line
		// carrying the epoch, the absolute UTC expiry and the length in
		// minutes. Silent on every envelope without a `lease` object, so no
		// other verb's receipt changes (tasks_lease.go).
		emitClaimLease(out, respBody)
		// A row that left `in_progress` WITHOUT being closed keeps its claim,
		// and until that lease lapses it is invisible to BOTH `bp task pulse`
		// and `bp task ready`. Shape-keyed on the response document, so the
		// `stage` that makes the state AND a later `task get` on it both say
		// so; silent on every other shape (tasks_stranded_claim.go).
		emitStrandedClaim(out, respBody)
		// The COMPLEMENT of the stranded shape: the claim has lapsed or been
		// released (claim.worker null, claim.epoch preserved) and the row is
		// back in the ready queue, but criteria are still unmet. Nothing
		// refuses such a row, so nothing else ever mentions the arrears
		// (tasks_arrears_claim.go).
		emitArrearsClaim(out, respBody)
		// The row's `brief` is a MIRROR of `description` and
		// `acceptance_criteria`; 1,761 terminal rows carry one that disagrees
		// with the fields it mirrors, and the ruling on that residue was to
		// LEAVE it. This says so at the reader instead. Keyed on the SINGLE
		// document envelope, never on a list page, and tolerant of the
		// server's legacy three-pass strip so it does not fire on
		// task-8ba550b59141bccb for the wrong reason
		// (tasks_brief_mirror_warn.go).
		emitBriefMirrorWarning(out, respBody)
		// A ruling the row ALREADY carries (content.disposition_reason), shouted
		// at claim time so a dispatcher cannot miss it. Verb-keyed (claim/next),
		// stderr in every output mode, silent on a row with no ruling
		// (tasks_ruling.go).
		emitTaskRuling(out, cmd, respBody)
		// The stale-cite advisory's POST-WRITE half: the publish has already
		// landed, so this is pure commentary — one stderr line per cited task
		// id with its CURRENT lifecycle_status. It never refuses, never
		// changes `code`, and never touches stdout, so `-o json` stays one
		// byte-identical document (publish_cites_guard.go).
		emitPublishCiteAdvisory(out, g, ctx, m, publishCites)
		// `doc mutate` / `doc patch` write the DRAFT lens while every canonical
		// reader is published-first, so a bare `rev:` receipt reads the same for
		// a landed ledger edit and for a write parked on a draft twin. This
		// names which lens moved, derived from the envelope's own
		// results[].document._draft/_publishedId/_type — zero extra requests —
		// and folds in #15851's fork advisory codes. stderr in every output
		// shape, so `-o json` stays byte-identical (mutate_perspective.go).
		emitMutatePerspective(out, cmd, respBody)
		// A publish receipt is `rev: <n>` and nothing else, and a rev is minted
		// by whichever server received the transaction — so the receipt reads
		// identically whether the write landed on the server the author meant
		// or on the one their active context happened to point at. This names
		// the target, derived from the request URL that was actually sent.
		// stderr in every output shape (publish_target_receipt.go, BP-ONB-18).
		emitPublishTarget(out, cmd, req.url, status)
	}
	// `bp task get <id>` earns a better not_found than the noun-wide hint: the
	// generic one names `bp task ls`, whose remedy costs the whole ledger. The
	// hinter is a CLOSURE, not a precomputed string, so the page walk behind the
	// prefix suggestion runs only when the refusal actually IS an unannotated
	// not_found — a 403, a 500, or a server that sent its own hint pays nothing.
	// `bp task get -o json` only: materialise the two wrong field paths
	// (.doc.content.claim / .doc.content.criteria) as `_misread` sentinels, so a
	// parser walking them can no longer read a null as UNCLAIMED or as a row with
	// NO CRITERIA. No-op for every other command and for the human table
	// (tasks_get_misread.go).
	respBody = annotateTaskGetMisreads(cmd, status, out.machineOut(), respBody)

	// The envelope key the --help promised, CHECKED against what the server
	// actually sent. A documented key nobody verifies is the same unfalsifiable
	// promise as the refusals this closes: true when written, silently wrong
	// afterwards. Advisory on stderr only — it never fails the command and
	// never edits the body (list_envelope_help.go).
	if note := listEnvelopeDrift(cmd, status, respBody); note != "" {
		out.errf("bp: %s", note)
	}

	// WHICH END the `task events` page came from. A bare `--limit` on the
	// id-ASC keyset feed returns the OLDEST N events of the whole backlog, so a
	// search for something recent answers zero — and a zero here is
	// indistinguishable from a genuine absence. Fires only when --since was left
	// at its default AND the server says has_more, i.e. only when the window
	// really did sit at the start of history with newer events behind it.
	// stderr only, so `-o json` stays byte-identical (tasks_events_window.go).
	if note := taskEventsWindowAdvisory(cmd, req.url, status, respBody); note != "" {
		out.errf("bp: %s", note)
	}

	// An unscoped index page WITHHOLDS every doc_id that lives in two datasets
	// and the client used to discard the server's own list of what it withheld
	// (`page.dataset_ambiguous`). Measured 2026-09-16: `bp task ls --all` served
	// 9424 rows with all eleven live twins absent and nothing said. Silent on
	// every envelope carrying no withheld set, so a single-dataset ledger renders
	// byte-identically (dataset_ambiguous.go). The --all walk emits its own copy
	// of this from inside paginatedAllWalk, where the stitch happens.
	warnIfDatasetTwinsWithheld(out, unwrapResult(respBody))

	// The claim lives at a DIFFERENT path per read verb and the wrong one never
	// errors: `.doc.claim` is correct for `task get` and absent from every flat
	// `ls`/`ready`/`prime` row, so a get-shaped reader answers UNCLAIMED on 30
	// of 30 live claims and a reconciliation sweep steals them. One stderr line,
	// only on a page that actually carries a live claim, never on stdout — so
	// `-o json` stays byte-identical (tasks_claim_path.go).
	emitTaskClaimPathAdvisory(out, cmd, status, out.machineOut(), respBody)
	// task-46e82dc40c385ed2: the do-not-build half of the same page. Unlike the
	// claim advisory above it fires in BOTH human and machine mode — its reader
	// is a lead skimming the table, not a jq script — and writes only to stderr.
	emitTaskDispatchAdvisory(out, cmd, status, respBody)

	var hinter func() string
	if typed := taskGetTypedID(cmd, tail); typed != "" {
		hinter = func() string { return taskGetNotFoundHint(out, m, ctx, typed) }
	}
	code := handleResponseHinted(out, m, cmd, status, respBody, hinter)

	// `bp doc get` reads the PUBLISHED perspective, so a draft-only id 404s with
	// a server hint that says the resource does not exist — the one sentence that
	// is false here. One probe on the drafts lens, paid only on this command's
	// 404 with no explicit --perspective, turns that into a statement about which
	// lens answered. stderr only, after the render, so the exit code and every
	// byte of `-o json` stay unchanged (doc_get_draft_perspective.go).
	emitDocGetDraftPerspective(out, g, ctx, m, cmd, tail, status)

	// A claimed row's draft twin can never be published, and the refusal that
	// says so prescribes `patch, then publish` — the one path the twin has
	// already closed, so the two refusals point at each other. The wall is
	// correct and stays; the SENTENCE is api/'s (lifecycle.ex, tracked as
	// task-922e616cb9b99243). This adds the sequence that actually lands, read
	// from the body the dispatch already holds — no probe — and keyed on the
	// broken remedy phrase so it goes silent the day api/ stops printing it.
	// stderr only, after the render, so the exit code and every byte of
	// `-o json` stay unchanged (stale_draft_publish_remedy.go).
	emitStaleDraftPublishRemedy(out, cmd, tail, status, respBody)

	// A publish with no pending draft 404s "document not found … does not exist
	// in this scope" — false for a document that is live. One probe of the
	// published lens, on this command's 404 only, says which it was
	// (doc_publish_no_draft.go). stderr only; exit code unchanged.
	emitDocPublishNothingToPublish(out, g, ctx, m, cmd, tail, status)

	// Its twin: an unpublish of a never-published draft 404s "does not exist
	// in this scope" too. One drafts-lens probe says it exists only as a draft
	// (doc_unpublish_draft_only.go). stderr only; exit code unchanged.
	emitDocUnpublishDraftOnly(out, g, ctx, m, cmd, tail, status)

	// A typo'd type answers like an empty one (doc_unknown_type.go): one
	// schema probe on an empty doc ls/query page or a doc create. stderr only.
	emitDocUnknownType(out, g, ctx, m, cmd, tail, status, respBody)

	// Every new document starts as a draft, and doc ls reads published: an
	// empty page of a type whose documents are all drafts says so
	// (doc_ls_drafts_only.go). stderr only; exit code unchanged.
	emitDocLsDraftsOnly(out, g, ctx, m, cmd, tail, status, respBody)

	// A Sanity-shaped `array` / `object` field applies cleanly and is then
	// read-only in Studio (schema_readonly_field_note.go). stderr only.
	emitSchemaReadonlyFieldNote(out, cmd, status, respBody)

	// The flag only ever overrides the HONEST success path (code == exitOK,
	// meaning handleResponse's 2xx branch rendered it, not a screen's own
	// refusal above with its own exit code). Rendering is byte-identical
	// either way — renderSuccess already ran inside handleResponse — only the
	// process exit code changes, and only when the caller opted in.
	if code == exitOK && failOnFailedDelivery && webhookDeliveryVerdictFailed(respBody) {
		return exitGeneric
	}
	return code
}

// resolveView decides the ?view= projection for a CLI invocation (AXI R1,
// charter decision 5 — option B): brief only when ALL of (a) the resolved
// output is machine-readable (json/yaml — folds the piped default and an
// explicit -o json; an explicit -o table while piped stays FULL), (b) the user
// did not force --full, and (c) the command's manifest declares a views
// contract with an agent default. Commands without a views declaration never
// get a view param — they are full-only by contract (task.get IS the escape
// hatch). Empty string means "send no view param" (server default, full).
func resolveView(out *writer, g globals, cmd manifest.Command) string {
	if g.full || !out.machineOut() {
		return ""
	}
	if cmd.Views == nil {
		return ""
	}
	return cmd.Views.DefaultForAgents
}

// agentViewGlobals returns g with the command's manifest-declared agent-default
// view applied — the ONE generic seam by which headless agent surfaces (the MCP
// bridge) inherit brief views from the capabilities contract with zero
// per-tool code. A command without a views declaration passes through
// untouched (no view param, full-only by contract).
func agentViewGlobals(g globals, cmd manifest.Command) globals {
	if !g.full && cmd.Views != nil && cmd.Views.DefaultForAgents != "" {
		g.view = cmd.Views.DefaultForAgents
	}
	return g
}

// emitHelpHints prints a success envelope's top-level {"help":[…]} entries —
// concrete next-step command templates the server authors beside its mutation
// emitters (AXI R5) — to STDERR, one "help: …" line each. It is called from
// runCommand's post-2xx hook (the warnIfDefaultPageMayBeTruncated call-site
// pattern), which fires in ALL four output modes; it must NEVER live inside
// renderSuccess, whose json/yaml arms print the raw payload and are
// structurally silent on advisory fields (see
// TestRenderSuccessJSONSilentOnAdvisories). stdout stays one parseable
// document; json/yaml consumers read the help field itself.
func emitHelpHints(out *writer, respBody []byte) {
	for _, h := range helpEntries(respBody) {
		out.errf("help: %s", h)
	}
}

// helpEntries extracts the non-empty string entries of a top-level "help"
// array from a response envelope, looking first at the raw body (the tasks
// endpoints emit flat envelopes) and then inside a {"result": …} wrapper.
// Absent, empty, or malformed help never prints and never errors.
func helpEntries(body []byte) []string {
	if hs := topLevelHelpStrings(body); len(hs) > 0 {
		return hs
	}
	return topLevelHelpStrings(unwrapResult(body))
}

func topLevelHelpStrings(body []byte) []string {
	var env struct {
		Help []any `json:"help"`
	}
	if json.Unmarshal(body, &env) != nil || len(env.Help) == 0 {
		return nil
	}
	hs := make([]string, 0, len(env.Help))
	for _, h := range env.Help {
		if s, ok := h.(string); ok && s != "" {
			hs = append(hs, s)
		}
	}
	return hs
}

// refuseWithRemedy emits ONE refusal on whichever channel the caller's output
// shape uses, and — this is the whole point — carries the remedy on BOTH.
//
// renderErrorEnvelope only carries `hint` for -o json/yaml; it returns false for
// `table` and `minimal`, and every caller then printed `msg` alone. So the
// reader law's own refusals — the --all walk (wave 27), the paginated default
// page (wave 28) and the 93 write verbs (wave 29) — each computed a precise,
// hand-written remedy and then dropped it for exactly the audience that reads
// human output. A person at a terminal saw "unreadable list page: HTTP 200 …"
// and no word about what to do; only a piped `-o json` consumer ever got
// "Retry, then check the server URL and that the API is up."
//
// The human shape is byte-for-byte the one renderError already uses for a
// classified API error (`out.userErr(msg)` then `  hint: …`) and the one
// seed_cmd.go:95 hand-rolled, so this unifies three spellings into one and
// leaves the machine envelope untouched.
func refuseWithRemedy(out *writer, code, msg, hint string) {
	if renderErrorEnvelope(out, code, msg, "", hint) {
		return
	}
	out.userErr("%s", msg)
	if hint != "" {
		out.errf("  hint: %s", hint)
	}
	humanErrorCode(out, code)
}

// unreadableListPageHint is the one wording both list-page refusals share —
// the --all walk (runPaginatedAll) and the DEFAULT single page
// (refuseUnreadableDefaultPage). It names the transport, not the query,
// because that is what an unreadable 200 always means.
const unreadableListPageHint = "the transport, not the query: a proxy/gateway page, a truncated or non-Barkpark response. Retry, then check the server URL and that the API is up."

// refuseUnreadableDefaultPage is the DEFAULT-read half of the PDS reader law
// (wave 28): no bp verb may report success on an exit code alone. Wave 27
// taught the --all walk to refuse an HTTP-200 body it cannot read as a list
// envelope, but that refusal sits behind `cmd.Paginated && g.all && !cmd.Writes`
// and --all is the RARE invocation. The DEFAULT single-page read — what every
// `bp task ready` / `bp doc ls` actually runs — laundered all nine of wave 27's
// poisons into rc=0: `-o minimal` printed the literal word "ok" over `null`, an
// unknown envelope and `{}`; `-o json` printed an ERROR ENVELOPE as a
// successful body; `-o table` printed nothing at all for `{}`. Twenty-four of
// twenty-seven poison×shape runs said nothing on any channel.
//
// The sentinel was already computed one line below and thrown away:
// warnIfDefaultPageMayBeTruncated does `rows, _ := extractListRows(…)` and then
// goes quiet on exactly these bodies, because an unreadable body yields 0 rows
// and 0 < limit.
//
// PLACEMENT IS LOAD-BEARING (PDS-D396). It lives HERE, at runCommand's post-2xx
// hook — the one site proven to fire in all four output shapes — and NOT:
//
//   - in renderMinimal, where extractListRows returns the "" sentinel for five
//     of seven REAL write receipts (the mutate transaction receipt, the
//     {ok,doc} claim receipt, {ok:false,reason}, the workspace-create slug
//     receipt, the publish {rev,id} receipt), so a fence there would red every
//     write verb in the CLI — measured, not feared
//     (TestExtractListRowsBlindToWriteReceipts);
//   - behind the neighbour's `g.limitSet` skip, which would let
//     `bp task ready --limit 5` against a proxy 502 stay silent — the same lie
//     one flag away;
//   - behind `g.all`, which already returned at the runPaginatedAll branch.
//
// Honest reads are untouched: every one of the seven `paginated: true` commands
// emits a key listEnvelopeKeys knows (TestPaginatedCommandsUseKnownEnvelopeKeys
// re-derives that population from the API source), and an EMPTY array still
// matches its key — a genuinely empty queue is readable, and stays rc=0.
//
// THE PREDICATE ITSELF WAS THE LAST SKIP (task-031d0e3520771b4a). It opened
// `if !cmd.Paginated || cmd.Writes`, so the law reached 7 of the 61 core reads:
// `bp webhook ls` against a gateway answering HTTP 200 `{}` printed nothing and
// exited 0 — the same lie one flag away, exactly as the paragraph above
// predicted. It now also covers listReadCommands (list_reads.go), the 31
// non-paginated reads whose success body is a list envelope, judged by SHAPE
// rather than by key. The 23 single-OBJECT reads stay out: extractListRows
// returns "" for their HAPPY path, so covering them here would refuse honest
// answers — screenUnpaginatedRead is their fence.
func refuseUnreadableDefaultPage(out *writer, cmd manifest.Command, status int, respBody []byte) (int, bool) {
	if cmd.Writes {
		return 0, false
	}
	// `cmd.Paginated` was the same class of skip this function's own docstring
	// warns about one paragraph up. Only 7 of the 61 core reads carry
	// `paginated: true`, so `bp webhook ls`, `bp schema ls`, `bp token ls` and
	// 28 more LIST reads sat outside the fence by construction and laundered a
	// rowless HTTP 200 into "no rows, exit 0". listReadCommands (list_reads.go)
	// is the population that answers with rows; the single-OBJECT reads
	// (doc.get, auth.me, data.counts, …) stay out, because extractListRows
	// returns the "" sentinel for their HAPPY path and a blanket widening would
	// refuse 23 honest reads.
	listRead := !cmd.Paginated && listReadCommands[cmd.ID]
	if !cmd.Paginated && !listRead {
		return 0, false
	}
	if listRead {
		// screenUnpaginatedRead (run.go, three functions down) already owns the
		// classes it can NAME better than "no list envelope": an empty body, an
		// HTML proxy page, a `result` filled with non-JSON, and — the one that
		// must not be swallowed — an error envelope on a 2xx, whose remedy is
		// "read the error", not "retry the transport". Hand those back so the
		// caller gets the right sentence and one fault gets one name. What is
		// left is exactly this row's residual hole: a body that parses, carries
		// no rows, and exits 0 today.
		if reason, _ := unreadableReadBody(respBody); reason != "" {
			return 0, false
		}
		// carriesRowArray, NOT extractListRows, and the difference is measured:
		// extractListRows matches on the KEY and then accepts whatever it holds,
		// so `{"webhooks":null}` — json.Unmarshal takes null into a slice — comes
		// back readable with key "webhooks" and 0 rows. That is the launder this
		// row is about wearing the right key. The shape test demands an actual
		// '[', and it is also what lets the 9 commands answering under a key
		// listEnvelopeKeys never recorded (sessions, orphans, links, …) stay
		// honest instead of being refused on their happy path.
		if carriesRowArray(unwrapResult(respBody)) {
			return 0, false
		}
	} else if _, key := extractListRows(unwrapResult(respBody)); key != "" {
		// The paginated arm keeps the strict key test WORD FOR WORD:
		// TestPaginatedCommandsUseKnownEnvelopeKeys certifies every
		// `paginated: true` command's key is recorded, so strictness there costs
		// nothing and refusing an unknown envelope is wave 27's proven behaviour.
		return 0, false
	}

	// The two arms fail for different reasons and must say so. A paginated read
	// is judged by the KEY (listEnvelopeKeys); a non-paginated list read is
	// judged by the SHAPE, because 11 of the 31 answer under a key this CLI
	// does not record. "no known list envelope" would be a false sentence on
	// the second arm.
	what := "carried no known list envelope"
	if listRead {
		what = "carried no rows: this command answers with a list, and the body holds no array"
	}
	msg := fmt.Sprintf(
		"unreadable list page: HTTP %d %s (%d bytes): %s",
		status, what, len(respBody), bodyPreview(respBody),
	)
	refuseWithRemedy(out, "unreadable_list_page", msg, unreadableListPageHint)
	return exitGeneric, true
}

// unreadableWriteReceiptHint is the one wording the write-receipt refusal
// carries. It names the transport like its read-side sibling, but it must ALSO
// say the thing a read never has to: an unconfirmable write is not a failed
// write. The mutation may well have landed; the receipt is what did not arrive.
const unreadableWriteReceiptHint = "the transport, not the write: a proxy/gateway page, a truncated or non-Barkpark response. The write may still have landed — re-read the target before retrying, then check the server URL and that the API is up."

// screenWriteReceipt is the WRITE half of the PDS reader law (wave 29): no bp
// verb may report success on an exit code alone. Waves 27 and 28 fenced the
// --all walk and the DEFAULT single-page read, but BOTH are gated on
// `cmd.Paginated && !cmd.Writes` — so every one of the 93 write verbs sat
// outside them BY CONSTRUCTION. Measured on origin/main against a fake API:
// `bp task next w1` printed `ok` at rc=0 over `null`, `{}`, `{"result":null}`
// and `[]`; `-o table` over `{}` printed ZERO BYTES on both channels at rc=0;
// an HTML 502 proxy page was echoed verbatim; and an ERROR envelope arriving on
// a 2xx was printed as the SUCCESS body under `-o json`.
//
// PLACEMENT IS LOAD-BEARING (PDS-D407), and it is NOT where it looks. It lives
// HERE, at runCommand's post-2xx hook — the one site proven to fire in all four
// output shapes — and NOT inside renderMinimal, whose "ok" fallback was
// instrumented on a clean build and found to be reached by three HONEST write
// receipts as well as five poisons, ONLY in -o minimal: zero bytes, an HTML
// page, an error envelope and plaintext never arrive there at all, and 26 of
// the 93 write verbs never render through renderMinimal in the first place.
//
// THE DISCRIMINATOR IS "did the server say anything at all", NEVER "does the
// body carry a key we recognise". An object under keys the CLI cannot summarise
// PASSES by design (see TestWriteReceiptPassesUnknownKeys): on a write that is
// a receipt the CLI cannot summarise, not a lie — and an allowlist there would
// red `{"ok":true}` and `{"deleted":true,…}` TODAY.
//
// It returns (exit code, handled) and has TWO honest outcomes, not one:
//
//   - a refusal at exitGeneric for a body that said nothing;
//   - a DECLARED empty receipt at exitOK for HTTP 204/205 with an empty body —
//     `chat.approve` really does answer `send_resp(conn, :no_content, "")`, so a
//     naive "empty body ⇒ refuse" would red an honest verb. That arm is not
//     silence: main printed a BARE EMPTY LINE there, and it now names what
//     happened. An UNDECLARED empty 200 still refuses.
func screenWriteReceipt(out *writer, cmd manifest.Command, status int, respBody []byte) (int, bool) {
	if !cmd.Writes {
		return 0, false
	}
	switch kind, reason, hint := writeReceiptVerdict(status, respBody); kind {
	case writeReceiptDeclaredEmpty:
		if !out.emitStructured(map[string]any{"ok": true, "confirmed": false, "reason": reason}) {
			out.outf("not confirmed: %s", reason)
		}
		return exitOK, true
	case writeReceiptPoisoned:
		msg := fmt.Sprintf(
			"unreadable write receipt: HTTP %d %s (%d bytes): %s",
			status, reason, len(respBody), bodyPreview(respBody),
		)
		refuseWithRemedy(out, "unreadable_write_receipt", msg, hint)
		return exitGeneric, true
	}
	return 0, false
}

// writeReceiptVerdictKind is the write fence's THREE outcomes, and the reason
// there are three rather than two is the 204/205 arm: a declared empty receipt
// is neither silence nor a renderable body.
type writeReceiptVerdictKind int

const (
	// writeReceiptRenderable — the body carries a statement about the write;
	// the caller renders it.
	writeReceiptRenderable writeReceiptVerdictKind = iota
	// writeReceiptDeclaredEmpty — HTTP 204/205 with an empty body: the server
	// DECLARED it has no receipt for this write. An honest outcome that must be
	// NAMED, never printed as a blank line and never refused.
	writeReceiptDeclaredEmpty
	// writeReceiptPoisoned — a stated success whose body said nothing at all.
	writeReceiptPoisoned
)

// writeReceiptVerdict is THE write fence — one function, one verdict, for every
// surface that turns a Barkpark write response into something a caller believes.
// It returns the kind, the sentence naming WHY, and the remedy hint that belongs
// to that sentence.
//
// PLACEMENT (pds-bl-mcp-exec-bypasses-write-fence, c1). It deliberately does NOT
// live in execManifestCommand (run.go:307), the headless dispatch primitive. That
// function's contract is "raw status + body, no guards, no rendering", and 3 of
// its 12 callers are internal READ probes (destroy_confirm.go, discard_draft_guard.go,
// doctor_onboarding.go) that must see the untouched response; a refusal there
// would either break their contract or push a fourth return value through every
// caller. The fence belongs where a response becomes a VERDICT, and there are
// exactly two such sites — the CLI render path (screenWriteReceipt, above) and
// the MCP tool result (mcpPoisonedReceipt, mcp_tasks.go). Both call this; neither
// re-derives it. Before this consolidation both re-implemented the 204/205 arm
// around a shared unreadableWriteReceipt, so half the fence was copied.
//
// THE DISCRIMINATOR ITSELF stays unreadableWriteReceipt (below): "did the server
// say anything at all", never "does the body carry a key we recognise".
func writeReceiptVerdict(status int, body []byte) (writeReceiptVerdictKind, string, string) {
	if (status == http.StatusNoContent || status == http.StatusResetContent) &&
		len(bytes.TrimSpace(body)) == 0 {
		return writeReceiptDeclaredEmpty,
			fmt.Sprintf("HTTP %d, no content returned — the server declared no receipt for this write", status),
			""
	}
	if reason := unreadableWriteReceipt(body); reason != "" {
		return writeReceiptPoisoned, reason, unreadableWriteReceiptHint
	}
	return writeReceiptRenderable, "", ""
}

// failOnFailedDeliveryFlag is the literal token for `bp webhook test-send
// --fail-on-failed-delivery` — task-60887badc1d2900f's decision (a): exit 0
// stands by default (webhook_controller.test_send/2 reports the delivery
// VERDICT in a 2xx body by design — "Returns the delivery verdict so the SPA
// can show an immediate ok/failed result"), and this is the additive,
// opt-in escape hatch for the one caller that cannot act on a printed line: a
// script. It is NOT declared on webhook.test-send's manifest entry
// (api/lib/barkpark/plugins/capabilities.ex — read, not touched, by this
// task), so it must never reach splitArgs, which would refuse it as an
// unknown command-local flag.
const failOnFailedDeliveryFlag = "--fail-on-failed-delivery"

// extractFailOnFailedDeliveryFlag removes every bare occurrence of
// failOnFailedDeliveryFlag from tail and reports whether it was present. It
// is a bool flag taking no value — an inline `--fail-on-failed-delivery=x`
// form is deliberately left in tail untouched, so it falls through to
// splitArgs' ordinary "unknown flag" refusal instead of silently succeeding
// on a typo'd value.
func extractFailOnFailedDeliveryFlag(tail []string) (bool, []string) {
	found := false
	kept := make([]string, 0, len(tail))
	for _, a := range tail {
		if a == failOnFailedDeliveryFlag {
			found = true
			continue
		}
		kept = append(kept, a)
	}
	return found, kept
}

// webhookDeliveryVerdictFailed reports whether a webhook test-send response
// body's top-level "delivery" object carries a non-success status.
// webhooks/delivery.ex enumerates exactly three: pending | ok | failed_giveup
// — "ok" is the only success state, so anything else (today, always
// "failed_giveup": both test-send and replay drive ONE synchronous attempt
// with no retry loop, so the verdict this function ever sees is terminal,
// never "pending") counts as failed. Malformed/absent bodies report false
// (no verdict to act on) rather than false-positive a refusal.
func webhookDeliveryVerdictFailed(respBody []byte) bool {
	var env struct {
		Delivery struct {
			Status string `json:"status"`
		} `json:"delivery"`
	}
	if json.Unmarshal(unwrapResult(respBody), &env) != nil {
		return false
	}
	return env.Delivery.Status != "" && env.Delivery.Status != "ok"
}

// unreadableWriteReceipt names WHY a 2xx write body said nothing, or "" when
// the body is a receipt worth rendering. The refusals are exactly the bodies
// that carry no statement about the write: non-JSON bytes (a proxy page, an
// interstitial, plaintext), an empty body with no 204/205 declaration, the JSON
// literal `null`, a `{"result":null}` envelope, an empty object, an empty
// array, and an error envelope that arrived on a 2xx. Everything else — every
// scalar, every non-empty array, every object regardless of its keys — passes.
func unreadableWriteReceipt(body []byte) string {
	if len(bytes.TrimSpace(body)) == 0 {
		return "returned an empty body without declaring one (no 204/205 no-content status)"
	}
	var raw any
	if json.Unmarshal(body, &raw) != nil {
		return "carried a body that is not JSON"
	}
	var payload any
	if json.Unmarshal(unwrapResult(body), &payload) != nil {
		return `carried a {"result": …} envelope whose payload is not JSON`
	}
	switch t := payload.(type) {
	case nil:
		if raw == nil {
			return "carried the JSON literal null"
		}
		return `carried {"result":null} — the envelope was empty`
	case map[string]any:
		if len(t) == 0 {
			return "carried an empty JSON object"
		}
		if code, isErr := errorEnvelopeOn2xx(t); isErr {
			return fmt.Sprintf("carried an ERROR envelope (%s) on a success status", code)
		}
	case []any:
		if len(t) == 0 {
			return "carried an empty JSON array"
		}
	}
	return ""
}

// errorEnvelopeOn2xx reports whether a 2xx payload is really the canonical
// failure envelope — `ok:false` AND an `error` member. That CONJUNCTION is the
// whole discriminator: `{"ok":false,"reason":"no_ready"}` is an HONEST 200 from
// the task queue (an empty queue is an outcome, not an error) and must stay
// rc=0, while `{"ok":false,"error":{…}}` on a 200 is a server contradicting
// itself. The returned code names the error for the refusal message.
func errorEnvelopeOn2xx(m map[string]any) (string, bool) {
	if ok, present := m["ok"].(bool); !present || ok {
		return "", false
	}
	switch e := m["error"].(type) {
	case map[string]any:
		if code, _ := e["code"].(string); code != "" {
			return code, true
		}
		return "unnamed", true
	case string:
		if e != "" {
			return e, true
		}
	}
	return "", false
}

// unreadableReadHint is the wording the non-paginated read refusal carries for
// the transport classes. Same register as its list and write siblings: name the
// transport, because that is what a 200 saying nothing always means on a read.
const unreadableReadHint = "the transport, not the query: a proxy/gateway page or a truncated response. Retry, then check the server URL and that the API is up."

// unreadableReadContradictionHint is for the ONE class that is not a transport
// fault: the server returned a success status carrying its own failure
// envelope. Retrying is the wrong advice there — the error is the answer, and
// the remedy is to read it.
const unreadableReadContradictionHint = "the SERVER contradicted itself — a success status carrying a failure envelope. The error above is the real outcome; do not treat this call as having succeeded, and report the status/body pair if it recurs."

// screenUnpaginatedRead is the THIRD hole in the PDS reader law, and the one
// left open by construction. Waves 27 and 28 fenced the `--all` walk and the
// paginated DEFAULT page; wave 29 fenced the 93 write verbs. All three are
// gated on `cmd.Paginated` or `cmd.Writes`, so the 52 commands that are
// NEITHER — every non-paginated read on the live manifest: doc.get,
// doc.related, doc.history, task.get, task.prime, task.events, media.search,
// media.suggest, schema.get, secret.get, auth.me, graph.*, … — sat outside
// every screen.
//
// MEASURED against a fake API serving HTTP 200 (bp doc get post p1, all four
// output shapes, 28 runs): every single one exited 0. `-o table` over `{}`
// printed ZERO BYTES on both channels — read by a human as "no data", not as
// "it broke". `-o minimal` printed the literal word `ok` over `{}`, `null`,
// `{"result":null}` and `[]`. An HTML 502 proxy page was echoed verbatim in all
// four shapes. And an ERROR ENVELOPE arriving on a 200 was printed as the
// SUCCESS body — `-o minimal` rendered it as `not ok`, at rc=0.
//
// THE DISCRIMINATOR IS NARROWER THAN THE WRITE SIDE, DELIBERATELY. A write has
// no honest empty receipt, so unreadableWriteReceipt refuses `{}` and `[]`. A
// READ does: an empty object from data.counts on a fresh dataset, and an empty
// array from media.collections on an empty library, are correct answers. Only
// bodies that carry no statement AT ALL are refused:
//
//   - an empty body on a status that did not declare one (no 204/205);
//   - an HTML DOCUMENT, which on an API read is always an interposed
//     proxy/gateway page;
//   - a `{"result": …}` envelope the server declared and then filled with
//     non-JSON;
//   - an error envelope on a 2xx — the server contradicting itself.
//
// THE NON-JSON CLASS IS DECIDED BY THE CONTENT-TYPE, NOT BY A PARSE ATTEMPT.
// A blanket "does not parse as JSON" would red onixedit.export, a REAL
// non-paginated read that streams ONIX 3.0 XML through this same dispatch
// (plugins/onixedit/cli.ex:34). The header is the honest discriminator: a
// server that DECLARES application/json and then sends bytes that are not JSON
// is contradicting itself, and that is a transport lie whoever sent it. A
// server that declares text/xml and sends XML is telling the truth.
//
// This closes the measured hole a load-balancer banner walked through: HTTP
// 200, `upstream connect error`, 23 bytes, rendered as the answer at exit 0 in
// all four output shapes. It is screened now only when the response also
// claims to be JSON — a bare gateway that declares text/plain or nothing at
// all still passes, because this function cannot tell that from an honest
// plaintext payload without inventing a rule the manifest does not state.
func screenUnpaginatedRead(out *writer, cmd manifest.Command, status int, respBody []byte, contentType string) (int, bool) {
	if cmd.Writes || cmd.Paginated {
		return 0, false
	}
	if (status == http.StatusNoContent || status == http.StatusResetContent) &&
		len(bytes.TrimSpace(respBody)) == 0 {
		return 0, false
	}

	reason, contradiction := unreadableReadBody(respBody)
	if reason == "" && declaredJSONThatIsNotJSON(contentType, respBody) {
		reason = "declared Content-Type " + contentType +
			" and sent bytes that are not JSON — a transport lie, not an answer"
	}
	if reason == "" {
		return 0, false
	}

	hint := unreadableReadHint
	if contradiction {
		hint = unreadableReadContradictionHint
	}
	msg := fmt.Sprintf(
		"unreadable read: HTTP %d %s (%d bytes): %s",
		status, reason, len(respBody), bodyPreview(respBody),
	)
	refuseWithRemedy(out, "unreadable_read", msg, hint)
	return exitGeneric, true
}

// unreadableReadBody names WHY a 2xx read body carries no statement, or "" when
// it is an answer worth rendering. The second return distinguishes the ONE
// non-transport class (a failure envelope on a success status) so the refusal
// can carry the right remedy instead of advising a retry that cannot help.
//
// Everything not listed in screenUnpaginatedRead's doc comment PASSES —
// including `{}`, `[]`, `null`, every scalar, non-HTML non-JSON bytes, and any
// object regardless of its keys. That is the point: a read has honest empty
// answers, and an allowlist of recognised shapes here would red them.
// declaredJSONThatIsNotJSON reports the one class the body alone cannot name:
// the server SAID application/json and then did not send JSON. A gateway that
// interposes its own plaintext banner keeps the upstream's declared type often
// enough that this catches it, while onixedit.export (application/xml) and any
// other honestly-typed payload are never touched.
//
// An EMPTY body is not judged here — unreadableReadBody already owns that case
// with a better sentence, and double-naming it would produce two reasons for
// one fault.
func declaredJSONThatIsNotJSON(contentType string, body []byte) bool {
	mediaType, _, err := mime.ParseMediaType(contentType)
	if err != nil {
		return false
	}
	if mediaType != "application/json" && !strings.HasSuffix(mediaType, "+json") {
		return false
	}
	if len(bytes.TrimSpace(body)) == 0 {
		return false
	}
	return json.Unmarshal(body, new(any)) != nil
}

func unreadableReadBody(body []byte) (string, bool) {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return "returned an empty body without declaring one (no 204/205 no-content status)", false
	}
	if isHTMLDocument(trimmed) {
		return "carried an HTML document, not an API response", false
	}
	if json.Unmarshal(body, new(any)) != nil {
		// Non-JSON that is not an HTML document: onixedit.export's ONIX XML
		// lives here, and so does a plaintext gateway error. Telling them apart
		// needs the response Content-Type. Pass rather than guess.
		return "", false
	}
	// unwrapResult returns the body unchanged when there is no `result` key, so
	// this ONE check covers both spellings of the envelope — `{"ok":false,
	// "error":…}` bare and nested under `result`.
	var payload any
	if json.Unmarshal(unwrapResult(body), &payload) != nil {
		return `carried a {"result": …} envelope whose payload is not JSON`, false
	}
	if m, ok := payload.(map[string]any); ok {
		if code, isErr := errorEnvelopeOn2xx(m); isErr {
			return fmt.Sprintf("carried an ERROR envelope (%s) on a success status", code), true
		}
	}
	return "", false
}

// isHTMLDocument reports whether b opens as an HTML document — a `<!doctype
// html>` or `<html` root, optionally behind an XML declaration (XHTML). It is
// NOT "looks like markup": ONIX 3.0 opens `<?xml …?><ONIXMessage`, which must
// keep passing, so the check demands the html root specifically.
func isHTMLDocument(b []byte) bool {
	s := bytes.TrimSpace(b)
	if bytes.HasPrefix(s, []byte("<?xml")) {
		if end := bytes.Index(s, []byte("?>")); end >= 0 {
			s = bytes.TrimSpace(s[end+2:])
		}
	}
	if len(s) > 512 {
		s = s[:512]
	}
	lower := bytes.ToLower(s)
	if bytes.HasPrefix(lower, []byte("<!doctype html")) {
		return true
	}
	// `<html` needs a TAG BOUNDARY after it, or `<htmlish>` — a perfectly good
	// element name in someone's XML vocabulary — reads as a proxy page.
	if !bytes.HasPrefix(lower, []byte("<html")) {
		return false
	}
	rest := lower[len("<html"):]
	if len(rest) == 0 {
		return true
	}
	switch rest[0] {
	case '>', '/', ' ', '\t', '\r', '\n':
		return true
	}
	return false
}

// warnIfDefaultPageMayBeTruncated keeps the normal single-page path honest: a
// full default page cannot prove that the server has no next page. The notice is
// stderr-only so JSON/YAML stdout stays machine-readable, and it is deliberately
// suppressed when the caller chose an explicit limit (or --all), for writes, and
// for non-paginated commands.
func warnIfDefaultPageMayBeTruncated(out *writer, g globals, cmd manifest.Command, respBody []byte) {
	if !cmd.Paginated || cmd.Writes || g.all {
		return
	}

	// AN EXPLICIT --limit USED TO SILENCE THIS ENTIRELY, which inverted the
	// guard: `--limit 50` returning exactly 50 rows is the single strongest
	// signal that the page was cut, and it was the one case that said nothing.
	// The flag that was HONOURED silenced the warning that the flag being
	// honoured made necessary. An explicit limit now sets the threshold rather
	// than suppressing the check.
	limit := defaultPageLimit(cmd)
	explicit := false
	if g.limitSet {
		limit, explicit = g.limit, true
	}
	body := unwrapResult(respBody)

	// A LIMIT OF 0 USED TO RETURN HERE, BEFORE has_more WAS EVER READ. A
	// paginated command that declares no `--limit` default and is called
	// without one had no threshold to compare against, so the guard gave up —
	// discarding the one field that needs no threshold at all. The check now
	// falls through to the has_more backstop below instead of returning.
	if limit <= 0 {
		warnIfServerPromisesMoreRows(out, body)
		return
	}

	// A SERVER-CLAMPED --limit FALLS THROUGH THE ROW-COUNT TEST BELOW, because
	// a clamp makes the page SHORTER than what was asked. `--limit 2000`
	// against the /v1/tasks cap of 1000 returns 1000 rows, and `1000 < 2000`
	// reads as "the page did not fill, so there is nothing more" — the exact
	// inference the cap invalidates. So asking for MORE bought LESS warning,
	// and the remedy this function itself recommends ("raise --limit") was the
	// action that silenced it. Measured on c42fde07c against guerrilla:
	// `bp task ls --limit 1000` warned, `--limit 2000` printed nothing at all
	// while the envelope said has_more:true, next_offset:1000.
	//
	// The row count cannot see a clamp; the ENVELOPE can. `page.limit` is the
	// EFFECTIVE limit after clamping (api tasks_controller/params.ex page_meta
	// documents it as "the number the caller asked for is not the number they
	// got, and this field is about what they got"), so `page.limit < --limit`
	// IS the clamp, stated by the only party that knows the cap. Reported here
	// rather than guessed, because the cap differs per route (1000 tasks, 500
	// events, 200 deployments, 50 related) and a client-side table of caps
	// would be a copy that drifts.
	//
	// has_more DECIDES WHICH TRUTH IS TOLD. A clamp is not by itself
	// incompleteness: if the population is smaller than the cap the page is
	// genuinely whole, and saying "more may be available" there would be the
	// same defect pointing the other way — an instrument that cries truncation
	// at every read is as useless as one that never does. So the reduction is
	// always named, and the continuation is promised only when the server
	// promises it.
	if explicit {
		if served, ok := pageEffectiveLimit(body); ok && served < limit {
			if pageHasMore(body) {
				out.userErr("your --limit of %d was reduced to %d by the server's cap; more rows remain beyond this page — page with --offset or re-run with --all", limit, served)
			} else {
				out.userErr("your --limit of %d was reduced to %d by the server's cap; this page is complete (the server reports no further rows), but a larger page is not available", limit, served)
			}
			return
		}
	}

	rows, _ := extractListRows(body)
	if len(rows) < limit {
		// A SHORT PAGE USED TO BE TREATED AS PROOF OF COMPLETENESS, and it is
		// not. Every branch above reasons about ROW ARITHMETIC — did the page
		// fill, was the limit clamped — and row arithmetic is a client-side
		// INFERENCE about a server-side fact. `page.has_more` is that fact,
		// stated by the only party that ran the query. The guard reached it in
		// exactly one place (explicit limit AND a readable clamp), so every
		// other way a page can come back short while more rows remain fell
		// through in silence: a route that bounds a page by response BYTES
		// rather than rows (GET /v1/data/query stops at 64MB), a server whose
		// own default is lower than the manifest's declared default, a filter
		// applied after the limit, or simply an envelope that omits
		// `page.limit` so pageEffectiveLimit answers !ok.
		//
		// The asymmetry is the whole point of the row this fixes: a caller who
		// gets a short page concludes "that is the population". Nothing else
		// in the response contradicts them, and the resulting count is
		// internally consistent and wrong. So has_more is consulted LAST and
		// UNCONDITIONALLY — it only ever adds a warning, never removes one,
		// which is why it cannot make any complete page noisy (a complete page
		// reports has_more:false, and a missing block reads false too).
		warnIfServerPromisesMoreRows(out, body)
		return
	}

	if explicit {
		out.userErr("result page filled your --limit of %d exactly; more may be available — raise --limit or re-run with --all", limit)
		return
	}
	out.userErr("result page reached the default limit of %d; more may be available — re-run with --all", limit)
}

// warnIfServerPromisesMoreRows is the backstop for every page that looks
// complete by row count but is not. It speaks only when the server itself
// promises further rows, so it is silent on a genuinely whole page and on any
// envelope that carries no page block at all.
//
// The notice rides stderr for the same reason the others do: `-o json` stdout
// must stay parseable. The MACHINE-readable half of this contract is the
// server's own envelope, which the CLI passes through untouched — a script
// reading `-o json` tests `.page.has_more` (tasks) or `.hasMore` (search, doc
// query) and gets the same fact this line states in prose.
func warnIfServerPromisesMoreRows(out *writer, body []byte) {
	if !pageHasMore(body) {
		return
	}
	out.userErr("this page did not fill, but the server reports more rows beyond it (page.has_more is true) — a short page is NOT the whole population here; page with --offset or re-run with --all")
}

// pageEffectiveLimit reads the limit the server ACTUALLY applied, after its own
// clamp, from a list envelope. The second return is false when the envelope
// carries no readable limit, which is the honest "this route told me nothing"
// and must never be confused with a limit of 0: every caller treats !ok as "no
// clamp evidence" and falls back to the row-count heuristic rather than
// inventing a reduction.
//
// TWO SPELLINGS, SAME FACT — the same split pageHasMore was fixed for. The task
// routes nest it (`page.limit`, snake_case); GET /v1/data/query and the search
// route echo it at the TOP level (`limit`, alongside `hasMore`/`nextOffset`/
// `count` — query_controller.ex clamps to [1,1000] and documents the echo as
// existing precisely so a paginator can read back what was applied). Reading
// only the nested spelling left the doc-query and search envelopes answering
// !ok, which is the hole warnIfDefaultPageMayBeTruncated's own comment names.
// The nested block wins when both are present; it is the more specific shape.
func pageEffectiveLimit(payload []byte) (int, bool) {
	var env struct {
		Page *struct {
			Limit *int `json:"limit"`
		} `json:"page"`
		Limit *int `json:"limit"`
	}
	if json.Unmarshal(payload, &env) != nil {
		return 0, false
	}
	if env.Page != nil && env.Page.Limit != nil {
		return *env.Page.Limit, true
	}
	if env.Limit != nil {
		return *env.Limit, true
	}
	return 0, false
}

// pageHasMore reports the server's own `page.has_more`. A missing block or a
// missing field reads false: this value only ever ADDS a promise of more rows,
// so the absent case must be the one that promises nothing.
// THE ENVELOPE HAS TWO SHAPES AND ONLY ONE WAS READ. The task routes nest the
// page block (`page.has_more`, snake_case); GET /v1/data/query and the search
// route state the same fact at the TOP LEVEL in camelCase (`hasMore`,
// alongside `nextOffset` and `count`). Reading only the nested spelling meant
// the two surfaces whose pages are bounded by response BYTES — precisely the
// ones that can return short while more rows remain — were the two this
// function always answered false for. Both spellings are read; either one
// saying true is the server promising more rows.
func pageHasMore(payload []byte) bool {
	more, stated := pageHasMoreStated(payload)
	return stated && more
}

// pageHasMoreStated is pageHasMore's three-valued form, for the callers that
// must tell "the server says there is nothing more" apart from "the server said
// nothing at all". A WARNING can collapse those two — an absent field must
// promise nothing, so pageHasMore folds absent into false. A LOOP TERMINATION
// cannot: a pager that reads an absent field as "drained" stops on the first
// envelope that omits it, and a pager that reads it as "continue" never stops.
// The second return is whether either spelling was present at all.
func pageHasMoreStated(payload []byte) (more bool, stated bool) {
	var env struct {
		Page *struct {
			HasMore *bool `json:"has_more"`
		} `json:"page"`
		HasMore *bool `json:"hasMore"`
	}
	if json.Unmarshal(payload, &env) != nil {
		return false, false
	}
	if env.Page != nil && env.Page.HasMore != nil {
		if *env.Page.HasMore {
			return true, true
		}
		// The nested block stated false; a top-level true still wins, matching
		// pageHasMore's "either one saying true is the server promising more".
		if env.HasMore != nil && *env.HasMore {
			return true, true
		}
		return false, true
	}
	if env.HasMore != nil {
		return *env.HasMore, true
	}
	return false, false
}

func defaultPageLimit(cmd manifest.Command) int {
	for _, flag := range cmd.Flags {
		if flag.Name != "limit" || flag.Default == nil {
			continue
		}
		limit, err := strconv.Atoi(fmt.Sprint(flag.Default))
		if err == nil && limit > 0 {
			return limit
		}
	}
	return 0
}

// authHeaders returns the tier-appropriate auth headers for cmd. Only `none`
// (public, existence-hiding floor) sends no credential. Every authenticated
// tier — read, write, admin and the scoped tiers — carries the resolved api bearer
// token whenever one is present, regardless of scoped_prefix: flat
// auth-required reads (e.g. GET /api/workspaces, GET /v1/tasks/:dataset) need
// the bearer just as much as scoped ones, and an OptionalToken public read
// simply ignores a bearer it doesn't need. `ingest` sends the shared ingest
// secret instead of the bearer. NOTE: a scoped_admin command is NEVER
// client-preflight-refused (rule #2) — it is sent with the bearer token and the
// server's 403, if any, is surfaced cleanly.
func authHeaders(cmd manifest.Command, ctx manifest.Context) map[string]string {
	h := map[string]string{}
	switch cmd.AuthTier {
	case "none":
		// Public — the command needs no credential, which is NOT the same as
		// "must not carry one" (task-621bcf889e730f4c). Withholding a bearer
		// the caller configured is what let BARKPARK_TOKEN=not-a-real-token
		// read the whole task type at rc=0: the headerless GET
		// /v1/data/query/production/task is a legitimate anonymous request, and
		// the server answered it as one. The SAME read carrying the garbage
		// bearer is a 401. So a public tier sends the bearer whenever one is
		// configured; an OptionalToken read ignores a credential it does not
		// need, and a refused one now fails loudly instead of being laundered
		// into an anonymous 200. A caller with no token still sends no header,
		// which is the public floor itself and is unchanged.
		if ctx.Token != "" {
			h["Authorization"] = "Bearer " + ctx.Token
		}
	case "read", "write", "admin", "scoped_admin", "scoped_read", "scoped_write":
		if ctx.Token != "" {
			h["Authorization"] = "Bearer " + ctx.Token
		}
	case "ingest":
		// Ingest commands (e.g. bulldocs writes) authenticate with the shared
		// ingest secret, NOT the api_tokens bearer. The server's
		// RequireIngestToken plug reads `Authorization: Bearer <secret>` and
		// constant-time-compares it against the configured :ingest_token
		// (wired from BARKPARK_INGEST_TOKEN). So the
		// secret rides the standard Authorization: Bearer header — same header,
		// different credential source than the bearer api token.
		if secret := ingestSecret(ctx); secret != "" {
			h["Authorization"] = "Bearer " + secret
		}
	default:
		// Unknown tier: be permissive and attach the token if we have one.
		if ctx.Token != "" {
			h["Authorization"] = "Bearer " + ctx.Token
		}
	}
	return h
}

// ingestSecret resolves the shared ingest secret for an `auth_tier: ingest`
// command. For an operator-local invocation it reads BARKPARK_INGEST_TOKEN
// first, then the legacy PAPERFLOW_INGEST_TOKEN env var the server still
// honours, and finally falls back to the resolved bearer token — best-effort,
// for the single-secret dev setup where both happen to be the same value. The
// server's RequireIngestToken plug compares whatever comes back against
// :ingest_token.
//
// THE ENV LOOKUP IS GATED ON ctx.AmbientCredentialsOK, AND THAT GATE IS THE
// SECURITY BOUNDARY. `ingest` is the only tier whose credential does not come
// from ctx.Token, so it is the only tier that reaches around a per-request token
// seam: `bp mcp serve --http` scrubs the process bearer and installs the
// caller's own (newMCPHTTPHandler, mcp_serve.go), but an ingest-tier bridge tool
// used to skip straight past that to os.Getenv and sign a remote, credential-
// less caller's request with the SERVING PROCESS'S ingest secret. Measured
// before the gate: a POST carrying no Authorization header at all reached the
// downstream ingest route as `Bearer <the process's BARKPARK_INGEST_TOKEN>` and
// the write was performed. That is a confused deputy — the env var authorises
// whoever can reach the socket rather than whoever proved anything.
//
// The remedy is REQUEST-SCOPED, not advisory: with AmbientCredentialsOK false
// the environment is never consulted and the only credential available is the
// one the request itself carried (ctx.Token, i.e. its Authorization bearer). A
// caller that legitimately holds the ingest secret presents it and is served
// unchanged; a caller that holds nothing gets no header and the server's
// RequireIngestToken plug refuses it. Deployment guidance ("do not set that var
// in the unit file") was rejected as the boundary for the obvious reason: it is
// not enforced by anything, and the next unit file, shell, or supervisor that
// exports it silently re-opens the hole.
func ingestSecret(ctx manifest.Context) string {
	if ctx.AmbientCredentialsOK {
		if s := os.Getenv("BARKPARK_INGEST_TOKEN"); s != "" {
			return s
		}
		if s := os.Getenv("PAPERFLOW_INGEST_TOKEN"); s != "" {
			return s
		}
	}
	return ctx.Token
}

// shortFlagAliases maps a single-dash short flag to the canonical long flag
// name it stands for. Only -f/--file is wired today (the universal batch-payload
// short form); the table keeps it discoverable and additive. A short alias is
// only honoured when the command actually declares the long flag — so it never
// invents a flag the manifest didn't.
var shortFlagAliases = map[string]string{
	"-f": "file",
}

// flagShaped reports whether tok names a flag DECLARED on this command — long
// form (--name, --name=val) or a dash-prefixed form (-name, or a registered
// short alias like -f) whose resolved name is in byName. It exists solely to
// stop a value-flag from silently swallowing the next flag as its value
// (`--foo --bar` binding --foo="--bar"): a dash-prefixed token that does NOT
// resolve to a declared flag (a negative number, an arbitrary literal) is left
// alone and still binds as the value.
func flagShaped(tok string, byName map[string]manifest.Flag) bool {
	if tok == "-" || !strings.HasPrefix(tok, "-") {
		return false
	}
	if long, aliased := shortFlagAliases[tok]; aliased {
		_, ok := byName[long]
		return ok
	}
	name := strings.TrimLeft(tok, "-")
	if name == "" {
		return false
	}
	if eq := strings.IndexByte(name, '='); eq >= 0 {
		name = name[:eq]
	}
	_, ok := byName[name]
	return ok
}

// splitArgs separates positional args from command-local flags in tail.
// Command flags are looked up in cmd.Flags; an unknown -flag is an error so a
// typo doesn't get silently swallowed as a positional. Long flags use
// --name[=val]; the -f short form aliases --file when the command declares it.
//
// A flag the manifest does NOT declare repeatable may appear AT MOST ONCE — a
// second occurrence is a usage error naming the flag and both values. See
// refuseRepeatedFlag: the collection map is map[string][]string, so a repeat
// used to survive parsing and get resolved by whichever consumer looked at the
// slice first, each with its own silent tie-break (buildBody takes
// vals[len(vals)-1]; applyQuery q.Add-ed BOTH as a duplicate scalar key, which
// Plug decodes by keeping one at random). That is the same class of silence
// this row exists to remove, and it is a property of the FLAG MODEL, not of
// --filter: the rule is general and every non-repeatable flag on every command
// is covered by it.
func splitArgs(cmd manifest.Command, tail []string) (pos []string, flags map[string][]string, err error) {
	return splitArgsWithManifest(nil, cmd, tail)
}

// splitArgsWithManifest is splitArgs with the loaded manifest in hand. The
// manifest is used for ONE thing: deciding whether an unknown flag is a stale
// binary (drift) or a cross-reference to a flag some OTHER command declares —
// see unknownFlagError. Every other parsing rule is identical, so the nil-
// manifest wrapper above is behaviour-preserving for callers that have none.
func splitArgsWithManifest(m *manifest.Manifest, cmd manifest.Command, tail []string) (pos []string, flags map[string][]string, err error) {
	flags = map[string][]string{}
	byName := map[string]manifest.Flag{}
	for _, f := range cmd.Flags {
		byName[f.Name] = f
	}

	i := 0
	for i < len(tail) && tail[i] != "--" {
		a := tail[i]

		// Long flag: --name or --name=value.
		if len(a) >= 2 && strings.HasPrefix(a, "--") {
			name := a[2:]
			val := ""
			hasInline := false
			if eq := strings.IndexByte(name, '='); eq >= 0 {
				val = name[eq+1:]
				name = name[:eq]
				hasInline = true
			}
			f, ok := byName[name]
			if !ok {
				return nil, nil, unknownFlagError(m, cmd, "--"+name, name)
			}
			if f.IsSwitch() {
				// `--force=false` must not silently set the flag true: an inline
				// value on a bool is a usage error, mirroring parseGlobals.
				if hasInline {
					return nil, nil, fmt.Errorf("flag --%s takes no value", name)
				}
				if err := refuseRepeatedFlag(cmd, f, flags[name], "true"); err != nil {
					return nil, nil, err
				}
				flags[name] = append(flags[name], "true")
			} else {
				if !hasInline {
					if i+1 >= len(tail) {
						return nil, nil, fmt.Errorf("flag --%s needs a value", name)
					}
					if flagShaped(tail[i+1], byName) {
						return nil, nil, fmt.Errorf("flag --%s needs a value", name)
					}
					val = tail[i+1]
					i++
				}
				if err := refuseRepeatedFlag(cmd, f, flags[name], val); err != nil {
					return nil, nil, err
				}
				flags[name] = append(flags[name], val)
			}
			i++
			continue
		}

		// Short flag: -f (and any future -x aliases). Resolve to its canonical
		// long flag, then reuse the long-flag value-consume path.
		if len(a) == 2 && a[0] == '-' && a != "-" {
			long, aliased := shortFlagAliases[a]
			if !aliased {
				return nil, nil, unknownFlagError(m, cmd, a, "")
			}
			f, ok := byName[long]
			if !ok {
				return nil, nil, unknownFlagError(m, cmd, a, long)
			}
			if f.IsSwitch() {
				if err := refuseRepeatedFlag(cmd, f, flags[long], "true"); err != nil {
					return nil, nil, err
				}
				flags[long] = append(flags[long], "true")
				i++
				continue
			}
			if i+1 >= len(tail) {
				return nil, nil, fmt.Errorf("flag %s needs a value", a)
			}
			if flagShaped(tail[i+1], byName) {
				return nil, nil, fmt.Errorf("flag %s needs a value", a)
			}
			if err := refuseRepeatedFlag(cmd, f, flags[long], tail[i+1]); err != nil {
				return nil, nil, err
			}
			flags[long] = append(flags[long], tail[i+1])
			i += 2
			continue
		}

		pos = append(pos, a)
		i++
	}
	return append(pos, afterEndOfFlags(tail, i)...), flags, nil
}

// setBodyFlagName is the CLI's key=value body-merge flag. It is repeatable BY
// CONSTRUCTION — buildBody folds every occurrence into one object, and every
// `set` flag the served manifest declares already carries `repeatable: true`.
// It is named here so a manifest that FORGETS the declaration (a plugin's own
// command, a hand-rolled fixture) cannot turn a working `--set a --set b` into
// a usage error: the flag model's repeat rule is a guard against silently
// DISCARDING a value, and --set discards nothing.
const setBodyFlagName = "set"

// flagAcceptsRepeat reports whether a flag may legitimately appear more than
// once on one command line: the manifest declared it repeatable, or it is the
// always-repeatable --set body flag.
func flagAcceptsRepeat(f manifest.Flag) bool {
	return f.Repeatable || f.Name == setBodyFlagName
}

// refuseRepeatedFlag is the general no-silent-last-wins rule. seen is what the
// flag has collected so far and next is the occurrence about to be appended; a
// non-repeatable flag that already has a value refuses, naming the flag and
// BOTH values so the caller can see exactly which of the two bp would have
// thrown away. A repeatable flag (or --set) is always allowed through.
//
// Scope, stated because the row asks which OTHER flags this covers: EVERY
// command-local flag the manifest declares, on every command — value flags and
// bool flags alike, in both the --long and the -f short spellings. The two
// exemptions are the manifest's own `repeatable: true` (today: doc.query's
// --filter, and the six --set flags) and setBodyFlagName. Global flags
// (-o/-w/-p/-d/--limit/--offset/--token/-s) never reach here; parseGlobals
// consumes them wherever they appear in argv and resolves them itself.
func refuseRepeatedFlag(cmd manifest.Command, f manifest.Flag, seen []string, next string) error {
	if len(seen) == 0 || flagAcceptsRepeat(f) {
		return nil
	}
	if f.IsSwitch() {
		return fmt.Errorf("flag --%s given twice for %s %s but is not repeatable; pass it once", f.Name, cmd.Noun, cmd.Verb)
	}
	return fmt.Errorf("flag --%s given twice for %s %s (%q then %q) but is not repeatable; bp will not silently keep just one of the two — pass it once", f.Name, cmd.Noun, cmd.Verb, seen[0], next)
}

// bindArgs maps positional values onto the command's declared args by position,
// enforcing required args. An empty-string positional counts as absent: a
// required arg then yields the friendly missing-arg error (with the usage block)
// instead of a cryptic unresolved-placeholder failure downstream, and an
// optional arg simply produces no map key. Extra positionals beyond the declared
// args are an error.
func bindArgs(cmd manifest.Command, pos []string) (map[string]string, error) {
	m := map[string]string{}
	for i, arg := range cmd.Args {
		if i < len(pos) && pos[i] != "" {
			m[arg.Name] = pos[i]
		} else if arg.Required {
			return nil, fmt.Errorf("missing required argument <%s> for %s %s", arg.Name, cmd.Noun, cmd.Verb)
		}
	}
	if len(pos) > len(cmd.Args) {
		return nil, fmt.Errorf("too many arguments for %s %s (expected %d)", cmd.Noun, cmd.Verb, len(cmd.Args))
	}
	return m, nil
}

// applyQuery appends query-string parameters: pagination (--limit/--offset for a
// paginated command), any manifest-declared string/int flags that are not the
// body-carrying file/set flags, and any declared positional arg whose location
// resolves to "query" (a non-path arg on a read — e.g. search's `q`). Path
// placeholders are already consumed by BuildURL and are skipped here.
func applyQuery(rawURL string, g globals, cmd manifest.Command, flags map[string][]string, args map[string]string) string {
	q := url.Values{}

	// The resolved response projection (AXI brief views). g.view is set only by
	// resolveView (CLI, gated on a manifest views declaration) or deliberately
	// by an MCP handler — so a non-empty value is always intentional.
	if g.view != "" {
		q.Set("view", g.view)
	}

	// --limit / --offset are GLOBAL flags: parseGlobals consumes them wherever
	// they appear in argv, so a command-local `limit`/`offset` flag the manifest
	// declares can NEVER see them — the same trap globals.go documents for
	// --dataset (globals.go:52). Gating the forward on `cmd.Paginated` alone
	// therefore DROPPED them, silently and before the request was built, on
	// every command that declares its own limit/offset without being paginated.
	// Six on the live manifest, all measured with --dry-run against
	// guerrilla.barkpark.cloud:
	//
	//	bp doc related X --limit 25   -> /v1/data/related/production/X   (no limit)
	//	bp doc history post p1 --limit 3 -> /v1/data/history/…/post/p1   (no limit)
	//	bp media search --limit 100 --offset 200 -> /v1/media/…/search   (NEITHER)
	//	bp media suggest --limit 20   -> /v1/media/…/search/suggestions  (no limit)
	//	bp task prime --limit 50      -> /v1/tasks/prime?view=brief      (no limit)
	//	bp task events --limit 25     -> /v1/tasks/events                (no limit)
	//
	// Each answered with the SERVER's default (10, 10, 50, 8, 10, 500) at rc=0,
	// so the caller read a page it had not asked for as the page it had.
	// media.search is the sharpest: its own flag summary reads "Hits to skip
	// (paginate with --limit)", and neither knob could ever leave the CLI, so
	// every "next page" was page one. The discriminator is the globals table,
	// not the route — on the same commands `--since 99` and `--kind image` rode
	// fine, because parseGlobals does not recognise them.
	//
	// The rule is DECLARATION-driven, not paginated-driven: forward the knob
	// when the command's own manifest says it accepts it. `paginated: true`
	// stays in the disjunction because those seven commands take limit/offset
	// as protocol whether or not they also enumerate them as flags.
	//
	// The trap is not limit/offset's — it is EVERY global value flag's, because
	// parseGlobals eats them all. -d/--dataset walked into it next: security
	// declared `dataset` on task.ready and taught the route to honour
	// `?dataset=`, and `bp task ready --dataset x` still sent nothing, so the
	// caller read an UNFILTERED page as a filtered one. So the loop below is the
	// rule itself, driven by globalQueryForwards (globals.go) rather than by one
	// hand-written pair of ifs per flag — the next global joins the table and
	// applyQuery does not change.
	forwarded := map[string]bool{}
	for _, gf := range globalQueryForwards(g) {
		if !gf.set {
			continue
		}
		if !commandDeclaresFlag(cmd, gf.name) && !(gf.paginatedProtocol && cmd.Paginated) {
			continue
		}
		q.Set(gf.name, gf.value)
		forwarded[gf.name] = true
	}

	// Declared positional args that belong in the query string (e.g. search.query
	// `q` against /v1/data/search/:dataset, which has no :q placeholder).
	for _, a := range cmd.Args {
		if cmd.ArgLocation(a) != "query" {
			continue
		}
		if v, ok := args[a.Name]; ok && v != "" {
			q.Add(a.Name, v)
		}
	}

	// Flags the CLI consumes itself — never forwarded as query params. `all` is a
	// global (client-side pagination); `file`/`set`/`quiet` carry the request body.
	clientOnly := map[string]bool{"file": true, "set": true, "quiet": true, "all": true}
	for _, f := range cmd.Flags {
		if clientOnly[f.Name] || f.Type == "file" || commandFlagBelongsInBody(cmd, f.Name) {
			continue
		}
		// A global value flag is already resolved above, and the globals are the
		// ONLY place it can arrive from (parseGlobals consumes them wherever
		// they appear, so `flags` never holds them). Skipping the name we
		// already set keeps that provable rather than assumed: were a caller to
		// populate both, `q.Add` here would append a SECOND scalar `limit=` and
		// Plug would keep one of the two by decode order — the duplicate-key
		// coin-flip the repeatable-flag branch below exists to avoid. Keyed on
		// the forwarded set, not on a literal limit/offset pair, so the guard
		// covers dataset and the next global for free.
		if forwarded[f.Name] {
			continue
		}
		if f.IsSwitch() {
			// A set bool flag rides as `?name=true` (server reads the string).
			if vals, ok := flags[f.Name]; ok && len(vals) > 0 && vals[len(vals)-1] == "true" {
				q.Set(f.Name, "true")
			}
			continue
		}
		if vals, ok := flags[f.Name]; ok {
			// A repeated flag given MORE THAN ONCE rides as the bracket list form
			// (`filter[]=a&filter[]=b`) rather than a duplicate scalar key. Plug
			// decodes a duplicate scalar key by keeping ONE value — which one
			// depends on decode order, so `--filter a --filter b` silently
			// answered a different question than it asked (Gyldendal #16: the
			// same pair returned 3 rows or 17 depending purely on order, 200 OK,
			// no warning). The list form reaches the server as a LIST, which
			// QueryController.normalize_filter_map/1 AND-composes. A single
			// value keeps the plain `name=v` spelling, so nothing that works
			// today changes shape.
			name := f.Name
			if f.Repeatable && len(vals) > 1 {
				name = f.Name + "[]"
			}
			for _, v := range vals {
				q.Add(name, v)
			}
		}
	}

	if len(q) == 0 {
		return rawURL
	}
	sep := "?"
	if strings.Contains(rawURL, "?") {
		sep = "&"
	}
	return rawURL + sep + q.Encode()
}

// buildBody builds the request body for a write command. Sources, in increasing
// precedence:
//
//  1. --file <path> (or - for stdin) when this is a mutation command; the file
//     must contain a JSON object and seeds the mutation payload. For other
//     commands, --file remains the complete request body.
//  2. declared non-path positional args (arg name -> value) whose location
//     resolves to "body" — e.g. webhook.create `url` -> {"url":"…"},
//     workspace.project-create `name` -> {"name":"…"}.
//  3. --set k=v pairs, merged last so repeated --set values win per key.
//
// A POST-bound, declared file-typed arg is special-cased FIRST, regardless of
// route: it ships as multipart/form-data with the file under the "file" form
// field, not as JSON —
// and as a streaming io.Reader (returned in stream, with body nil) so a large
// upload is neither buffered whole in memory nor killed by the 30s wall-clock.
// Reads return nil; a write with no body source sends an empty JSON object so a
// POST/PUT that expects JSON does not choke on an empty body.
func buildBody(cmd manifest.Command, flags map[string][]string, args map[string]string) (body []byte, stream io.Reader, contentType string, err error) {
	return buildBodyWithStdinOwnership(cmd, flags, args, true)
}

// buildBodyWithStdinOwnership keeps process-stdin policy at the existing
// human/headless dispatch seam. Direct CLI commands own stdin, so `--file -`
// may consume it; a redirected stdin they do NOT consume is reported by
// unusedStdinNotice and never refused here (S2 #20 — see that function for the
// contract and what it replaced). Headless dispatchers (MCP stdio and HTTP) do
// not own process stdin: it may be a protocol transport, so they neither
// inspect nor consume it, and `--file -` is refused outright.
//
// The assembled body then passes checkParkPayloadCeiling before it is handed
// back — see park_ceiling.go for why that guard is a wrapper and not another
// branch inside the assembly below.
func buildBodyWithStdinOwnership(cmd manifest.Command, flags map[string][]string, args map[string]string, ownsProcessStdin bool) (body []byte, stream io.Reader, contentType string, err error) {
	body, stream, contentType, err = assembleBody(cmd, flags, args, ownsProcessStdin)
	if err != nil {
		return nil, nil, "", err
	}
	if err := checkParkPayloadCeiling(cmd, body); err != nil {
		return nil, nil, "", err
	}
	return body, stream, contentType, nil
}

// assembleBody is the body assembly itself: --file/stdin, declared body args,
// --set merges and the mutation wrapper. It has several return sites, which is
// exactly why the ceiling check sits in the wrapper above rather than being
// repeated at each of them.
func assembleBody(cmd manifest.Command, flags map[string][]string, args map[string]string, ownsProcessStdin bool) (body []byte, stream io.Reader, contentType string, err error) {
	if !cmd.Writes {
		return nil, nil, "", nil
	}

	// Media upload (or any POST command with a declared file-typed arg):
	// multipart, streamed via io.Pipe so it rides doRequestStream's transfer
	// client.
	if path, ok := mediaUploadFileArg(cmd, args); ok {
		r, ct, err := buildMultipartFile(path)
		return nil, r, ct, err
	}

	// For ordinary writes, --file is the whole request body. Mutation commands
	// instead treat it as the document object that declared args and --set merge
	// into before the mutation wrapper is applied.
	//
	// An unused redirected stdin no longer aborts anything here — the notice is
	// unusedStdinNotice's job and rides out on manifestRequest.warnings. See
	// that function for the contract and why the refusal was the wrong shape.
	var fileObj map[string]any
	if files, ok := flags["file"]; ok && len(files) > 0 {
		path := files[len(files)-1]
		if path == "-" && !ownsProcessStdin {
			return nil, nil, "", fmt.Errorf("--file - is unavailable in headless dispatch")
		}
		var raw []byte
		if path == "-" {
			raw, err = io.ReadAll(os.Stdin)
		} else {
			raw, err = os.ReadFile(path)
		}
		if err != nil {
			return nil, nil, "", fmt.Errorf("read --file %q: %w", path, err)
		}
		// A plain (non-mutation) write with no body flags to merge ships the file
		// verbatim. But when the command has body-membership flags set (e.g.
		// bulldocs.patch --if-rev), the file is the base object those flags merge
		// into — parse it so the guard joins the payload instead of being dropped.
		//
		// A declared BODY-location arg that the caller actually supplied is the
		// third reason to parse rather than ship verbatim. `bp bulldocs publish
		// <slug> --file paper.json` posts to /v1/plugins/bulldocs/papers, whose
		// path carries no :slug, so `slug` is a BODY arg — and shipping the file
		// verbatim dropped it on the floor. The server then read the slug out of
		// the file alone: a file with no slug answered "slug plus either blocks
		// (list), body_html (string), or bpml (string) are required" on a command
		// that had just been GIVEN one, and a file carrying a DIFFERENT slug
		// published the paper under the file's slug with a receipt that never
		// named it (BP-ONB-17). Parsing here routes the arg through the
		// body-arg seeding loop below, where the user-given value lands.
		if cmd.MutationOp == "" && !commandHasSetBodyFlags(cmd, flags) && !commandHasSuppliedBodyArgs(cmd, args) {
			// Verbatim, but still JSON: it ships as application/json, so a file
			// that does not parse is refused HERE, naming the file and the parse
			// error. Shipping it earned only the server's "invalid request body …
			// check Content-Type", which names neither (task-224f60146d9ff2a7).
			var probe any
			if err := json.Unmarshal(raw, &probe); err != nil {
				return nil, nil, "", fmt.Errorf("read --file %q: --file body is not valid JSON: %w", path, err)
			}
			return raw, nil, "application/json", nil
		}
		bodyKind := "mutation body"
		if cmd.MutationOp == "" {
			bodyKind = "--file body"
		}
		if err := json.Unmarshal(raw, &fileObj); err != nil {
			return nil, nil, "", fmt.Errorf("read --file %q: %s must be a JSON object: %w", path, bodyKind, err)
		}
		if fileObj == nil {
			return nil, nil, "", fmt.Errorf("read --file %q: %s must be a JSON object", path, bodyKind)
		}
	}

	// Seed the body object from declared body-location args, then merge --set.
	//
	// The --file object is the base ONLY where --set itself merges flat. A
	// SetKey command nests its fields one level down (doc.patch: {patch: {id,
	// type, set: {…}}}), and a --file object dropped at THIS level would land
	// its fields as SIBLINGS of `set` inside the mutation wrapper — a body the
	// writer does not read as field changes, with `set` left empty. See the
	// setTarget assignment below, where a SetKey command's file object goes
	// instead, and TestSetKeyFileBodyLandsUnderSetKey which pins both halves.
	obj := map[string]any{}
	if cmd.SetKey == "" && fileObj != nil {
		obj = fileObj
	}
	for _, a := range cmd.Args {
		if cmd.ArgLocation(a) != "body" {
			continue
		}
		if v, ok := args[a.Name]; ok && v != "" {
			// The typed arg wins over the same key in --file. That precedence is
			// not new — TestBuildBodyDocCreateFileMergeAndDryRun has pinned it
			// for `doc create <type>` since the flag was built (a file saying
			// "type":"wrong" loses to the positional). What was missing is that
			// the file-verbatim shortcut above returned before this loop ever
			// ran, so on `bulldocs publish` the typed value did not merely lose
			// a tie — it never reached the wire at all. The honesty half is the
			// RECEIPT: renderMinimal names the slug the write landed on, so a
			// file-vs-argument disagreement is visible in the output rather than
			// settled in silence.
			obj[a.Name] = v
		}
	}
	for _, f := range cmd.Flags {
		if !commandFlagBelongsInBody(cmd, f.Name) {
			continue
		}
		if values := flags[f.Name]; len(values) > 0 {
			// stampBodyKey is bodyFlagKey for every command but task.stamp,
			// whose `criterion-text` needs the snake_case spelling the server
			// reads. Routed through one helper so the exception cannot be
			// applied in one call site and forgotten in another.
			key := stampBodyKey2(cmd, f.Name)
			if f.Repeatable {
				// A REPEATABLE body flag is a list, so it ships as a JSON array —
				// EVEN AT LENGTH ONE. Last-wins here would send `"files": "a"` for
				// a single `--files a`, and a server that types the field as a list
				// refuses a bare string; the caller would then see a flag that works
				// at two paths and 400s at one. The whole slice is copied so the
				// body cannot alias the parsed flag map.
				obj[key] = append([]string{}, values...)
				continue
			}
			obj[key] = values[len(values)-1]
		}
	}
	// --set fields target: nested under SetKey (e.g. patch's `set`) or, by
	// default, merged flat into the body object.
	setTarget := obj
	if cmd.SetKey != "" {
		setTarget = map[string]any{}
		if fileObj != nil {
			// --file on a SetKey command IS the set payload: the whole point of
			// the flag is a body too large for a command line, and on a patch
			// that body is the fields to change. --set keys merge on top of it.
			setTarget = fileObj
		}
	}
	// Keys a `--set key:=null` retired: on a patch they ride the mutation's
	// `unset` list instead of storing a null (see below).
	var unsetKeys []string
	if sets, ok := flags["set"]; ok && len(sets) > 0 {
		for _, kv := range sets {
			// key:=raw-json sends a TYPED value (httpie convention): the
			// server's patch path merges verbatim with no coercion, so
			// `--set priority=3` stores the STRING "3" (task validators
			// 422 it; untyped schemas silently flip the JSONB type).
			// `--set priority:=3` sends the number; arrays/objects/bools/
			// null ride the same way. Plain key=value stays a string —
			// type is the caller's explicit choice, never sniffed from the
			// value (a title that LOOKS numeric must stay a string).
			if eq := strings.Index(kv, ":="); eq >= 0 && !strings.Contains(kv[:eq], "=") {
				key := kv[:eq]
				if err := checkSetKeyEmpty(kv, key); err != nil {
					return nil, nil, "", err
				}
				var typed any
				if err := json.Unmarshal([]byte(kv[eq+2:]), &typed); err != nil {
					return nil, nil, "", fmt.Errorf("invalid --set %q: %q is not valid JSON (key:=value sends raw JSON; use key=value for strings)", kv, kv[eq+2:])
				}
				// `--set key:=null` on a patch DELETES the key. Storing a
				// literal null instead left junk keys unremovable through the
				// CLI: the patch op merges `set` into content, so a null value
				// is a present key holding null and there is no other delete
				// verb. The mutate patch op's own `unset` list is the delete
				// (Map.drop in Mutations.apply_one/3), so route it there.
				//
				// The nesting refusal below is deliberately NOT applied to this
				// branch: naming a key that already exists literally — such as
				// the "content.description" a pre-fix dotted patch created — is
				// the ONLY way its author can remove it. Refusing the dot here
				// would seal the junk in.
				if typed == nil && setSupportsUnset(cmd) {
					unsetKeys = append(unsetKeys, key)
					continue
				}
				if err := checkSetKeyIndexing(kv, key); err != nil {
					return nil, nil, "", err
				}
				if err := checkSetKeyNesting(kv, key); err != nil {
					return nil, nil, "", err
				}
				if err := checkSetIDKeyRouting(cmd, kv, key); err != nil {
					return nil, nil, "", err
				}
				// `--set 'content:={…}'` on a patch double-nests to
				// content.content. The server only WARNS (Warnings advisory,
				// mutations.ex warn_on_nested_content/1) and still returns a
				// rev, so the no-op reads as success. Refuse it here with the
				// same hint the dotted spelling gets — one mistake, one
				// answer. Map values only, matching the server's own guard: a
				// scalar field legitimately named `content` is not this shape.
				if _, isMap := typed.(map[string]any); isMap && key == "content" && cmd.SetKey != "" {
					return nil, nil, "", setNestingError(kv, key, "blocks:=[…]")
				}
				setTarget[key] = typed
				continue
			}
			eq := strings.IndexByte(kv, '=')
			if eq < 0 {
				return nil, nil, "", fmt.Errorf("invalid --set %q (want key=value, or key:=json for typed values)", kv)
			}
			key := kv[:eq]
			if err := checkSetKeyEmpty(kv, key); err != nil {
				return nil, nil, "", err
			}
			if err := checkSetKeyIndexing(kv, key); err != nil {
				return nil, nil, "", err
			}
			if err := checkSetKeyNesting(kv, key); err != nil {
				return nil, nil, "", err
			}
			if err := checkSetIDKeyRouting(cmd, kv, key); err != nil {
				return nil, nil, "", err
			}
			setTarget[key] = kv[eq+1:]
		}
	}
	if cmd.SetKey != "" {
		obj[cmd.SetKey] = setTarget
	}
	if len(unsetKeys) > 0 {
		obj["unset"] = unsetKeys
	}

	// BEFORE ADDING A GUARD HERE, READ internal/cli/set_key_nesting_test.go.
	// Three of its cases pin a ruling that exists nowhere else in the repo, one
	// stating it in a comment verbatim: "the CORRECT spelling still lands — the
	// refusal is not a wall." A bare `--set description=NEW` patch on a type:task
	// document is a SUPPORTED operation. The author who built the dotted-key
	// nesting refusal above deliberately fenced it that way, and those tests are
	// the only record of that decision.
	//
	// It has already killed one approved design. A task's `brief` mirrors its
	// `description`, and a client-side guard refusing a description-only task
	// patch was built here to stop the two drifting apart — it worked, and it red
	// those three contracts. The reason is structural rather than incidental:
	// buildBody holds only the patch, never the current document, so client-side
	// the only moves are to refuse the edit or to clobber the brief's other
	// blocks. Neither is acceptable, and no amount of care with the message
	// changes that.
	//
	// The mirror is kept in step SERVER-side instead, at the writer chokepoint
	// that does hold the document: Barkpark.Tasks.BriefMirror
	// (api/lib/barkpark/tasks/brief_mirror.ex, @canonical
	// capability:task-brief-mirror-resync), wired into create_document/4 and
	// upsert_document/4. That also covers the MCP bridge, LiveView and raw HTTP,
	// which a CLI guard never could.
	//
	// A mutation command (doc publish/unpublish/delete) wraps its body-arg object
	// into the mutate batch shape: {mutations: [{<op>: {type, id, …}}]}.
	if cmd.MutationOp != "" {
		wrapped := map[string]any{
			"mutations": []any{map[string]any{cmd.MutationOp: obj}},
		}
		raw, _ := json.Marshal(wrapped)
		return raw, nil, "application/json", nil
	}

	if len(obj) == 0 {
		// A write with no body source: send an empty JSON object so a POST/PUT
		// that expects JSON does not choke on an empty body.
		return []byte("{}"), nil, "application/json", nil
	}
	raw, _ := json.Marshal(obj)
	return raw, nil, "application/json", nil
}

// setNestingError is the ONE refusal both spellings of the content-nesting
// mistake get: `--set 'content:={…}'` and `--set 'content.description=…'` are
// the same error typed two ways, so they must read the same way. The message
// names the mechanism (--set fields are merged INTO content, nothing nests) and
// then spells the bare inner field the caller wanted. `example` is that
// spelling.
func setNestingError(kv, key, example string) error {
	return fmt.Errorf("invalid --set %q: --set fields are merged INTO the document's content, "+
		"so %q does not nest — it lands a literal key. Set the inner field directly, "+
		"e.g. --set '%s' (use --file to send a body verbatim if you really meant a literal key)",
		kv, key, example)
}

// checkSetKeyEmpty refuses a --set whose key is empty or blank: `--set =x`,
// `--set ' =x'`, `--set :=1`.
//
// Stranger walk (2026-09-30): `bp doc create post --set =x` exited 0 and
// stored a content key named "" holding "x" — a field no schema declares, no
// Studio form shows and no `--set` can name again. A blank key is always a
// typo (a lost shell variable, `--set $FIELD=x` with FIELD unset), never a
// field, so it is a usage error.
func checkSetKeyEmpty(kv, key string) error {
	if strings.TrimSpace(key) != "" {
		return nil
	}
	return fmt.Errorf("invalid --set %q: the field name before the = is empty (want key=value, or key:=json for typed values)", kv)
}

// checkSetKeyIndexing refuses a --set key carrying a bracket segment —
// `acceptance_criteria[5]`, `blocks[0].text`, anything shaped `name[…]`.
//
// task ve-bl-stamp-flatkey-bug: a row once carried two top-level content keys
// literally named `acceptance_criteria[5].evidence` and
// `acceptance_criteria[5].met` while the real acceptance_criteria array was
// untouched. The merge at every write path is SHALLOW
// (Barkpark.Content.Mutations.apply_one/3), so a bracket is never an index into
// a stored list any more than a dot is a path: `--set
// 'acceptance_criteria[5]:={…}'` stored the bracketed STRING as a key, returned
// a rev and exited 0. The evidence landed where no reader looks and the
// criterion stayed unmet — a success-shaped write with the canonical array
// unchanged.
//
// The dotted-key refusal below did not catch it; worse, its hint SPELLED it.
// Given `acceptance_criteria[5].evidence` it took the head up to the first dot
// and advised `--set 'acceptance_criteria[5]:={…}'` — the one spelling that
// lands the residue. So this check runs FIRST, and a bracketed key never
// reaches that hint.
//
// The `key:=null` unset branch is deliberately upstream of this call: naming a
// bracketed key literally is the only way its author can delete residue an
// older CLI stored, exactly as for a dotted one.
func checkSetKeyIndexing(kv, key string) error {
	open := strings.IndexByte(key, '[')
	if open < 0 && !strings.ContainsRune(key, ']') {
		return nil
	}
	head := key
	if open > 0 {
		head = key[:open]
	}
	hint := "set the WHOLE field, e.g. --set '" + head + ":=[…]' with the full list"
	if head == "acceptance_criteria" {
		hint = "stamp the criterion through its own verb — `bp task stamp <id> <worker> <epoch> " +
			"--criterion N --criterion-text-file crit.txt --met --evidence '…'` — which updates the array element"
	}
	return fmt.Errorf("invalid --set %q: --set fields are merged INTO the document's content by a SHALLOW merge, "+
		"so %q is not an index into a stored list — it lands a literal key of that name beside the real %q, "+
		"and the write still returns a rev. %s (use --file to send a body verbatim, or `--set '%s:=null'` on a patch "+
		"to DELETE a literal key an older client stored)",
		kv, key, head, hint, key)
}

// checkSetKeyNesting refuses a --set key containing a dot. The merge is SHALLOW
// at every write path, so `--set content.description=x` stored a key literally
// named "content.description" beside the real `description` and still returned
// a rev — every success signal a caller checks (rev, exit 0, a clean publish,
// a moved updated_at) said the write landed while the field never changed. A
// dot is never a path here, so the honest answer is a refusal, not a silent
// literal. The ONE exception lives at the call site: `key:=null` on a patch is
// a deletion, and a junk key already stored under a dotted name can only be
// named to remove it.
func checkSetKeyNesting(kv, key string) error {
	if !strings.Contains(key, ".") {
		return nil
	}
	// `content.<field>` is the exact double-nest mistake, one spelling further
	// on: the read path prints these fields under a `content` object, so the
	// caller writes back the path they just read. Point at the bare field.
	if inner := strings.TrimPrefix(key, "content."); inner != key && inner != "" && !strings.Contains(inner, ".") {
		return setNestingError(kv, key, inner+"=…")
	}
	head := key[:strings.Index(key, ".")]
	return setNestingError(kv, key, head+":={…}")
}

// ── `--set id=…` is never the document id (task-a1c40938ef1e94cc) ──────────
//
// `bp doc create task --set id=my-chosen-id` exited 0 and put the document at a
// GENERATED address (`task-e9e41ef2841a0f51`). The id the caller named was not
// applied: on the create family the server reads the address from `_id` (or
// `doc_id`) INSIDE the payload —
//
//	api/lib/barkpark/content/mutations.ex apply_one/3:
//	  id = attrs["_id"] || attrs["doc_id"]
//
// — and a bare `id` is not in `Writer.@reserved_in`, so `from_envelope/1` folds
// it into `content` as an ordinary field. The write therefore reports success
// twice over (exit 0, a rev, a content field that reads back) while the row
// lives somewhere the caller cannot name, and the caller's own follow-up
// `bp doc get <type> my-chosen-id` answers a misleading `not_found`.
//
// A patch has the same trap one door along: it addresses the document by its
// positional `<id>` argument, and `--set` fields ride the mutate op's `set`,
// which is shallow-merged into content — so `--set id=…` there is a content
// field too, never the address, and `--set _id=…` is junk for the same reason.
//
// The escape hatch for a document type that really does own a scalar content
// field named `id` is `--file`, which sends the body verbatim; and a junk `id`
// key an unpatched bp already stored is removable with `--set id:=null` on a
// patch, which routes to `unset` BEFORE this guard runs (see the call site).
const setIDKeyMechanism = "is not the document id"

// setCreateFamilyOps are the mutation ops whose payload carries its own address
// under `_id`. Kept as a set rather than `!= "patch"` so a future op that
// addresses differently does not inherit the create hint by default.
var setCreateFamilyOps = map[string]bool{
	"create": true, "createOrReplace": true, "createIfNotExists": true, "replace": true,
}

// fileBodyAside is the "or --file to send a body verbatim" escape hatch these
// refusals offer, DERIVED from the manifest rather than asserted.
//
// It exists because the refusal below hardcoded that aside on BOTH arms, and
// the `patch` arm's command declares `[set]` only: `bp doc patch` names no
// `file` flag, so splitArgs rejects `--file` outright (exit 2). The refusal was
// therefore answering a wrong --set key with a flag the very next invocation
// would refuse — the same lying-surface class the W4 help fix removed from
// usage.go (writeBodyHint derives its hint from cmd.Flags for exactly this
// reason), surviving in a surface that fix did not reach. See also
// commandHasFileFlag's own doc comment: "help text and guard messages must
// never mention --file for a command whose parser rejects it."
//
// Empty string when the command declares no file flag, so the sentence closes
// cleanly without it.
func fileBodyAside(cmd manifest.Command, key string) string {
	if !commandHasFileFlag(cmd) {
		return ""
	}
	return fmt.Sprintf(" (or --file to send a body verbatim if you really meant a content field named %q)", key)
}

// checkSetIDKeyRouting refuses a `--set` key the write will never route to the
// document id. Scoped to mutation commands: only they have an address to miss.
func checkSetIDKeyRouting(cmd manifest.Command, kv, key string) error {
	switch {
	case setCreateFamilyOps[cmd.MutationOp] && key == "id":
		return fmt.Errorf("invalid --set %q: %q %s here — `bp %s %s` keys the document as `_id` inside the payload, "+
			"and a bare `id` is merged INTO content as an ordinary field while the row gets a GENERATED id. "+
			"Use --set '_id=…' to choose the address%s",
			kv, key, setIDKeyMechanism, cmd.Noun, cmd.Verb, fileBodyAside(cmd, key))
	case cmd.MutationOp == "patch" && (key == "id" || key == "_id"):
		return fmt.Errorf("invalid --set %q: %q %s here — `bp %s %s <type> <id>` addresses the document by its `<id>` argument, "+
			"and --set fields are merged INTO content, so %q would land as an ordinary content field and move nothing. "+
			"Drop it%s; "+
			"`--set %s:=null` deletes such a key if an older bp already stored one",
			kv, key, setIDKeyMechanism, cmd.Noun, cmd.Verb, key, fileBodyAside(cmd, key), key)
	}
	return nil
}

// setSupportsUnset reports whether this command's wire shape has a place to put
// a deletion. Only the mutate `patch` op does: its body carries an `unset` list
// the server drops from content. A create/replace body has no such slot, and
// there a `--set field:=null` is a legitimate null-valued field on a new
// document — so it keeps riding as a null.
func setSupportsUnset(cmd manifest.Command) bool {
	return cmd.MutationOp == "patch" && cmd.SetKey != ""
}

// commandFlagBelongsInBody reports whether a command-local flag rides in the
// JSON request body instead of the query string. The rule is MANIFEST-DRIVEN,
// not a table of command ids:
//
//   - A BATCH write command's payload IS a JSON body (the `ops` array), so its
//     scalar control flags belong at the body head. bulldocs.patch's `--if-rev`
//     optimistic-concurrency guard is the motivating case: the server reads
//     `Map.get(params, "ifRev")`, so a `?if-rev=1` query param never matched and
//     the guard was a silent no-op (a stale patch overwrote a newer paper
//     instead of 412). Routed through the body (as camelCase `ifRev`, see
//     bodyFlagKey) the guard fires. Client-consumed flags (`file` carries the
//     payload via the --file path; `set`/`quiet`/`all` are consumed by the CLI
//     itself) are excluded — this MUST mirror applyQuery's clientOnly set, or a
//     batch write's own control flag (e.g. `doc mutate --quiet`) would both skip
//     the query string AND leak into the wire body.
//   - cycle.open predates the batch rule: it is a non-batch write whose *_json
//     contract flags ride the body by id. Retained verbatim.
func commandFlagBelongsInBody(cmd manifest.Command, name string) bool {
	// clientConsumed mirrors applyQuery's clientOnly set: these flags never ride
	// the wire (as query OR body) — the CLI consumes them locally.
	switch name {
	case "file", "set", "quiet", "all":
		return false
	}
	if cmd.Writes && cmd.Batch {
		return true
	}
	if cmd.ID == "cycle.open" {
		switch name {
		case "experiment_contract_json", "correction_of_json", "correction_of_digest", "release_gate_receipt_json":
			return true
		}
	}
	// task.stamp's PROSE rides the body, because in the query string it rides the
	// REQUEST LINE — and that is where the wall is.
	//
	// MEASURED, not assumed (task-b71ece4e1a8d1f6d): a stamp whose encoded URI
	// reaches 9,933 bytes is refused, deterministically, 3/3, as
	// `stream error: … INTERNAL_ERROR; received from peer`. 9,913 bytes lands.
	// The refusal names no field, no bound and no unit, is indistinguishable
	// from a network blip, and is DETERMINISTIC WHILE LOOKING TRANSIENT — so the
	// response it invites is retry, and the conclusion after two retries is "the
	// ledger is unreliable tonight".
	//
	// WHY THIS IS THE FIX RATHER THAN A LIMIT CHECK: a server cannot describe a
	// request it never finished parsing. No validation message is reachable from
	// a request line the peer rejected, so the only repair that can produce a
	// good error is to stop putting prose there. `close` already posts its
	// reason in the body and has no such wall (URI 69 bytes against a 9,812-byte
	// reason); this puts stamp on the same footing.
	//
	// THE SERVER ALREADY ACCEPTS BOTH, so this needs no coordinated deploy:
	// Phoenix merges query and body into conn.params, and TasksController.stamp/2
	// reads Map.get(params, "evidence") / "note" off that merge. An OLD bp keeps
	// working against a NEW server and vice versa. The query path is retained for
	// compatibility, NOT because it is correct.
	//
	// `criterion-text` RIDES THE BODY TOO, under the snake_case key the server
	// reads. The generic bodyFlagKey would camelCase it to "criterionText", which
	// TasksController reads as NO key at all - so stampBodyKey maps it to
	// "criterion_text", one of the two spellings stamp_criterion_text/1 accepts
	// (`Map.get(params, "criterion_text") || Map.get(params, "criterion-text")`).
	//
	// It matters because it is the OFF-BY-ONE GUARD: a --met carrying no
	// criterion-text is refused 409 criterion_text_required. So a silent key
	// rename here fails CLOSED rather than flipping a neighbouring criterion -
	// but it would still be a refusal nobody could diagnose, which is why the
	// key is pinned by a test rather than trusted.
	if cmd.ID == "task.stamp" {
		switch name {
		// `amended-criterion` is criterion wording too — the --amend
		// replacement (task-f65368969b1a2471) — and rides the body under the
		// snake_case key for the same reason criterion-text does.
		case "evidence", "note", "criterion-text", "amended-criterion":
			return true
		}
	}
	// task.landed's `--files` MANIFEST rides the body, and it is the one flag on
	// this command that MUST: it is a LIST, and the query string has no honest
	// spelling for one here.
	//
	// The query-string form would be `files[]=a&files[]=b` — the bracket shape
	// applyQuery gives a repeated flag, and the shape the server's own refusal
	// sentence offers as an alternative. It breaks in the ONE-path case, which is
	// the common case: a single occurrence keeps the plain `files=a` spelling,
	// Plug decodes that to the STRING "a", and Landed.check_files/1 refuses a
	// non-list outright — so `--files x` would 400 while `--files x --files y`
	// worked, an arity-dependent failure no caller could guess. Riding the body
	// as a JSON array (buildBody emits the whole []string for a repeatable body
	// flag) makes one path and forty the same shape.
	//
	// And it keeps a 40-path manifest off the REQUEST LINE, which is where the
	// measured wall is (see the task.stamp note above: ~9.9KB of encoded URI is
	// refused as an unattributable stream error). 40 paths is the server's own
	// verbatim limit, so the largest legal manifest is the one that would have
	// come closest to it.
	if cmd.ID == "task.landed" && name == "files" {
		return true
	}
	return false
}

// commandHasSetBodyFlags reports whether the caller actually set any body-membership
// flag on cmd. When true, a --file payload for a non-mutation write must be parsed
// and merged (so e.g. bulldocs.patch's --if-rev joins the ops object at the body
// head) rather than shipped verbatim.
// commandHasSuppliedBodyArgs reports whether the caller supplied a value for any
// declared arg that lands in the request BODY. Such an arg has to be merged into
// a --file payload rather than dropped, so its presence disqualifies the
// ship-the-file-verbatim shortcut in buildBodyWithStdinOwnership. Args that ride
// the path or the query string are already on the wire and do not count.
func commandHasSuppliedBodyArgs(cmd manifest.Command, args map[string]string) bool {
	for _, a := range cmd.Args {
		if cmd.ArgLocation(a) != "body" {
			continue
		}
		if v, ok := args[a.Name]; ok && v != "" {
			return true
		}
	}
	return false
}

func commandHasSetBodyFlags(cmd manifest.Command, flags map[string][]string) bool {
	for _, f := range cmd.Flags {
		if commandFlagBelongsInBody(cmd, f.Name) && len(flags[f.Name]) > 0 {
			return true
		}
	}
	return false
}

// bodyFlagKey maps a hyphenated CLI flag name to the camelCase JSON key the API
// reads for it (`if-rev` → `ifRev`). Names without a hyphen — cycle.open's
// snake_case *_json contract flags, single-word flags — pass through unchanged,
// so the server-side spelling is preserved exactly.
// stampBodyKey is bodyFlagKey for task.stamp, where one flag needs a spelling
// the generic camelCase rule would destroy. `criterion-text` must arrive as
// "criterion_text": the server reads that or the hyphenated form, never
// "criterionText". Kept as a named seam rather than an if buried inside
// bodyFlagKey so the exception is visible from either function.
func stampBodyKey(name string) string {
	switch name {
	case "criterion-text":
		return "criterion_text"
	case "amended-criterion":
		// Params.stamp_amended_criterion/1 reads "amended_criterion" or
		// "amended-criterion"; the camelCase "amendedCriterion" is NO key.
		return "amended_criterion"
	}
	return bodyFlagKey(name)
}

// stampBodyKey2 applies that exception ONLY to task.stamp. Every other command
// keeps the generic camelCase rule, so this cannot silently change a body key
// on some unrelated verb that happens to declare a hyphenated flag.
func stampBodyKey2(cmd manifest.Command, name string) string {
	if cmd.ID == "task.stamp" {
		return stampBodyKey(name)
	}
	return bodyFlagKey(name)
}

func bodyFlagKey(name string) string {
	if !strings.Contains(name, "-") {
		return name
	}
	parts := strings.Split(name, "-")
	var b strings.Builder
	b.WriteString(parts[0])
	for _, p := range parts[1:] {
		if p == "" {
			continue
		}
		b.WriteString(strings.ToUpper(p[:1]))
		b.WriteString(p[1:])
	}
	return b.String()
}

// unusedStdinNotice returns the ONE stderr line to print when this invocation
// was handed a redirected stdin it will not read, or "" when there is nothing
// to say. It never reads, never blocks and never fails the command.
//
// THE CONTRACT, stated because it REPLACES a refusal (Gyldendal finding #20,
// "knekker enhver while-read-lokke"): bp does not abort because of a stdin it
// does not consume. It says so, on stderr, naming what WOULD have consumed it,
// and proceeds. The old shape returned exit 2 from buildBody, which is the
// worst of both worlds — inside `while read -r id; do bp doc patch task "$id"
// --set …; done < ids.txt` the loop and bp share fd 0, so every iteration
// aborted while the reads around them succeeded and the run looked healthy.
// A refusal is only justified when proceeding would LOSE the piped data; here
// the command was never going to read stdin under any flag combination it was
// given, so nothing is lost by proceeding and everything is lost by stopping.
// The notice keeps the honesty the refusal was buying: the pipe is ignored and
// the user is told, in the same breath as the flag that would change that.
//
// Silence (not a notice) is correct in four cases:
//   - a read: no body, so stdin was never a candidate;
//   - `--file -`: stdin IS the body, exactly as asked;
//   - a multipart upload with a file-typed ARG: the payload is that file;
//   - a write with NEITHER a file flag NOR a mutation_op (task close, task
//     next, webhook create, most cloud verbs — 59 of the 72 write commands in
//     the served manifest): there is no flag that could ever route stdin into
//     it, so naming one would be a lie and warning on every `while read`
//     iteration would be noise about a non-choice.
func unusedStdinNotice(cmd manifest.Command, flags map[string][]string, args map[string]string) string {
	if !cmd.Writes {
		return ""
	}
	if _, ok := mediaUploadFileArg(cmd, args); ok {
		return ""
	}
	if !stdinHasRedirectedInput() {
		return ""
	}
	if files, ok := flags["file"]; ok && len(files) > 0 {
		path := files[len(files)-1]
		if path == "-" {
			return ""
		}
		return fmt.Sprintf("piped stdin is unused: --file %s is the body for this %s %s. Pass --file - to read the body from stdin instead.", path, cmd.Noun, cmd.Verb)
	}
	// Recommend --file - only where the manifest actually declares the flag —
	// `doc patch` declares [set] only, and telling its user to pass a flag the
	// parser rejects with exit 2 is worse than no hint.
	if commandHasFileFlag(cmd) {
		return fmt.Sprintf("piped stdin is unused by %s %s. Pass --file - to send it as the request body.", cmd.Noun, cmd.Verb)
	}
	if cmd.MutationOp != "" {
		return fmt.Sprintf("piped stdin is unused: %s %s does not accept --file, so its body comes from its arguments and --set only.", cmd.Noun, cmd.Verb)
	}
	return ""
}

// commandHasFileFlag reports whether cmd's manifest declares the --file body
// flag (by name or file type — the same dual test applyQuery uses to keep the
// flag client-side). The manifest is authoritative: help text and guard
// messages must never mention --file for a command whose parser rejects it.
func commandHasFileFlag(cmd manifest.Command) bool {
	for _, f := range cmd.Flags {
		if f.Name == "file" || f.Type == "file" {
			return true
		}
	}
	return false
}

// stdinHasRedirectedInput reports whether redirected (non-terminal) stdin
// currently carries bytes that a write would silently discard. Redirection
// alone is not enough: CI `run:` steps, cron, and Makefile pipelines routinely
// hand the process an EMPTY pipe, and a guard against swallowing data must not
// hard-error when there is no data. It deliberately never reads — --file -
// remains the sole stdin consumer — and never blocks: the byte count comes
// from a non-blocking readiness probe (see stdinPendingBytes), so an
// open-but-empty pipe with a live writer proceeds without the warning rather
// than hanging. Regular-file redirects are sized via Stat. When the probe
// cannot answer (exotic file types, or platforms without one), it falls back
// to the historical conservative answer: redirected means guarded.
func stdinHasRedirectedInput() bool {
	info, err := os.Stdin.Stat()
	if err != nil {
		return false
	}
	if info.Mode()&os.ModeCharDevice != 0 {
		return false
	}
	if info.Mode().IsRegular() {
		// SIZE is not BYTES REMAINING: a `while read ... done < file` loop
		// shares this fd's offset with the shell's own `read` builtin (both
		// inherited it from the same open file description), so by the time
		// bp runs mid-loop the file has already been partially or fully
		// consumed. info.Size() reports the file's total length regardless of
		// offset, so a fully-drained regular-file redirect (0 bytes left to
		// read) still measured as "has data" and tripped this guard on every
		// iteration — the offset-blind half of the Gyldendal while-read
		// finding (gfr-w1-stdin-guard-altitude). Compare size against the
		// CURRENT offset instead. A Seek failure (a regular file that somehow
		// can't report position) falls back to the historical size-only
		// answer rather than silently disabling the guard.
		if pos, err := os.Stdin.Seek(0, io.SeekCurrent); err == nil {
			return info.Size() > pos
		}
		return info.Size() > 0
	}
	n, ok := stdinPendingBytes(os.Stdin)
	if !ok {
		return true
	}
	return n > 0
}

// mediaUploadFileArg returns the bound file path when cmd has a POST-bound,
// file-typed DECLARED ARG — the signal that the payload must be sent as
// multipart/form-data rather than JSON. This used to also require the route's
// path_template to contain the substring "/media", which stood in for "this
// command uploads a file" instead of reading the manifest's own declaration
// of that fact. A plugin's own ingest route (e.g. a sheets or bulldocs import
// endpoint spelled without "/media" anywhere) has a legitimate file-typed arg
// too, and fell through to the JSON path: the file's PATH STRING got shipped
// as a JSON value ({"file":"/abs/path"}) instead of the file's BYTES as a
// multipart part, and the server answered "multipart field \"file\" is
// required". The manifest's own `type: "file"` on a declared ARG (as opposed
// to a `--file` FLAG — see commandHasFileFlag — which reads a local JSON
// payload off disk and is not this at all) is the authoritative signal by
// itself; the route text was never load-bearing beyond restating what the one
// existing holder (media.upload) already declares structurally.
func mediaUploadFileArg(cmd manifest.Command, args map[string]string) (string, bool) {
	if cmd.HTTP.Method != "POST" {
		return "", false
	}
	for _, a := range cmd.Args {
		if a.Type != "file" {
			continue
		}
		if v, ok := args[a.Name]; ok && v != "" {
			return v, true
		}
	}
	return "", false
}

// buildMultipartFile streams path as a multipart/form-data body under the "file"
// form field (the field name the server's media upload plug expects) via
// io.Pipe, so the file is never buffered whole in memory. It opens+stats the
// file up front (keeping the friendly missing-file error text), then a goroutine
// writes the form part and io.Copies the file into the pipe, calling
// pw.CloseWithError on any failure so the in-flight HTTP request aborts with that
// error. The returned reader is NOT replayable — safe only because
// doRequestStream never retries. The content type carries the generated boundary.
func buildMultipartFile(path string) (io.Reader, string, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, "", fmt.Errorf("read upload file %q: %w", path, err)
	}
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, "", fmt.Errorf("read upload file %q: %w", path, err)
	}
	// os.Open succeeds on a directory; the read only fails inside the pipe
	// goroutine, AFTER the request is in flight — so `bp media upload <dir>`
	// surfaced as `request failed: Post …: multipart write: read <dir>: is a
	// directory` (code request_failed, exit 1) instead of the usage error a bad
	// path gets (stranger walk, 2026-09-30). Refuse it here, before any request.
	if info.IsDir() {
		f.Close()
		return nil, "", fmt.Errorf("read upload file %q: is a directory — pass a file", path)
	}
	// A 0-byte file is never a meaningful upload for either file-argument verb
	// (media upload, sheets import): the server stored a 0-byte "empty.png" as a
	// media asset, listed and pickable in Studio's library, rendering as nothing
	// (stranger walk, 2026-09-30). Refuse it here, before any request.
	if info.Size() == 0 {
		f.Close()
		return nil, "", fmt.Errorf("read upload file %q: the file is empty (0 bytes) — nothing to upload", path)
	}
	pr, pw := io.Pipe()
	mw := multipart.NewWriter(pw)
	go func() {
		defer f.Close()
		fw, err := mw.CreateFormFile("file", filepath.Base(path))
		if err != nil {
			pw.CloseWithError(fmt.Errorf("multipart create: %w", err))
			return
		}
		if _, err := io.Copy(fw, f); err != nil {
			pw.CloseWithError(fmt.Errorf("multipart write: %w", err))
			return
		}
		if err := mw.Close(); err != nil {
			pw.CloseWithError(fmt.Errorf("multipart close: %w", err))
			return
		}
		pw.Close()
	}()
	return pr, mw.FormDataContentType(), nil
}

// checkRedirect and maxRedirects come from internal/httpx, the single owner of
// bp's redirect policy: a WRITE is never followed, a READ is (capped at
// maxRedirects hops). Installed on BOTH generic request clients here — the 30s
// doRequest client and the header-timeout-only transfer client — so no bp call
// path can quietly fall back to Go's default policy, which downgrades a POST to
// a bodyless GET and reported the redirect target's 200 as a successful write.
// See httpx.CheckRedirect for the full reasoning and the reconciliation with the
// five ErrUseLastResponse probe sites elsewhere in internal/.
const maxRedirects = httpx.MaxRedirects

var checkRedirect = httpx.CheckRedirect

// transferResponseHeaderTimeout bounds only the wait for a response's headers on
// the streaming transfer client (media upload, upgrade download) — NOT the
// transfer body's wall-clock. A var, not a const, so tests can shrink it.
var transferResponseHeaderTimeout = 60 * time.Second

// newTransferClient builds an HTTP client with NO absolute Timeout — only
// connection-phase deadlines (dial, TLS handshake, response-header wait). A
// media upload or binary download whose BODY legitimately takes minutes must not
// be killed mid-transfer the way the 30s doRequest client kills any upload
// >30s wall-clock. Mirrors curl/gh/stripe: cap the connection, never the body.
// Reads transferResponseHeaderTimeout at call time so a test's shrunk value
// takes effect.
func newTransferClient() *http.Client {
	return &http.Client{
		CheckRedirect: checkRedirect,
		Transport: &http.Transport{
			Proxy: http.ProxyFromEnvironment,
			DialContext: (&net.Dialer{
				Timeout:   10 * time.Second,
				KeepAlive: 30 * time.Second,
			}).DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: transferResponseHeaderTimeout,
		},
	}
}

// doRequestStream is doRequest for a streaming, non-replayable body (the
// multipart media upload io.Pipe): it takes an io.Reader and drives the
// header-timeout-only transfer client so a large/slow upload is not killed by
// doRequest's 30s wall-clock cap. contentLength >= 0 sets Content-Length; -1
// leaves it unknown (chunked). It performs NO retries — required, since a pipe
// body cannot be replayed.
func doRequestStream(method, rawURL string, headers map[string]string, body io.Reader, contentLength int64) (int, []byte, error) {
	status, respBody, _, err := doRequestStreamCT(method, rawURL, headers, body, contentLength)
	return status, respBody, err
}

// doRequestStreamCT is doRequestStream plus the response Content-Type. The
// header is the ONLY thing that separates a plaintext gateway banner from an
// honest non-JSON payload, and dropping it is why a load-balancer's "upstream
// connect error" at HTTP 200 used to render as the answer at exit 0.
//
// Added ALONGSIDE doRequestStream rather than replacing it so no existing
// caller has to change: the three-value form stays the signature every current
// call site compiles against, and only the manifest dispatch reaches for the
// fourth value.
func doRequestStreamCT(method, rawURL string, headers map[string]string, body io.Reader, contentLength int64) (int, []byte, string, error) {
	req, err := http.NewRequest(method, rawURL, body)
	if err != nil {
		return 0, nil, "", err
	}
	if contentLength >= 0 {
		req.ContentLength = contentLength
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := newTransferClient().Do(req)
	if err != nil {
		return 0, nil, "", err
	}
	defer resp.Body.Close()
	// Record the correlation id the API stamps on every reply, so a refusal
	// whose hand-built body omitted request_id still renders one.
	noteResponseHeader(resp.Header)
	ct := resp.Header.Get("Content-Type")
	respBody, err := readCapped(resp.Body, responseByteCap)
	if err != nil {
		return resp.StatusCode, nil, ct, err
	}
	return resp.StatusCode, respBody, ct, nil
}

// doRequest performs the HTTP call and returns status + body. It is the
// three-value form 30 call sites across seed/migrate/paper/vercel/tinker/
// scaffy/builtins compile against; it discards the Content-Type that
// doRequestCT reads, so none of them had to change when the screen started
// needing the header.
func doRequest(method, rawURL string, headers map[string]string, body []byte) (int, []byte, error) {
	status, respBody, _, err := doRequestCT(method, rawURL, headers, body)
	return status, respBody, err
}

// doRequestCT is doRequest plus the response Content-Type — the discriminator
// screenUnpaginatedRead needs to tell a plaintext gateway banner from an
// honest non-JSON payload like onixedit.export's ONIX 3.0 XML.
//
// It sends through retryingDispatchClient (dispatch_retry.go) rather than a
// bare per-call client, which is the whole of this function's change: a GET or
// HEAD that meets a transient internal_error 500 is now retried on the SAME
// bounded policy the /v1/capabilities fetch has always used — same 3-attempt
// cap, same 250ms/1s backoff, same deadline-budget check, same stderr line per
// retry. That closes the defect: `bp` printed "transient internal_error …
// retrying" for its capabilities call and then hard-failed the actual command
// on the very next 500, because the manifest dispatch shared none of that
// machinery.
//
// A non-GET/HEAD request through here is NOT retried and never was: the
// transport's method gate hands it straight back, so all ~30 non-manifest
// callers of doRequest/doRequestCT keep byte-identical single-shot behaviour.
// The one class of write that DOES get repeated is the task ledger write, and
// it does not come through here at all — it takes sendLedgerWrite, whose retry
// RE-READS the store before every attempt (tasks_write_retry.go). One request,
// one retry policy.
func doRequestCT(method, rawURL string, headers map[string]string, body []byte) (int, []byte, string, error) {
	status, respBody, ct, _, err := doRequestUsing(retryingDispatchClient(), method, rawURL, headers, body)
	return status, respBody, ct, err
}

// doRequestFull is doRequestCT plus the response HEADERS, sent on a SINGLE-SHOT
// client. Only the ledger-write path calls it — for the write itself and for
// the read-backs that confirm whether the write landed — and it reads the
// headers for one field: Retry-After, which a server uses to name its own
// recovery window.
//
// It deliberately does NOT ride retryingDispatchClient. A ledger write already
// carries a retry (sendLedgerWrite), and that one is safe precisely because it
// re-reads the store between attempts; stacking the transport's blind repeat
// underneath it would multiply the attempts and re-send a POST the read-back
// never got to vet. Two retry policies on one request is not twice as robust,
// it is one policy nobody owns.
func doRequestFull(method, rawURL string, headers map[string]string, body []byte) (int, []byte, string, http.Header, error) {
	return doRequestUsing(&http.Client{Timeout: dispatchClientTimeout, CheckRedirect: checkRedirect}, method, rawURL, headers, body)
}

// doRequestUsing is the send both of the above share, parameterised on the ONE
// thing that differs between them: the client (and so the retry policy). Split
// out rather than duplicated so a change to header handling, redirect policy or
// the response cap cannot apply to one path and miss the other.
func doRequestUsing(client *http.Client, method, rawURL string, headers map[string]string, body []byte) (int, []byte, string, http.Header, error) {
	var rdr io.Reader
	if body != nil {
		rdr = bytes.NewReader(body)
	}
	req, err := http.NewRequest(method, rawURL, rdr)
	if err != nil {
		return 0, nil, "", nil, err
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, "", nil, err
	}
	defer resp.Body.Close()
	// Same recording as the streaming send: this is the ONE seam doRequest,
	// doRequestCT and doRequestFull all funnel through, and the first two throw
	// the headers away on the way back to their ~40 call sites.
	noteResponseHeader(resp.Header)
	ct := resp.Header.Get("Content-Type")
	respBody, err := readCapped(resp.Body, responseByteCap)
	if err != nil {
		return resp.StatusCode, nil, ct, resp.Header, err
	}
	return resp.StatusCode, respBody, ct, resp.Header, nil
}

// maxResponseBytes caps how much of an HTTP response body the generic request
// paths will buffer.
const maxResponseBytes = 64 << 20 // 64MB — generous cap for query/doc bodies; hostile or runaway responses fail loudly instead of OOMing

// responseByteCap is the cap doRequest and doRequestStream apply. It equals
// maxResponseBytes and is a variable only so a test can lower it and make the
// --all walk meet an over-cap page without allocating 64MB.
var responseByteCap int64 = maxResponseBytes

// responseTooLargeError is readCapped's refusal of an over-cap body. It is a
// type so the --all walk can tell "this page was too big" from every other
// transport failure and retry the same offset with fewer rows.
type responseTooLargeError struct{ max int64 }

func (e *responseTooLargeError) Error() string {
	return fmt.Sprintf("response exceeds %d bytes — refusing to parse a truncated body", e.max)
}

// readCapped reads at most max bytes from r, failing loudly rather than silently
// truncating: it reads one byte past the cap so an over-limit body is detected
// (io.LimitReader alone would just truncate). Used by the generic HTTP request
// paths so a malformed/hostile server cannot OOM the process.
func readCapped(r io.Reader, max int64) ([]byte, error) {
	b, err := io.ReadAll(io.LimitReader(r, max+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > max {
		return nil, &responseTooLargeError{max: max}
	}
	return b, nil
}

// renderError renders a classified API error. Under -o json/yaml it emits the
// canonical {ok:false, error:{code, message, request_id, hint, details}} envelope
// on stdout (same contract as the cloud built-ins' useError, richer because
// apiError carries request_id + hint + details) so a scripted `bp … -o json | jq`
// gets a parseable body rather than empty stdout. For table/minimal it prints the
// human shape to stderr: the message line, the server's `details` as sorted
// `key: value` lines (per-code actionable lines for the two publish-wall codes
// — see detailLinesForCode), an indented fix-suggestion hint when one is registered,
// and — under -v — the machine code and request id for support. details comes
// FIRST of the continuation lines because it is the specific fact (which filter,
// which field, which rule) while the hint is the generic advice; a reader who
// stops after one line should get the fact. Centralised so every error path
// (single request, paginated reads) is identical.
func renderError(out *writer, ae apiError) {
	if renderErrorEnvelopeStatus(out, ae.code, ae.errorMessage(), ae.requestID, ae.hint(), ae.details, ae.datasetRemedy, ae.status, ae.retryAfter) {
		return
	}
	out.userErr("%s", ae.errorMessage())
	for _, line := range detailLinesForCode(ae.code, ae.details) {
		out.errf("  %s", line)
	}
	if h := ae.hint(); h != "" {
		out.errf("  hint: %s", h)
	}
	if ae.datasetRemedy != "" {
		out.errf("  bp: %s", ae.datasetRemedy)
	}
	humanErrorCode(out, ae.code)
	if ae.requestID != "" {
		out.info("  request_id: %s", ae.requestID)
	}
}

// handleResponse renders a success or maps an error body to an exit code. It
// takes the manifest, not just the command, so a refusal can name the command
// that would ANSWER it — see notFoundHint.
func handleResponse(out *writer, m *manifest.Manifest, cmd manifest.Command, status int, respBody []byte) int {
	return handleResponseHinted(out, m, cmd, status, respBody, nil)
}

// handleResponseHinted is handleResponse with one seam: hinter, when non-nil,
// supplies a command-specific not_found remedy that outranks the manifest-derived
// notFoundHint.
//
// It is a FUNCTION, not a string, because the hint it exists for
// (taskGetNotFoundHint) pays HTTP round-trips to compute its "did you mean"
// half. Passing a string would mean paying them on every dispatch, including
// every success. Passing a closure means paying them only where the refusal
// actually reaches the local-hint branch — an unannotated not_found — which is
// also the only place a hint is ever rendered. A hinter that returns "" falls
// back to notFoundHint, so a command can opt in without promising an answer.
func handleResponseHinted(out *writer, m *manifest.Manifest, cmd manifest.Command, status int, respBody []byte, hinter func() string) int {
	if status >= 200 && status < 300 {
		renderSuccess(out, cmd, respBody)
		return exitOK
	}
	ae := classifyError(status, respBody)
	// Did the request that earned this refusal carry a credential? A 401 that
	// says "set BARKPARK_API_TOKEN" to a caller who sent one names a remedy
	// they already applied.
	ae.credentialSent = out.credentialSent
	// Record WHICH refusal this was, for the client-side wrappers that layer a
	// second read on top of a failed dispatch (runTaskClaim). They only get an
	// exit code back from runCommand, and exit 6 covers the whole task
	// claim/close contention row of the exit table — six different reasons whose
	// diagnoses are not interchangeable. Per-invocation state on the writer, not
	// a package global: one writer per bp run.
	out.lastErrorCode = ae.code
	out.lastErrorArm = ae.arm
	// A not_found the server did not annotate gets the remedy derived from the
	// command that was actually dispatched, rather than the code table's
	// one-size-fits-all document answer. serverHint still outranks it — the
	// server knows more than we do — and notFoundHint returns "" rather than
	// inventing a verb the manifest cannot confirm.
	// The twin-resolver refusal, restated in argv. Unlike the not_found branch
	// this does NOT wait for an empty serverHint: the server's hint is present,
	// correct, and the very thing being translated — it names `?dataset=`, which
	// a bp caller has nowhere to type. So this is an ADDITIONAL line below the
	// hint, never a replacement for it.
	if ae.code == ambiguousDatasetCode {
		ae.datasetRemedy = ambiguousDatasetRemedy(cmd, manifestRoster(m), ae.details)
	}
	if ae.code == "not_found" && ae.serverHint == "" {
		ae.localHint = ""
		if hinter != nil {
			ae.localHint = hinter()
		}
		if ae.localHint == "" {
			ae.localHint = notFoundHint(m, cmd)
		}
	}
	renderError(out, ae)
	return ae.exit
}

// renderSuccess prints a successful body in the resolved output shape. The API
// wraps data in {"result": …}; the CLI unwraps it for display so the user sees
// the payload, not the envelope. minimal/quiet prints rev + ids only.
func renderSuccess(out *writer, cmd manifest.Command, respBody []byte) {
	payload := unwrapResult(respBody)

	// Document listings get their `_id` mirrored to `doc_id` and a `count` when
	// the envelope carries none — one place, so the single-page passthrough and
	// the stitched `--all` walk (both of which land here) emit the SAME shape.
	// Every other command's body is returned byte-identical; see
	// doc_listing_row_id_key.go.
	payload = enrichDocListingRows(cmd, payload)

	// Handoff-card shape: a 2xx object carrying a non-empty string "quickstart"
	// (the ticket-key mint / rotate receipt) prints that block verbatim as the
	// primary human output — the 2-minute-onboarding card the operator forwards.
	// Shape-keyed, never verb-keyed (like emitWarnings): any response may opt in
	// by carrying the field. Only the human `table` default shows the card;
	// `json`/`yaml` consumers read the structured field and `minimal` stays the
	// terse agent receipt.
	if out.output == "table" {
		if card := quickstartCard(payload); card != "" {
			out.outf("%s", card)
			emitWarnings(out, payload)
			emitNotices(out, payload)
			return
		}
	}

	switch out.output {
	case "minimal":
		renderMinimal(out, payload)
		emitWarnings(out, payload)
		emitNotices(out, payload)
	case "yaml":
		var v any
		if json.Unmarshal(payload, &v) == nil {
			out.renderYAML(v)
		} else {
			out.outf("%s", string(payload))
		}
	case "table":
		// `bp task get` only: the row's title and, directly under it, the
		// recorded disposition + disposition_reason — above the key/value dump
		// where the whole `doc` object collapses into one truncated cell. No-op
		// for every other verb and for a row carrying no ruling
		// (tasks_ruling.go).
		emitTaskGetRulingHeader(out, cmd, payload)
		renderTable(out, payload)
		emitWarnings(out, payload)
		emitNotices(out, payload)
	default: // json
		out.renderRaw(payload)
	}
}

// quickstartCard returns the value of a top-level string "quickstart" field on
// a 2xx object payload (the ticket-key mint/rotate handoff card), or "" when the
// field is absent, empty, or not a string. Pure/shape-keyed so any endpoint can
// opt into the plain-block render by carrying the field.
func quickstartCard(payload []byte) string {
	var env struct {
		Quickstart string `json:"quickstart"`
	}
	if json.Unmarshal(payload, &env) != nil {
		return ""
	}
	return strings.TrimRight(env.Quickstart, "\n")
}

// emitWarnings prints a top-level {"warnings":[…]} advisory list to stderr for
// the human output shapes (minimal/table). Shape-keyed, never verb-keyed: any
// 2xx envelope may carry advisories — bare strings (e.g. the tasks close endpoint
// warns when a task is closed done with unmet acceptance_criteria, lvw-t6) OR the
// authoring wall's {code,severity,message} objects on the mutate success envelope
// (ae-w1). Both shapes render; an object without a non-empty message is skipped
// (malformed entries never print). Advisory only: exit code and stdout payload are
// untouched; json/yaml consumers read the field itself.
func emitWarnings(out *writer, payload []byte) {
	var env struct {
		Warnings []any `json:"warnings"`
	}
	if json.Unmarshal(payload, &env) != nil {
		return
	}
	for _, w := range env.Warnings {
		switch v := w.(type) {
		case string:
			if v != "" {
				out.errf("warning: %s", v)
			}
		case map[string]any:
			msg, _ := v["message"].(string)
			if msg == "" {
				continue // malformed / message-less object — stay silent
			}
			if code, _ := v["code"].(string); code != "" {
				out.errf("warning[%s]: %s", code, msg)
			} else {
				out.errf("warning: %s", msg)
			}
		}
	}
}

// emitNotices prints a top-level {"notices":[…]} typed list to stderr for the
// human output shapes (minimal/table), mirroring emitWarnings. Rail-awareness
// (rail-l1): a claim/close/prime 2xx envelope may carry advisory multi-agent
// notices — blocked_while_claimed (a blocker was filed onto a task you hold) or
// rail_changed (the parent rail you observed moved). Each renders as
// "notice: <type> …" with the salient fields. Advisory only: exit code and
// stdout payload are untouched; json/yaml consumers read the field itself.
// Shape-keyed, never verb-keyed; malformed or absent notices never crash.
func emitNotices(out *writer, payload []byte) {
	var env struct {
		Notices []map[string]any `json:"notices"`
	}
	if json.Unmarshal(payload, &env) != nil {
		return
	}
	for _, n := range env.Notices {
		typ, _ := n["type"].(string)
		switch typ {
		case "":
			continue
		case "blocked_while_claimed":
			task, _ := n["task_id"].(string)
			out.errf("notice: blocked_while_claimed task=%s blockers=%s", task, joinStrings(n["blockers"]))
		case "rail_changed":
			parent, _ := n["parent_id"].(string)
			rev, _ := n["rail_rev"].(string)
			out.errf("notice: rail_changed parent=%s rail_rev=%s", parent, rev)
		default:
			out.errf("notice: %s", typ)
		}
	}
}

// joinStrings renders a decoded JSON array of strings as a comma-separated
// list, skipping non-string entries. Returns "" for a non-array value.
func joinStrings(v any) string {
	items, ok := v.([]any)
	if !ok {
		return ""
	}
	parts := make([]string, 0, len(items))
	for _, it := range items {
		if s, ok := it.(string); ok {
			parts = append(parts, s)
		}
	}
	return strings.Join(parts, ",")
}

// emitTaskHelpLines is the TYPED twin of emitHelpHints (which parses raw JSON):
// it prints a claim/close outcome's already-decoded help[] templates to stderr,
// one "help: …" line each, exactly as runCommand does for the manifest path.
// The typed-helper claim/close surfaces (frontier, cmux dispatch) hold the help
// as a []string on the apiclient outcome, not raw bytes, so they call this rather
// than re-marshalling. Empty/absent help prints nothing (charter D18).
func emitTaskHelpLines(out *writer, help []string) {
	for _, h := range help {
		if h == "" {
			continue
		}
		out.errf("help: %s", h)
	}
}

// emitTaskNoticeLines is the TYPED twin of emitNotices: it renders a claim/close
// outcome's already-decoded rail-awareness notices to stderr in the same
// "notice: <type> …" shape emitNotices prints from raw JSON. The frontier/cmux
// claim paths decode notices into []apiclient.TaskNotice but never surfaced them
// — this closes that gap without a second decode. Unknown future notice types
// print their bare type (never guessed); an empty/nil slice prints nothing.
func emitTaskNoticeLines(out *writer, notices []apiclient.TaskNotice) {
	for _, n := range notices {
		switch n.Type {
		case "":
			continue
		case "blocked_while_claimed":
			out.errf("notice: blocked_while_claimed task=%s blockers=%s", n.TaskID, strings.Join(n.Blockers, ","))
		case "rail_changed":
			out.errf("notice: rail_changed parent=%s rail_rev=%s", n.ParentID, n.RailRev)
		default:
			out.errf("notice: %s", n.Type)
		}
	}
}

// unwrapResult strips a top-level {"result": X} envelope, returning X's raw
// bytes. A body without that envelope is returned unchanged.
func unwrapResult(body []byte) []byte {
	var env map[string]json.RawMessage
	if err := json.Unmarshal(body, &env); err != nil {
		return body
	}
	if r, ok := env["result"]; ok {
		return r
	}
	return body
}

// renderMinimal prints the token-efficient receipt: the rev and any document
// ids found in the payload. It is the default write receipt (default_output
// "minimal") and the -q shape.
func renderMinimal(out *writer, payload []byte) {
	var v any
	if json.Unmarshal(payload, &v) != nil {
		out.outf("%s", strings.TrimSpace(string(payload)))
		return
	}
	// Shape-keyed receipts for {"ok":…} envelopes (e.g. the tasks endpoints) —
	// keyed off the response shape, never off a verb:
	//
	//   * {"ok":false,"reason":…} on a 2xx (the tasks queue-claim returns
	//     {"ok":false,"reason":"no_ready"} with HTTP 200 on an empty queue — a
	//     valid outcome, not an error; exit stays 0 and non-2xx ok:false shapes
	//     still route through classifyError) prints the reason token. A bare
	//     "ok" there would be actively misleading.
	//   * {"ok":true,"doc":{…}} (a claim-style write returning the affected
	//     doc) prints the doc's identifying line — doc_id plus the fencing
	//     epoch when the doc carries a claim — because the caller needs both
	//     to act on what it just claimed. Falls through to the generic
	//     rev/ids/ok receipt when the doc has no recognisable id.
	if m, isMap := v.(map[string]any); isMap {
		if okv, present := m["ok"].(bool); present {
			if !okv {
				if reason, _ := m["reason"].(string); reason != "" {
					out.outf("%s", reason)
				} else {
					out.outf("not ok")
				}
				return
			}
			if doc, isDoc := m["doc"].(map[string]any); isDoc {
				if line := docReceiptLine(doc); line != "" {
					out.outf("%s", line)
					return
				}
			}
		}
		// Workspace/project create receipts ({"workspace":{…}} / {"project":
		// {…}}): the actionable handle is the SLUG — the -w/-p globals take
		// slugs, not row uuids — so the receipt prints it. A bare "ok" here
		// forced a second call just to learn the handle the next command needs.
		// Skipped when the payload ALSO carries a list envelope: project-ls
		// returns {"workspace":{…},"projects":[…]} — the user wants the projects
		// listed, not the workspace-context slug echoed back.
		if _, hasList := envelopeRows(m); !hasList {
			for _, k := range []string{"workspace", "project"} {
				if obj, ok := m[k].(map[string]any); ok {
					if slug, ok := obj["slug"].(string); ok && slug != "" {
						out.outf("%s: %s", k, slug)
						return
					}
				}
			}
		}
	}
	// An outcome-bearing receipt is printed BEFORE the generic id/rev harvest,
	// because that harvest cannot see an outcome: it collects ids and a rev, and
	// prints a bare "ok" when it finds neither. On the writes whose body reports
	// what actually happened, that is the difference between a receipt and a
	// lie. The rev still prints below it — a doc delete's rev is worth keeping.
	if m, isMap := v.(map[string]any); isMap {
		if line := outcomeReceiptLine(m); line != "" {
			out.outf("%s", line)
			if rev := findRev(v); rev != "" {
				out.outf("rev: %s", rev)
			} else if tx := findTransaction(v); tx != "" {
				out.outf("transaction: %s", tx)
			}
			return
		}
	}
	ids := collectIDs(v)
	// A create that answers with its row WRAPPED under one resource key —
	// `bp webhook create` -> {"webhook": {"id": …, …}} — has no top-level id,
	// so the harvest came back empty and the receipt was a bare "ok" (stranger
	// walk, 2026-09-30): the caller never saw the id every later webhook verb
	// (get, delete, deliveries, replay) needs. Look one level into a body that
	// is exactly ONE known resource wrapper (wrappedResourceKeys). Named, not
	// generic: a nested VERDICT such as `webhook replay`'s {"delivery": {...}}
	// is deliberately left as "ok" (TestSucceedingVerdictIsLeftAlone), and a
	// list envelope's rows are already walked by collectIDs.
	if len(ids) == 0 {
		if inner := singleWrappedObject(v); inner != nil {
			ids = collectIDs(inner)
		}
	}
	// The one-time secret riding beside the wrapped row (`bp webhook rotate` ->
	// {"secret": "whsec_…", "webhook": {…}}) is the whole point of that write:
	// the server moves the old secret aside and never shows the new one again.
	// Dropping it left a bare "ok" and a webhook signed with a secret nobody
	// could learn (stranger walk, 2026-09-30).
	oneTimeSecret := wrappedOneTimeSecret(v)
	rev := findRev(v)
	tx := ""
	if rev != "" {
		out.outf("rev: %s", rev)
	} else if tx = findTransaction(v); tx != "" {
		out.outf("transaction: %s", tx)
	}
	// A write that answers with a top-level `slug` and no id is addressed BY that
	// slug — the paper-ingest receipt ({"ok":true,"slug":…,"rev":…}) is the
	// case. Printing it is the only way a caller can see WHICH paper the write
	// landed on: `bp bulldocs publish` used to answer a bare `rev: 2` while the
	// paper went to a slug the caller never typed (BP-ONB-17). collectIDs is
	// deliberately left alone — adding "slug" to its key list would re-key every
	// slug-bearing LIST row too.
	slugPrinted := false
	if m, isMap := v.(map[string]any); isMap && len(ids) == 0 {
		if slug, ok := m["slug"].(string); ok && slug != "" {
			out.outf("slug: %s", slug)
			slugPrinted = true
		}
	}
	for _, id := range ids {
		out.outf("id: %s", id)
	}
	if oneTimeSecret != "" {
		out.outf("secret: %s", oneTimeSecret)
	}
	if rev == "" && tx == "" && len(ids) == 0 && !slugPrinted && oneTimeSecret == "" {
		out.outf("ok")
	}
}

// outcomeKeys are the receipt fields that name WHAT A WRITE DID, in the order
// they are consulted. The API uses each of them in three different value
// shapes, and the shape decides how the line reads: a NUMBER is a tally
// (`share rm` -> {"removed": 2}), a STRING is the thing itself (`schema delete`
// -> {"deleted": "Post"}), an OBJECT is the row that was affected (`token
// revoke` -> {"revoked": {id, label, revoked_at}}).
var outcomeKeys = []string{
	"removed", "deleted", "revoked", "updated", "purged",
	"affected", "applied", "cleared", "pruned",
}

// receiptIdentKeys are the fields that identify a row inside an outcome object,
// most specific first. It is deliberately wider than collectIDs' list: that one
// is tuned for document and list rows, and the admin receipts key their subject
// differently — a removed workspace seat carries principal_id/identity and no
// "id" at all, which is why `bp workspace member-rm` printed a bare "ok".
var receiptIdentKeys = []string{
	"_id", "doc_id", "id", "principal_id", "identity", "email",
	"label", "name", "slug", "scope",
}

// failedStatuses are the verdict tokens that mean the operation a receipt
// describes did NOT succeed, even though the HTTP call did. `failed_giveup` is
// the one a webhook delivery actually reports: the server's status set is
// `pending | ok | failed_giveup` (api webhooks/delivery.ex @statuses), so a
// list holding only `failed` let `bp webhook test-send` print "ok" for a
// refused endpoint (stranger walk, 2026-09-30).
var failedStatuses = map[string]bool{
	"failed": true, "failed_giveup": true, "failure": true, "error": true, "dead": true, "refused": true,
}

// outcomeReceiptLine renders the one line that says what a write actually did,
// or "" when the payload carries no such field and the generic id/rev receipt
// is the right answer.
//
// renderMinimal harvests ids and a rev and prints "ok" when it finds neither,
// so a field that reports the OUTCOME is invisible to it. Measured against the
// server's real bodies, eight receipts across SEVEN bp verbs lost the only
// field that said what happened — and three printed a different identifier in
// its place, which reads as confirmation of something that did not occur:
//
//	verb                 server said              printed        now
//	share rm             removed: 0               id: <scope>    removed: 0 (<scope>)
//	share rm             removed: 2               id: <scope>    removed: 2 (<scope>)
//	media delete         deleted: <asset id>      ok             deleted: <asset id>
//	webhook delete       deleted: <id>            id: <name>     deleted: <id>
//	schema delete        deleted: <name>          id: <row uuid> deleted: <name>
//	workspace member-rm  removed: {seat}          ok             removed: <principal>
//	token revoke         revoked: {id,label,…}    ok             revoked: <id>
//	webhook test-send    delivery.status: failed_giveup  ok      delivery: failed_giveup: …
//
// `bp doc delete` is deliberately NOT in that list, though an earlier draft of
// this comment claimed it: doc.delete rides POST /v1/data/mutate/:dataset with
// mutation_op "delete" and gets the mutate envelope, not the flat
// {deleted, type, rev} body legacy_controller returns. That flat shape is still
// rendered correctly below — the rev prints beneath the outcome line — but no
// bp verb produces it today, so it is COVERED, not FIXED.
//
// Two are worth naming. `share rm` printed a BYTE-IDENTICAL receipt for "two
// shares revoked" and "nothing was revoked", both at exit 0 — on a revocation
// verb, that is the failure mode that matters: you walk away believing access
// is gone. And `bp token revoke`, the verb you reach for when a credential has
// leaked, answered "ok" without ever echoing the revoked_at the server returned.
//
// `bp webhook test-send` is the odd one: the controller returns HTTP 200 with
// the delivery VERDICT in the body by design (webhook_controller.test_send/2
// says so), so an endpoint that refused the connection produced a 200, and the
// nested verdict was invisible to the top-level id harvest. A command whose
// whole purpose is to tell you whether an endpoint works answered "ok" for one
// that had just failed.
//
// NOTE ON THE EXIT CODE, deliberately unchanged: a failed test delivery still
// exits 0. The exit ladder is keyed on the error envelope's `code` and this is
// a 2xx, so renumbering it is a change to the contract spine rather than a
// rendering fix, and it belongs to whoever owns that table. This removes the
// false statement; it does not touch the ladder.
func outcomeReceiptLine(m map[string]any) string {
	// A DOCUMENT is not a receipt. Envelope.render (api) flattens a document's
	// content fields to the top level, so `bp doc get <type> <id> -q` can hand
	// this function a payload whose own author-controlled field happens to be
	// called `updated` or `removed` — and a numeric one would then be printed as
	// this write's outcome, replacing the id the -q receipt exists to give. The
	// "_id" guard is the same one envelopeRows uses in table.go, for the same
	// reason: only a wrapper envelope is a receipt.
	if _, isDoc := m["_id"]; isDoc {
		return ""
	}

	for _, k := range outcomeKeys {
		switch val := m[k].(type) {
		case float64:
			// A tally. The scope rides along because it is what the caller asked
			// about, and `removed: 0` alone does not say 0 of what.
			if scope, ok := m["scope"].(string); ok && scope != "" {
				return fmt.Sprintf("%s: %d (%s)", k, int64(val), scope)
			}
			return fmt.Sprintf("%s: %d", k, int64(val))
		case string:
			if val != "" {
				return fmt.Sprintf("%s: %s", k, val)
			}
		case map[string]any:
			// The affected row. Falls through to the old receipt when the object
			// carries nothing that identifies it — never replace a receipt with a
			// worse one.
			if id := receiptIdent(val); id != "" {
				return fmt.Sprintf("%s: %s", k, id)
			}
		}
	}

	// A nested verdict object one level down, carrying a string "status". Only a
	// FAILING status is surfaced: a succeeding one is already consistent with
	// what the caller was told, and hijacking that receipt would trade
	// information for noise.
	for _, k := range sortedKeys(m) {
		obj, isObj := m[k].(map[string]any)
		if !isObj {
			continue
		}
		status, _ := obj["status"].(string)
		if status == "" || !failedStatuses[strings.ToLower(status)] {
			continue
		}
		line := fmt.Sprintf("%s: %s", k, status)
		if code, ok := obj["last_status_code"].(float64); ok {
			line += fmt.Sprintf(" (HTTP %d)", int64(code))
		}
		if txt, ok := obj["last_error_text"].(string); ok && txt != "" {
			line += ": " + txt
		}
		return line
	}
	return ""
}

// receiptIdent returns the field that identifies the row an outcome object
// describes, or "" when the object carries none.
func receiptIdent(obj map[string]any) string {
	for _, k := range receiptIdentKeys {
		if s, ok := obj[k].(string); ok && s != "" {
			return s
		}
	}
	return ""
}

// docReceiptLine renders the one-line minimal receipt for a single returned
// doc object: its doc_id (falling back to _id / id), plus the fencing epoch
// when the doc carries a claim, plus the doc's rev when present — e.g.
// "<doc_id> epoch=<n> rev=<rev>". The rev is what a close pins to fence its
// write, so a claim receipt that carries one echoes it. Returns "" when no id
// is found, so the caller falls through to the generic rev/ids receipt.
func docReceiptLine(doc map[string]any) string {
	id := ""
	for _, k := range []string{"doc_id", "_id", "id"} {
		if s, ok := doc[k].(string); ok && s != "" {
			id = s
			break
		}
	}
	if id == "" {
		return ""
	}
	line := id
	if claim, ok := doc["claim"].(map[string]any); ok {
		// JSON numbers decode to float64; the epoch is an integer by contract
		// (content.claim.epoch, bumped on every claim).
		if e, ok := claim["epoch"].(float64); ok {
			line += fmt.Sprintf(" epoch=%d", int64(e))
		}
	}
	// Rev rides the top-level doc object (render_doc emits "rev"; older/other
	// shapes may use "_rev"). Shape-keyed only — appended whenever the claim-
	// style doc carries one, no verb-specific logic.
	if rev := scalarString(doc["rev"], doc["_rev"]); rev != "" {
		line += " rev=" + rev
	}
	return line
}

// scalarString returns the first argument that renders as a non-empty scalar
// (string or JSON number), formatted as a string. Used so a rev decoded as
// either a hex string or a bare number both print cleanly.
func scalarString(vals ...any) string {
	for _, v := range vals {
		switch t := v.(type) {
		case string:
			if t != "" {
				return t
			}
		case float64:
			return strconv.FormatInt(int64(t), 10)
		}
	}
	return ""
}

// findRev returns a DOCUMENT revision a write receipt carries, and "" when it
// carries none. It used to fall through to `transactionId`, so every document
// write printed the mutate TRANSACTION id under `rev:` (task-5b487af45acda805).
// _rev is the optimistic-concurrency token, so a user who copied that "rev"
// into a conditional write got a 412 for a value that names no revision.
//
// Order: a top-level _rev/rev (the publish and paper receipts), then the one
// result of a single-document mutate ({"results":[{"document":{"_rev":…}}]}).
// A multi-result batch has no single rev, so it returns "".
func findRev(v any) string {
	t, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	for _, k := range []string{"_rev", "rev"} {
		if s, ok := t[k].(string); ok && s != "" {
			return s
		}
	}
	if results, ok := t["results"].([]any); ok && len(results) == 1 {
		if r, ok := results[0].(map[string]any); ok {
			if doc, ok := r["document"].(map[string]any); ok {
				if s, ok := doc["_rev"].(string); ok && s != "" {
					return s
				}
			}
		}
	}
	// A wrapped row ({"document": {...}}, `doc restore-revision`): the rev is
	// the wrapped document's own _rev.
	if inner := singleWrappedObject(v); inner != nil {
		if s, ok := inner["_rev"].(string); ok && s != "" {
			return s
		}
	}
	return ""
}

// findTransaction returns a mutate receipt's transaction id. It prints under
// its own label, `transaction:`, and never as a revision.
func findTransaction(v any) string {
	if t, ok := v.(map[string]any); ok {
		if s, ok := t["transactionId"].(string); ok {
			return s
		}
	}
	return ""
}

// wrappedResourceKeys are the write receipts that answer with the created row
// WRAPPED under its resource name. Extend it when another create answers
// {"<resource>": {"id": ...}} and prints a bare "ok".
//
// "document" is `bp doc restore-revision` ({"document": {...}} from
// HistoryController.restore): its receipt was a bare "ok" that never named the
// draft the restore wrote (task-e792a0ef5d6df084).
var wrappedResourceKeys = []string{"webhook", "document"}

// oneTimeSecretKey is the field a write uses to hand back a credential it will
// never show again (`webhook rotate`). It is only read beside a wrapped row, so
// a document's own `secret` field is never taken for one.
const oneTimeSecretKey = "secret"

// singleWrappedObject returns the object inside a body that is exactly one of
// wrappedResourceKeys holding one object ({"webhook": {...}}), optionally with
// a one-time secret beside it, and nil for anything else.
func singleWrappedObject(v any) map[string]any {
	m, ok := v.(map[string]any)
	if !ok {
		return nil
	}
	n := len(m)
	if s, isStr := m[oneTimeSecretKey].(string); isStr && s != "" {
		n--
	}
	// A `true` verdict flag beside the row adds nothing to name, so it does not
	// disqualify the wrapper: restore answers {"restored": true, "document": …}.
	for _, val := range m {
		if b, isBool := val.(bool); isBool && b {
			n--
		}
	}
	if n != 1 {
		return nil
	}
	for _, k := range wrappedResourceKeys {
		if obj, ok := m[k].(map[string]any); ok {
			return obj
		}
	}
	return nil
}

// wrappedOneTimeSecret returns the one-time secret of a wrapped-row receipt
// ({"secret": "whsec_…", "webhook": {…}}) and "" for any other body.
func wrappedOneTimeSecret(v any) string {
	m, ok := v.(map[string]any)
	if !ok || singleWrappedObject(v) == nil {
		return ""
	}
	s, _ := m[oneTimeSecretKey].(string)
	return s
}

func collectIDs(v any) []string {
	var ids []string
	switch t := v.(type) {
	case map[string]any:
		// ONE id per object, first match wins: _id (documents), doc_id (task
		// rows — their "id" is the row uuid, but every task verb takes the
		// doc_id), then id (media assets). The name/scope fallbacks cover the
		// admin list rows that carry no id at all — schema.ls / plugin.ls rows
		// are keyed by "name", share.ls rows by "scope". Without them those
		// commands printed a bare "ok" under -o minimal (zero information).
		// Order matters: id-bearing rows (docs/tasks/media/workspaces/projects)
		// match before the fallbacks, so their output is unchanged.
		// Appending every present key printed two lines per task row.
		for _, k := range []string{"_id", "doc_id", "id", "from_doc_id", "name", "scope"} {
			if val, ok := t[k]; ok {
				if s, ok := val.(string); ok && s != "" {
					ids = append(ids, s)
					break
				}
			}
		}
		if rows, ok := envelopeRows(t); ok {
			for _, d := range rows {
				ids = append(ids, collectIDs(d)...)
			}
		}
	case []any:
		for _, item := range t {
			ids = append(ids, collectIDs(item)...)
		}
	}
	return ids
}

// paginationWalkAttempts bounds how many times the --all walk restarts after it
// catches the collection shifting under it (see paginatedAllWalk). One retry is
// usually enough — a single claim landing mid-walk is a moment, not a state —
// but a busy ledger can lose two snapshots in a row, and every attempt is a
// plain GET. The LAST attempt refuses loudly instead of retrying, so the walk
// ends either with a complete answer or with a named error, never with a
// silently short list.
const paginationWalkAttempts = 3

// paginationShiftedHint is the remedy carried by a pagination_shifted refusal.
const paginationShiftedHint = "the collection changed while --all was walking it — a task claimed or closed, a document created or deleted. Offset pages are windows on a live query, so a row leaving the set BEFORE the current page shifts every later row back one place and one row is served by no page at all. Re-run (a quiet moment walks clean), or narrow the query until the answer fits a single page."

// runPaginatedAll fetches every offset page of a paginated read and prints the
// concatenated documents in the resolved output shape. A walk that caught the
// collection moving is retried, then refused; see paginatedAllWalk.
// paginatedAllOpts tunes one --all walk. The zero value is the walk every
// caller got before `--match` existed, which is why it is a struct: a new knob
// must not be able to change what an existing call site does.
type paginatedAllOpts struct {
	// filter, when non-nil, selects which walked rows are PRINTED. It never
	// touches which rows are FETCHED, nor the lookahead anchor or the stall
	// fingerprint — those are computed over the server's rows exactly as
	// before, so a filtered walk detects a shifting collection with the same
	// teeth as an unfiltered one.
	filter func(json.RawMessage) bool
	// pageSize overrides the rows requested per page; 0 means
	// defaultWalkPageSize.
	//
	// WHY THIS IS TUNABLE AT ALL. 100 is the size every --all walk has always
	// used, and the #5588 order lock reads its offsets (0, 100, 200, …), so it
	// stays the default for every existing caller. But `bp task ls --match`
	// exists to make resolving a truncated id CHEAP, and GET /v1/tasks clamps
	// limit at 1000 (Params.parse_limit(params["limit"], 1000, 1000)) — so at
	// 100 it pays 82 round-trips for the 8,120-row ledger where 9 would do.
	// That is 9x the latency and 9x the exposure to any per-request failure,
	// on the one command whose whole premise is that the old remedy cost too
	// much. The anchor and stall machinery are page-size agnostic; only the
	// window changes.
	pageSize int
}

const defaultWalkPageSize = 100

// queryRouteMaxLimit is GET /v1/data/query's own clamp on limit
// (query_controller.ex: parse_int(params["limit"], 100) |> min(1000)).
const queryRouteMaxLimit = 1000

// queryRouteCommands are the commands that read GET /v1/data/query (the
// manifest declares no max limit, so the clamp is keyed on the command, as
// unknownTypeCommands is).
var queryRouteCommands = map[string]bool{"doc.ls": true, "doc.query": true}

// walkPageSizeFor picks the --all window for a command that set none. `bp doc
// ls|query --all` walked the query route in 100-row pages: 181 round-trips for
// 18,020 products, 42 s where an --offset loop at limit 1000 took 8.4 s
// (task-7a470da4ca568e74). The query route takes a 1000-row page, so its walk
// uses the clamp minus one, for the same reason taskWalkPageSize does: the +1
// lookahead row then lands ON the clamp and every boundary stays anchored.
// Every other command keeps defaultWalkPageSize.
func walkPageSizeFor(cmd manifest.Command) int {
	if queryRouteCommands[cmd.ID] {
		return queryRouteMaxLimit - 1
	}
	return defaultWalkPageSize
}

// walkPageByteTarget is the response size an --all page aims for: a quarter
// of the client's byte cap. Pensum's session records average about 150 kB a
// row with their payload, so the query route's 999-row window asked for about
// 150 MB in one response and readCapped refused it (2026-11-04). A page sized
// to a quarter of the cap leaves room for rows that are larger than the
// previous page's average.
func walkPageByteTarget() int64 { return responseByteCap / 4 }

// shrinkWalkPageSize picks the next window after a page overflowed the cap.
// The client stops reading at the cap, so it never learns how far over the
// body was. Pensum's 999-row page was more than twice the cap, and a quarter
// of 999 rows was still 37 MB. So the window drops to a sixteenth, a quarter
// of the target if the body had been exactly at the cap, and
// nextWalkPageSize grows it back from the real size of the next page. It
// never goes below one row.
func shrinkWalkPageSize(pageSize int) int {
	return max(pageSize/16, 1)
}

// nextWalkPageSize sizes the next window from the bytes the last one cost. It
// scales the row count toward walkPageByteTarget, grows at most twice per page
// so one page of small rows cannot jump straight back to an over-cap window,
// and never exceeds the caller's own page size.
func nextWalkPageSize(pageSize, bodyBytes, maxPageSize int) int {
	if bodyBytes <= 0 {
		return pageSize
	}
	n := int(int64(pageSize+1) * walkPageByteTarget() / int64(bodyBytes))
	return min(max(n, 1), 2*pageSize, maxPageSize)
}

// noteWalkSummary prints, under -v, how many requests an --all walk made, the
// rows it kept and the bytes it read.
func noteWalkSummary(out *writer, pages, rows int, bytes int64) {
	if out.verbose {
		out.errf("bp: --all fetched %d pages, %d rows, %d bytes", pages, rows, bytes)
	}
}

func runPaginatedAll(out *writer, cmd manifest.Command, baseURL string, headers map[string]string, opts paginatedAllOpts) int {
	if opts.pageSize <= 0 {
		opts.pageSize = defaultWalkPageSize
	}
	for attempt := 1; ; attempt++ {
		code, shifted := paginatedAllWalk(out, cmd, baseURL, headers, attempt == paginationWalkAttempts, opts)
		if !shifted {
			return code
		}
	}
}

// paginatedAllWalk performs ONE offset walk. It returns (exit code, false) for
// every terminal outcome, and (0, true) when it caught the collection shifting
// under it and the caller may retry — `final` turns that retry signal into the
// pagination_shifted refusal.
//
// THE SHIFT, AND WHY IT WAS SILENT (task-406343e4f378cbdf). The walk asks for
// disjoint offset windows of a query the server RE-EVALUATES per request —
// api/lib/barkpark/tasks/queue.ex applies limit/offset to an ordinary ordered
// SELECT (order_by priority, inserted_at, id), with no snapshot and no cursor —
// and membership of the ready set is defined by mutable columns:
// content.lifecycle_status and content.claim.worker. So when a row that sorts
// BEFORE the current page boundary leaves the set between page k and page k+1 —
// one `bp task next` by any of a hundred agents is enough — every later row
// shifts back one position and the row that WAS at the boundary offset is
// served by no page at all. The result is short, correctly ordered,
// well-formed, and exit 0: the caller cannot tell it from a complete answer,
// and the omission always makes a contradiction-hunting join print a SMALLER
// number, which is the direction that looks safe. The stall guard below cannot
// see it — it catches a page that REPEATS, and a shift produces no repeat. The
// ready envelope carries no total either (tasks_controller.ex task_list_response
// emits %{ok: true, docs: …} and nothing else), so there is no server-declared
// count to check the walk against.
//
// THE FIX IS A LOOKAHEAD ANCHOR. Each page is requested with limit pageSize+1.
// The extra row is never rendered; it is remembered. The next page's FIRST row
// must be that row. A removal before the boundary makes the next page open one
// row late, an insertion makes it open one row early — either way the anchor
// breaks, so a skipped row can no longer pass as a complete walk. The requested
// OFFSETS are unchanged (0, 100, 200, … — the #5588 order lock still reads
// them), and a server that ignores `limit` simply returns no lookahead row, in
// which case that one boundary goes unverified and says so on stderr rather
// than being quietly assumed.
func paginatedAllWalk(out *writer, cmd manifest.Command, baseURL string, headers map[string]string, final bool, opts paginatedAllOpts) (int, bool) {
	pageSize := opts.pageSize
	if pageSize <= 0 {
		pageSize = defaultWalkPageSize
	}
	filter := opts.filter
	offset := 0
	var all []json.RawMessage
	seenFullPages := map[string]int{}
	// Detected on page 1, then held for every page and the final re-wrap so the
	// renderer sees the envelope shape the command emits (docs/hits/… not just
	// documents). Empty until the first page is extracted.
	key := ""
	// anchor is the identity of the row the PREVIOUS request saw one place past
	// its page — the row this page must open with. Empty before the first page,
	// and empty for any boundary the server left unverifiable.
	anchor := ""
	// The doc_ids the server WITHHELD from these pages because they exist in
	// more than one dataset. Unioned across pages and re-attached to the stitch
	// below: the re-wrap emits `{key: rows}` and drops every sibling of the row
	// array, so `--all` — the one mode whose premise is "this is the whole
	// population" — was the one mode that lost the server's own statement of
	// what it left out (dataset_ambiguous.go).
	var twins []datasetTwin
	// A full page with no lookahead row leaves its boundary unverified, but it
	// is a FALSE alarm when the next page comes back empty: then the list
	// ended exactly on the page edge and there was no row to anchor
	// (task-2b8d011b6c573467: `bp media ls --all` warned at offset 1300 while
	// returning every row). So the warning waits for the next page and is
	// printed only when that page has rows. -1 = nothing pending.
	pendingUnverified := -1
	// The window may shrink or regrow page by page (nextWalkPageSize), but
	// never past the size the caller asked for.
	maxPageSize := pageSize
	pages, walkBytes := 0, int64(0)
	for {
		pageURL := withOffsetLimit(baseURL, offset, pageSize+1)
		status, respBody, err := doRequest(cmd.HTTP.Method, pageURL, headers, nil)
		var tooLarge *responseTooLargeError
		if errors.As(err, &tooLarge) && pageSize > 1 {
			// The page did not fit under the client's byte cap. Ask for the
			// SAME offset again with fewer rows. Nothing from this page was
			// kept, so the anchor and the stall check are untouched.
			smaller := shrinkWalkPageSize(pageSize)
			if out.verbose {
				out.errf("bp: --all page at offset %d exceeded %d bytes with %d rows; retrying with %d rows", offset, tooLarge.max, pageSize+1, smaller+1)
			}
			pageSize = smaller
			continue
		}
		if err != nil {
			if !renderErrorEnvelope(out, "request_failed", "request failed: "+err.Error(), "", "") {
				out.userErr("request failed: %v", err)
				humanErrorCode(out, "request_failed")
			}
			return exitGeneric, false
		}
		if status >= 500 && pageSize > 1 {
			// A heavy page can fail on the server before it can overflow the
			// cap here. On 2026-11-04 the 999-row Pensum page answered 503
			// storage_unavailable after about 15 s, while 62 rows answered
			// at once. A read changed nothing, so the walk asks for the same
			// offset again with fewer rows. The window reaches one row in a
			// few steps, and a server that still fails then is reported.
			smaller := shrinkWalkPageSize(pageSize)
			if out.verbose {
				out.errf("bp: --all page at offset %d failed with HTTP %d with %d rows; retrying with %d rows", offset, status, pageSize+1, smaller+1)
			}
			pageSize = smaller
			continue
		}
		if status < 200 || status >= 300 {
			ae := classifyError(status, respBody)
			renderError(out, ae)
			return ae.exit, false
		}
		pages++
		walkBytes += int64(len(respBody))
		rows, k := extractListRows(unwrapResult(respBody))
		// PDS wave 27 — the reader half of the epic's law. extractListRows
		// returns the "" sentinel for ANY body it cannot read as a list
		// envelope, and an HTTP 200 is no proof the body came from Barkpark: a
		// proxy 502 interstitial, a truncated write, `null`, `{}`, a bare array
		// and plaintext all arrive at 200. This clause REVERSES the previous
		// fallback (`if key == "" { key = "documents" }`), which laundered every
		// one of those into a well-formed EMPTY SUCCESS envelope byte-identical
		// to a genuinely empty queue — a reader lying to the worker who most
		// needs the truth. Refuse PER PAGE (page 5 of a walk is as unreadable as
		// page 1) with a named code, never a bare exit.
		if k == "" {
			msg := fmt.Sprintf(
				"unreadable list page at offset %d: HTTP %d carried no known list envelope (%d bytes): %s",
				offset, status, len(respBody), bodyPreview(respBody),
			)
			refuseWithRemedy(out, "unreadable_list_page", msg, unreadableListPageHint)
			return exitGeneric, false
		}
		if key == "" {
			key = k
		}
		if pendingUnverified >= 0 {
			if len(rows) > 0 {
				out.userErr("pagination boundary at offset %d is unverified: the server returned %d rows for a limit of %d, so --all has no lookahead row to anchor the next page against", pendingUnverified, pageSize, pageSize+1)
			}
			pendingUnverified = -1
		}
		twins = mergeDatasetTwins(twins, datasetTwinsFromPage(unwrapResult(respBody)))
		// Split the lookahead off the page. It anchors the NEXT request and is
		// never rendered, so the emitted rows stay exactly the pageSize windows
		// the walk has always emitted.
		docs := rows
		lookahead := ""
		if len(rows) > pageSize {
			docs = rows[:pageSize]
			lookahead = rowIdentity(rows[pageSize])
		}
		if len(docs) == pageSize {
			identity := paginatedPageIdentity(docs)
			if firstOffset, seen := seenFullPages[identity]; seen {
				msg := fmt.Sprintf("pagination stalled at offset %d: full page repeats offset %d", offset, firstOffset)
				if !renderErrorEnvelope(out, "pagination_stalled", msg, "", "") {
					out.userErr("%s", msg)
					humanErrorCode(out, "pagination_stalled")
				}
				return exitGeneric, false
			}
			seenFullPages[identity] = offset
		}
		// Continuity. This page must open with the row the PREVIOUS request
		// already saw at this exact index. Anything else means the collection
		// moved between the two requests, and a walk over a moved collection
		// cannot prove it served every row — so it must not print its result as
		// though it had.
		if anchor != "" {
			opened := "<no rows>"
			if len(docs) > 0 {
				opened = rowIdentity(docs[0])
			}
			if opened != anchor {
				if !final {
					return 0, true
				}
				msg := fmt.Sprintf(
					"pagination shifted under the walk at offset %d: after %d attempts this page still opens with %s where the previous page had already seen %s one place earlier. The collection moved mid-walk, so rows between the pages may never have been served — refusing to print a possibly-short list as if it were complete.",
					offset, paginationWalkAttempts, opened, anchor,
				)
				refuseWithRemedy(out, "pagination_shifted", msg, paginationShiftedHint)
				return exitGeneric, false
			}
		}
		if filter == nil {
			all = append(all, docs...)
		} else {
			for _, row := range docs {
				if filter(row) {
					all = append(all, row)
				}
			}
		}
		if len(docs) < pageSize {
			// A walk that never advanced past page one has the server's OWN
			// envelope in hand — render it VERBATIM, exactly as the non---all
			// path would. The re-wrap below marshals a nil []json.RawMessage as
			// JSON null and drops every sibling field (`count` first among
			// them), so `--all` over an honest empty queue printed
			// {"documents":null} — a corrupted twin of the {"count":0,
			// "documents":[]} the server sent, breaking `jq '.documents[]'` on
			// exactly the emptiest page (pds-w27-bl-task-next-and-all-corrupt-
			// the-honest-shape). Multi-page walks keep the re-wrap: a stitched
			// result has no single server body to pass through.
			// ...but ONLY for an unfiltered walk. Under --match the server's
			// body is the UNFILTERED page: passing it through verbatim would
			// print every row on it as though it had matched — the loudest
			// possible way for a filter to fail, and invisible on any ledger
			// small enough to fit in one page. A filtered walk always takes the
			// re-wrap below, whose mustArray pins an empty result to [] rather
			// than null.
			if offset == 0 && filter == nil {
				// The verbatim body still carries page.dataset_ambiguous, so the
				// machine half needs nothing here — only the prose half.
				noteWalkSummary(out, pages, len(docs), walkBytes)
				warnIfDatasetTwinsWithheld(out, unwrapResult(respBody))
				renderSuccess(out, cmd, respBody)
				return exitOK, false
			}
			break
		}
		if lookahead == "" {
			// A FULL page with no lookahead row: we asked for pageSize+1 and the
			// server gave us pageSize. It ignored the limit, so it handed us no
			// row to anchor the next page against and this one boundary cannot
			// be checked. Say so on stderr — an unverified boundary that
			// announces itself is the whole difference between this walk and the
			// one that dropped a row in silence — once the next page shows there
			// were rows past it (pendingUnverified above).
			pendingUnverified = offset + pageSize
		}
		anchor = lookahead
		offset += pageSize
		// Size the next window from this page's bytes. The lookahead row
		// still lands at exactly the next offset, so a resized page keeps the
		// boundary anchored.
		pageSize = nextWalkPageSize(pageSize, len(respBody), maxPageSize)
	}
	noteWalkSummary(out, pages, len(all), walkBytes)

	// key is always set here: the loop runs at least once and refuses (above)
	// any page it could not read a key from, so an unknown envelope can no
	// longer reach the success renderer.
	wrapped, _ := json.Marshal(map[string]any{key: json.RawMessage(mustArray(all))})
	// Carry the withheld set across the stitch, under the SAME
	// `page.dataset_ambiguous` path a single page uses, so one jq expression
	// reads both modes. A no-op when nothing was withheld — the stitch of a
	// twin-free ledger stays byte-identical, because a field that is always
	// present measures nothing. Rows are untouched: this REPORTS the omission,
	// it does not un-collapse the page.
	wrapped = attachDatasetTwins(wrapped, twins)
	warnIfDatasetTwinsWithheld(out, wrapped)
	renderSuccess(out, cmd, mustResult(wrapped))
	return exitOK, false
}

// rowIdentity names ONE paginated row for the lookahead anchor. The first
// id-bearing key wins, most-unique first: `_id` (documents) and `id` (task
// rows, media assets) are per-row unique, while `doc_id` is unique only within
// a dataset — the live ready queue currently serves two rows sharing the doc_id
// akbr-feedback-2026-08-epic — so it ranks below `id`. A row carrying none of
// them falls back to a hash of its bytes: exact for the "is this the same row"
// question the anchor asks, at the cost of a false alarm if that row is edited
// mid-walk (which refuses loudly, the safe direction).
func rowIdentity(row json.RawMessage) string {
	var obj map[string]json.RawMessage
	if json.Unmarshal(row, &obj) == nil {
		for _, k := range []string{"_id", "id", "doc_id"} {
			raw, ok := obj[k]
			if !ok {
				continue
			}
			var s string
			if json.Unmarshal(raw, &s) == nil && s != "" {
				return k + ":" + s
			}
		}
	}
	return fmt.Sprintf("sha256:%x", sha256.Sum256(row))
}

func paginatedPageIdentity(rows []json.RawMessage) string {
	hash := sha256.New()
	var length [8]byte
	for _, row := range rows {
		binary.BigEndian.PutUint64(length[:], uint64(len(row)))
		_, _ = hash.Write(length[:])
		_, _ = hash.Write(row)
	}
	return string(hash.Sum(nil))
}

func withOffsetLimit(rawURL string, offset, limit int) string {
	sep := "?"
	if strings.Contains(rawURL, "?") {
		// Replace existing offset/limit by appending — last value wins on the server.
		sep = "&"
	}
	return fmt.Sprintf("%s%soffset=%d&limit=%d", rawURL, sep, offset, limit)
}

// extractListRows pulls the row array out of a list envelope, trying the known
// envelope keys (table.go's listEnvelopeKeys) in order. It returns the rows and
// the matched key; the first key whose value is a JSON array wins — an EMPTY
// array still counts as a match so key detection works on an empty first page.
// key is "" when the payload carries no known list envelope.
func extractListRows(payload []byte) ([]json.RawMessage, string) {
	var env map[string]json.RawMessage
	if json.Unmarshal(payload, &env) != nil {
		return nil, ""
	}
	for _, k := range listEnvelopeKeys {
		raw, ok := env[k]
		if !ok {
			continue
		}
		var rows []json.RawMessage
		if json.Unmarshal(raw, &rows) == nil {
			return rows, k
		}
	}
	return nil, ""
}

// bodyPreview renders a short, single-line, printable excerpt of a response
// body for the unreadable_list_page message — enough to tell a proxy HTML page
// from `null` from empty bytes without dumping an arbitrary payload into the
// error envelope.
func bodyPreview(body []byte) string {
	const max = 120
	if len(body) == 0 {
		return "<empty body>"
	}
	// Truncate on a GRAPHEME boundary: a body cut mid-sequence would render
	// as U+FFFD noise, or a flag as one boxed letter, in the very message
	// meant to help identify it.
	s := string(body)
	if len(s) > max {
		s = textcut.Prefix(s, max) + "…"
	}
	s = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\r' || r == '\t' {
			return ' '
		}
		if r < 0x20 || r == 0x7f {
			return '.'
		}
		return r
	}, s)
	return strings.TrimSpace(s)
}

// mustArray marshals rows for the multi-page re-wrap. A nil slice would render
// as JSON null — the empty-page corruption the single-page pass-through above
// exists to prevent — so it is pinned to []. (Multi-page walks always carry
// rows today; this is the belt to that suspender.)
func mustArray(items []json.RawMessage) []byte {
	if items == nil {
		items = []json.RawMessage{}
	}
	b, _ := json.Marshal(items)
	return b
}

func mustResult(inner []byte) []byte {
	b, _ := json.Marshal(map[string]json.RawMessage{"result": inner})
	return b
}

// warnDroppedPagination names the pagination knobs the caller set that this
// command cannot carry, instead of dropping them in silence.
//
// applyQuery forwards --limit/--offset only when the command is `paginated` or
// declares the flag itself (the DECLARATION rule, documented at its call site
// with the six live commands that motivated it). What it has never done is SAY
// so. The result is the sharpest lie a read can tell: `bp token ls --limit 5`
// exits 0 having asked for, and printed, the server's whole unpaginated
// inventory — the caller reads a page it did not ask for as the page it did.
// `bp workspace member-ls --offset 50` is the same shape; both list every seat
// or credential in the workspace, which is exactly where a silent truncation
// (or a silent NON-truncation the caller believes is a page) misleads most.
//
// THIS REFUSES. It used to warn, and the reversal is deliberate and owned —
// see the note below, because the code must not carry a rationale it no longer
// follows.
//
// THE OLD RATIONALE, VERBATIM, SO THE REVERSAL IS LEGIBLE: "This warns rather
// than refuses on purpose: the request is still correct and still answers the
// question, and refusing would break every existing script that passes a
// harmless global." That reasoning rested on a caller population that could be
// enumerated. It cannot: a repo-wide sweep finds ZERO
// `bp … --all/--limit/--offset` invocations in scripts/ or .github/, and the
// callers that actually pass these flags are AGENTS, which live outside this
// repo entirely. An enumeration that returns zero because it cannot see the
// callers is not evidence of safety.
//
// So the register flips to the #13620 precedent — refuse a knob you cannot
// honour — on the ground that a flag honoured in APPEARANCE and discarded in
// FACT is the same class of defect as every other silent drop: the caller
// believes it asked for something it did not get, and nothing on any channel
// contradicts them. A refusal is loud and recoverable; a silent drop is
// neither. THIS IS A BEHAVIOUR BREAK for any caller that sprinkles --all across
// mixed verbs, and it is meant to be trivially reversible: delete the two
// `refused` returns and restore out.errf to get the notice back.
//
// WHAT WAS ACTUALLY SILENT, measured against the live manifest before the
// change (bp doc get post p1 --dry-run, BOTH channels captured — capturing
// stdout alone is what made all three look silent):
//
//	--limit 7    stderr: note: --limit ignored — `doc get` does not accept …
//	--offset 5   stderr: note: --offset ignored — `doc get` does not accept …
//	--all        stderr: (nothing)
//
// --all is honoured by exactly one branch of runCommand — `cmd.Paginated &&
// g.all && !cmd.Writes` — so a paginated WRITE swallows it too, not just the
// non-paginated reads the limit/offset arm covers. Hence the separate
// condition: that arm is keyed on how --all is actually CONSUMED, not on
// cmd.Paginated alone.
func refuseDroppedKnobs(out *writer, g globals, cmd manifest.Command) (int, bool) {
	// --all rides only the paginated-READ walk; a write or a non-paginated
	// command drops it.
	if g.all && (!cmd.Paginated || cmd.Writes) {
		what := "does not paginate"
		if cmd.Writes {
			what = "is a write, and a write is never paginated"
		}
		return useError(out, "usage", fmt.Sprintf(
			"--all cannot be honoured: `%s %s` %s. Nothing was sent. Re-run without --all — the answer is a single result, not a walked collection.",
			cmd.Noun, cmd.Verb, what,
		), exitUsage), true
	}

	if cmd.Paginated {
		return 0, false
	}
	var dropped []string
	if g.limitSet && !commandDeclaresFlag(cmd, "limit") {
		dropped = append(dropped, "--limit")
	}
	if g.offsetSet && !commandDeclaresFlag(cmd, "offset") {
		dropped = append(dropped, "--offset")
	}
	if len(dropped) == 0 {
		return 0, false
	}
	return useError(out, "usage", fmt.Sprintf(
		"%s cannot be honoured: `%s %s` does not accept pagination. Nothing was sent. Re-run without %s — the answer is the server's full result, not a page.",
		strings.Join(dropped, " and "), cmd.Noun, cmd.Verb, strings.Join(dropped, " or "),
	), exitUsage), true
}

// confirmProdWrite prompts on stderr and reads a [y/N] answer from stdin.
func confirmProdWrite(out *writer, cmd manifest.Command, ctx manifest.Context) bool {
	// Gate on the ANSWER stream (stdin) and the PROMPT stream (stderr) — the two
	// streams this prompt actually uses — deliberately NOT stdout. That keeps
	// `bp … -o json > file` interactive: redirecting the JSON receipt leaves the
	// operator at a terminal that can still answer. (uninstall_cmd.go gates on
	// stdout because its prompt is on stdout; ours is on stderr, so we diverge.)
	// Non-TTY stdin (CI, piped, `echo | bp …`) can't answer the prompt: ReadString
	// hits EOF, the answer is empty, and the caller's "aborted" message never names
	// the flag that unblocks it. Name --yes here instead.
	if !(isatty.IsTerminal(os.Stdin.Fd()) && isatty.IsTerminal(os.Stderr.Fd())) {
		out.userErr("prod write to %s needs confirmation — re-run with --yes", ctx.Server)
		return false
	}
	fmt.Fprintf(out.stderr, "⚠ PROD: %s %s writes to %s. Continue? [y/N] ", cmd.Noun, cmd.Verb, ctx.Server)
	reader := bufio.NewReader(os.Stdin)
	line, _ := reader.ReadString('\n')
	line = strings.TrimSpace(strings.ToLower(line))
	return line == "y" || line == "yes"
}

// isLocalHost is THE pinned classifier for the prod write-guard: true only
// when server dials a provably-loopback target, decided by EXACT host (hostOf)
// — never substring. Both guard twins (isProd here, isProdServer in
// tasks_create_cmd.go) collapse onto it; there must never be a second copy.
//
// EXACT-HOST (onb-backlog-isprod-localhost-substring-corner): the previous
// shape substring-matched "localhost"/"127.0.0.1"/"0.0.0.0" anywhere in the
// URL, so a hostile hostname that merely EMBEDS a local token
// (localhost.evil.com, my-127.0.0.1.attacker.net) classified local and
// skipped the destructive-write confirm — the last fail-open escape after the
// #12033 fail-closed flip. Now the host is parsed out, lowercased, ONE
// trailing dot stripped (DNS root form), and matched exactly:
// {localhost, 0.0.0.0, ::1, [::1]} ∪ IPv4 127.0.0.0/8 (covers Debian's
// 127.0.1.1). Empty/unparseable → NOT local (the guard fails closed).
//
// Deliberately NARROWER than ServerKind (config.go), which is a UX classifier:
// RFC1918 LAN ranges, *.local mDNS names, and *.localhost stay PROD here —
// those dial OTHER machines (or resolver-dependent names), and a false prompt
// is the safe failure; --yes and /v1/meta production:false are the sanctioned
// exits. Do NOT "unify" the two — the divergence pin test in
// isprod_localhost_test.go reds if someone tries.
func isLocalHost(server string) bool {
	host := strings.ToLower(hostOf(server))
	host = strings.TrimSuffix(host, ".")
	if host == "" {
		return false // fail closed: no provable host means PROD
	}
	switch host {
	case "localhost", "0.0.0.0", "::1", "[::1]":
		return true
	}
	if isIPv4(host) {
		return atoiByte(strings.Split(host, ".")[0]) == 127 // loopback 127.0.0.0/8
	}
	return false
}

// isProd decides whether the target is production via a name/url heuristic on
// the manifest's server identity and the dialed server URL.
//
// FAIL CLOSED (onb-backlog-isprod-custom-host-write-confirm): the old shape
// defaulted to non-prod unless the host matched a substring allowlist
// (api.barkpark.cloud / "prod"), so a custom production hostname like
// cms.gyldendal.no skipped the destructive-write confirm entirely — and every
// live fleet host emits the generic server.name "barkpark", so the name leg
// caught no real prod either. Now any host that is not provably local IS prod:
// localhost/loopback/0.0.0.0 stay unprompted, everything else confirms. The
// two ways out are --yes (the sole client-side bypass — no env carve-out) and
// the server itself advertising production:false on /v1/meta
// (serverDeclaredNonProd — consulted by the write-guard call sites, not here,
// so this stays a pure offline heuristic that whoami can always evaluate).
//
// Classification reads ctx.Server ALONE (D35): m.Server.BaseURL is the
// server's own echo of the dialed host — display-only elsewhere — and letting
// it into the classifier handed the server a guard-suppression channel (a
// manifest base_url containing "localhost" masked a non-local ctx.Server).
// The name leg below only ever ADDS prod, so a server can tighten the guard
// on itself but never loosen it.
func isProd(ctx manifest.Context, m *manifest.Manifest) bool {
	name := strings.ToLower(m.Server.Name)
	if name == "prod" || name == "production" {
		return true
	}
	return !isLocalHost(ctx.Server)
}

// dryRun prints the resolved method/path/headers(redacted)/body and exits 0
// WITHOUT calling (M0 decision A1). Since the manifest's dry_run is false in v1,
// it announces the client-side-preview degradation.
func dryRun(out *writer, cmd manifest.Command, rawURL string, headers map[string]string, body []byte) int {
	out.errf("dry-run: client-side preview only (server validate-only not available)")
	redacted := redactHeaders(headers)
	body = redactBody(cmd, body)

	// Machine-readable modes emit the preview as a structured document so a
	// `--dry-run -o json | jq` pipe stays parseable. The stderr notice above is
	// off-stdout and does not pollute it.
	if out.output == "json" || out.output == "yaml" {
		// The YAML emitter only recurses into map[string]any, so widen the
		// redacted header map (JSON handles either shape).
		hdrs := make(map[string]any, len(redacted))
		for k, v := range redacted {
			hdrs[k] = v
		}
		payload := map[string]any{
			"method":  cmd.HTTP.Method,
			"url":     rawURL,
			"headers": hdrs,
		}
		if len(body) > 0 {
			var parsed any
			if json.Unmarshal(body, &parsed) == nil {
				payload["body"] = parsed
			} else {
				payload["body"] = string(body)
			}
		}
		if out.output == "json" {
			out.renderJSON(payload)
		} else {
			out.renderYAML(payload)
		}
		return exitOK
	}

	out.outf("%s %s", cmd.HTTP.Method, rawURL)
	keys := make([]string, 0, len(redacted))
	for k := range redacted {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		out.outf("%s: %s", k, redacted[k])
	}
	if len(body) > 0 {
		out.outf("")
		out.outf("%s", string(body))
	}
	return exitOK
}

// redactHeaders masks credential header values so a dry-run never prints a token.
func redactHeaders(h map[string]string) map[string]string {
	out := map[string]string{}
	for k, v := range h {
		lk := strings.ToLower(k)
		if lk == "authorization" || strings.Contains(lk, "secret") || strings.Contains(lk, "token") {
			out[k] = redact(v)
		} else {
			out[k] = v
		}
	}
	return out
}

// redactBody masks credential VALUES in a JSON request body the same way
// redactHeaders masks credential headers, so a dry-run preview never prints a
// secret: any string under a key naming a secret/token/password/api key, and a
// `secret` command's `value` (`bp secret set <name> <value> --dry-run`). A body
// with nothing to mask, or that is not JSON, is returned byte-identical.
func redactBody(cmd manifest.Command, body []byte) []byte {
	if len(body) == 0 {
		return body
	}
	var parsed any
	if json.Unmarshal(body, &parsed) != nil {
		return body
	}
	changed := false
	var walk func(v any) any
	walk = func(v any) any {
		switch t := v.(type) {
		case map[string]any:
			for k, val := range t {
				if s, ok := val.(string); ok && s != "" && secretBodyKey(cmd, k) {
					t[k] = "****"
					changed = true
					continue
				}
				t[k] = walk(val)
			}
			return t
		case []any:
			for i := range t {
				t[i] = walk(t[i])
			}
			return t
		}
		return v
	}
	parsed = walk(parsed)
	if !changed {
		return body
	}
	out, err := json.Marshal(parsed)
	if err != nil {
		return body
	}
	return out
}

func secretBodyKey(cmd manifest.Command, key string) bool {
	lk := strings.ToLower(key)
	if cmd.Noun == "secret" && lk == "value" {
		return true
	}
	for _, s := range []string{"secret", "token", "password", "api_key", "apikey"} {
		if strings.Contains(lk, s) {
			return true
		}
	}
	return false
}

func redact(v string) string {
	if strings.HasPrefix(v, "Bearer ") {
		return "Bearer ****"
	}
	return "****"
}
