package cli

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"sort"
	"sync"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// The parallel write path of `bp import` (task-c3c095c3969e25d2).
//
// Published rows are written with the direct publish (importEncodeRow), and
// the batches go out on up to --concurrency connections at once. Every
// published row is confirmed before the first draft row is sent: a direct
// publish deletes the draft twin of the id it writes, so a draft batch that
// landed first would be lost under its published row.
//
// One goroutine, run, owns the plan, the journal and the writer; the workers
// only send. A worker has an importSender of its own, so a stalled connection
// is dropped for that worker alone (task-1e302921c7545cb0).

const (
	importDefaultConcurrency      = 4
	importDefaultAssetConcurrency = 6
	importMaxConcurrency          = 32
)

// importEncodeRows encodes every row for the write mode.
func importEncodeRows(rows []*importRow, twoStep bool) {
	for _, r := range rows {
		importEncodeRow(r, twoStep)
	}
}

// importWriter sends the import's batches.
type importWriter struct {
	out         *writer
	ctx         manifest.Context
	u           string
	path        string
	batchBytes  int
	requestCap  int
	concurrency int
	twoStep     bool
	journal     *importJournal

	// twoStepTypes are the types the server refused the direct publish for
	// in this run; their rows are sent as createOrReplace + publish.
	twoStepTypes map[string]bool

	// pending rows still to pack, in apply order, and the rows of batches the
	// server could not finish, packed again first at the smaller size.
	pending []*importRow
	retry   []*importRow
	retried map[int]bool // lines of single documents already sent again

	total, applied, sent, maxRows, dispatched int
	restoreWarned                             bool
}

type importJob struct {
	seq       int
	batch     importBatch
	canShrink bool
	canRetry  bool
}

type importResult struct {
	job     importJob
	outcome importOutcome
}

// importOutcome is what the server answered for one batch. A worker decides
// it; run renders it, so only one goroutine writes to the terminal.
type importOutcome struct {
	ok       bool
	slow     string // the server could not finish: send again smaller
	timedOut bool   // a transport error: the worker drops its connections
	err      error  // a transport error that is not retried
	status   int
	body     []byte
	// refusedType names the type the server refused the direct publish for.
	refusedType    string
	restoreUnknown bool
}

func (w *importWriter) run(ordered []*importRow) int {
	var published, drafts []*importRow
	for _, r := range ordered {
		if r.Action == "skip" {
			continue
		}
		w.total++
		if r.Draft {
			drafts = append(drafts, r)
		} else {
			published = append(published, r)
		}
	}
	w.twoStepTypes = map[string]bool{}
	w.retried = map[int]bool{}
	for _, phase := range [][]*importRow{published, drafts} {
		if code := w.phase(phase); code != exitOK {
			return code
		}
	}
	return exitOK
}

