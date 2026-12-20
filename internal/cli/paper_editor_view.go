package cli

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Barkdown launches separate bp processes for a raw read and a fenced batch.
// An editor can opt into pairing them by providing a private directory for
// the lifetime of the session. Ordinary CLI, headless and BPML writes never
// borrow a proof from an unrelated read. Never fetch a new view on save:
// visibility can change without advancing the content revision.
func sendEditorRequest(req *manifestRequest, ctx manifest.Context, command, output string, tail []string) (int, []byte, string, error) {
	root := os.Getenv("BARKDOWN_PAPER_VIEW_DIR")
	if root == "" || output != "json" || (command != docGetCommandID && command != "bulldocs.patch") {
		return sendManifestRequest(req)
	}

	u, err := url.Parse(req.url)
	if err != nil {
		return sendManifestRequest(req)
	}
	if command == docGetCommandID && len(tail) == 4 && tail[0] == "paper" &&
		tail[2] == "--perspective" && tail[3] == "raw" && u.Query().Get("perspective") == "raw" {
		status, body, ct, err := sendManifestRequest(req)
		if err == nil && status == 200 {
			rememberEditorRead(root, ctx, tail[1], body)
		}
		return status, body, ct, err
	}
	if command == "bulldocs.patch" && len(tail) == 3 && tail[1] == "--file" && tail[2] == "-" &&
		strings.HasSuffix(u.Path, "/bulldocs/papers/"+tail[0]+"/ops") {
		req.body = withEditorView(root, ctx, tail[0], req.body)
	}
	return sendManifestRequest(req)
}

// The caller, credentials, destination and revision must all match. No
// document bytes, paths, slugs or credentials are stored in the directory.
func editorReadDir(root string, ctx manifest.Context, slug string, rev int64) string {
	scope, _ := json.Marshal([]string{ctx.Server, ctx.Workspace, ctx.Project, ctx.Dataset, ctx.Token, slug})
	return filepath.Join(root, fmt.Sprintf("%d-%x-%d", os.Getppid(), sha256.Sum256(scope), rev))
}

func rememberEditorRead(root string, ctx manifest.Context, slug string, body []byte) {
	var envelope struct {
		Result struct {
			ID     string          `json:"_id"`
			Type   string          `json:"_type"`
			Draft  bool            `json:"_draft"`
			Rev    int64           `json:"rev"`
			Blocks json.RawMessage `json:"blocks"`
		} `json:"result"`
	}
	if json.Unmarshal(body, &envelope) != nil {
		return
	}
	p := envelope.Result
	if p.ID != slug || p.Type != "paper" || p.Draft || p.Rev <= 0 {
		return
	}
	// Keep distinct reads at the same revision distinct. A second view
	// makes that revision ambiguous, even if visibility later flips back.
	name := "incomplete"
	if len(p.Blocks) > 0 && p.Blocks[0] == '[' {
		name = fmt.Sprintf("%x", sha256.Sum256(p.Blocks))
	}
	_ = os.MkdirAll(filepath.Join(editorReadDir(root, ctx, slug, p.Rev), name), 0700)
}

func withEditorView(root string, ctx manifest.Context, slug string, body []byte) []byte {
	var batch map[string]json.RawMessage
	var rev int64
	if json.Unmarshal(body, &batch) != nil || len(batch) != 2 || json.Unmarshal(batch["ifRev"], &rev) != nil ||
		rev <= 0 || len(batch["ops"]) == 0 || batch["ops"][0] != '[' {
		return body
	}
	entries, err := os.ReadDir(editorReadDir(root, ctx, slug, rev))
	if err != nil || len(entries) != 1 || !entries[0].IsDir() {
		return body
	}
	view := entries[0].Name()
	if digest, err := hex.DecodeString(view); err != nil || len(digest) != sha256.Size {
		return body
	}
	batch["blocksView"], _ = json.Marshal(view)
	encoded, err := json.Marshal(batch)
	if err != nil {
		return body
	}
	return encoded
}
