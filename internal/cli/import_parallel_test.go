package cli

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// task-c3c095c3969e25d2: `bp import` writes published rows with the direct
// publish in parallel batches, uploads assets concurrently with SHA-1 dedupe,
// and resumes after an interruption.

func writeImportRows(t testing.TB, published, drafts, pad int) string {
	t.Helper()
	var b strings.Builder
	for n := 0; n < published; n++ {
		fmt.Fprintf(&b, `{"_id":"p-%05d","_type":"post","title":"%s"}`+"\n", n, strings.Repeat("x", pad))
	}
	for n := 0; n < drafts; n++ {
		fmt.Fprintf(&b, `{"_id":"drafts.p-%05d","_type":"post","title":"draft %d"}`+"\n", n, n)
	}
	path := filepath.Join(t.TempDir(), "backup.ndjson")
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

// PARALLEL DIRECT PUBLISH (criterion 0). Batches go out on several
// connections at once, never more than --concurrency, every published row is
// one direct publish, and no draft batch reaches the server before the last
// published batch was answered: a direct publish deletes the draft twin.
func TestRunImportSendsDirectPublishBatchesInParallel(t *testing.T) {
	path := writeImportRows(t, 400, 40, 200)
	dst := newImportFakeServer(t)
	dst.delay = 20 * time.Millisecond
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{output: "json"}, path, "--concurrency", "4", "--batch-bytes", "8192")
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if dst.maxActive < 2 || dst.maxActive > 4 {
		t.Errorf("the server saw %d requests at once, want 2 to 4", dst.maxActive)
	}
	if len(dst.docs) != 440 {
		t.Fatalf("target holds %d documents, want 440", len(dst.docs))
	}
	for n := 0; n < 40; n++ {
		id := fmt.Sprintf("p-%05d", n)
		if _, ok := dst.docs[id]; !ok {
			t.Errorf("%s was not published", id)
		}
		if got := string(dst.docs["drafts."+id]["title"]); got != fmt.Sprintf(`"draft %d"`, n) {
			t.Errorf("drafts.%s title = %s; the draft was lost under its published twin", id, got)
		}
	}
	seenDraft := false
	for k, r := range dst.requests {
		seq := importMutationSeq(t, r.body)
		for _, m := range seq {
			switch {
			case strings.HasPrefix(m, "direct:"):
				if seenDraft {
					t.Fatalf("request %d publishes %s after a draft batch was sent", k+1, m)
				}
			case strings.HasPrefix(m, "createOrReplace:drafts."):
				seenDraft = true
			default:
				t.Errorf("request %d carries %s, want only direct publishes and draft writes", k+1, m)
			}
		}
	}
	var report struct {
		Applied       int  `json:"applied"`
		Concurrency   int  `json:"concurrency"`
		DirectPublish bool `json:"direct_publish"`
	}
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("stdout is not one JSON document: %v\n%s", err, stdout)
	}
	if report.Applied != 440 || report.Concurrency != 4 || !report.DirectPublish {
		t.Errorf("report = %+v, want 440 applied at concurrency 4 with the direct publish", report)
	}
}

// A type the server refuses the direct publish for (a paper, a system type)
// is sent again as createOrReplace + publish, and only that type.
func TestRunImportFallsBackToTwoStepForARefusedType(t *testing.T) {
	path := filepath.Join(t.TempDir(), "backup.ndjson")
	lines := []string{
		`{"_id":"post-1","_type":"post","title":"p"}`,
		`{"_id":"paper-1","_type":"paper","title":"x"}`,
		`{"_id":"post-2","_type":"post","title":"q"}`,
	}
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	dst.refuseDirect = map[string]bool{"paper": true}
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path)
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if !strings.Contains(stderr, `"paper" documents through createOrReplace + publish`) {
		t.Errorf("stderr does not name the fallback:\n%s", stderr)
	}
	for _, id := range []string{"post-1", "paper-1", "post-2"} {
		if _, ok := dst.docs[id]; !ok {
			t.Errorf("%s was not published", id)
		}
	}
	last := importMutationSeq(t, dst.requests[len(dst.requests)-1].body)
	want := []string{"direct:post-1", "createOrReplace:paper-1", "direct:post-2", "publish:paper-1"}
	if strings.Join(last, " ") != strings.Join(want, " ") {
		t.Errorf("the resent batch = %v, want %v", last, want)
	}
}