// phase sends rows on up to w.concurrency workers and waits for every answer.
// On the first refusal it hands out no more batches, lets the batches in
// flight finish, and reports the earliest row that was not confirmed.
func (w *importWriter) phase(rows []*importRow) int {
	if len(rows) == 0 {
		return exitOK
	}
	w.pending, w.retry = rows, nil
	jobs := make(chan importJob)
	results := make(chan importResult, w.concurrency)
	workers, inflight := 0, 0
	// Every return below runs with no batch in flight: an error stops the
	// hand-out, the loop drains the answers of the batches already sent, and
	// the workers have exited before phase returns, so nothing reaches the
	// target after the import reported its result.
	var wg sync.WaitGroup
	defer func() {
		close(jobs)
		wg.Wait()
	}()
	// fatal is the exit code of an error that stops the run outright (a
	// batch that cannot be packed, a journal that cannot be written); -1
	// while there is none.
	fatal := -1
	stop := func(code string, msg string, exit int) {
		if fatal < 0 {
			fatal = useError(w.out, code, msg, exit)
		}
	}

	type failure struct {
		job     importJob
		outcome importOutcome
	}
	var failed []failure
	confirmed := map[int]bool{}

	for {
		for len(failed) == 0 && fatal < 0 && inflight < w.concurrency {
			b, ok, err := w.next()
			if err != nil {
				stop("validation_failed", fmt.Sprintf("import: %v", err), exitValidation)
				break
			}
			if !ok {
				break
			}
			if msg := w.journal.takeWarning(); msg != "" && !w.out.machineOut() {
				w.out.errf("import: %s", msg)
			}
			if err := w.journal.record("sent", b.rows); err != nil {
				stop("failed", fmt.Sprintf("import: writing the resume journal: %v", err), exitGeneric)
				break
			}
			if workers == inflight {
				workers++
				wg.Add(1)
				go func() {
					defer wg.Done()
					importWorker(w, jobs, results)
				}()
			}
			w.dispatched++
			single := len(b.rows) == 1
			jobs <- importJob{seq: w.dispatched, batch: b, canShrink: !single, canRetry: single && !w.retried[b.rows[0].Line]}
			inflight++
		}
		if inflight == 0 {
			break
		}
		res := <-results
		inflight--
		b, o := res.job.batch, res.outcome
		// A 4xx is the server's definitive answer that it applied nothing
		// from the batch. The journal says so, so a resume does not take these
		// rows for its own uncertain writes: a row the target holds by then
		// is a real collision again, refused or skipped under --missing. A
		// transport error, a 5xx or an unreadable 2xx stays "sent", because
		// the batch may have committed.
		if o.status >= 400 && o.status < 500 {
			if err := w.journal.record("rejected", b.rows); err != nil {
				stop("failed", fmt.Sprintf("import: writing the resume journal: %v", err), exitGeneric)
			}
		}
		switch {
		case o.ok:
			if o.restoreUnknown && !w.restoreWarned {
				w.restoreWarned = true
				w.out.errf("import: this server does not read `restore`, so it may add schema initial values and derived titles to the documents it creates. Upgrade the server for an exact restore.")
			}
			if err := w.journal.record("done", b.rows); err != nil {
				stop("failed", fmt.Sprintf("import: writing the resume journal: %v", err), exitGeneric)
			}
			for _, r := range b.rows {
				confirmed[r.ord] = true
			}
			w.applied += len(b.rows)
			w.sent++
			if !w.out.machineOut() && (w.sent > 1 || w.applied < w.total) {
				w.out.errf("import: batch %d applied (%d of %d documents)", w.sent, w.applied, w.total)
			}
		case o.refusedType != "" && importSentDirect(b.rows, o.refusedType):
			// The server keeps its own door for this type (a paper or a
			// system type). It applied nothing from the batch, so the batch
			// goes again with that type's rows as createOrReplace + publish.
			// Another batch in flight may carry the same type and come back
			// refused too; it is sent again the same way.
			if !w.twoStepTypes[o.refusedType] {
				w.twoStepTypes[o.refusedType] = true
				w.out.errf("import: the server writes %q documents through createOrReplace + publish, not the direct publish; sending them that way", o.refusedType)
			}
			w.requeue(b.rows)
		case o.slow != "" && len(b.rows) == 1:
			w.retried[b.rows[0].Line] = true
			w.out.errf("import: the document at line %d did not finish: %s. Sending it again on a new connection.", b.rows[0].Line, o.slow)
			w.requeue(b.rows)
		case o.slow != "":
			half := len(b.rows) / 2
			if w.maxRows == 0 || half < w.maxRows {
				w.maxRows = half
			}
			w.requeue(b.rows)
			w.out.errf("import: the batch at line %d (%d documents) did not finish: %s. Sending %d documents per batch from here.",
				b.rows[0].Line, len(b.rows), o.slow, w.maxRows)
		default:
			failed = append(failed, failure{res.job, o})
		}
	}
	if fatal >= 0 {
		return fatal
	}
	if len(failed) == 0 {
		return exitOK
	}

	// Render the refusal of the earliest failed batch in apply order, and
	// name the earliest row of this phase that no batch confirmed.
	sort.Slice(failed, func(a, b int) bool { return failed[a].job.batch.rows[0].ord < failed[b].job.batch.rows[0].ord })
	first := failed[0]
	code := first.outcome.render(w.out, first.job.batch)
	resume := first.job.batch.rows[0]
	for _, r := range rows {
		if !confirmed[r.ord] {
			resume = r
			break
		}
	}
	w.out.errf("import: batch %d stopped at line %d of %s. %d of %d document(s) were applied; nothing from that batch was confirmed.",
		first.job.seq, first.job.batch.rows[0].Line, w.path, w.applied, w.total)
	w.out.errf("  resume with: bp import %s --from-line %d", w.path, resume.Line)
	if w.journal.active() {
		w.out.errf("  or run the same command again: %s records the %d confirmed document(s), and a re-run skips them", w.journal.path, w.applied)
	}
	return code
}

