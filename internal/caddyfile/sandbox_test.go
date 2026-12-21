package caddyfile

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"
)

// The values deploy/caddy/barkifact-sandbox.caddy is rendered with.
var referenceSandbox = SandboxHost{
	Suffix:   "media.guerrilla.barkpark.cloud",
	Upstream: "localhost:4001",
	CertPath: "/etc/caddy/barkifact/fullchain.pem",
	KeyPath:  "/etc/caddy/barkifact/privkey.pem",
}

const referenceSandboxFile = "../../deploy/caddy/barkifact-sandbox.caddy"

func mustRenderSandbox(t *testing.T, s SandboxHost) string {
	t.Helper()
	out, err := RenderSandboxHost(s)
	if err != nil {
		t.Fatalf("RenderSandboxHost(%+v): %v", s, err)
	}
	return out
}

// The reference file a person pastes on a hand-managed box is the renderer's
// output under a comment header, byte for byte, so the two can't drift.
func TestSandboxHostReferenceFileIsTheRenderedBlock(t *testing.T) {
	raw, err := os.ReadFile(referenceSandboxFile)
	if err != nil {
		t.Fatalf("read %s: %v", referenceSandboxFile, err)
	}
	ref := string(raw)
	want := mustRenderSandbox(t, referenceSandbox)
	if !strings.HasSuffix(ref, want) {
		t.Fatalf("%s does not end with the rendered block; regenerate it.\n--- rendered ---\n%s", referenceSandboxFile, want)
	}
	for i, line := range strings.Split(strings.TrimSuffix(ref, want), "\n") {
		if line != "" && !strings.HasPrefix(line, "#") {
			t.Fatalf("%s line %d is above the rendered block and is not a comment: %q", referenceSandboxFile, i+1, line)
		}
	}
}

func TestSandboxHostBlockShape(t *testing.T) {
	out := mustRenderSandbox(t, referenceSandbox)
	for _, want := range []string{
		SandboxHostMarker,
		"*.media.guerrilla.barkpark.cloud, media.guerrilla.barkpark.cloud {",
		"tls /etc/caddy/barkifact/fullchain.pem /etc/caddy/barkifact/privkey.pem",
		"reverse_proxy localhost:4001 {",
		"handle_errors 502 503 504 {",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("block lacks %q\n%s", want, out)
		}
	}
	// The Studio-only blocks instance-deploy.sh arms are found by these
	// markers; the sandbox block must never look like one of them.
	for _, never := range []string{"BARKPARK_MAINTENANCE", "BARKPARK_MCP_ROUTE", "BARKPARK_CONNECTORS_ROUTE", "on_demand", "handle_errors {"} {
		if strings.Contains(out, never) {
			t.Errorf("block carries %q", never)
		}
	}
	if strings.Count(out, "{") != strings.Count(out, "}") {
		t.Errorf("unbalanced braces:\n%s", out)
	}
}

