package cli

// media_download.go is `bp media download <id>[,<id>...]`: save each asset's
// file to a folder under its file name. --collection <id> adds every asset of
// a media collection; --transform 'w=800&fm=webp' saves that rendition (the
// docs/media/IMAGE-TRANSFORMS.md parameters, passed through). Each download gets
// its own temporary file in the output directory until the transfer succeeds.

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

const (
	mediaDownloadMaxAssets  = 1000
	mediaDownloadPageCap    = 10 << 20 // a metadata or listing answer past this is refused
	mediaDownloadUnsizedCap = 1 << 30  // bounds a file with no listed size (a rendition)
)

type mediaDownloadArgs struct {
	ids                    []string
	out, collection, query string
	force                  bool
}

// mediaDownloadAsset is the part of an asset answer a download needs.
type mediaDownloadAsset struct {
	ID           string `json:"id"`
	OriginalName string `json:"originalName"`
	Path         string `json:"path"`
	Size         *int64 `json:"size"`
}

// mediaDownloadResult is one asset: saved to File, or failed with Err.
type mediaDownloadResult struct {
	ID   string `json:"id"`
	File string `json:"file,omitempty"`
	Err  string `json:"error,omitempty"`
	exit int
}

func printMediaDownloadHelp(out *writer) {
	out.outf("usage: bp media download <id>[,<id>...] [--collection <id>] [--out <dir>] [--transform 'w=800&fm=webp'] [--force]")
	out.outf("")
	out.outf("Saves files to --out (default: the working directory) and prints one line per file.")
	out.outf("For duplicate names, including names that differ only by case, the command puts")
	out.outf("the asset ID before each later name. Use --force to overwrite existing files.")
	out.outf("--collection adds every asset in a collection. --transform saves the requested")
	out.outf("rendition (docs/media/IMAGE-TRANSFORMS.md). Each call accepts up to %d assets.", mediaDownloadMaxAssets)
	out.outf("Any failure returns a non-zero exit code.")
}

func parseMediaDownloadArgs(tail []string) (mediaDownloadArgs, error) {
	a := mediaDownloadArgs{out: "."}
	for i := 0; i < len(tail); i++ {
		key, inline, hasInline := splitFlagToken(tail[i])
		if key == "--force" {
			a.force = true
			continue
		}
		if key != "--out" && key != "--collection" && key != "--transform" {
			if strings.HasPrefix(key, "-") {
				return a, fmt.Errorf("unknown flag %s", key)
			}
			for _, id := range strings.Split(tail[i], ",") {
				if id = strings.TrimSpace(id); id != "" {
					a.ids = append(a.ids, id)
				}
			}
			continue
		}
		v, ni, err := flagValue(tail, i, inline, hasInline, key)
		if err != nil {
			return a, err
		}
		i = ni - 1
		switch key {
		case "--out":
			a.out = v
		case "--collection":
			a.collection = v
		default:
			a.query = strings.TrimPrefix(v, "?")
			if _, err := url.ParseQuery(a.query); err != nil || a.query == "" {
				return a, fmt.Errorf("--transform takes URL parameters such as 'w=800&fm=webp', not %q", v)
			}
		}
	}
	if len(a.ids) == 0 && a.collection == "" {
		return a, fmt.Errorf("name at least one asset id, or --collection <id>")
	}
	if len(a.ids) > mediaDownloadMaxAssets {
		return a, fmt.Errorf("%d ids is over the limit of %d a call", len(a.ids), mediaDownloadMaxAssets)
	}
	return a, nil
}

