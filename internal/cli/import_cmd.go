package cli

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/FRIKKern/barkpark/internal/apiclient"
	"github.com/FRIKKern/barkpark/internal/manifest"
)

// importMaxMutations is the per-request mutation cap the server enforces in
// BarkparkWeb.Plugs.RequireWithinQuota (@max_mutations 1_000, a 422
// batch_too_large above it).
const importMaxMutations = 1000

// importMaxRequestBytes is the default /v1/data body cap. The endpoint caps a
// /v1/data body at three documents at the per-document cap
// (endpoint.ex data_body_length/0: min(DocumentSize.max_bytes() * 3, 100 MB)),
// and the per-document default is 10_000_000 bytes, so the default body cap is
// 30_000_000 bytes. A server configured with a smaller document cap has a
// smaller body cap; --batch-bytes lowers the client side to match.
const importMaxRequestBytes = 30_000_000

// importDefaultBatchBytes is the size a batch is packed to when --batch-bytes
// is not given. It is well under importMaxRequestBytes on purpose
// (task-1e302921c7545cb0): on 2026-11-06 and 2026-11-18 the first 30 MB batch
// to a new Azure box stalled, and both runs finished with --batch-bytes
// 5000000. A single document bigger than this still goes alone in its own
// request, up to importMaxRequestBytes.
const importDefaultBatchBytes = 5_000_000

// importServerOwnedKeys are the envelope keys the server writes and a restore
// must not send back: Barkpark.Content.Envelope's reserved set minus _id and
// _type, which name the document. It is the same list the old manual recipe in
// `bp export --help` deleted with jq.
var importServerOwnedKeys = []string{"_rev", "_draft", "_publishedId", "_createdAt", "_updatedAt"}

// importBodyPrefix opens every mutate body. `restore: true`
// (task-419052f535f92f4b) asks the server to write each created document as
// exported: no schema initial values, no layout scaffold and no derived title.
// A server older than the flag ignores it and names it in a
// mutate.unknown_key warning, which the import reports once.
const importBodyPrefix = `{"restore":true,"mutations":[`

// importRow is one document line of the NDJSON backup.
type importRow struct {
	Line   int    // 1-based physical line in the file
	ID     string // the exported _id, drafts.<id> for a draft row
	Type   string
	Draft  bool
	Action string // create | overwrite | skip
	// doc is the document as sent: the exported object with the server-owned
	// keys removed. The Sanity and --media steps rewrite it before the
	// mutations are encoded from it.
	doc []byte
	// mutations are the encoded mutation objects for this row (importEncodeRow):
	// one direct publish for a published row, one createOrReplace for a draft
	// row, or createOrReplace + publish for a published row whose type the
	// server refuses the direct publish for. A row's mutations always travel in
	// the same batch, so a row is applied whole or not at all.
	mutations [][]byte
	// ord is the row's place in apply order; inflight marks a row an earlier
	// run sent without seeing it confirmed (from the resume journal).
	ord      int
	inflight bool
}

// importBatch is a run of rows sent as one /v1/data/mutate request.
type importBatch struct {
	rows      []*importRow
	mutations int
	body      []byte
}