// next packs the next batch: rows to send again first, then the pending rows.
func (w *importWriter) next() (importBatch, bool, error) {
	from := &w.pending
	if len(w.retry) > 0 {
		from = &w.retry
	}
	if len(*from) == 0 {
		return importBatch{}, false, nil
	}
	// Encode only what this batch can take: importMaxMutations rows is the
	// most one batch holds.
	limit := len(*from)
	if limit > importMaxMutations {
		limit = importMaxMutations
	}
	for _, r := range (*from)[:limit] {
		importEncodeRow(r, w.twoStep || w.twoStepTypes[r.Type])
	}
	b, n, err := importNextBatch((*from)[:limit], w.batchBytes, w.requestCap, w.maxRows)
	if err != nil {
		return importBatch{}, false, err
	}
	*from = (*from)[n:]
	return b, len(b.rows) > 0, nil
}

// importSentDirect reports whether rows carried a direct publish of typ, so a
// refusal of the direct publish for typ is answered by sending them again.
func importSentDirect(rows []*importRow, typ string) bool {
	for _, r := range rows {
		if r.Type == typ && !r.Draft && len(r.mutations) == 1 {
			return true
		}
	}
	return false
}

// requeue puts rows back to be packed again, keeping the retry list in apply
// order when several batches come back.
func (w *importWriter) requeue(rows []*importRow) {
	w.retry = append(w.retry, rows...)
	sort.SliceStable(w.retry, func(a, b int) bool { return w.retry[a].ord < w.retry[b].ord })
}

func (w *importWriter) twoStepTypeList() []string {
	out := make([]string, 0, len(w.twoStepTypes))
	for t := range w.twoStepTypes {
		out = append(out, t)
	}
	sort.Strings(out)
	return out
}

func importWorker(w *importWriter, jobs <-chan importJob, results chan<- importResult) {
	sender := newImportSender()
	defer sender.close()
	headers := ctxAuthHeaders(w.ctx)
	headers["Content-Type"] = "application/json"
	for job := range jobs {
		o := importSendBatch(sender, w.u, headers, job.batch, job.canShrink, job.canRetry)
		if o.timedOut {
			sender.reset()
		}
		results <- importResult{job: job, outcome: o}
	}
}

// importSendBatch sends one batch and classifies the answer. The server
// applies one request in one transaction, so a batch that is not confirmed
// applied nothing.
//
// When canShrink is set and the server could not finish the batch in time (a
// client timeout, a 413 or 504, or storage_unavailable), the outcome is slow,
// for the caller to send the rows again in smaller batches. canRetry does the
// same for a single document that timed out, so the caller can send it once
// more on a new connection. Sending them again is safe even if a timed-out
// batch did commit: the direct publish, createOrReplace and publish write the
// same content a second time.
func importSendBatch(sender *importSender, u string, headers map[string]string, b importBatch, canShrink, canRetry bool) importOutcome {
	status, respBody, err := sender.send(http.MethodPost, u, headers, b.body)
	if err != nil {
		var ne net.Error
		if errors.As(err, &ne) && ne.Timeout() && (canShrink || canRetry) {
			return importOutcome{slow: "the request timed out", timedOut: true}
		}
		return importOutcome{err: err, timedOut: true}
	}
	o := importOutcome{status: status, body: respBody}
	if status < 200 || status >= 300 {
		ae := classifyError(status, respBody)
		if canShrink && (status == 413 || status == 504 || ae.code == "storage_unavailable") {
			if ae.code != "" {
				o.slow = fmt.Sprintf("HTTP %d %s", status, ae.code)
			} else {
				o.slow = fmt.Sprintf("HTTP %d", status)
			}
			return o
		}
		o.refusedType = importDirectPublishRefused(ae)
		return o
	}
	if builtinWriteReceiptErr("import mutate", status, respBody) != nil {
		return o
	}
	o.restoreUnknown = bytes.Contains(respBody, []byte("mutate.unknown_key")) && bytes.Contains(respBody, []byte("restore"))
	written, werr := migrateBatchWritten(respBody)
	o.ok = werr == nil && written == b.mutations
	return o
}

