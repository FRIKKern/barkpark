package cli

// migrate_media.go is `bp migrate --media`: copy each media file with its
// asset id before the documents, through the media copy of `bp export/import
// --media` (media_copy.go). A file the target holds with the same size and
// SHA-1 is skipped.

import (
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

// migratePlanMedia lists the media of both datasets and plans the copy.
func migratePlanMedia(from, to migrateEndpoint) (*importMedia, error) {
	list := func(e migrateEndpoint, side string) ([]mediaCopyAsset, error) {
		assets, status, body, err := listDatasetMedia(e.ctx(), e.dataset)
		if err == nil && (status < 200 || status >= 300) {
			err = fmt.Errorf("%s", classifyError(status, body).errorMessage())
		}
		if err != nil {
			return nil, fmt.Errorf("cannot read the media of the %s %s: %v", side, migrateScopeName(e), err)
		}
		return assets, nil
	}
	src, err := list(from, "source")
	if err != nil {
		return nil, err
	}
	m := &importMedia{assets: src, ids: map[string]bool{}, paths: map[string]string{}}
	for _, a := range src {
		if a.ID == "" || strings.ContainsAny(a.ID, `/\`) || !safeBlobPath(a.Path) {
			return nil, fmt.Errorf("the source lists asset %q with an unsafe id or path %q", a.ID, a.Path)
		}
		m.ids[a.ID] = true
	}
	held, err := list(to, "target")
	if err != nil {
		return nil, err
	}
	m.plan(held, false)
	return m, nil
}

// migrateCopyMedia copies each planned file one at a time: read from the
// source into a temporary file, checked against its listed size and SHA-1,
// then uploaded to the target with its id, and removed.
func migrateCopyMedia(out *writer, plan migratePlan) error {
	m := plan.media
	dir, err := os.MkdirTemp("", "bp-migrate-media-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	if err := os.Mkdir(filepath.Join(dir, "files"), 0o700); err != nil {
		return err
	}
	m.dir = dir
	client := newTransferClient()
	pacer := newMediaPacer(defaultMediaRatePerMinute)
	upload := plan.to.scopedURL("/v1/media/" + url.PathEscape(plan.to.dataset) + "/upload")
	for k, a := range m.send {
		dest := filepath.Join(dir, "files", a.ID)
		if err := migrateFetchMedia(client, pacer, plan.from, a, dest); err != nil {
			return fmt.Errorf("reading %s (%s) from the source: %v", a.ID, a.Path, err)
		}
		path, err := m.uploadOne(upload, plan.to.ctx(), a)
		_ = os.Remove(dest)
		if err != nil {
			return fmt.Errorf("uploading %s: %v", a.ID, err)
		}
		m.paths[a.ID] = path
		if !out.machineOut() && (k+1)%25 == 0 {
			out.errf("migrate: %d of %d media file(s) copied", k+1, len(m.send))
		}
	}
	return nil
}

// migrateFetchMedia streams one file to dest. It reads at most one byte past
// the listed size, so a longer body stops there, and checks the size and,
// when the source lists one, the SHA-1. A failed file is removed.
func migrateFetchMedia(client *http.Client, pacer *mediaPacer, from migrateEndpoint, a mediaCopyAsset, dest string) (err error) {
	ref := mediaBlobRef{path: a.Path, project: from.project}
	target := blobFetchURL(from.url, from.workspace, ref)
	resp, err := pacer.do(client, func() (*http.Request, error) {
		req, rerr := http.NewRequest(http.MethodGet, target, nil)
		if rerr == nil && from.token != "" {
			req.Header.Set("Authorization", "Bearer "+from.token)
		}
		return req, rerr
	})
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		body, _ := readCapped(resp.Body, maxResponseBytes)
		return fmt.Errorf("HTTP %d: %s", resp.StatusCode, classifyError(resp.StatusCode, body).errorMessage())
	}
	f, err := os.Create(dest)
	if err != nil {
		return err
	}
	defer func() {
		if err != nil {
			_ = os.Remove(dest)
		}
	}()
	h := sha1.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(resp.Body, a.Size+1))
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	if n != a.Size {
		return fmt.Errorf("the source listed %d bytes and sent %d or more", a.Size, n)
	}
	if sum := hex.EncodeToString(h.Sum(nil)); a.SHA1 != "" && !strings.EqualFold(sum, a.SHA1) {
		return fmt.Errorf("the bytes read have sha1 %s, the source lists %s", sum, a.SHA1)
	}
	return nil
}

// migrateMediaResolve points each copied asset document in docs at the
// target's copy of its file, as `bp import --media` does (importMedia.resolve).
func migrateMediaResolve(m *importMedia, docs []json.RawMessage) error {
	for i, raw := range docs {
		var head struct {
			ID   string `json:"_id"`
			Type string `json:"_type"`
		}
		if err := json.Unmarshal(raw, &head); err != nil {
			return err
		}
		path := m.paths[strings.TrimPrefix(strings.TrimPrefix(head.ID, "drafts."), "asset-")]
		if head.Type != "mediaAsset" || path == "" {
			continue
		}
		var doc map[string]json.RawMessage
		if err := json.Unmarshal(raw, &doc); err != nil {
			return err
		}
		if err := setAssetFilePath(doc, path); err != nil {
			return err
		}
		body, err := json.Marshal(doc)
		if err != nil {
			return err
		}
		docs[i] = body
	}
	return nil
}

// setAssetFilePath sets fileInfo.path and fileInfo.url of an asset document
// to the target's path, keeping every other fileInfo field.
func setAssetFilePath(doc map[string]json.RawMessage, path string) error {
	info := map[string]any{}
	if fi, ok := doc["fileInfo"]; ok {
		_ = json.Unmarshal(fi, &info)
	}
	info["path"] = path
	info["url"] = "/media/files/" + path
	fi, err := json.Marshal(info)
	if err != nil {
		return err
	}
	doc["fileInfo"] = fi
	return nil
}