// runImport restores a `bp export` NDJSON backup into the active dataset
// (`bp import <file.ndjson>`). It keeps the semantics of the manual recipe that
// `bp export --help` used to print: a published row becomes createOrReplace +
// publish, a drafts.<id> row becomes createOrReplace on that draft id and stays
// a draft, published rows go first, and the server-owned keys are dropped. It
// adds what a shell recipe cannot: a dry run, a refusal for ids that already
// exist, batching under the mutate limits, and a resumable failure point.
func runImport(out *writer, g globals, ctx manifest.Context, args []string) int {
	if g.help {
		usageImport(out, true)
		return exitOK
	}
	var path string
	overwrite := false
	missing := false
	dryRun := g.dryRun
	yes := g.yes
	fromLine := 0
	batchBytes, requestCap := importDefaultBatchBytes, importMaxRequestBytes
	mediaDir := ""
	schemasPath := ""
	replaceMedia := false
	concurrency, assetConcurrency := importDefaultConcurrency, importDefaultAssetConcurrency
	twoStep, noResume := false, false
	i := 0
	for i < len(args) {
		a := args[i]
		key, inlineVal, hasInline := splitFlagToken(a)
		switch key {
		case "--overwrite":
			overwrite = true
			i++
		case "--missing":
			missing = true
			i++
		case "--dry-run":
			dryRun = true
			i++
		case "--yes":
			yes = true
			i++
		case "--replace-media":
			replaceMedia = true
			i++
		case "--two-step-publish":
			twoStep = true
			i++
		case "--no-resume":
			noResume = true
			i++
		case "--concurrency", "--asset-concurrency":
			v, ni, err := flagValue(args, i, inlineVal, hasInline, key)
			if err != nil {
				return usageErrf(out, func() { usageImport(out, false) }, "%v", err)
			}
			n, err := strconv.Atoi(v)
			if err != nil || n < 1 || n > importMaxConcurrency {
				return usageErrf(out, func() { usageImport(out, false) }, "invalid %s %q (want 1 to %d)", key, v, importMaxConcurrency)
			}
			if key == "--concurrency" {
				concurrency = n
			} else {
				assetConcurrency = n
			}
			i = ni
		case "--from-line":
			v, ni, err := flagValue(args, i, inlineVal, hasInline, "--from-line")
			if err != nil {
				return usageErrf(out, func() { usageImport(out, false) }, "%v", err)
			}
			n, err := strconv.Atoi(v)
			if err != nil || n < 1 {
				return usageErrf(out, func() { usageImport(out, false) }, "invalid --from-line %q (want a line number, 1 or more)", v)
			}
			fromLine = n
			i = ni
		case "--media":
			v, ni, err := flagValue(args, i, inlineVal, hasInline, "--media")
			if err != nil {
				return usageErrf(out, func() { usageImport(out, false) }, "%v", err)
			}
			mediaDir = v
			i = ni
		case "--schemas":
			v, ni, err := flagValue(args, i, inlineVal, hasInline, "--schemas")
			if err != nil {
				return usageErrf(out, func() { usageImport(out, false) }, "%v", err)
			}
			schemasPath = v
			i = ni
		case "--batch-bytes":
			v, ni, err := flagValue(args, i, inlineVal, hasInline, "--batch-bytes")
			if err != nil {
				return usageErrf(out, func() { usageImport(out, false) }, "%v", err)
			}
			n, err := strconv.Atoi(v)
			if err != nil || n < 1024 {
				return usageErrf(out, func() { usageImport(out, false) }, "invalid --batch-bytes %q (want a byte count, 1024 or more)", v)
			}
			batchBytes, requestCap = n, n
			i = ni
		default:
			if strings.HasPrefix(a, "-") && a != "-" {
				return usageErrf(out, func() { usageImport(out, false) },
					"unknown import flag %q (want --dry-run / --overwrite / --missing / --from-line / --batch-bytes / --concurrency / --asset-concurrency / --two-step-publish / --no-resume / --media / --replace-media / --schemas / --yes)", a)
			}
			if path != "" {
				return usageErrf(out, func() { usageImport(out, false) }, "import takes one file; got %q and %q", path, a)
			}
			path = a
			i++
		}
	}
	if path == "" {
		return usageErrf(out, func() { usageImport(out, false) }, "import needs the NDJSON file a `bp export` wrote")
	}
	if missing && overwrite {
		return usageErrf(out, func() { usageImport(out, false) }, "--missing skips the documents that exist and --overwrite replaces them; give one")
	}
	if replaceMedia && mediaDir == "" {
		return usageErrf(out, func() { usageImport(out, false) }, "--replace-media works only with --media <dir>")
	}

	dataset := ctx.Dataset
	if dataset == "" {
		dataset = "production"
	}
	scope := exportScope(manifest.Context{Workspace: ctx.Workspace, Project: ctx.Project, Dataset: dataset})

	// A `sanity dataset export` tarball is read through its rewritten
	// data.ndjson; its assets upload after the refusal and confirmation
	// checks below, so a refused import uploads nothing.
	src := path
	var sanity *sanityImport
	if importIsSanityTarball(path) {
		// A Portable Text body becomes PortableDoc only on a field the target
		// declares as the block editor, so the target's schemas are read first.
		blocks, err := sanityFetchBlocksFields(ctx, dataset)
		if err != nil {
			return useError(out, "request_failed",
				fmt.Sprintf("import: cannot read the schemas of %s: %v. Nothing was written.", scope, err), exitGeneric)
		}
		s, err := sanityPrepare(path, scope, blocks)
		if err != nil {
			return useError(out, "validation_failed", fmt.Sprintf("import: %s: %v. Nothing was written.", path, err), exitValidation)
		}
		defer s.cleanup()
		sanity, src = s, s.ndjson
	} else if code := importCheckSidecar(out, path); code != exitOK {
		return code
	}

	var media *importMedia
	if mediaDir != "" {
		if sanity != nil {
			return usageErrf(out, nil, "--media reads a `bp export --media` directory and cannot be combined with a Sanity tarball")
		}
		m, err := readImportMedia(mediaDir)
		if err != nil {
			return useError(out, "validation_failed", fmt.Sprintf("import: %v. Nothing was written.", err), exitValidation)
		}
		media = m
	}

	var schemas *schemaCopyFile
	if schemasPath != "" {
		sc, err := readSchemaCopy(schemasPath)
		if err != nil {
			return useError(out, "validation_failed", fmt.Sprintf("import: %v. Nothing was written.", err), exitValidation)
		}
		schemas = sc
	}

	rows, err := importReadRows(src)
	if err != nil {
		return useError(out, "validation_failed", fmt.Sprintf("import: %s: %v. Nothing was written.", path, err), exitValidation)
	}
	ordered := importApplyOrder(rows)

	// --from-line names the row a failed run stopped at. Everything the import
	// applies BEFORE that row in apply order is skipped, which is exactly the
	// set the failed run already wrote.
	if fromLine > 0 {
		start := -1
		for k, r := range ordered {
			if r.Line == fromLine {
				start = k
				break
			}
		}
		if start < 0 {
			return usageErrf(out, nil, "--from-line %d: %s has no document on line %d", fromLine, path, fromLine)
		}
		for _, r := range ordered[:start] {
			r.Action = "skip"
		}
	}

	// The resume journal (<file>.import-journal.ndjson) names the rows an
	// earlier run against this server and scope confirmed, and the rows it
	// sent without seeing an answer. Confirmed rows are skipped; a sent row the
	// target now holds is that run's own write, so it is overwritten rather
	// than refused.
	journal, err := openImportJournal(path, src, ctx.Server, scope, noResume)
	if err != nil {
		return useError(out, "validation_failed", fmt.Sprintf("import: %v. Nothing was written.", err), exitValidation)
	}
	resumed := journal.apply(ordered)
	if resumed > 0 && !out.machineOut() {
		out.errf("import: resuming: %d document(s) an earlier run confirmed are skipped (%s; --no-resume starts over)", resumed, journal.path)
	}

	existing, err := importTargetIDs(ctx, dataset)
	if err != nil {
		return useError(out, "request_failed",
			fmt.Sprintf("import: cannot read the ids already in %s: %v. Nothing was written.", scope, err), exitGeneric)
	}

	// A schema file from an older export may hold array and reference
	// members cut down to type, to and name. Applying it would replace the
	// nested fields the target stores for those members, so it is refused
	// before anything is written, in the dry run too.
	if schemas != nil {
		cuts, err := checkSchemaCopyCut(ctx, dataset, schemas)
		if err != nil {
			return useError(out, "request_failed",
				fmt.Sprintf("import: cannot read the schemas already in %s: %v. Nothing was written.", scope, err), exitGeneric)
		}
		if len(cuts) > 0 {
			named := make([]string, 0, len(cuts))
			for _, c := range cuts {
				named = append(named, c.Schema+" ("+strings.Join(c.Fields, ", ")+")")
			}
			details, _ := json.Marshal(map[string]any{"schemas": cuts})
			msg := fmt.Sprintf("import: %s is not marked as the stored schema form, and its members are cut down to type, to and name where %s stores more: %s. Applying it would drop those nested fields. Nothing was written.",
				schemasPath, scope, strings.Join(named, "; "))
			remedy := "export the schemas again with this bp, which reads them as stored, and import that file"
			if !renderErrorEnvelopeRemedy(out, "validation_failed", msg, "", remedy, details, "") {
				out.userErr("%s", msg)
				out.errf("  hint: %s", remedy)
				humanErrorCode(out, "validation_failed")
			}
			return exitValidation
		}
	}

	// The target's media list says which files a stopped run already sent
	// (task-634da0d58fbf2543), so a resumed import skips them.
	if media != nil {
		held, status, body, err := listDatasetMedia(ctx, dataset)
		if err == nil && (status < 200 || status >= 300) {
			err = fmt.Errorf("%s", classifyError(status, body).errorMessage())
		}
		if err != nil {
			return useError(out, "request_failed",
				fmt.Sprintf("import: cannot read the media already in %s: %v. Nothing was written.", scope, err), exitGeneric)
		}
		media.plan(held, replaceMedia)
	}

	var collisions []string
	for _, r := range ordered {
		if r.Action == "skip" {
			continue
		}
		if importCollides(r, existing) {
			r.Action = "overwrite"
			// The asset document of a file this import uploads is created by
			// the upload, so it is overwritten on every run, not refused.
			// --missing skips every other row the target already holds, as
			// Sanity's `dataset import --missing` does, including a row an
			// earlier run sent without an answer: someone else may have
			// written that id since. Without --missing such a row is
			// overwritten, not refused as a collision with its own write.
			if media == nil || !media.owns(r) {
				if missing {
					r.Action = "skip"
				} else if !r.inflight {
					collisions = append(collisions, r.ID)
				}
			}
		} else {
			r.Action = "create"
		}
	}

	importEncodeRows(ordered, twoStep)
	batches, err := importBatches(ordered, batchBytes, requestCap, 0)
	if err != nil {
		return useError(out, "validation_failed", fmt.Sprintf("import: %v. Nothing was written.", err), exitValidation)
	}

	refused := len(collisions) > 0 && !overwrite
	if dryRun {
		// The dry run predicts the real run: when it would be refused, the
		// report says so and the exit code is the refusal's.
		var refusedIDs []string
		if refused {
			refusedIDs = collisions
		}
		if schemas != nil && !out.machineOut() {
			out.outf("dry run: %d schema(s) from %s would be applied to %s first", len(schemas.Schemas), schemasPath, scope)
		}
		if media != nil && !out.machineOut() {
			out.outf("dry run: from %s, %s", mediaDir, media.planSummary("would be uploaded with their asset ids"))
			if media.refused() {
				out.outf("dry run: %s", media.refusal(scope))
			}
		}
		importRenderPlan(out, path, scope, ordered, len(batches), refusedIDs, sanity, schemas)
		if refused || (media != nil && media.refused()) {
			return exitConflict
		}
		return exitOK
	}

	if media != nil && media.refused() {
		details, _ := json.Marshal(map[string]any{"media": media.differ})
		msg := media.refusal(scope)
		remedy := "re-run with --replace-media to delete the target's file under each id and upload the exported one, or import into an empty dataset"
		if !renderErrorEnvelopeRemedy(out, "conflict", msg, "", remedy, details, "") {
			out.userErr("%s", msg)
			out.errf("  hint: %s", remedy)
			humanErrorCode(out, "conflict")
		}
		return exitConflict
	}

	if refused {
		details, _ := json.Marshal(map[string]any{"ids": collisions})
		msg := fmt.Sprintf("import: %d document(s) in %s already exist in %s and would be replaced: %s. Nothing was written.",
			len(collisions), path, scope, strings.Join(collisions, ", "))
		remedy := "re-run with --overwrite to replace them or --missing to skip them, or import into an empty dataset"
		if !renderErrorEnvelopeRemedy(out, "conflict", msg, "", remedy, details, "") {
			out.userErr("%s", msg)
			out.errf("  hint: %s", remedy)
			humanErrorCode(out, "conflict")
		}
		return exitConflict
	}

	if isProd(ctx, &manifest.Manifest{}) && !yes && !serverDeclaredNonProd(ctx.Server) {
		if !confirmProdWrite(out, manifest.Command{Noun: "import", Verb: path}, ctx) {
			out.errf("aborted: prod write not confirmed")
			return exitUsage
		}
	}

	// The schemas go first: the first one creates the dataset on a new
	// target, and the documents after them are written against them.
	if schemas != nil {
		if err := applySchemas(out, ctx, dataset, schemas); err != nil {
			return useError(out, "request_failed",
				fmt.Sprintf("import: %v. No media or document was written; run the import again to apply the schemas again and continue.", err), exitGeneric)
		}
		if !out.machineOut() {
			out.errf("import: applied %d schema(s) to %s", len(schemas.Schemas), scope)
		}
	}
	if sanity != nil {
		if err := sanity.upload(out, ctx, dataset, scope, assetConcurrency); err != nil {
			return useError(out, "request_failed",
				fmt.Sprintf("import: %v. No document was written; the assets already uploaded are recorded in %s%s and a re-run reuses them.",
					err, path, sanityAssetsSuffix), exitGeneric)
		}
		sanity.resolve(ordered)
		importEncodeRows(ordered, twoStep)
		if _, err = importBatches(ordered, batchBytes, requestCap, 0); err != nil {
			return useError(out, "validation_failed", fmt.Sprintf("import: %v. Nothing was written.", err), exitValidation)
		}
	}
	if media != nil {
		if !out.machineOut() && media.skipped > 0 {
			out.errf("import: %d of %d media file(s) are already on the target and are skipped", media.skipped, len(media.assets))
		}
		if err := media.upload(out, ctx, dataset, assetConcurrency); err != nil {
			return useError(out, "request_failed",
				fmt.Sprintf("import: %v. No document was written; run the import again to resume, the files already uploaded are kept.", err), exitGeneric)
		}
		if err := media.resolve(ordered); err != nil {
			return useError(out, "validation_failed", fmt.Sprintf("import: %v. No document was written.", err), exitValidation)
		}
		importEncodeRows(ordered, twoStep)
		if _, err = importBatches(ordered, batchBytes, requestCap, 0); err != nil {
			return useError(out, "validation_failed", fmt.Sprintf("import: %v. Nothing was written.", err), exitValidation)
		}
	}

	w := &importWriter{
		out: out, ctx: ctx, path: path,
		u:          ctxScopedURL(ctx, "/v1/data/mutate/"+url.PathEscape(dataset)),
		batchBytes: batchBytes, requestCap: requestCap,
		concurrency: concurrency, twoStep: twoStep,
		journal: journal,
	}
	if code := w.run(ordered); code != exitOK {
		return code
	}
	if err := journal.finish(); err != nil && !out.machineOut() {
		out.errf("import: the import finished, but its resume journal could not be cleared: %v", err)
	}
	applied, sent, maxRows := w.applied, w.sent, w.maxRows

	counts := importActionCounts(ordered)
	payload := map[string]any{
		"ok": true, "file": path, "scope": scope, "dry_run": false,
		"applied": applied, "batches": sent, "counts": counts,
	}
	if maxRows > 0 {
		payload["batch_documents"] = maxRows
	}
	payload["concurrency"] = concurrency
	payload["direct_publish"] = !twoStep
	if len(w.twoStepTypes) > 0 {
		payload["two_step_types"] = w.twoStepTypeList()
	}
	if resumed > 0 {
		payload["resumed"] = resumed
	}
	if sanity != nil {
		payload["sanity"] = sanity.summary()
	}
	if schemas != nil {
		payload["schemas"] = len(schemas.Schemas)
	}
	if media != nil {
		payload["media"] = len(media.assets)
		payload["media_uploaded"] = len(media.send)
		payload["media_skipped"] = media.skipped
		payload["media_size_only"] = media.sizeOnly
		if media.replace {
			payload["media_replaced"] = len(media.differ)
		}
	}
	if out.emitStructured(payload) {
		return exitOK
	}
	if media != nil {
		out.outf("%s", media.planSummary("uploaded with their asset ids"))
	}
	out.outf("imported %d documents into %s from %s (%d created, %d overwritten, %d skipped) in %d batch(es)",
		applied, scope, path, counts["create"], counts["overwrite"], counts["skip"], sent)
	if maxRows > 0 {
		out.outf("the server could not finish larger batches, so the import ended at %d documents per batch", maxRows)
	}
	if sanity != nil {
		out.outf("%d asset(s) referenced by %d value(s) point at Barkpark media; %d Sanity system document(s) were not imported",
			len(sanity.assets), sanity.refs, sanity.skipped)
		sanity.reportPortableText(out, false)
	}
	return exitOK
}