// The headers block, checked against the rules the app holds for untrusted
// content (FramePolicy and BarkparkWeb.Plugs.SandboxHost).
func TestSandboxHostHeadersMatchTheUntrustedContentRules(t *testing.T) {
	out := mustRenderSandbox(t, referenceSandbox)

	src, err := os.ReadFile("../../api/priv/plugins/barkifact/lib/frame_policy.ex")
	if err != nil {
		t.Fatalf("read frame_policy.ex: %v", err)
	}
	m := regexp.MustCompile(`@sandbox "([^"]+)"`).FindSubmatch(src)
	if m == nil {
		t.Fatal("frame_policy.ex has no @sandbox attribute; the ceiling can't be checked against it")
	}
	if got, want := SandboxCSPCeiling, "sandbox "+string(m[1]); got != want {
		t.Errorf("Caddy's CSP ceiling %q is not the frame's sandbox %q: Caddy would cap pages below or above what the frame grants", got, want)
	}
	for _, flag := range []string{"allow-same-origin", "allow-forms", "allow-top-navigation", "allow-downloads", "allow-modals"} {
		if strings.Contains(SandboxCSPCeiling, flag) {
			t.Errorf("the ceiling grants %s", flag)
		}
	}

	for _, want := range []string{
		"\t\tdefer\n",
		"\t\t-Set-Cookie\n",
		"\t\theader_down -Set-Cookie\n",
		"\trequest_header -Cookie\n",
		"\trequest_header -Authorization\n",
		fmt.Sprintf("\t\t+Content-Security-Policy %q\n", SandboxCSPCeiling),
		"\t\tX-Content-Type-Options nosniff\n",
		"\t\tReferrer-Policy no-referrer\n",
		"\t\tCross-Origin-Opener-Policy same-origin\n",
		"\t\t?Cache-Control no-store\n",
		"\t@write not method GET HEAD\n",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("headers lack %q", strings.TrimSpace(want))
		}
	}

	// Things Caddy must NOT do, each because it would break or weaken a page:
	//   - set frame-ancestors or replace the app's CSP: errors must stay
	//     framable by Studio, refusals unframable;
	//   - send Cross-Origin-Resource-Policy same-origin/same-site: the page
	//     runs in an opaque origin, so its own CSS, JS and images would be
	//     refused;
	//   - drop Access-Control-Allow-Origin: an opaque page's fetch of its own
	//     files is cross-origin and needs the app's `*`;
	//   - cache: unpublishing or deleting a page takes effect at once.
	for _, never := range []string{"frame-ancestors", "\t\tContent-Security-Policy", "Cross-Origin-Resource-Policy", "Access-Control", "cache_", "public", "immutable"} {
		if strings.Contains(out, never) {
			t.Errorf("block carries %q", never)
		}
	}
}

func TestSandboxHostRefusesUnsafeValues(t *testing.T) {
	ok := referenceSandbox
	cases := map[string]func(*SandboxHost){
		"empty suffix":        func(s *SandboxHost) { s.Suffix = "" },
		"single-label suffix": func(s *SandboxHost) { s.Suffix = "media" },
		"wildcard suffix":     func(s *SandboxHost) { s.Suffix = "*.media.example.com" },
		"brace in suffix":     func(s *SandboxHost) { s.Suffix = "media.example.com {" },
		"space in suffix":     func(s *SandboxHost) { s.Suffix = "media.example.com other.com" },
		"no port":             func(s *SandboxHost) { s.Upstream = "localhost" },
		"port zero":           func(s *SandboxHost) { s.Upstream = "localhost:0" },
		"port too big":        func(s *SandboxHost) { s.Upstream = "localhost:70000" },
		"two upstreams":       func(s *SandboxHost) { s.Upstream = "localhost:4001 localhost:4002" },
		"scheme upstream":     func(s *SandboxHost) { s.Upstream = "http://localhost:4001" },
		"no cert":             func(s *SandboxHost) { s.CertPath = "" },
		"no key":              func(s *SandboxHost) { s.KeyPath = "" },
		"brace in key":        func(s *SandboxHost) { s.KeyPath = "/etc/k}" },
		"quote in cert":       func(s *SandboxHost) { s.CertPath = `/etc/c"x.pem` },
		"backtick in key":     func(s *SandboxHost) { s.KeyPath = "/etc/k`x.pem" },
		"hash in cert":        func(s *SandboxHost) { s.CertPath = "/etc/#c.pem" },
		"relative cert":       func(s *SandboxHost) { s.CertPath = "fullchain.pem" },
	}
	for name, mut := range cases {
		t.Run(name, func(t *testing.T) {
			s := ok
			mut(&s)
			if out, err := RenderSandboxHost(s); err == nil {
				t.Fatalf("rendered an unsafe block:\n%s", out)
			}
		})
	}
	s := ok
	s.Suffix = "Media.Example.COM."
	if out := mustRenderSandbox(t, s); !strings.Contains(out, "*.media.example.com, media.example.com {") {
		t.Errorf("suffix not normalized:\n%s", out)
	}
}

// caddyBin returns the caddy binary, or skips. CI's Go runner has no caddy (the
// same skip TestRenderedConfigIsValidCaddyfile takes); run these locally.
func caddyBin(t *testing.T) string {
	t.Helper()
	bin, err := exec.LookPath("caddy")
	if err != nil {
		t.Skip("caddy binary not on PATH — skipping real-Caddy check")
	}
	return bin
}

