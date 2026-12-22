package cli

// BUILT-IN WRITE RECEIPTS — the census the wave-29 write fence needs and did
// not have.
//
// screenWriteReceipt (run.go) sits at runCommand's post-2xx hook, so it covers
// the GENERIC manifest path: all 93 manifest write verbs, in all four output
// shapes. #15900 extended the same ONE verdict (writeReceiptVerdict) to every
// manifest-dispatched MCP write, and #15917 (task-c3c5b24d4724f95e) to the two
// curated MCP chat built-ins. What NONE of those reach is the BUILT-IN CLI
// verbs: commands that compose their own request and render their own receipt
// without ever entering runCommand. A proxy page, an empty 200 or an error
// envelope on a 2xx is laundered into a success line on every one of them that
// derives its receipt from the STATUS rather than from the BODY.
//
// This table is that population, re-derived from source. It is not a curated
// list: builtinWriteCensusDerive (builtin_write_census_test.go) recomputes the
// (file, function) → site-count map from the source tree on every test run and
// reds when the two disagree, so a NEW built-in write — or a new call site
// inside a censused function — cannot land without a row here.
//
// WHAT THE DERIVATION SEES, and what it cannot. Two signals, both line-level
// over internal/cli/**.go minus _test.go, mcp*.go and run.go:
//
//	(a) RAW TRANSPORT — a line naming http.MethodPost/Put/Patch/Delete or the
//	    literal "POST"/"PUT"/"PATCH"/"DELETE". This catches doRequest, direct
//	    http.NewRequest[WithContext], and the wrappers that take the method as
//	    an argument (supportMainJSON, cp.do, tinkerRequest).
//	(b) APICLIENT — a call to an internal/apiclient *Client method that is
//	    TRANSITIVELY a write, on an expression the file itself proves is an
//	    *apiclient.Client. The write-method set is derived from
//	    internal/apiclient source too, so adding a write method there and
//	    calling it from a built-in reds on BOTH halves.
//
// It CANNOT see a write whose method string is computed at runtime, nor one
// issued from outside internal/cli. That bound is named, not hidden: the fence
// this census governs is the one the CLI's own built-ins can reach.
type builtinWriteReceipt struct {
	// File is the repo-relative path; Func the enclosing function name.
	File string
	Func string
	// Sites is how many write call sites the derivation finds in Func. It is
	// part of the key on purpose: runSeed issues TWO mutate POSTs (the batch
	// and the --publish follow-up) and a fence on one is not a fence on both.
	Sites int
	// Endpoint names what is written, for a reader who is not going to open
	// the file.
	Endpoint string
	// Class is machineRendered when the receipt reaches a caller as structured
	// output (-o json/yaml, renderRaw, emitStructured) or as a number a script
	// can read back; humanOnly when it only ever reaches a terminal.
	//
	// The class does NOT decide whether the receipt is screened — a human line
	// that lies is still a lie. It decides how loud the lie is, and therefore
	// the order this census was worked in.
	Class string
	// Disposition is the decision, and every row carries exactly one:
	//
	//	dispScreened   — the 2xx goes through screenBuiltinWriteReceipt, i.e.
	//	                 through writeReceiptVerdict, the ONE verdict function.
	//	dispCannotLie  — the receipt is STRUCTURALLY unable to lie: the success
	//	                 line is derived from a decoded typed field the server
	//	                 must supply, so an empty/HTML/null/error-envelope body
	//	                 cannot produce it. Why is the proof.
	//	dispOutOfFence — a write to a NON-Barkpark API (Hetzner, Vercel's own
	//	                 control plane) or a surface with its own census. Named
	//	                 so the population is complete; not screened here.
	Disposition string
	// Why is the one-sentence justification. For dispCannotLie it must name
	// the field the server has to supply; for dispOutOfFence, the other owner.
	Why string
}

const (
	machineRendered = "machine-rendered"
	humanOnly       = "human-only"

	dispScreened   = "screened"
	dispCannotLie  = "cannot-lie"
	dispOutOfFence = "out-of-fence"
)