// importCheckSidecar refuses a file whose `bp export --out` sidecar disagrees
// with it, because that file is a truncated or edited backup. A file with no
// sidecar (a `bp export > file` redirect) is imported with a note on stderr.
func importCheckSidecar(out *writer, path string) int {
	raw, err := os.ReadFile(path + exportMetaSuffix)
	if err != nil {
		if os.IsNotExist(err) {
			out.errf("import: %s has no %s sidecar, so it cannot be checked for truncation", path, exportMetaSuffix)
			return exitOK
		}
		return useError(out, "validation_failed", fmt.Sprintf("import: cannot read %s%s: %v", path, exportMetaSuffix, err), exitValidation)
	}
	var meta exportMeta
	if err := json.Unmarshal(raw, &meta); err != nil || meta.SHA256 == "" {
		return useError(out, "validation_failed",
			fmt.Sprintf("import: the sidecar %s%s is unreadable. Run `bp export --verify %s` before restoring from it.", path, exportMetaSuffix, path),
			exitValidation)
	}
	sum, docs, _, err := deriveExportDigest(path)
	if err != nil {
		return useError(out, "validation_failed", fmt.Sprintf("import: cannot read %s: %v", path, err), exitValidation)
	}
	if sum != meta.SHA256 || docs != meta.Documents {
		return useError(out, "validation_failed",
			fmt.Sprintf("import: %s does not match its sidecar (%d documents, sidecar says %d). Nothing was written. Run `bp export --verify %s` for the details.",
				path, docs, meta.Documents, path),
			exitValidation)
	}
	return exitOK
}

