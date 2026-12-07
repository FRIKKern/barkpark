package cli

// media_upload_batch.go is `bp media upload` with several files or a folder:
// each file goes through the same POST /v1/media/:dataset/upload the manifest
// verb uses, a few at a time, with one line per file, a count, and a non-zero
// exit naming the files that failed. --skip-existing reads the dataset's media
// list (listDatasetMedia, as `bp import --media` does) and skips a file whose
// SHA-1 it holds. One plain file still rides the manifest verb.

import (
	"encoding/json"
	"fmt"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

const mediaBatchMaxConcurrency = 16

type mediaBatchArgs struct {
	paths                   []string
	recursive, skipExisting bool
	concurrency             int
	batchFlag               bool // a flag only the batch knows was given
}

// mediaBatchResult is one file: uploaded (ID), skipped (ID held) or failed (Err).
type mediaBatchResult struct {
	Path    string `json:"path"`
	ID      string `json:"id,omitempty"`
	Skipped bool   `json:"skipped,omitempty"`
	Err     string `json:"error,omitempty"`
}

func printMediaUploadBatchHelp(out *writer) {
	out.outf("usage: bp media upload <file|dir>... [--recursive] [--concurrency N] [--skip-existing] [--dry-run] [--yes]")
	out.outf("")
	out.outf("Uploads every file, one line per file (its asset id or the error) and a count.")
	out.outf("A failed file does not stop the others; the exit is then non-zero. Hidden files")
	out.outf("in a folder are skipped; --recursive descends into sub-folders. --concurrency is")
	out.outf("4 by default, at most %d. --skip-existing skips a file whose SHA-1 the dataset holds.", mediaBatchMaxConcurrency)
}

func parseMediaBatchArgs(tail []string) (mediaBatchArgs, error) {
	a := mediaBatchArgs{concurrency: 4}
	for i := 0; i < len(tail); i++ {
		key, inline, hasInline := splitFlagToken(tail[i])
		switch {
		case key == "--":
			a.paths = append(a.paths, tail[i+1:]...)
			return a, nil
		case key == "--recursive":
			a.recursive, a.batchFlag = true, true
		case key == "--skip-existing":
			a.skipExisting, a.batchFlag = true, true
		case key == "--concurrency":
			a.batchFlag = true
			v, ni, err := flagValue(tail, i, inline, hasInline, key)
			if err != nil {
				return a, err
			}
			n, err := strconv.Atoi(v)
			if err != nil || n < 1 || n > mediaBatchMaxConcurrency {
				return a, fmt.Errorf("--concurrency takes a number from 1 to %d, not %q", mediaBatchMaxConcurrency, v)
			}
			a.concurrency, i = n, ni-1
		case strings.HasPrefix(key, "-") && key != "-":
			return a, fmt.Errorf("unknown flag %s", key)
		default:
			a.paths = append(a.paths, tail[i])
		}
	}
	return a, nil
}

// mediaUploadBatchGated: a batch flag, more than one path, or a directory.
func mediaUploadBatchGated(tail []string) bool {
	a, err := parseMediaBatchArgs(tail)
	if a.batchFlag || (err == nil && len(a.paths) > 1) {
		return true
	}
	if err != nil || len(a.paths) == 0 {
		return false
	}
	fi, err := os.Stat(a.paths[0])
	return err == nil && fi.IsDir()
}

// collectMediaBatchFiles expands folders into their regular, non-hidden files
// (sub-folders only with recursive). A path it cannot read is a failed result.
func collectMediaBatchFiles(paths []string, recursive bool) (files []string, failed []mediaBatchResult) {
	for _, p := range paths {
		// The callback never returns an error, so WalkDir never does either.
		_ = filepath.WalkDir(p, func(path string, d fs.DirEntry, err error) error {
			switch {
			case err != nil:
				failed = append(failed, mediaBatchResult{Path: path, Err: err.Error()})
			case path == p && !d.IsDir():
				files = append(files, path)
			case path == p:
			case strings.HasPrefix(d.Name(), ".") || (d.IsDir() && !recursive):
				if d.IsDir() {
					return filepath.SkipDir
				}
			case d.Type().IsRegular():
				files = append(files, path)
			}
			return nil
		})
	}
	return files, failed
}

// uploadMediaBatchFile sends one file as the manifest verb does and returns
// the asset id the receipt names.
func uploadMediaBatchFile(u string, ctx manifest.Context, path string) (string, error) {
	body, ct, err := buildMultipartFile(path)
	if err != nil {
		return "", err
	}
	headers := ctxAuthHeaders(ctx)
	headers["Content-Type"] = ct
	status, resp, err := doRequestStream("POST", u, headers, body, -1)
	if err != nil {
		return "", err
	}
	if status < 200 || status >= 300 {
		return "", fmt.Errorf("the server answered %d: %s", status, classifyError(status, resp).errorMessage())
	}
	if err := builtinWriteReceiptErr("media upload", status, resp); err != nil {
		return "", err
	}
	var receipt struct {
		Result struct {
			ID string `json:"id"`
		} `json:"result"`
	}
	if json.Unmarshal(resp, &receipt) != nil || receipt.Result.ID == "" {
		return "", fmt.Errorf("the server named no asset id: %s", bodyPreview(resp))
	}
	return receipt.Result.ID, nil
}

// runMediaUploadBatch is `bp media upload <file|dir>...`.
func runMediaUploadBatch(out *writer, g globals, ctx manifest.Context, tail []string) int {
	if g.help {
		printMediaUploadBatchHelp(out)
		return exitOK
	}
	a, err := parseMediaBatchArgs(tail)
	if err == nil && len(a.paths) == 0 {
		err = fmt.Errorf("name at least one file or folder")
	}
	if err != nil {
		return usageErrf(out, func() { printMediaUploadBatchHelp(out) }, "media upload: %v", err)
	}
	dataset := docDiffDataset(ctx)
	files, results := collectMediaBatchFiles(a.paths, a.recursive)

	held := map[string]string{} // sha1 -> asset id
	if a.skipExisting {
		assets, status, body, err := listDatasetMedia(ctx, dataset)
		if err == nil && (status < 200 || status >= 300) {
			err = fmt.Errorf("%s", classifyError(status, body).errorMessage())
		}
		if err != nil {
			return useError(out, "request_failed", fmt.Sprintf("media upload: cannot read the media already in %s: %v. Nothing was uploaded.", dataset, err), exitGeneric)
		}
		for _, m := range assets {
			if m.SHA1 != "" {
				held[strings.ToLower(m.SHA1)] = m.ID
			}
		}
	}
	var send []string
	for _, f := range files {
		var sum string
		if a.skipExisting {
			sum, _ = mediaFileSHA1(f)
		}
		if id := held[sum]; id != "" {
			results = append(results, mediaBatchResult{Path: f, ID: id, Skipped: true})
		} else {
			send = append(send, f)
		}
	}
	for _, r := range results {
		printMediaBatchLine(out, r)
	}

	u := ctxScopedURL(ctx, "/v1/media/"+url.PathEscape(dataset)+"/upload")
	if g.dryRun {
		for _, f := range send {
			out.progressf("would upload  %s", f)
		}
		out.errf("dry run: %d file(s) would be uploaded to %s; nothing was sent", len(send), u)
		return finishMediaBatch(out, results, false)
	}
	if len(send) > 0 && isProd(ctx, &manifest.Manifest{}) && !g.yes && !serverDeclaredNonProd(ctx.Server) {
		if !confirmProdWrite(out, manifest.Command{Noun: "media", Verb: "upload"}, ctx) {
			out.errf("aborted: prod write not confirmed")
			return exitUsage
		}
	}
	var mu sync.Mutex
	var wg sync.WaitGroup
	slots := make(chan struct{}, a.concurrency)
	for _, f := range send {
		wg.Add(1)
		slots <- struct{}{}
		go func() {
			defer func() { <-slots; wg.Done() }()
			r := mediaBatchResult{Path: f}
			if id, err := uploadMediaBatchFile(u, ctx, f); err != nil {
				r.Err = err.Error()
			} else {
				r.ID = id
			}
			mu.Lock()
			defer mu.Unlock()
			results = append(results, r)
			printMediaBatchLine(out, r)
		}()
	}
	wg.Wait()
	return finishMediaBatch(out, results, true)
}

func printMediaBatchLine(out *writer, r mediaBatchResult) {
	switch {
	case r.Err != "":
		out.progressf("failed    %s  %s", r.Path, r.Err)
	case r.Skipped:
		out.progressf("skipped   %s  %s (already in the dataset)", r.Path, r.ID)
	default:
		out.progressf("uploaded  %s  %s", r.Path, r.ID)
	}
}

// finishMediaBatch prints the count (when sent) and names the failed files.
func finishMediaBatch(out *writer, results []mediaBatchResult, sent bool) int {
	var uploaded, skipped int
	var failed []string
	for _, r := range results {
		switch {
		case r.Err != "":
			failed = append(failed, r.Path)
		case r.Skipped:
			skipped++
		default:
			uploaded++
		}
	}
	if sent && !out.emitStructured(map[string]any{"files": results, "uploaded": uploaded, "skipped": skipped, "failed": len(failed)}) {
		out.outf("%d uploaded, %d skipped, %d failed", uploaded, skipped, len(failed))
	}
	if len(failed) > 0 {
		out.userErr("media upload: %d file(s) failed: %s", len(failed), strings.Join(failed, ", "))
		return exitGeneric
	}
	return exitOK
}
