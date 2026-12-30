package cli

// media_download.go is `bp media download <id>[,<id>...]`: save each asset's
// file to a folder under its file name. --collection <id> adds every asset of
// a media collection; --transform 'w=800&fm=webp' saves that rendition (the
// docs/media/IMAGE-TRANSFORMS.md parameters, passed through). Each file is read
// as for `bp export --media`, into its own hidden file. Only a complete
// download can replace an existing file, and only with --force.

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
	"golang.org/x/text/cases"
	"golang.org/x/text/unicode/norm"
)

const (
	mediaDownloadMaxAssets  = 1000
	mediaDownloadPageCap    = 10 << 20 // a metadata or listing answer past this is refused
	mediaDownloadUnsizedCap = 1 << 30  // bounds a file with no listed size (a rendition)
	mediaDownloadMaxName    = 255      // bytes in a file name, the limit of most disks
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
	out.outf("Saves each asset's file to --out (default: the working directory) under its file")
	out.outf("name, one line per file; an existing file is kept unless --force. Names that differ")
	out.outf("only in upper and lower case, or in how Unicode writes a letter (é in two encodings,")
	out.outf("ß and ss), count as the same. Of two such files the later gets its id in front, or a")
	out.outf("short name made from its id. --collection adds every asset of a media collection;")
	out.outf("--transform saves that image rendition instead (docs/media/IMAGE-TRANSFORMS.md).")
	out.outf("At most %d assets a call; any failure exits non-zero.", mediaDownloadMaxAssets)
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
	if !filepath.IsLocal(name) || strings.HasPrefix(name, ".") || strings.Contains(name, "..") || len(name) > 200 ||
		strings.ContainsFunc(name, func(r rune) bool { return r < 0x20 || r == 0x7f }) {
		name = id
	}
	fm = strings.Replace(fm, "pjpg", "jpg", 1)
	if fm != "" && len(fm) <= 8 && !strings.ContainsFunc(fm, func(r rune) bool { return (r < 'a' || r > 'z') && (r < '0' || r > '9') }) {
		name = strings.TrimSuffix(name, filepath.Ext(name)) + "." + fm
	}
	return name
}

// mediaDownloadNameKey is equal for two names bp counts as the same, on every
// system: Unicode's rules for upper and lower case (so ß is ss and ﬁ is fi) and
// for a letter encoded in two ways. A Mac disk often holds one file for both.
func mediaDownloadNameKey(name string) string {
	return norm.NFD.String(cases.Fold().String(norm.NFD.String(name)))
}

// mediaDownloadNames gives the files of one call their names. A name counts as
// taken when its key is, or when this disk holds a file of the call under it.
type mediaDownloadNames struct {
	asked map[string]bool   // file names asked for, exactly as spelled
	given map[string]string // asset id/name asked for -> the name it got
	taken map[string]bool   // keys of the names given
	saved []os.FileInfo
}

// pick keeps name if it can. A second asset of one name gets its id in front;
// if that is taken or too long, the id and a number. An asset listed again asks
// for its second name each time, so it is saved under two names at most.
func (m *mediaDownloadNames) pick(dir, id, name string) string {
	withID, ext := id+"-"+name, filepath.Ext(name)
	if len(ext) > 20 {
		ext = "" // not an extension, and the number must fit
	}
	if m.asked[name] {
		name = withID
	}
	m.asked[name] = true
	if got := m.given[id+"/"+name]; got != "" {
		// A failed fetch reserved a name but left no file. Another asset may
		// now own it under a spelling that this disk treats as the same.
		st, err := os.Lstat(filepath.Join(dir, got))
		if err == nil && slices.ContainsFunc(m.saved, func(f os.FileInfo) bool {
			return f.Name() == got && os.SameFile(f, st)
		}) {
			return got
		}
	}
	got := name
	for n := 1; len(got) > mediaDownloadMaxName || m.isTaken(dir, got); n++ {
		if got = withID; n > 1 {
			got = id + "-" + strconv.Itoa(n) + ext
		}
	}
	m.given[id+"/"+name], m.taken[mediaDownloadNameKey(got)] = got, true
	return got
}