// importReadRows parses the backup. Each non-empty line must be one JSON
// object with a string _id and _type. The export controller's
// `{"_barkpark_export":"incomplete"}` marker has neither, so a backup the
// server cut short is refused here, before anything is written. The lines are
// read without a size cap because one exported document can be many megabytes.
func importReadRows(path string) ([]*importRow, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	r := bufio.NewReader(f)
	var rows []*importRow
	seen := map[string]int{}
	line := 0
	for {
		raw, rerr := r.ReadBytes('\n')
		if rerr != nil && !errors.Is(rerr, io.EOF) {
			return nil, rerr
		}
		if len(raw) > 0 {
			line++
			if trimmed := bytes.TrimSpace(raw); len(trimmed) > 0 {
				row, err := importParseRow(trimmed, line)
				if err != nil {
					return nil, err
				}
				if prev, dup := seen[row.ID]; dup {
					return nil, fmt.Errorf("line %d repeats the id %q from line %d", line, row.ID, prev)
				}
				seen[row.ID] = line
				rows = append(rows, row)
			}
		}
		if rerr != nil {
			break
		}
	}
	if len(rows) == 0 {
		return nil, fmt.Errorf("the file holds no documents")
	}
	return rows, nil
}

// importParseRow turns one NDJSON line into a row and its mutations. The
// fields are kept as raw JSON so every value round-trips byte for byte; only
// the server-owned keys are removed.
func importParseRow(raw []byte, line int) (*importRow, error) {
	var doc map[string]json.RawMessage
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, fmt.Errorf("line %d is not a JSON object: %v", line, err)
	}
	if _, ok := doc["_barkpark_export"]; ok {
		return nil, fmt.Errorf("line %d is the export's incomplete marker, so the backup was cut short; do not restore from it", line)
	}
	var id, typ string
	if err := json.Unmarshal(doc["_id"], &id); err != nil || id == "" {
		return nil, fmt.Errorf("line %d has no string _id", line)
	}
	if err := json.Unmarshal(doc["_type"], &typ); err != nil || typ == "" {
		return nil, fmt.Errorf("line %d (%s) has no string _type", line, id)
	}
	for _, k := range importServerOwnedKeys {
		delete(doc, k)
	}
	body, err := json.Marshal(doc)
	if err != nil {
		return nil, fmt.Errorf("line %d: %v", line, err)
	}

	row := &importRow{Line: line, ID: id, Type: typ, Draft: strings.HasPrefix(id, "drafts."), doc: body}
	importEncodeRow(row, false)
	return row, nil
}

