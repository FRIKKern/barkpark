package cli

// migrate_media.go is `bp migrate --media`: copy the source dataset's media
// files to the target with their asset ids, before the documents, through the
// plan and upload `bp import --media` uses (media_copy.go). Files go one at a
// time through a scratch directory: read up to the listed size, checked
// against the listed SHA-1, uploaded, then removed.

import (
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// mediaContext is the manifest.Context the media_copy helpers read.
func (e migrateEndpoint) mediaContext() manifest.Context {
	return manifest.Context{Server: e.url, Token: e.token, Workspace: e.workspace, Project: e.project}
}

// migrateListMedia lists every media file of one dataset on ep.
func migrateListMedia(ep migrateEndpoint, dataset string) ([]mediaCopyAsset, error) {
	assets, status, body, err := listDatasetMedia(ep.mediaContext(), dataset)
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, fmt.Errorf("status %d: %s", status, classifyError(status, body).errorMessage())
	}
	for _, a := range assets {
		if a.ID == "" || strings.ContainsAny(a.ID, `/\`) || !safeBlobPath(a.Path) {
			return nil, fmt.Errorf("media %q has an unsafe id or path %q", a.ID, a.Path)
		}
	}
	return assets, nil
}

// migrateCopyMedia plans the copy against what the target dataset holds and
// sends each file the plan did not skip. A file the target holds under the
// same id with other bytes refuses the run before anything is sent.
func migrateCopyMedia(out *writer, plan migratePlan) (*importMedia, error) {
	src, err := migrateListMedia(plan.from, plan.dataset)
	if err != nil {
		return nil, fmt.Errorf("list source media: %v", err)
	}
	held, err := migrateListMedia(plan.to, plan.toDataset)
	if err != nil {
		return nil, fmt.Errorf("list target media: %v", err)
	}
	dir, err := os.MkdirTemp("", "bp-migrate-media-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	if err := os.MkdirAll(filepath.Join(dir, "files"), 0o755); err != nil {
		return nil, err
	}
	m := &importMedia{dir: dir, assets: src, ids: map[string]bool{}, paths: map[string]string{}}
	for _, a := range src {
		m.ids[a.ID] = true
	}
	m.plan(held, false)
	if m.refused() {
		names := make([]string, 0, len(m.differ))
		for _, d := range m.differ {
			names = append(names, d.String())
		}
		return nil, fmt.Errorf("%s/%s already holds %d media file(s) under the same asset id with other bytes: %s",
			plan.to.name, plan.toDataset, len(m.differ), strings.Join(names, ", "))
	}

	toCtx := plan.to.mediaContext()
	upload := ctxScopedURL(toCtx, "/v1/media/"+url.PathEscape(plan.toDataset)+"/upload")
	client := newTransferClient()
	pacer := newMediaPacer(defaultMediaRatePerMinute)
	for k, a := range m.send {
		dest := filepath.Join(dir, "files", a.ID)
		ref := mediaBlobRef{path: a.Path, size: a.Size, sizeKnown: true, project: plan.from.project}
		if _, _, ferr, _ := fetchOneBlob(client, pacer, plan.from.url, plan.from.token, plan.from.workspace, ref, dest); ferr != nil {
			return nil, fmt.Errorf("read media %s (%s): %v", a.ID, a.Path, ferr)
		}
		if a.SHA1 != "" {
			if sum, serr := mediaFileSHA1(dest); serr != nil || sum != a.SHA1 {
				return nil, fmt.Errorf("media %s: the bytes read do not match sha1 %s", a.ID, a.SHA1)
			}
		}
		path, uerr := m.uploadOne(upload, toCtx, a)
		_ = os.Remove(dest)
		if uerr != nil {
			return nil, fmt.Errorf("upload media %s: %v", a.ID, uerr)
		}
		m.paths[a.ID] = path
		if !out.machineOut() && (k+1)%25 == 0 {
			out.errf("migrate: %d of %d media file(s) copied", k+1, len(m.send))
		}
	}
	if !out.machineOut() {
		out.outf("  ✓ media: %s", m.planSummary("copied"))
	}
	return m, nil
}

// migrateMediaFileInfo points each copied asset document's fileInfo at the
// target's copy of its file, as `bp import --media` does: the target stores
// the bytes under its own path. Every other document passes through as read.
func migrateMediaFileInfo(docs []json.RawMessage, m *importMedia) []json.RawMessage {
	if m == nil {
		return docs
	}
	out := make([]json.RawMessage, len(docs))
	for i, raw := range docs {
		out[i] = raw
		var doc map[string]json.RawMessage
		if json.Unmarshal(raw, &doc) != nil {
			continue
		}
		var id, typ string
		_ = json.Unmarshal(doc["_id"], &id)
		_ = json.Unmarshal(doc["_type"], &typ)
		path := m.paths[strings.TrimPrefix(strings.TrimPrefix(id, "drafts."), "asset-")]
		if typ != "mediaAsset" || path == "" {
			continue
		}
		info := map[string]any{}
		_ = json.Unmarshal(doc["fileInfo"], &info)
		info["path"] = path
		info["url"] = "/media/files/" + path
		fi, ferr := json.Marshal(info)
		if ferr != nil {
			continue
		}
		doc["fileInfo"] = fi
		if b, berr := json.Marshal(doc); berr == nil {
			out[i] = b
		}
	}
	return out
}
