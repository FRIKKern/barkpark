package cli

import (
	"encoding/json"
	"net/url"
	"os"
	"regexp"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Seating a viewer on a box with no mail server takes two bp commands, both
// declared by the server's manifest (api capabilities.ex) and dispatched by
// the generic manifest path, with no built-in:
//
//	bp workspace member-add <email> --keep_password   (vouch, keep the password)
//	bp auth login-link <email>                        (one-time sign-in link)
//
// These tests read each command out of capabilities.ex instead of retyping
// it, then check the request bp builds from it.

var (
	viewerHTTPDecl   = regexp.MustCompile(`"(GET|POST|PUT|PATCH|DELETE)",\s*"(/[^"]*)",\s*"([a-z_]+)"`)
	viewerArgDecl    = regexp.MustCompile(`arg\("([^"]+)",\s*(true|false),\s*"([^"]+)"`)
	viewerFlagDecl   = regexp.MustCompile(`flag\(\s*"([^"]+)",\s*"([^"]+)"`)
	viewerPrefixDecl = regexp.MustCompile(`scoped_prefix:\s*"([^"]+)"`)
)

// declaredCoreCmd rebuilds one core_cmd block of capabilities.ex as the
// manifest.Command bp would read from GET /v1/capabilities.
func declaredCoreCmd(t *testing.T, id string) manifest.Command {
	t.Helper()
	raw, err := os.ReadFile(capabilitiesPath)
	if err != nil {
		t.Fatalf("read %s: %v", capabilitiesPath, err)
	}
	src := string(raw)
	start := strings.Index(src, `core_cmd(`+"\n"+`        "`+id+`",`)
	if start < 0 {
		t.Fatalf("%s declares no core_cmd %q", capabilitiesPath, id)
	}
	block := src[start:]
	if next := strings.Index(block[1:], "core_cmd("); next >= 0 {
		block = block[:next+1]
	}

	h := viewerHTTPDecl.FindStringSubmatch(block)
	if h == nil {
		t.Fatalf("core_cmd %q: no method/path/tier triple", id)
	}
	noun, verb, _ := strings.Cut(id, ".")
	cmd := manifest.Command{
		ID: id, Noun: noun, Verb: verb, AuthTier: h[3],
		HTTP:   manifest.HTTP{Method: h[1], PathTemplate: h[2]},
		Writes: strings.Contains(block, "writes: true"),
	}
	for _, a := range viewerArgDecl.FindAllStringSubmatch(block, -1) {
		cmd.Args = append(cmd.Args, manifest.Arg{Name: a[1], Required: a[2] == "true", Type: a[3]})
	}
	for _, f := range viewerFlagDecl.FindAllStringSubmatch(block, -1) {
		cmd.Flags = append(cmd.Flags, manifest.Flag{Name: f[1], Type: f[2]})
	}
	if p := viewerPrefixDecl.FindStringSubmatch(block); p != nil {
		cmd.ScopedPrefix = scopedPrefixOf(p[1])
	}
	return cmd
}

func TestLoginLinkMintsForTheNamedAccount(t *testing.T) {
	cmd := declaredCoreCmd(t, "auth.login-link")
	if cmd.AuthTier != "admin" || !cmd.Writes {
		t.Fatalf("auth.login-link: tier=%q writes=%v, want an admin-tier write", cmd.AuthTier, cmd.Writes)
	}

	req, derr := buildManifestRequest(globals{}, tokenCtx("https://box.example"),
		&manifest.Manifest{}, cmd, []string{"reader@example.com"}, false)
	if derr != nil {
		t.Fatalf("buildManifestRequest: %v", derr)
	}
	if req.method != "POST" {
		t.Errorf("method = %q, want POST", req.method)
	}
	u, _ := url.Parse(req.url)
	if u.Path != "/v1/auth/login-links" {
		t.Errorf("path = %q, want /v1/auth/login-links (instance-wide, not workspace-scoped)", u.Path)
	}
	var body map[string]any
	if err := json.Unmarshal(req.body, &body); err != nil {
		t.Fatalf("body is not JSON: %v (%q)", err, req.body)
	}
	if body["email"] != "reader@example.com" {
		t.Errorf("body = %s, want the email the link signs in", req.body)
	}

	if _, derr := buildManifestRequest(globals{}, tokenCtx("https://box.example"),
		&manifest.Manifest{}, cmd, nil, false); derr == nil {
		t.Error("auth.login-link without an email must be refused before any request")
	}
}

func TestMemberAddKeepPasswordReachesTheServer(t *testing.T) {
	cmd := declaredCoreCmd(t, "workspace.member-add")

	req, derr := buildManifestRequest(globals{}, tokenCtx("https://box.example"),
		&manifest.Manifest{}, cmd, []string{"reader@example.com", "--keep_password"}, false)
	if derr != nil {
		t.Fatalf("buildManifestRequest: %v", derr)
	}
	u, _ := url.Parse(req.url)
	if u.Path != "/w/gyldendal/p/default/v1/members" {
		t.Errorf("path = %q, want the scoped members route", u.Path)
	}
	sent := u.Query().Get("keep_password")
	var body map[string]any
	_ = json.Unmarshal(req.body, &body)
	if v, ok := body["keep_password"]; ok {
		sent = strings.ToLower(strings.TrimSpace(viewerFlagValue(v)))
	}
	if sent != "true" {
		t.Errorf("--keep_password did not reach the server as true; url=%q body=%s", req.url, req.body)
	}

	// Without the switch keep_password is never true, so the server keeps its
	// default (the reclaim, owner ruling #7).
	req, derr = buildManifestRequest(globals{}, tokenCtx("https://box.example"),
		&manifest.Manifest{}, cmd, []string{"reader@example.com"}, false)
	if derr != nil {
		t.Fatalf("buildManifestRequest: %v", derr)
	}
	if strings.Contains(req.url, "keep_password=true") || strings.Contains(string(req.body), `"keep_password":true`) {
		t.Errorf("keep_password=true sent without the switch; url=%q body=%s", req.url, req.body)
	}
}

func viewerFlagValue(v any) string {
	b, _ := json.Marshal(v)
	return strings.Trim(string(b), `"`)
}