// importEncodeRow encodes r.doc as the row's mutations. A published row is one
// direct publish, `{"createOrReplace": doc, "publish": true}`
// (task-6e2552cdeb223fa2): the server lands it on the published row in one
// row write, with one revision, event and audit row, and deletes a draft twin
// the way a publish does. With twoStep it is the older createOrReplace on the
// draft id followed by publish, for a type the server refuses the direct
// publish for (papers and system types) or a server without it. A draft row is
// one createOrReplace on its drafts.<id> either way.
func importEncodeRow(r *importRow, twoStep bool) {
	switch {
	case r.Draft:
		r.mutations = [][]byte{importJoin(`{"createOrReplace":`, r.doc, `}`)}
	case twoStep:
		publish, _ := json.Marshal(map[string]any{"publish": map[string]string{"id": r.ID, "type": r.Type}})
		r.mutations = [][]byte{importJoin(`{"createOrReplace":`, r.doc, `}`), publish}
	default:
		r.mutations = [][]byte{importJoin(`{"createOrReplace":`, r.doc, `,"publish":true}`)}
	}
}

func importJoin(prefix string, body []byte, suffix string) []byte {
	b := make([]byte, 0, len(prefix)+len(body)+len(suffix))
	b = append(b, prefix...)
	b = append(b, body...)
	return append(b, suffix...)
}