// importDirectPublishRefused reads the server's refusal of the direct publish
// for a type (Barkpark.Content.Errors, direct_publish_unsupported):
// validation_failed with details {mutation: createOrReplace, publish: true,
// type}. It returns the type, or "" for any other refusal.
func importDirectPublishRefused(ae apiError) string {
	if ae.code != "validation_failed" || len(ae.details) == 0 {
		return ""
	}
	var d struct {
		Mutation string `json:"mutation"`
		Publish  bool   `json:"publish"`
		Type     string `json:"type"`
	}
	if json.Unmarshal(ae.details, &d) != nil || d.Mutation != "createOrReplace" || !d.Publish {
		return ""
	}
	return d.Type
}

// render prints why the batch was not confirmed and returns the exit code.
func (o importOutcome) render(out *writer, b importBatch) int {
	if o.err != nil {
		return useError(out, "request_failed", fmt.Sprintf("import: request failed: %v. The server may or may not have applied this batch; a re-run overwrites it.", o.err), exitGeneric)
	}
	if o.slow != "" {
		return useError(out, "request_failed", fmt.Sprintf("import: the batch at line %d did not finish: %s.", b.rows[0].Line, o.slow), exitGeneric)
	}
	if o.status < 200 || o.status >= 300 {
		ae := classifyError(o.status, o.body)
		if ae.code == "publish_approval_required" {
			ae.publishHint = "Nothing in this batch was written. Papers and system types go as a draft and then a publish, and this server publishes a draft only after somebody has read and confirmed it. The other types are not affected."
		}
		renderError(out, ae)
		return ae.exit
	}
	if rc, handled := screenBuiltinWriteReceipt(out, "import mutate", o.status, o.body); handled {
		if rc == exitOK {
			rc = exitGeneric
		}
		return rc
	}
	written, werr := migrateBatchWritten(o.body)
	if werr != nil {
		return useError(out, "unreadable_write_receipt", "import: "+werr.Error(), exitGeneric)
	}
	return useError(out, "unreadable_write_receipt",
		fmt.Sprintf("import: the server confirmed %d of %d mutations in this batch", written, b.mutations), exitGeneric)
}

// importParallel runs fn(0) … fn(n-1) on up to concurrency goroutines. After
// the first error it starts no more calls, waits for the ones running, and
// returns the error of the lowest index that failed.
func importParallel(n, concurrency int, fn func(k int) error) error {
	if concurrency < 1 {
		concurrency = 1
	}
	var (
		mu      sync.Mutex
		next    int
		failed  = -1
		failErr error
		wg      sync.WaitGroup
	)
	take := func() (int, bool) {
		mu.Lock()
		defer mu.Unlock()
		if failed >= 0 || next >= n {
			return 0, false
		}
		k := next
		next++
		return k, true
	}
	for g := 0; g < concurrency && g < n; g++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				k, ok := take()
				if !ok {
					return
				}
				if err := fn(k); err != nil {
					mu.Lock()
					if failed < 0 || k < failed {
						failed, failErr = k, err
					}
					mu.Unlock()
				}
			}
		}()
	}
	wg.Wait()
	return failErr
}