func TestSandboxHostBlockIsValidCaddyfile(t *testing.T) {
	bin := caddyBin(t)
	cert, key := wildcardPair(t, "media.example.com")
	block := mustRenderSandbox(t, SandboxHost{Suffix: "media.example.com", Upstream: "localhost:4001", CertPath: cert, KeyPath: key})

	// Alone, and beside a managed box's Studio block (the bp setup shape).
	studio := "example.com {\n\treverse_proxy localhost:4001\n" + MaintenanceHandler("\t") + "}\n\n"
	for name, cfg := range map[string]string{"alone": block, "beside studio": studio + block} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "Caddyfile")
			if err := os.WriteFile(path, []byte(cfg), 0o600); err != nil {
				t.Fatal(err)
			}
			cmd := exec.Command(bin, "validate", "--adapter", "caddyfile", "--config", path)
			cmd.Env = append(os.Environ(), "XDG_DATA_HOME="+t.TempDir(), "XDG_CONFIG_HOME="+t.TempDir())
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("caddy validate rejected it: %v\n--- config ---\n%s\n--- caddy ---\n%s", err, cfg, out)
			}
		})
	}
}

// Boots a real Caddy with the rendered block in front of a fake app and reads
// the headers off the wire.
func TestSandboxHostBehaviour(t *testing.T) {
	bin := caddyBin(t)

	var mu sync.Mutex
	var seen http.Header
	var down bool
	app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		seen = r.Header.Clone()
		seen.Set("X-Seen-Host", r.Host)
		isDown := down
		mu.Unlock()
		if isDown {
			panic(http.ErrAbortHandler)
		}
		h := w.Header()
		h.Add("Set-Cookie", "a=1; Path=/")
		h.Add("Set-Cookie", "b=2; Path=/")
		h.Set("Content-Security-Policy", "sandbox allow-scripts allow-same-origin allow-forms; default-src 'none'; frame-ancestors https://studio.example.com")
		h.Set("Access-Control-Allow-Origin", "*")
		if r.URL.Path == "/cached" {
			h.Set("Cache-Control", "no-cache")
		}
		h.Set("Content-Type", "text/html; charset=utf-8")
		io.WriteString(w, "<p>page</p>")
	}))
	defer app.Close()
	appAddr := strings.TrimPrefix(app.URL, "http://")
	_, appPort, _ := net.SplitHostPort(appAddr)

	cert, key := wildcardPair(t, "media.example.com")
	block := mustRenderSandbox(t, SandboxHost{Suffix: "media.example.com", Upstream: "localhost:" + appPort, CertPath: cert, KeyPath: key})
	httpPort, httpsPort := freePort(t), freePort(t)
	cfg := fmt.Sprintf("{\n\tadmin off\n\thttp_port %d\n\thttps_port %d\n\tskip_install_trust\n}\n\n%s", httpPort, httpsPort, block)
	path := filepath.Join(t.TempDir(), "Caddyfile")
	if err := os.WriteFile(path, []byte(cfg), 0o600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "run", "--adapter", "caddyfile", "--config", path)
	cmd.Env = append(os.Environ(), "XDG_DATA_HOME="+t.TempDir(), "XDG_CONFIG_HOME="+t.TempDir())
	var log strings.Builder
	cmd.Stdout, cmd.Stderr = &log, &log
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); _ = cmd.Wait() }()

	client := &http.Client{
		Timeout: 5 * time.Second,
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
				return (&net.Dialer{}).DialContext(ctx, network, fmt.Sprintf("127.0.0.1:%d", httpsPort))
			},
			TLSClientConfig: &tls.Config{InsecureSkipVerify: true}, // the throwaway cert
		},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	do := func(method, host, p string) *http.Response {
		t.Helper()
		req, _ := http.NewRequest(method, "https://"+host+p, nil)
		req.Header.Set("Cookie", "__Host-bp_session=secret")
		req.Header.Set("Authorization", "Bearer secret")
		var resp *http.Response
		var err error
		for i := 0; i < 50; i++ {
			if resp, err = client.Do(req); err == nil {
				return resp
			}
			time.Sleep(100 * time.Millisecond)
		}
		t.Fatalf("%s %s%s: %v\n--- caddy ---\n%s", method, host, p, err, log.String())
		return nil
	}

	page := "0123456789abcdef0123456789abcdef.media.example.com"
	resp := do("GET", page, "/t/tok/index.html")
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatalf("GET page: %d\n%s", resp.StatusCode, log.String())
	}
	h := resp.Header
	if c := h.Values("Set-Cookie"); len(c) != 0 {
		t.Errorf("Set-Cookie reached the browser: %q", c)
	}
	csp := h.Values("Content-Security-Policy")
	if len(csp) != 2 || csp[1] != SandboxCSPCeiling || !strings.Contains(csp[0], "frame-ancestors https://studio.example.com") {
		t.Errorf("want the app's CSP and the ceiling, got %q", csp)
	}
	for k, v := range map[string]string{
		"X-Content-Type-Options":      "nosniff",
		"Referrer-Policy":             "no-referrer",
		"Cross-Origin-Opener-Policy":  "same-origin",
		"Origin-Agent-Cluster":        "?1",
		"Cache-Control":               "no-store",
		"Access-Control-Allow-Origin": "*",
		"Server":                      "",
	} {
		if got := h.Get(k); got != v {
			t.Errorf("%s = %q, want %q", k, got, v)
		}
	}
	mu.Lock()
	if seen.Get("Cookie") != "" || seen.Get("Authorization") != "" {
		t.Errorf("credentials reached the app: Cookie=%q Authorization=%q", seen.Get("Cookie"), seen.Get("Authorization"))
	}
	if seen.Get("X-Seen-Host") != page {
		t.Errorf("app saw Host %q, want %q (the plug matches on it)", seen.Get("X-Seen-Host"), page)
	}
	mu.Unlock()

	// The app's own Cache-Control wins; Caddy only fills a gap.
	resp = do("GET", page, "/cached")
	resp.Body.Close()
	if got := resp.Header.Get("Cache-Control"); got != "no-cache" {
		t.Errorf("Cache-Control = %q, want the app's no-cache", got)
	}

	// The bare parent goes to the app too (the plug 404s it).
	resp = do("HEAD", "media.example.com", "/")
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Errorf("HEAD parent: %d", resp.StatusCode)
	}

	resp = do("POST", page, "/t/tok/index.html")
	resp.Body.Close()
	if resp.StatusCode != 405 {
		t.Errorf("POST: %d, want 405 from Caddy", resp.StatusCode)
	}

	mu.Lock()
	down = true
	mu.Unlock()
	resp = do("GET", page, "/t/tok/index.html")
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 503 || string(body) != "Back in a moment." || resp.Header.Get("Content-Type") != "text/plain; charset=utf-8" || resp.Header.Get("Retry-After") != "15" {
		t.Errorf("app down: %d %q %q", resp.StatusCode, body, resp.Header)
	}
	if got := resp.Header.Values("Content-Security-Policy"); len(got) != 1 || got[0] != SandboxErrorCSP {
		t.Errorf("app down: CSP %q, want %q", got, SandboxErrorCSP)
	}
	for k, v := range map[string]string{"X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "Cache-Control": "no-store"} {
		if got := resp.Header.Get(k); got != v {
			t.Errorf("app down: %s = %q, want %q", k, got, v)
		}
	}
	if c := resp.Header.Values("Set-Cookie"); len(c) != 0 {
		t.Errorf("app down: Set-Cookie %q", c)
	}
}

func freePort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

// wildcardPair writes a throwaway cert for *.<suffix> and <suffix>, the names
// the real certificate must carry.
func wildcardPair(t *testing.T, suffix string) (certPath, keyPath string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: suffix},
		DNSNames:     []string{"*." + suffix, suffix},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, &tmpl, &tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	certPath, keyPath = filepath.Join(dir, "fullchain.pem"), filepath.Join(dir, "privkey.pem")
	if err := os.WriteFile(certPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyPath, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}), 0o600); err != nil {
		t.Fatal(err)
	}
	return certPath, keyPath
}