// importApplyOrder puts every published row before every draft row, keeping
// file order inside each group, so a draft lands on top of its published twin.
func importApplyOrder(rows []*importRow) []*importRow {
	ordered := make([]*importRow, 0, len(rows))
	for _, r := range rows {
		if !r.Draft {
			ordered = append(ordered, r)
		}
	}
	for _, r := range rows {
		if r.Draft {
			ordered = append(ordered, r)
		}
	}
	for k, r := range ordered {
		r.ord = k
	}
	return ordered
}

// importTargetIDs reads every id already in the target dataset, drafts
// included, through the same streamed export `bp export` uses.
func importTargetIDs(ctx manifest.Context, dataset string) (map[string]bool, error) {
	client := apiclient.New(apiclient.Config{
		BaseURL:   ctx.Server,
		Token:     ctx.Token,
		Workspace: ctx.Workspace,
		Project:   ctx.Project,
		Dataset:   dataset,
	})
	ids := map[string]bool{}
	err := client.Export(context.Background(), apiclient.ExportOpts{Perspective: "raw"}, func(line string) error {
		var head struct {
			ID string `json:"_id"`
		}
		if err := json.Unmarshal([]byte(line), &head); err != nil {
			return fmt.Errorf("unreadable export line: %v", err)
		}
		if head.ID != "" {
			ids[head.ID] = true
		}
		return nil
	})
	return ids, err
}

// importCollides reports whether applying r replaces a document the target
// already holds. A published row writes its draft id and then publishes over
// the published id, so either one existing is a collision. A draft row writes
// only its own drafts.<id>.
func importCollides(r *importRow, existing map[string]bool) bool {
	if r.Draft {
		return existing[r.ID]
	}
	return existing[r.ID] || existing["drafts."+r.ID]
}

// importBatches packs the rows that are not skipped into requests of at most
// importMaxMutations mutations, maxBytes body bytes and, when maxRows > 0,
// maxRows documents. A document bigger than maxBytes goes alone in its own
// request when that request fits capBytes, the most the server reads. The body
// is built here from the encoded mutations, so the size checked is the size
// sent. The order inside a batch is set by importBatchBody.
func importBatches(rows []*importRow, maxBytes, capBytes, maxRows int) ([]importBatch, error) {
	var batches []importBatch
	for len(rows) > 0 {
		b, n, err := importNextBatch(rows, maxBytes, capBytes, maxRows)
		if err != nil {
			return nil, err
		}
		rows = rows[n:]
		if len(b.rows) > 0 {
			batches = append(batches, b)
		}
	}
	return batches, nil
}