// mediaDownloadName is the name an asset is saved under: the base name of its
// untrusted original name, or its id when that is empty, hidden, has "..", a
// control character or is too long. A plain-letters fm replaces the extension.
func mediaDownloadName(original, id, fm string) string {
	name := original[strings.LastIndexAny(original, `/\`)+1:]
	if name == "" || strings.HasPrefix(name, ".") || strings.Contains(name, "..") || len(name) > 200 ||
		strings.ContainsFunc(name, func(r rune) bool { return r < 0x20 || r == 0x7f }) {
		name = id
	}
	fm = strings.Replace(fm, "pjpg", "jpg", 1)
	if fm != "" && len(fm) <= 8 && !strings.ContainsFunc(fm, func(r rune) bool { return (r < 'a' || r > 'z') && (r < '0' || r > '9') }) {
		name = strings.TrimSuffix(name, filepath.Ext(name)) + "." + fm
	}
	return name
}

// mediaDownloadKey maps each letter to the largest rune in its SimpleFold
// cycle so names that compare equal under strings.EqualFold share a key.
func mediaDownloadKey(name string) string {
	return strings.Map(func(r rune) rune {
		for next := unicode.SimpleFold(r); next > r; next = unicode.SimpleFold(r) {
			r = next
		}
		return r
	}, name)
}

func safeMediaDownloadID(id string) bool {
	return id != "" && !strings.HasPrefix(id, ".") && !strings.ContainsAny(id, "/\\\x00") && len(id) <= 200
}

// mediaDownloadGet reads one JSON answer into v; a body past 10 MB is refused.
func mediaDownloadGet(ctx manifest.Context, u string, v any) (error, int) {
	req, err := http.NewRequest(http.MethodGet, u, nil)
	if err != nil {
		return err, exitGeneric
	}
	for k, val := range ctxAuthHeaders(ctx) {
		req.Header.Set(k, val)
	}
	resp, err := (&http.Client{Timeout: dispatchClientTimeout, CheckRedirect: checkRedirect}).Do(req)
	if err != nil {
		return err, exitGeneric
	}
	defer resp.Body.Close()
	body, err := readCapped(resp.Body, mediaDownloadPageCap)
	var tooLarge *responseTooLargeError
	switch {
	case errors.As(err, &tooLarge):
		return fmt.Errorf("the answer runs past 10 MB and was refused"), exitGeneric
	case err != nil:
		return err, exitGeneric
	case resp.StatusCode < 200 || resp.StatusCode >= 300:
		ae := classifyError(resp.StatusCode, body)
		return errors.New(ae.errorMessage()), ae.exit
	case json.Unmarshal(body, v) != nil:
		return fmt.Errorf("the answer did not parse: %s", bodyPreview(body)), exitGeneric
	}
	return nil, exitOK
}

// mediaDownloadCollection lists every asset of a collection, page by page.
func mediaDownloadCollection(ctx manifest.Context, dataset, id string) ([]mediaDownloadAsset, error, int) {
	var all []mediaDownloadAsset
	for offset := 0; ; {
		var page struct {
			Result struct {
				Hits       []mediaDownloadAsset `json:"hits"`
				HasMore    bool                 `json:"hasMore"`
				NextOffset int                  `json:"nextOffset"`
			} `json:"result"`
		}
		u := ctxScopedURL(ctx, "/v1/media/"+url.PathEscape(dataset)+"/collections/"+url.PathEscape(id)+"/assets?limit=500&offset="+strconv.Itoa(offset))
		if err, code := mediaDownloadGet(ctx, u, &page); err != nil {
			return nil, err, code
		}
		if all = append(all, page.Result.Hits...); len(all) > mediaDownloadMaxAssets {
			return nil, fmt.Errorf("it holds more than %d assets, the limit a call", mediaDownloadMaxAssets), exitUsage
		}
		if !page.Result.HasMore || len(page.Result.Hits) == 0 {
			return all, nil, exitOK
		}
		offset = max(page.Result.NextOffset, offset+len(page.Result.Hits))
	}
}

func saveMediaDownload(tmp, dest string, force bool) error {
	if !force {
		// A hard link publishes the complete file only if the name is still free.
		if err := os.Link(tmp, dest); err == nil {
			_ = os.Remove(tmp)
			return nil
		} else if os.IsExist(err) {
			return err
		}
		// Some file systems lack hard links. Check again after the transfer.
		if _, err := os.Lstat(dest); err == nil {
			return fmt.Errorf("%s already exists; --force overwrites it", dest)
		} else if !os.IsNotExist(err) {
			return err
		}
	}
	return os.Rename(tmp, dest)
}

// runMediaDownload is `bp media download`.
func runMediaDownload(out *writer, g globals, ctx manifest.Context, tail []string) int {
	if g.help {
		printMediaDownloadHelp(out)
		return exitOK
	}
	a, err := parseMediaDownloadArgs(tail)
	if err != nil {
		return usageErrf(out, func() { printMediaDownloadHelp(out) }, "media download: %v", err)
	}
	dataset := docDiffDataset(ctx)
	var assets []mediaDownloadAsset
	var results []mediaDownloadResult
	for _, id := range a.ids {
		var one struct {
			Result mediaDownloadAsset `json:"result"`
		}
		if !safeMediaDownloadID(id) {
			results = append(results, mediaDownloadResult{ID: id, Err: "not an asset id", exit: exitUsage})
		} else if err, code := mediaDownloadGet(ctx, ctxScopedURL(ctx, "/v1/media/"+url.PathEscape(dataset)+"/"+url.PathEscape(id)), &one); err != nil {
			results = append(results, mediaDownloadResult{ID: id, Err: err.Error(), exit: code})
		} else {
			assets = append(assets, one.Result)
		}
	}
	if a.collection != "" {
		listed, err, code := mediaDownloadCollection(ctx, dataset, a.collection)
		if err != nil {
			return useError(out, "request_failed", fmt.Sprintf("media download: collection %s: %v. Nothing was saved.", a.collection, err), code)
		}
		if assets = append(assets, listed...); len(assets) > mediaDownloadMaxAssets {
			return usageErrf(out, func() { printMediaDownloadHelp(out) }, "media download: %d assets is over the limit of %d a call", len(assets), mediaDownloadMaxAssets)
		}
	}
	if err := os.MkdirAll(a.out, 0o755); err != nil {
		return useError(out, "failed", fmt.Sprintf("media download: %v", err), exitGeneric)
	}
	for _, r := range results {
		printMediaDownloadLine(out, r)
	}

	q, _ := url.ParseQuery(a.query)
	ws, project := ctx.Workspace, ctx.Project
	if ws == "" {
		ws = "default"
	}
	if project == "" {
		project = "default"
	}
	client, pacer := newTransferClient(), newMediaPacer(defaultMediaRatePerMinute)
	used := map[string]bool{}
	for _, as := range assets {
		r := mediaDownloadResult{ID: as.ID, exit: exitGeneric}
		base := mediaDownloadName(as.OriginalName, as.ID, q.Get("fm"))
		name := base
		// Keep the same names for batches that include a file named <name>.partial.
		for n := 1; used[mediaDownloadKey(name)] || used[mediaDownloadKey(name+".partial")]; n++ {
			name = as.ID + "-" + base
			if n > 1 {
				name = strconv.Itoa(n) + "-" + name
			}
		}
		used[mediaDownloadKey(name)] = true
		dest := filepath.Join(a.out, name)
		ref := mediaBlobRef{path: as.Path, project: project, query: a.query, maxBytes: mediaDownloadUnsizedCap}
		if as.Size != nil && a.query == "" {
			ref.size, ref.sizeKnown = *as.Size, true
		}
		tmp := filepath.Join(a.out, ".bp-"+rand.Text()+".partial")
		if _, statErr := os.Lstat(dest); !safeMediaDownloadID(as.ID) || !safeBlobPath(as.Path) {
			r.Err = fmt.Sprintf("the server named an unsafe id or path %q", as.Path)
		} else if statErr == nil && !a.force {
			r.Err = dest + " already exists; --force overwrites it"
		} else if _, _, err, code := fetchOneBlobWithFlags(client, pacer, strings.TrimRight(ctx.Server, "/"), ctx.Token, ws, ref, tmp, os.O_WRONLY|os.O_EXCL); err != nil {
			r.Err, r.exit = err.Error(), code
		} else if err := saveMediaDownload(tmp, dest, a.force); err != nil {
			_ = os.Remove(tmp)
			r.Err = err.Error()
		} else {
			r.File = dest
		}
		results = append(results, r)
		printMediaDownloadLine(out, r)
	}
	return finishMediaDownload(out, results)
}

func printMediaDownloadLine(out *writer, r mediaDownloadResult) {
	if r.Err != "" {
		out.progressf("failed  %s  %s", r.ID, r.Err)
	} else {
		out.progressf("saved   %s  %s", r.File, r.ID)
	}
}

// finishMediaDownload prints the count and names the assets that failed.
func finishMediaDownload(out *writer, results []mediaDownloadResult) int {
	saved, exit := 0, exitOK
	var failed []string
	for _, r := range results {
		if r.Err == "" {
			saved++
			continue
		}
		failed = append(failed, r.ID)
		if exit == exitOK {
			exit = max(r.exit, exitGeneric)
		}
	}
	if !out.emitStructured(map[string]any{"files": results, "saved": saved, "failed": len(failed)}) {
		out.outf("%d saved, %d failed", saved, len(failed))
	}
	if len(failed) > 0 {
		out.userErr("media download: %d file(s) failed: %s", len(failed), strings.Join(failed, ", "))
	}
	return exit
}