// builtinWriteCensus is the whole built-in write population. Sorted by file.
var builtinWriteCensus = []builtinWriteReceipt{
	// ---- chat ------------------------------------------------------------
	{
		File: "internal/cli/chat_cmd.go", Func: "runChatUnarchive", Sites: 1,
		Endpoint: "POST /v1/chat/sessions/:id/unarchive", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the SAME shape #15917 fenced on the MCP side: chatArchiveFlip json.Unmarshals a 200 into ChatSession, " +
			"and {}, null and {\"result\":null} all decode to a ZERO session with a nil error — printed as " +
			"`unarchived   untitled session` at rc=0.",
	},
	// ---- chat-host -------------------------------------------------------
	{
		File: "internal/cli/chat_host_cmd.go", Func: "chatHostPost", Sites: 1,
		Endpoint: "POST /w/:ws/v1/chat-hosts/enrollments | /:id/enrollment", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "its one caller, mintChatHostCode, reports a code only on HTTP 201 AND a decoded non-empty host.id AND " +
			"enrollment_token; {}, null, HTML or a 201 missing either field is `the server answered HTTP 201 without a host and a code`.",
	},
	{
		File: "internal/cli/chat_host_cmd.go", Func: "chatHostDelete", Sites: 1,
		Endpoint: "DELETE /w/:ws/v1/chat-hosts/:id", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "its one caller, runChatHostRevoke, says Revoked only on HTTP 200 AND a decoded host.id equal to the id it sent " +
			"AND host.revoked == true; anything else is `without the revoked host; run bp chat-host list to check`.",
	},
	// ---- cloud / hetzner: their own census (hzResDone), classified only ----
	{
		File: "internal/cli/cloud/dns.go", Func: "newUpsertRequest", Sites: 1,
		Endpoint: "POST <hetzner-dns>/records", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "Hetzner's DNS API, not Barkpark — the write fence's verdict is about Barkpark receipt shapes.",
	},
	{
		File: "internal/cli/cloud/dns.go", Func: "newDeleteByIDRequest", Sites: 1,
		Endpoint: "DELETE <hetzner-dns>/records/:id", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "Hetzner's DNS API, not Barkpark.",
	},
	{
		File: "internal/cli/cloud_support_cmd.go", Func: "stepRosterRow", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "the cloud/support surface carries its own receipt census (hzResDone); classified here, screened there.",
	},
	{
		File: "internal/cli/cloud_support_cmd.go", Func: "stepBind", Sites: 2,
		Endpoint: "POST /v1/fleet/support-tokens; POST <cp>/v1/fleet/supports", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "cloud/support census (hzResDone).",
	},
	{
		File: "internal/cli/cloud_support_cmd.go", Func: "stepToken", Sites: 1,
		Endpoint: "DELETE /v1/fleet/support-tokens/:id", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "cloud/support census (hzResDone).",
	},
	{
		File: "internal/cli/cloud_support_cmd.go", Func: "stepRoster", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "cloud/support census (hzResDone).",
	},
	{
		File: "internal/cli/cloud_support_cmd.go", Func: "stepCPRow", Sites: 1,
		Endpoint: "DELETE <cp>/v1/fleet/supports/:id", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "cloud/support census (hzResDone).",
	},
	{
		File: "internal/cli/cloud_support_cmd.go", Func: "supportTokenProbe", Sites: 1,
		Endpoint: "POST /v1/fleet/support-tokens (probe)", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "cloud/support census (hzResDone); a reachability probe, whose only output is the status.",
	},
	// ---- cloud workspace transfer ----------------------------------------
	{
		File: "internal/cli/cloud_workspace_cmd.go", Func: "runCloudWorkspaceImport", Sites: 1,
		Endpoint: "POST <base>/api/workspaces/:slug/import", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the machine view is out.renderRaw(body) VERBATIM — an HTML proxy page on a 200 was echoed as the " +
			"import receipt at rc=0, and the human view's importCounts({}) printed `0 rows across 0 tables` as a success.",
	},
	{
		File: "internal/cli/cloud_workspace_cmd.go", Func: "putOneBlob", Sites: 1,
		Endpoint: "PUT <base>/api/workspaces/:slug/media/blob/:path", Class: humanOnly,
		Disposition: dispCannotLie,
		Why: "the success path REQUIRES a `bytes` number the server echoed AND requires it to equal the bytes sent; " +
			"a nil `bytes` is already `target accepted the blob but echoed no byte count — the transfer cannot be verified`.",
	},
	// ---- cmux ------------------------------------------------------------
	{
		File: "internal/cli/cmux_dispatch.go", Func: "runCmuxDispatch", Sites: 1,
		Endpoint: "POST /v1/tasks/:id/claim (TaskClaimResources)", Class: humanOnly,
		Disposition: dispCannotLie,
		Why: "TaskClaimResources reports a WON claim only on env.OK==true AND a decoded doc.claim.epoch>0; " +
			"{}, null and {\"result\":null} decode to ok:false (a SKIP, not a success), a non-JSON body fails " +
			"taskPostRaw's decode, and an ok:true carrying no positive epoch is an explicit hard error.",
	},
	{
		File: "internal/cli/cmux_hook.go", Func: "hookPreToolUse", Sites: 1,
		Endpoint: "POST /v1/tasks/:id/pulse (TaskPulse)", Class: humanOnly,
		Disposition: dispCannotLie,
		Why: "TaskPulse goes through taskPost, which refuses anything but ok:true, and then REQUIRES a decoded " +
			"doc.claim.epoch>0 — `pulse …: server returned no fencing epoch`.",
	},
	{
		File: "internal/cli/cmux_hook.go", Func: "hookReclaimEpoch", Sites: 1,
		Endpoint: "POST /v1/tasks/:id/claim (TaskClaimN)", Class: humanOnly,
		Disposition: dispCannotLie,
		Why:         "TaskClaimN: same taskPost ok:true wall plus the same doc.claim.epoch>0 requirement.",
	},
	{
		File: "internal/cli/cmux_hook.go", Func: "hookCloseAtEpoch", Sites: 1,
		Endpoint: "POST /v1/tasks/:id/close (TaskCloseN)", Class: humanOnly,
		Disposition: dispCannotLie,
		Why: "TaskCloseN goes through taskPost: the success line needs `ok:true`, which only the server can supply. " +
			"{} / null / {\"result\":null} all decode to ok:false and become an error; a non-JSON or empty body " +
			"fails the envelope decode outright.",
	},
	// ---- doc ---------------------------------------------------------------
	{
		File: "internal/cli/doc_duplicate_cmd.go", Func: "runDocDuplicate", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the receipt is the new document's id, which a script reads back; the 2xx goes through " +
			"screenBuiltinWriteReceipt, and a body with no results[0].id is then refused, not printed as an empty id.",
	},
	{
		File: "internal/cli/doc_groq_cmd.go", Func: "docGroqPost", Sites: 1,
		Endpoint: "POST /w/:ws/p/:proj/v2025-02-19/data/query/:dataset (a read)", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "it writes nothing: it is the GROQ read, sent as a POST only when the query is too long for a URL, and " +
			"the server's read_post is the GET's read action; there is no write receipt to lie, and the answer prints " +
			"through the same docGroqRun as the GET's.",
	},
	{
		File: "internal/cli/publish_review.go", Func: "fetchPublishReview", Sites: 1,
		Endpoint: "POST /v1/data/publish-review/:dataset", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "it writes nothing: the route returns a review and saves none. Its callers go on only when parsePublishReview " +
			"finds id, type, a signed review, before and result; {}, null or HTML is `the server's review could not be read`.",
	},
	// ---- hetzner control plane -------------------------------------------
	{
		File: "internal/cli/hetzner_instance_cmd.go", Func: "Deprovision", Sites: 1,
		Endpoint: "POST <cp>/v1/internal/barkparks/:id/deprovision", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "the cloud control-plane surface, which has its own receipt census (hzResDone).",
	},
	{
		File: "internal/cli/hetzner_instance_cmd.go", Func: "Adopt", Sites: 1,
		Endpoint: "POST <cp>/v1/internal/barkparks", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "cloud control-plane census (hzResDone).",
	},
	// ---- import ----------------------------------------------------------
	{
		File: "internal/cli/import_parallel.go", Func: "importSendBatch", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset (one batch of a bp import restore)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr (a poisoned receipt is rendered by screenBuiltinWriteReceipt " +
			"in importOutcome.render), and the batch then counts as applied only when migrateBatchWritten reads a " +
			"results array as long as the mutations sent; the `applied` number in the receipt is the sum of those " +
			"confirmed batches, never len(rows).",
	},
	{
		File: "internal/cli/import_sanity.go", Func: "uploadOne", Sites: 1,
		Endpoint: "POST /v1/media/:dataset/upload (one asset of a bp import from a Sanity export)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr, and the asset counts as uploaded only when the receipt " +
			"decodes a non-empty result.assetDocId; that id is what the imported documents reference, so an empty " +
			"or HTML 200 refuses the import before any document is written.",
	},
	// ---- instance up: Microsoft Graph and Entra, not Barkpark -------------
	{
		File: "internal/cli/instance_up_entra.go", Func: "", Sites: 1,
		Endpoint: "POST login.microsoftonline.com/:tenant/oauth2/v2.0/token (does Entra accept the new client secret)", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why: "a token request to Entra's own endpoint, owned by Microsoft; instanceUpSecretAccepted only reads " +
			"whether the status is 200 and writes nothing Barkpark keeps.",
	},
	{
		File: "internal/cli/instance_up_entra.go", Func: "entraSecret", Sites: 1,
		Endpoint: "POST graph.microsoft.com/v1.0/applications/:id/addPassword (the client secret of the app entra.bicep made)", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why: "a write to Microsoft Graph, not Barkpark; the step counts the secret as made only when the reply " +
			"decodes a non-empty secretText, which it writes to the secret file.",
	},
	{
		File: "internal/cli/media_copy.go", Func: "deleteTargetMedia", Sites: 1,
		Endpoint: "DELETE /v1/media/:dataset/:id?force=true (bp import --media --replace-media)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr, and the file counts as deleted only when the receipt " +
			"decodes result.deleted equal to the id sent, so an empty or HTML 200 stops the import before the " +
			"upload and before any document is written.",
	},
	{
		File: "internal/cli/media_copy.go", Func: "uploadOne", Sites: 1,
		Endpoint: "POST /v1/media/:dataset/upload (one file of a bp import --media)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr, and the file counts as uploaded only when the receipt " +
			"decodes result.id equal to the exported asset id and result.sha1 equal to the exported SHA-1, so an " +
			"empty or HTML 200 refuses the import before any document is written.",
	},
	{
		File: "internal/cli/media_upload_batch.go", Func: "uploadMediaBatchFile", Sites: 1,
		Endpoint: "POST /v1/media/:dataset/upload (one file of a bp media upload batch)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr, and the file counts as uploaded only when the receipt " +
			"decodes a non-empty result.id, so an empty or HTML 200 is a failed line and a non-zero exit.",
	},
	{
		File: "internal/cli/schema_copy.go", Func: "applySchemas", Sites: 1,
		Endpoint: "POST /v1/schemas/:dataset (one schema of a bp import --schemas)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr, and the schema counts as applied only when the receipt " +
			"decodes a name equal to the name sent, so an empty or HTML 200 stops the import before any media " +
			"or document is written.",
	},
	{
		File: "internal/cli/schema_sync_cmd.go", Func: "deleteSchemaForPush", Sites: 1,
		Endpoint: "DELETE /v1/schemas/:dataset/:name (one schema of a bp schema push --prune)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx goes through builtinWriteReceiptErr, and the schema counts as deleted only when the receipt " +
			"decodes a deleted name equal to the name sent, so an empty or HTML 200 stops the push and is not " +
			"reported as a delete.",
	},
	// ---- migrate ---------------------------------------------------------
	{
		File: "internal/cli/migrate_cmd.go", Func: "migrateSchemas", Sites: 1,
		Endpoint: "POST /v1/schemas/:dataset", Class: machineRendered,
		Disposition: dispScreened,
		Why: "count++ fires on the 2xx STATUS alone and nothing reads the body, so an empty 200 or an HTML page " +
			"per schema printed `✓ schemas: N POSTed to target` and put N in the -o json receipt.",
	},
	{
		File: "internal/cli/migrate_cmd.go", Func: "migrateWriteBatch", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "migrateBatchWritten counts the SERVER's `results` array and errors when it is absent or unparsable " +
			"(`we could not tell` must never be reported as `all of them landed`); every poison body yields a nil " +
			"Results or a decode error, and migrateTypeReceipt then refuses the checkmark on a short write.",
	},
	// ---- paper working copy ----------------------------------------------
	{
		File: "internal/cli/paper_wc_cmd.go", Func: "runPaperPush", Sites: 1,
		Endpoint: "POST /v1/plugins/bulldocs/papers/:slug/sync (PaperSync)", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "PaperSync unmarshals the 200 and then refuses on `!result.OK` — `server answered 200 without ok:true` — " +
			"so every poison body (empty, null, {}, {\"result\":null}, HTML, ok:false error envelope) is already a " +
			"non-zero exit before any receipt renders.",
	},
	{
		File: "internal/cli/paper_wc_cmd.go", Func: "runPaperPushCheck", Sites: 1,
		Endpoint: "POST /v1/plugins/bulldocs/papers/validate (dry-run)", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "the verdict is `valid:true`, a field only the server can set: an unparsable body is an explicit " +
			"`unparsable validate reply` refusal, and every readable poison leaves valid=false → exitGeneric.",
	},
	// ---- seed ------------------------------------------------------------
	{
		File: "internal/cli/seed_cmd.go", Func: "runSeed", Sites: 2,
		Endpoint: "POST /v1/data/mutate/:dataset (batch, then --publish batch)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the LOUDEST hole in the population: both counts in the receipt are LOCAL (len(docs), and ids read off " +
			"the documents we sent), so `{\"ok\":true,\"count\":3,\"ids\":[…],\"published\":true}` printed at rc=0 " +
			"over an empty 200, a proxy page or an error envelope on a 2xx. Nothing in it was ever a measurement.",
	},
	// ---- token mint ------------------------------------------------------
	{
		File: "internal/cli/token_create_cmd.go", Func: "runTokenCreate", Sites: 1,
		Endpoint: "POST /w/:ws/p/:project/v1/tokens (or /v1/tokens/elevated for write/admin)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx runs through screenBuiltinWriteReceipt BEFORE any receipt renders, and the render then " +
			"REQUIRES three server-only fields (parseTokenMintReceipt: a non-empty `token`, a non-empty " +
			"`permissions` and a non-empty `workspace`) — the receipt's whole claim is which TIER landed in which " +
			"WORKSPACE, so a body that names neither must not be able to print it. The second site is the " +
			"--dry-run preview (task-7dc7985e5b44b9a6), which names POST and sends nothing.",
	},
	{
		File: "internal/cli/instance_admin_token_cmd.go", Func: "runInstanceAdminToken", Sites: 1,
		Endpoint: "POST /w/:ws/p/:project/v1/tokens/elevated (bearer: Cloud's stored instance credential)", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx runs through screenBuiltinWriteReceipt, then parseTokenMintReceipt REQUIRES the server's `token`, " +
			"`permissions` and `workspace` before anything is written to a sink or the config — a body that names " +
			"none of them cannot install a credential or print a receipt.",
	},
	{
		File: "internal/cli/instance_studio_token_cmd.go", Func: "studioTokenMint", Sites: 1,
		Endpoint: "POST /v1/auth/studio-tokens", Class: machineRendered,
		Disposition: dispScreened,
		Why: "the 2xx runs through screenBuiltinWriteReceipt, then parseTokenMintReceipt REQUIRES the server's `token`, " +
			"`permissions` and `workspace` before the BARKPARK_TOKEN line prints.",
	},
	{
		File: "internal/cli/login_sso.go", Func: "ssoExchange", Sites: 1,
		Endpoint: "POST /v1/auth/sso/exchange", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "anything but 201 is an error, and the body must carry a non-empty `token` before bp saves a session " +
			"or prints the signed-in receipt; the email and expiry it prints come from the same body.",
	},
	{
		File: "internal/cli/login_sso.go", Func: "ssoLogout", Sites: 1,
		Endpoint: "DELETE /v1/auth/logout", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "the receipt says the server revoked the session only when the 2xx body's `revoked` count is at least 1; " +
			"any other answer is reported as an unconfirmed revoke.",
	},
	// ---- task create -----------------------------------------------------
	{
		File: "internal/cli/tasks_create_committed_fault.go", Func: "sendTaskMutationsFull", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset (create, then publish)", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "the caller renders nothing without firstMutationRecord, which REQUIRES a server-generated id out of " +
			"`results[0].id` — `task create: server returned no id` — and the publish arm repeats it on its own " +
			"response (`the publish response carried no result`). The one exception is a publish 5xx the server " +
			"marks `Idempotency-Committed: true`: the id is the one the create already returned, and the receipt " +
			"says published because the server says the publish committed (task-dbee0d3a56ab4459).",
	},
	// ---- task next -------------------------------------------------------
	{
		File: "internal/cli/tasks_next_cmd.go", Func: "runTaskNextFrontier", Sites: 1,
		Endpoint: "POST /v1/tasks/:id/claim (TaskClaimResources)", Class: machineRendered,
		Disposition: dispCannotLie,
		Why: "the filing named this one FIRST, and it is already safe: TaskClaimResources emits a claim only on " +
			"ok:true AND doc.claim.epoch>0, so the frontier receipt cannot print an epoch the server did not send.",
	},
	// ---- tinker REPL -----------------------------------------------------
	{
		File: "internal/cli/tinker_cmd.go", Func: "runTinker", Sites: 1,
		Endpoint: "POST /v1/data/mutate/:dataset (REPL `mutate`)", Class: humanOnly,
		Disposition: dispScreened,
		Why: "tinkerRequest ends in out.renderRaw(respBody) — an empty 200 printed NOTHING and returned to the " +
			"prompt, which in a REPL reads as `it worked`.",
	},
	// ---- vercel deploy flow ----------------------------------------------
	{
		File: "internal/cli/vercel_cmd.go", Func: "vercelEnsureWorkspace", Sites: 1,
		Endpoint: "POST <base>/api/workspaces", Class: humanOnly,
		Disposition: dispScreened,
		Why:         "`✓ workspace '%s' created` is printed off the 2xx status alone; the body is read only on failure.",
	},
	{
		File: "internal/cli/vercel_cmd.go", Func: "vercelApplySchema", Sites: 1,
		Endpoint: "POST /v1/schemas/:dataset", Class: humanOnly,
		Disposition: dispScreened,
		Why:         "`✓ schema applied` is printed off the 2xx status alone.",
	},
	{
		File: "internal/cli/vercel_cmd.go", Func: "vercelSeed", Sites: 2,
		Endpoint: "POST /v1/data/mutate/:dataset (seed, then publish)", Class: humanOnly,
		Disposition: dispScreened,
		Why: "`✓ seeded` and `✓ published %d document(s)` are both printed off the 2xx status; the published count " +
			"is len(ids) read out of the LOCAL seed file, never out of the response.",
	},
	{
		File: "internal/cli/vercel_cmd.go", Func: "vercelMintReadToken", Sites: 1,
		Endpoint: "POST /v1/tokens", Class: humanOnly,
		Disposition: dispCannotLie,
		Why: "the function's whole product is the server's `token` string: an unparsable body is a `parse mint " +
			"response` error and an empty token is `mint token: server returned no token`.",
	},
	{
		File: "internal/cli/vercel_cmd.go", Func: "vercelDisableProtection", Sites: 1,
		Endpoint: "PATCH https://api.vercel.com/v9/projects/:id", Class: humanOnly,
		Disposition: dispOutOfFence,
		Why:         "Vercel's own API, not Barkpark — a Barkpark receipt verdict has nothing to say about its bodies.",
	},
}