// importNextBatch packs the first batch of rows under the limits importBatches
// names and reports how many rows it read, skipped rows included. The parallel
// writer packs one batch at a time with it, so a smaller batch size takes
// effect on the next batch it hands out.
func importNextBatch(rows []*importRow, maxBytes, capBytes, maxRows int) (importBatch, int, error) {
	if capBytes < maxBytes {
		capBytes = maxBytes
	}
	var cur importBatch
	curBytes := 0
	const envelope = len(importBodyPrefix + `]}`)
	k := 0
	for ; k < len(rows); k++ {
		r := rows[k]
		if r.Action == "skip" {
			continue
		}
		rowBytes := 0
		for _, m := range r.mutations {
			rowBytes += len(m) + 1 // +1 for the separating comma
		}
		if envelope+rowBytes > capBytes {
			return importBatch{}, 0, fmt.Errorf("the document on line %d (%s) needs %d bytes, over the %d-byte request cap; raise --batch-bytes if the server allows it",
				r.Line, r.ID, envelope+rowBytes, capBytes)
		}
		if len(cur.rows) > 0 && (cur.mutations+len(r.mutations) > importMaxMutations || curBytes+rowBytes > maxBytes ||
			(maxRows > 0 && len(cur.rows) >= maxRows)) {
			break
		}
		if curBytes == 0 {
			curBytes = envelope
		}
		cur.rows = append(cur.rows, r)
		cur.mutations += len(r.mutations)
		curBytes += rowBytes
	}
	if len(cur.rows) == 0 {
		return cur, k, nil
	}
	cur.body = importBatchBody(cur.rows)
	limit := maxBytes
	if len(cur.rows) == 1 {
		limit = capBytes
	}
	if len(cur.body) > limit {
		return importBatch{}, 0, fmt.Errorf("the batch from line %d is %d bytes, over the %d-byte cap", cur.rows[0].Line, len(cur.body), limit)
	}
	return cur, k, nil
}

func importBatchBody(rows []*importRow) []byte {
	var buf bytes.Buffer
	buf.WriteString(importBodyPrefix)
	n := 0
	write := func(m []byte) {
		if n > 0 {
			buf.WriteByte(',')
		}
		buf.Write(m)
		n++
	}
	// Published rows' createOrReplace, then their publishes, then the draft
	// rows. A draft row's createOrReplace must come AFTER the publishes: it
	// writes drafts.<id>, and a publish of <id> later in the same batch would
	// promote that draft's content over the published row.
	for _, r := range rows {
		if !r.Draft {
			write(r.mutations[0])
		}
	}
	for _, r := range rows {
		for _, m := range r.mutations[1:] {
			write(m)
		}
	}
	for _, r := range rows {
		if r.Draft {
			write(r.mutations[0])
		}
	}
	buf.WriteString(`]}`)
	return buf.Bytes()
}

func importActionCounts(rows []*importRow) map[string]int {
	counts := map[string]int{"create": 0, "overwrite": 0, "skip": 0}
	for _, r := range rows {
		counts[r.Action]++
	}
	return counts
}

// importRenderPlan prints the dry-run report: one row per document in apply
// order, with what a real run would do to it.
func importRenderPlan(out *writer, path, scope string, rows []*importRow, batches int, refusedIDs []string, sanity *sanityImport, schemas *schemaCopyFile) {
	counts := importActionCounts(rows)
	docs := make([]map[string]any, 0, len(rows))
	for _, r := range rows {
		docs = append(docs, map[string]any{"line": r.Line, "id": r.ID, "type": r.Type, "draft": r.Draft, "action": r.Action})
	}
	payload := map[string]any{
		"ok": true, "file": path, "scope": scope, "dry_run": true,
		"batches": batches, "counts": counts, "documents": docs,
	}
	if len(refusedIDs) > 0 {
		payload["refused_ids"] = refusedIDs
	}
	if sanity != nil {
		payload["sanity"] = sanity.summary()
	}
	if schemas != nil {
		payload["schemas"] = len(schemas.Schemas)
	}
	if out.emitStructured(payload) {
		return
	}
	if sanity != nil {
		out.outf("dry run: %d asset(s) referenced by %d value(s): %d to upload, %d already uploaded. %d Sanity system document(s) would not be imported.",
			len(sanity.assets), sanity.refs, sanity.pending(), len(sanity.assets)-sanity.pending(), sanity.skipped)
		sanity.reportPortableText(out, true)
	}
	out.outf("dry run: importing %s into %s. Nothing was written.", path, scope)
	for _, r := range rows {
		state := "published"
		if r.Draft {
			state = "draft"
		}
		out.outf("  %-9s line %-6d %-9s %s (%s)", r.Action, r.Line, state, r.ID, r.Type)
	}
	out.outf("%d to create, %d to overwrite, %d to skip, in %d batch(es)",
		counts["create"], counts["overwrite"], counts["skip"], batches)
	if len(refusedIDs) > 0 {
		out.outf("a real run would be refused: %d document(s) already exist: %s. Add --overwrite to replace them or --missing to skip them.",
			len(refusedIDs), strings.Join(refusedIDs, ", "))
	}
}