// Batches in flight at once may all carry the refused type. Each is sent
// again two-step, and the note is printed once.
func TestRunImportFallsBackForARefusedTypeInParallelBatches(t *testing.T) {
	var b strings.Builder
	for n := 0; n < 200; n++ {
		typ := "post"
		if n%10 == 0 {
			typ = "paper"
		}
		fmt.Fprintf(&b, `{"_id":"d-%04d","_type":%q,"title":"%s"}`+"\n", n, typ, strings.Repeat("x", 200))
	}
	path := filepath.Join(t.TempDir(), "backup.ndjson")
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}
	dst := newImportFakeServer(t)
	dst.refuseDirect = map[string]bool{"paper": true}
	dst.delay = 20 * time.Millisecond
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--concurrency", "4", "--batch-bytes", "4096")
	if code != exitOK {
		t.Fatalf("import exit = %d; stdout=%s stderr=%s", code, stdout, stderr)
	}
	if len(dst.docs) != 200 {
		t.Errorf("target holds %d documents, want 200", len(dst.docs))
	}
	if n := strings.Count(stderr, `"paper" documents through createOrReplace + publish`); n != 1 {
		t.Errorf("the fallback note was printed %d times, want 1:\n%s", n, stderr)
	}
}

// RESUME (criterion 1). A run cut off after the server committed a batch but
// before the answer arrived leaves the journal: a plain re-run skips the
// confirmed rows, overwrites the rows it sent without an answer (no collision
// refusal for its own write), creates the rest, and removes the journal.
func TestRunImportResumesAfterAnInterruption(t *testing.T) {
	path := writeImportRows(t, 3000, 0, 0)
	journal := path + importJournalSuffix
	dst := newImportFakeServer(t)
	dst.dropAfterApply = 2
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--concurrency", "1")
	if code == exitOK {
		t.Fatalf("an interrupted import exited 0; stderr=%s", stderr)
	}
	// The handler may still be closing the dropped connection, so the count
	// is read under its lock.
	dst.mu.Lock()
	committed := len(dst.docs)
	dst.mu.Unlock()
	if committed != 2000 {
		t.Fatalf("target holds %d documents, want the 2000 the server committed", committed)
	}
	if !strings.Contains(stderr, "or run the same command again") {
		t.Errorf("stderr does not offer the plain re-run:\n%s", stderr)
	}
	if _, err := os.Stat(journal); err != nil {
		t.Fatalf("no resume journal after the interruption: %v", err)
	}
	// A killed run can leave a torn last line; the reader skips it.
	jf, err := os.OpenFile(journal, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = jf.WriteString(`{"key":"torn`)
	jf.Close()

	// --no-resume ignores the journal, so the rows already there collide.
	dst.dropAfterApply = 0
	before := len(dst.requests)
	code, _, stderr = runImportForTest(t, dst.ctx(), globals{}, path, "--no-resume")
	if code != exitConflict || len(dst.requests) != before {
		t.Fatalf("--no-resume exit = %d with %d new requests, want a conflict refusal and none; stderr=%s", code, len(dst.requests)-before, stderr)
	}

	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path)
	if code != exitOK {
		t.Fatalf("resume exit = %d; stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "(1000 created, 1000 overwritten, 1000 skipped)") {
		t.Errorf("resume stdout = %q, want 1000 created, 1000 overwritten, 1000 skipped", stdout)
	}
	if !strings.Contains(stderr, "resuming: 1000 document(s)") {
		t.Errorf("stderr does not say it is resuming:\n%s", stderr)
	}
	sent := 0
	for _, r := range dst.requests[before:] {
		sent += r.mutations
	}
	if sent != 2000 || len(dst.docs) != 3000 {
		t.Errorf("resume sent %d mutations and the target holds %d, want 2000 and 3000", sent, len(dst.docs))
	}
	if _, err := os.Stat(journal); !os.IsNotExist(err) {
		t.Errorf("the journal is still there after a finished import: %v", err)
	}
}

// RESUME, parallel. With batches in flight on several connections a refusal
// stops the run after the batches in flight are answered. The re-run sends
// exactly the rows no batch confirmed.
func TestRunImportParallelFailureResumesWithoutResending(t *testing.T) {
	path := writeImportRows(t, 600, 0, 300)
	dst := newImportFakeServer(t)
	dst.delay = 5 * time.Millisecond
	dst.failIDs = map[string]bool{"p-00450": true}
	code, _, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--concurrency", "4", "--batch-bytes", "20000")
	if code == exitOK {
		t.Fatalf("import with a refused batch exited 0; stderr=%s", stderr)
	}
	if !strings.Contains(stderr, "resume with: bp import") {
		t.Errorf("stderr does not name the resume point:\n%s", stderr)
	}
	landed := len(dst.docs)
	if landed == 0 || landed >= 600 {
		t.Fatalf("target holds %d documents after the refusal, want some but not all", landed)
	}

	dst.failIDs = nil
	before := len(dst.requests)
	code, stdout, stderr := runImportForTest(t, dst.ctx(), globals{}, path, "--concurrency", "4", "--batch-bytes", "20000")
	if code != exitOK {
		t.Fatalf("resume exit = %d; stderr=%s", code, stderr)
	}
	sent := 0
	for _, r := range dst.requests[before:] {
		sent += r.mutations
	}
	if sent != 600-landed {
		t.Errorf("resume sent %d rows, want the %d no batch confirmed", sent, 600-landed)
	}
	if !strings.Contains(stdout, fmt.Sprintf("%d skipped", landed)) || len(dst.docs) != 600 {
		t.Errorf("resume stdout = %q with %d documents, want %d skipped and 600", stdout, len(dst.docs), landed)
	}
}

// CONCURRENT ASSET UPLOAD WITH SHA-1 DEDUPE (criterion 1). Two Sanity asset
// ids with the same bytes upload once and share the Barkpark asset, the
// uploads run at once, and an upload that fails stops the import before any
// document is written; the re-run uploads only the file that did not land.
func TestRunImportSanityUploadsConcurrentlyDedupesBySHA1AndResumes(t *testing.T) {
	const shaC = "cccccccccccccccccccccccccccccccccccccccc"
	const shaD = "dddddddddddddddddddddddddddddddddddddddd"
	lines := []string{
		`{"_id":"post-1","_type":"post","hero":{"_type":"image","_sanityAsset":"image@file://./images/` + sanityShaA + `-10x10.png"},"brochure":{"_type":"file","_sanityAsset":"file@file://./files/` + sanityShaB + `.pdf"}}`,
		// The same bytes as the hero under another Sanity id.
		`{"_id":"post-2","_type":"post","hero":{"_type":"image","_sanityAsset":"image@file://./images/` + shaC + `-10x10.png"}}`,
		`{"_id":"post-3","_type":"post","hero":{"_type":"image","_sanityAsset":"image@file://./images/` + shaD + `-20x20.png"}}`,
	}
	files := map[string]string{
		"images/" + sanityShaA + "-10x10.png": "\x89PNG same bytes",
		"images/" + shaC + "-10x10.png":       "\x89PNG same bytes",
		"images/" + shaD + "-20x20.png":       "\x89PNG other bytes",
		"files/" + sanityShaB + ".pdf":        "%PDF fake",
	}
	tarball := writeSanityTarball(t, lines, files)
	f := newSanityFakeServer(t)
	f.uploadDelay = 40 * time.Millisecond
	f.failUpload = map[string]bool{shaD + "-20x20.png": true}

	code, _, stderr := runImportForTest(t, f.ctx(), globals{}, tarball, "--asset-concurrency", "4")
	if code == exitOK {
		t.Fatalf("import with a failed upload exited 0; stderr=%s", stderr)
	}
	if len(f.docs) != 0 {
		t.Fatalf("a failed upload wrote %d documents, want 0", len(f.docs))
	}
	if f.uploadMax < 2 {
		t.Errorf("the uploads ran %d at a time, want them concurrent", f.uploadMax)
	}
	if n := f.uploadCount(); n != 2 {
		t.Errorf("first run stored %d uploads, want 2: the shared bytes once and the pdf", n)
	}

	f.failUpload = nil
	code, stdout, stderr := runImportForTest(t, f.ctx(), globals{output: "json"}, tarball, "--asset-concurrency", "4")
	if code != exitOK {
		t.Fatalf("re-run exit = %d; stderr=%s", code, stderr)
	}
	if n := f.uploadCount(); n != 3 {
		t.Errorf("after the re-run the server stored %d uploads, want 3 (only the missing file was sent again)", n)
	}
	var report struct {
		Sanity struct {
			Deduped int `json:"deduped"`
		} `json:"sanity"`
	}
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("stdout is not one JSON document: %v\n%s", err, stdout)
	}
	docs := importDocsByID(t, importExportTo(t, f.importFakeServer))
	a, c := sanityAssetRef(t, docs["post-1"]["hero"]), sanityAssetRef(t, docs["post-2"]["hero"])
	if a == "" || a != c {
		t.Errorf("hero refs = %q and %q, want one shared asset for the same bytes", a, c)
	}
	if d := sanityAssetRef(t, docs["post-3"]["hero"]); d == "" || d == a {
		t.Errorf("post-3 ref = %q, want its own asset", d)
	}
}

func TestImportParallelStopsAfterTheFirstError(t *testing.T) {
	var calls atomic.Int32
	err := importParallel(100, 4, func(k int) error {
		calls.Add(1)
		if k == 3 {
			return fmt.Errorf("item %d", k)
		}
		time.Sleep(time.Millisecond)
		return nil
	})
	if err == nil || err.Error() != "item 3" {
		t.Fatalf("err = %v, want item 3", err)
	}
	if n := calls.Load(); n >= 100 {
		t.Errorf("ran %d of 100 calls after an error, want it to stop early", n)
	}
	if err := importParallel(0, 4, func(int) error { return fmt.Errorf("never") }); err != nil {
		t.Errorf("no items: err = %v", err)
	}
}
