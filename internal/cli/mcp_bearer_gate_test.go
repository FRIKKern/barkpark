package cli

// The /mcp door's bearer gate (mcpBearerGate): a presented bearer the API
// does not know gets 401 before anything is served, and the challenge names
// the RFC 9728 document. No bearer, a live bearer and
// the wider toolsets are served as before.

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

const mcpToolsListBody = `{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}`

// postMCP sends one raw JSON-RPC POST to the door, as a remote client would.
func postMCP(t *testing.T, endpoint, auth string, header map[string]string) *http.Response {
	t.Helper()
	req, err := http.NewRequest(http.MethodPost, endpoint, strings.NewReader(mcpToolsListBody))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	if auth != "" {
		req.Header.Set("Authorization", auth)
	}
	for k, v := range header {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func TestMCPHTTPRefusesBadBearerBeforeServing(t *testing.T) {
	cases := []struct {
		name string
		auth string
	}{
		{name: "unknown bearer", auth: "Bearer wrong-token"},
		{name: "not a bearer", auth: "Basic Zm9vOmJhcg=="},
		{name: "empty bearer", auth: "Bearer "},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			backend, endpoint := newMCPHTTPStack(t, "tasks")

			resp := postMCP(t, endpoint, tc.auth, map[string]string{"X-Forwarded-Proto": "https"})
			if resp.StatusCode != http.StatusUnauthorized {
				body, _ := io.ReadAll(resp.Body)
				t.Fatalf("tools/list with %q: status %d, want 401; body %s", tc.auth, resp.StatusCode, body)
			}
			challenge := resp.Header.Get("WWW-Authenticate")
			host := strings.TrimPrefix(endpoint, "http://")
			want := `Bearer error="invalid_token", resource_metadata="https://` + host + `/.well-known/oauth-protected-resource/mcp"`
			if challenge != want {
				t.Fatalf("WWW-Authenticate = %q, want %q", challenge, want)
			}
			body, _ := io.ReadAll(resp.Body)
			if strings.Contains(string(body), "task_") {
				t.Fatalf("a refused request leaked the tool list: %s", body)
			}

			seen, _, claims := backend.snapshot()
			if claims != 0 {
				t.Fatalf("refused request caused %d claim(s)", claims)
			}
			for _, s := range seen {
				if s.Path != "/v1/auth/token" {
					t.Fatalf("a refused request reached %s downstream; only the bearer check may run", s.Path)
				}
				if strings.Contains(s.Auth, mcpHTTPAmbientToken) {
					t.Fatalf("AMBIENT TOKEN LEAKED on the bearer check: %q", s.Auth)
				}
			}
		})
	}
}

func TestMCPHTTPServesLiveAndAbsentBearer(t *testing.T) {
	for _, auth := range []string{"Bearer " + mcpHTTPGoodToken, ""} {
		_, endpoint := newMCPHTTPStack(t, "tasks")
		resp := postMCP(t, endpoint, auth, nil)
		body, _ := io.ReadAll(resp.Body)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("tools/list with %q: status %d, want 200; body %s", auth, resp.StatusCode, body)
		}
		if !strings.Contains(string(body), "task_show") {
			t.Fatalf("tools/list with %q did not list the tools: %s", auth, body)
		}
	}
}

func TestMCPBearerGateFailsClosedWhenTheCheckCannotAnswer(t *testing.T) {
	api := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		rw.WriteHeader(http.StatusBadGateway)
	}))
	t.Cleanup(api.Close)
	served := false
	gate := mcpBearerGate(api.URL, http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) { served = true }))

	req := httptest.NewRequest(http.MethodPost, "/mcp", strings.NewReader(mcpToolsListBody))
	req.Header.Set("Authorization", "Bearer anything")
	rec := httptest.NewRecorder()
	gate.ServeHTTP(rec, req)
	if rec.Code != http.StatusServiceUnavailable || served {
		t.Fatalf("status %d served=%v, want 503 and not served", rec.Code, served)
	}
}

func TestMCPBearerGateArmedOnCuratedToolsetsOnly(t *testing.T) {
	for toolset, want := range map[string]bool{
		mcpToolsetTasksBestEffort: true,
		mcpToolsetChatBestEffort:  true,
		"all":                     false,
		"doc":                     false,
	} {
		if got := mcpGateArmed(toolset); got != want {
			t.Fatalf("mcpGateArmed(%q) = %v, want %v", toolset, got, want)
		}
	}
	// The wide toolset keeps forward-through alone: an ingest secret is a
	// valid bearer there that /v1/auth/token cannot vouch for.
	m, err := manifest.Parse([]byte(mcpHTTPTestManifest))
	if err != nil {
		t.Fatal(err)
	}
	h, err := newMCPHTTPHandler(newWriter(io.Discard, io.Discard), globals{yes: true}, manifest.Context{Server: "http://127.0.0.1:1", Dataset: "production"}, m, "all", nil)
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/mcp", strings.NewReader(mcpToolsListBody))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	req.Header.Set("Authorization", "Bearer ingest-secret")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code == http.StatusUnauthorized || rec.Code == http.StatusServiceUnavailable {
		t.Fatalf("--tools all ran the bearer gate: status %d", rec.Code)
	}
}

func TestMCPResourceMetadataURLRefusesShapedHost(t *testing.T) {
	for host, want := range map[string]string{
		"box.example.com":     "http://box.example.com/.well-known/oauth-protected-resource/mcp",
		"127.0.0.1:4010":      "http://127.0.0.1:4010/.well-known/oauth-protected-resource/mcp",
		"[::1]:4010":          "http://[::1]:4010/.well-known/oauth-protected-resource/mcp",
		`evil", error="x`:     "",
		"box.example.com/a b": "",
	} {
		req := httptest.NewRequest(http.MethodPost, "/mcp", nil)
		req.Host = host
		if got := mcpResourceMetadataURL(req); got != want {
			t.Fatalf("host %q: got %q, want %q", host, got, want)
		}
	}
}