func (m *mediaDownloadNames) isTaken(dir, name string) bool {
	st, err := os.Lstat(filepath.Join(dir, name))
	return m.taken[mediaDownloadNameKey(name)] ||
		err == nil && slices.ContainsFunc(m.saved, func(f os.FileInfo) bool { return os.SameFile(f, st) })
}

func safeMediaDownloadID(id string) bool {
	return filepath.IsLocal(id) && !strings.HasPrefix(id, ".") && !strings.ContainsAny(id, "/\\\x00") && len(id) <= 200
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

// mediaDownloadSave fetches one file into a new file beside dest and saves it
// once whole. The new file is hidden, which mediaDownloadName never lets a name
// be, and is only used if nothing has that name.
func mediaDownloadSave(client *http.Client, pacer *mediaPacer, ctx manifest.Context, ws string, ref mediaBlobRef, dest string, force bool, link func(string, string) error) (error, int) {
	part := filepath.Join(filepath.Dir(dest), ".bp-download-"+rand.Text())
	f, err := os.OpenFile(part, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o666)
	if err != nil {
		return err, exitGeneric
	}
	defer os.Remove(part)
	body, err, code := fetchBlobBody(client, pacer, strings.TrimRight(ctx.Server, "/"), ctx.Token, ws, ref)
	if err != nil {
		_ = f.Close()
		return err, code
	}
	defer body.Close()
	if _, _, err, code := writeBlob(body, ref, f); err != nil {
		return err, code
	}
	if force {
		return os.Rename(part, dest), exitGeneric
	}
	// Another download may have finished during the fetch. Link publishes
	// the whole file without replacing a destination that now exists.
	err = link(part, dest)
	if err != nil && !errors.Is(err, os.ErrExist) {
		err = mediaDownloadRename(part, dest)
	}
	if errors.Is(err, os.ErrExist) {
		err = fmt.Errorf("%s already exists; --force overwrites it", dest)
	}
	return err, exitGeneric
}

// A disk without hard links still needs an exclusive claim on dest.
// An interruption can leave an empty reservation, never a partial copy.
func mediaDownloadRename(part, dest string) error {
	f, err := os.OpenFile(dest, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	reserved, statErr := f.Stat()
	err = f.Close()
	if statErr != nil {
		return statErr
	}
	ours := func() bool {
		st, err := os.Lstat(dest)
		return err == nil && st.Size() == 0 && os.SameFile(reserved, st)
	}
	if err == nil {
		if !ours() {
			return os.ErrExist
		}
		err = os.Rename(part, dest)
	}
	if err != nil && ours() {
		_ = os.Remove(dest)
	}
	return err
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
	names := mediaDownloadNames{asked: map[string]bool{}, given: map[string]string{}, taken: map[string]bool{}}
	for _, as := range assets {
		r := mediaDownloadResult{ID: as.ID, exit: exitGeneric}
		name := mediaDownloadName(as.OriginalName, as.ID, q.Get("fm"))
		if safeMediaDownloadID(as.ID) { // else it fails below
			name = names.pick(a.out, as.ID, name)
		}
		dest := filepath.Join(a.out, name)
		ref := mediaBlobRef{path: as.Path, project: project, query: a.query, maxBytes: mediaDownloadUnsizedCap}
		if as.Size != nil && a.query == "" {
			ref.size, ref.sizeKnown = *as.Size, true
		}
		if _, statErr := os.Lstat(dest); !safeMediaDownloadID(as.ID) || !safeBlobPath(as.Path) {
			r.Err = fmt.Sprintf("the server named an unsafe id or path %q", as.Path)
		} else if statErr == nil && !a.force {
			r.Err = dest + " already exists; --force overwrites it"
		} else if err, code := mediaDownloadSave(client, pacer, ctx, ws, ref, dest, a.force, os.Link); err != nil {
			r.Err, r.exit = err.Error(), code
		} else {
			r.File = dest
			if st, err := os.Lstat(dest); err == nil {
				names.saved = append(names.saved, st)
			}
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