// usageImport prints the import help. An explicit --help goes to stdout; the
// error paths keep it on stderr.
func usageImport(out *writer, toStdout bool) {
	p := out.errf
	if toStdout {
		p = out.outf
	}
	p("usage: bp import <file.ndjson | sanity-export.tar.gz> [--dry-run] [--overwrite | --missing] [--from-line N] [--batch-bytes N] [--concurrency N] [--asset-concurrency N] [--two-step-publish] [--no-resume] [--media <dir>] [--replace-media] [--schemas <file>] [--yes]")
	p("")
	p("Restore a `bp export` NDJSON backup into the active dataset (set it with -d).")
	p("")
	p("A published row (no `drafts.` prefix) is written straight to its published id")
	p("with the direct publish, {\"createOrReplace\": doc, \"publish\": true}: one row write,")
	p("one revision, and the publish gates still run. A type the server keeps its own")
	p("door for (papers, system types) is sent as createOrReplace + publish instead. A")
	p("draft row (`drafts.<id>`) becomes createOrReplace on that draft id and stays a")
	p("draft. Every published row is confirmed before the first draft row is sent, so a")
	p("draft lands on top of its published twin.")
	p("The server-owned keys _rev, _draft, _publishedId, _createdAt and _updatedAt are")
	p("dropped. When <file>.meta exists, the file must match it or nothing is written.")
	p("Each document is written as exported: the server adds no schema initial values")
	p("and derives no title (the mutate door's restore flag).")
	p("")
	p("flags:")
	p("  --dry-run          report per document whether it would be created, overwritten")
	p("                     or skipped, and write nothing")
	p("  --overwrite        replace documents that already exist in the target. Without it")
	p("                     the import refuses and names the ids that exist")
	p("  --missing          create only the documents the target lacks and skip the ids")
	p("                     it already holds. A published row is skipped when its id or")
	p("                     its draft exists. Cannot be combined with --overwrite")
	p("  --from-line N      resume a failed import: skip every row applied before the row")
	p("                     on line N. A failed batch prints the line to resume from")
	p("  --concurrency N    send up to N batches at once (default 4, at most 32)")
	p("  --asset-concurrency N")
	p("                     upload up to N asset or media files at once (default 6)")
	p("  --two-step-publish send each published row as createOrReplace + publish, for a")
	p("                     server older than the direct publish")
	p("  --no-resume        ignore the resume journal and send every row again")
	p("  --batch-bytes N    request body cap. By default batches are packed to 5000000")
	p("                     bytes, and one bigger document goes alone up to 30000000, the")
	p("                     server default for /v1/data. Lower it for a server with a")
	p("                     smaller document cap")
	p("  --media <dir>      upload the files a `bp export --media <dir>` wrote, with their")
	p("                     asset ids, before the documents. The mediaAsset rows then")
	p("                     overwrite the asset documents the uploads made, with fileInfo")
	p("                     pointing at the target's copy. Run it again to resume. The")
	p("                     import first reads the target's media list and skips each")
	p("                     file the target holds under the same id with the same size,")
	p("                     and the same SHA-1 when both sides have one. It prints how")
	p("                     many it skipped and how many of those it matched by size only")
	p("  --replace-media    with --media: when the target holds an id with another size")
	p("                     or SHA-1, delete the target's file and upload the exported")
	p("                     one. Without it the import refuses and names those ids")
	p("  --schemas <file>   apply the schemas a `bp export --schemas <file>` wrote before")
	p("                     any media or document. Each one is an upsert, so a re-run")
	p("                     applies them again with no change. The first one creates the")
	p("                     dataset. The workspace must exist: `bp workspace create <slug>`")
	p("  --yes              skip the confirmation for a production target")
	p("")
	p("A batch holds at most 1000 mutations and is applied by the server as one")
	p("transaction, so a refused batch applies nothing from that batch. Each batch is")
	p("recorded in <file>" + importJournalSuffix + " when it is sent and when it is")
	p("confirmed. Running the same command again after a stop or a kill skips the")
	p("confirmed rows and overwrites the rows that were sent without an answer; a")
	p("finished import removes its entries. A batch the")
	p("server cannot finish in time (a timeout, 413, 504 or storage_unavailable) is")
	p("sent again at half its documents, down to one, and later batches keep that size.")
	p("After a timeout the next request opens a new connection, and a single document")
	p("that timed out is sent once more before the import stops.")
	p("")
	p("A `sanity dataset export` tarball (.tar.gz or .tgz) imports its data.ndjson. Each")
	p("asset file uploads once as Barkpark media (files with the same SHA-1 upload once")
	p("between them, --asset-concurrency at a time) and every image/file value pointing at")
	p("it is rewritten to {asset: {_type: reference, _ref: <Barkpark asset id>}}. Sanity's")
	p("own sanity.* documents (assets, preview secrets, …) are not imported. Uploads start")
	p("only after the checks above pass; <tarball>.assets.json records each uploaded asset")
	p("per target, so a re-run or a --from-line resume uploads nothing twice. A value whose")
	p("file is missing from the tarball refuses the import before anything is written.")
	p("A Portable Text body on a richText field the target declares as the block editor")
	p("(\"editor\": \"blocks\") becomes PortableDoc: styles, lists, marks and links, and the")
	p("object blocks the field declares. A body holding anything else, or formatting")
	p("PortableDoc cannot carry (an unknown annotation, a nested list, a custom style), is kept")
	p("as it was and named in the report, so no formatting is lost. An internalLink")
	p("becomes a wikilink pinned to the document it references.")
	p("")
	p("  bp import backup.ndjson --dry-run")
	p("  bp import backup.ndjson")
	p("  bp import backup.ndjson --concurrency 8 --batch-bytes 5000000")
	p("  bp import production.tar.gz --dry-run")
}
