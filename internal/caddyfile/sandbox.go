package caddyfile

import (
	"fmt"
	"strings"
)

// SandboxHostMarker opens the sandbox host site block, so a person or a script
// reading a box's Caddyfile can tell it is there (grep -q).
const SandboxHostMarker = "# BARKPARK_SANDBOX_HOST"

// SandboxCSPCeiling is the CSP Caddy adds to every sandbox-host response, next
// to the one the app sends. A browser enforces every CSP header it gets, and
// the effective sandbox is the intersection of their flags, so this caps a page
// at the flags the Barkifact frame grants (FramePolicy's @sandbox) whatever the
// app sends: no allow-same-origin, no forms, no top navigation, no downloads.
// It sets nothing else, so the app's frame-ancestors (Studio for a page and an
// error, 'none' for a top-level refusal) stays in force.
const SandboxCSPCeiling = "sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox"

// SandboxErrorCSP is the CSP of the short text Caddy itself answers while the
// app is unreachable: sandboxed and loading nothing. It names no
// frame-ancestors, because Caddy doesn't know the Studio origin, so the shell
// can show the text in its frame.
const SandboxErrorCSP = "sandbox; default-src 'none'; base-uri 'none'; form-action 'none'"

// SandboxHost describes the Caddy site for the sandbox host family
// (api/lib/barkpark_web/sandbox_host.ex): `<label>.<Suffix>` serves one
// Barkifact page's untrusted bytes, the bare `<Suffix>` is reserved. Both go
// to the same app as Studio, where BarkparkWeb.Plugs.SandboxHost answers them
// before the session, the static files and the router run.
type SandboxHost struct {
	// Suffix is the family's parent, `media.<studio host>` by default
	// (e.g. "media.guerrilla.barkpark.cloud"). It must match the app's
	// BARKPARK_SANDBOX_HOST, or the host it derives from PHX_HOST.
	Suffix string
	// Upstream is the app's "host:port", the same one the Studio block proxies
	// to. On a blue/green box use the same `localhost:<slot>` spelling, so
	// instance-deploy.sh's port flip (a global sed) moves both blocks.
	Upstream string
	// CertPath and KeyPath are a certificate for `*.<Suffix>` and `<Suffix>`.
	// Let's Encrypt issues a wildcard only over DNS-01, which stock Caddy
	// can't do, so the cert is issued outside Caddy and read from disk.
	CertPath string
	KeyPath  string
}

// RenderSandboxHost returns the sandbox host site block, or an error when a
// value is missing or unsafe to splice into a Caddyfile. It never renders a
// half block: an unusable one must not reach a shared Caddyfile, where one bad
// line fails every site on the box.
func RenderSandboxHost(s SandboxHost) (string, error) {
	suffix := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(s.Suffix)), ".")
	if strings.HasPrefix(suffix, "*.") || !validDomain(suffix) || strings.Count(suffix, ".") < 1 {
		return "", fmt.Errorf("sandbox host: Suffix %q is not a host with at least two labels (e.g. media.example.com)", s.Suffix)
	}
	if !validUpstream(s.Upstream) {
		return "", fmt.Errorf("sandbox host: Upstream %q is not host:port (e.g. localhost:4000)", s.Upstream)
	}
	if !plainAbsPath(s.CertPath) || !plainAbsPath(s.KeyPath) {
		return "", fmt.Errorf("sandbox host: CertPath and KeyPath are required and must be plain absolute paths (the *.%s certificate)", suffix)
	}

	var b strings.Builder
	w := func(format string, a ...any) { fmt.Fprintf(&b, format+"\n", a...) }

	w("%s — Barkifact pages: untrusted HTML, CSS and JS.", SandboxHostMarker)
	w("# Rendered by internal/caddyfile/sandbox.go; see docs/plugins/barkifact.md.")
	w("# The app answers these hosts before Studio runs and sets the page headers;")
	w("# this block is the second wall. Never add Studio routes here.")
	w("*.%s, %s {", suffix, suffix)
	w("\ttls %s %s", s.CertPath, s.KeyPath)
	w("")
	w("\t# Read-only: GET and HEAD, no body.")
	w("\t@write not method GET HEAD")
	w("\trespond @write 405 {")
	w("\t\tclose")
	w("\t}")
	w("\trequest_body {")
	w("\t\tmax_size 1KB")
	w("\t}")
	w("")
	w("\t# No credentials reach the app from here.")
	w("\trequest_header -Cookie")
	w("\trequest_header -Authorization")
	w("")
	w("\theader {")
	w("\t\tdefer")
	w("\t\t-Set-Cookie")
	w("\t\t-Server")
	w("\t\t+Content-Security-Policy %q", SandboxCSPCeiling)
	w("\t\tX-Content-Type-Options nosniff")
	w("\t\tReferrer-Policy no-referrer")
	w("\t\tCross-Origin-Opener-Policy same-origin")
	w("\t\tOrigin-Agent-Cluster \"?1\"")
	w("\t\tX-Robots-Tag noindex")
	w("\t\tStrict-Transport-Security \"max-age=31536000\"")
	w("\t\t?Cache-Control no-store")
	w("\t}")
	w("")
	w("\treverse_proxy %s {", s.Upstream)
	w("\t\theader_down -Set-Cookie")
	w("\t\ttransport http {")
	w("\t\t\tdial_timeout 5s")
	w("\t\t\tresponse_header_timeout 30s")
	w("\t\t}")
	w("\t}")
	w("")
	w("\t# A deploy's restart window: a short text, never the Studio page.")
	w("\t# The header block above does not reach an error response, so it")
	w("\t# gets its own: sandboxed, loads nothing.")
	w("\thandle_errors 502 503 504 {")
	w("\t\theader Retry-After \"15\"")
	w("\t\theader Content-Type \"text/plain; charset=utf-8\"")
	w("\t\theader Content-Security-Policy %q", SandboxErrorCSP)
	w("\t\theader X-Content-Type-Options nosniff")
	w("\t\theader Referrer-Policy no-referrer")
	w("\t\theader Cache-Control no-store")
	w("\t\trespond \"Back in a moment.\" 503")
	w("\t}")
	w("}")
	return b.String(), nil
}

// validUpstream accepts "host:port" where host is a plain hostname or IPv4
// address and port is 1–65535, so the value can't break the Caddyfile or name
// a second upstream.
func validUpstream(u string) bool {
	host, port, ok := strings.Cut(u, ":")
	if !ok || host == "" || !validDomain(host) || strings.HasPrefix(host, "*") {
		return false
	}
	n := 0
	for _, r := range port {
		if r < '0' || r > '9' {
			return false
		}
		n = n*10 + int(r-'0')
		if n > 65535 {
			return false
		}
	}
	return n > 0
}

// plainAbsPath accepts an absolute path of letters, digits and "/._-" only.
// safeCaddyPath keeps out spaces and braces but lets a quote, a backtick or a
// "#" through, and the Caddyfile reads each as syntax: one such byte on the
// tls line fails every site on the box at its next restart.
func plainAbsPath(p string) bool {
	if !strings.HasPrefix(p, "/") || !safeCaddyPath(p) {
		return false
	}
	for _, r := range p {
		if r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || strings.ContainsRune("/._-", r) {
			continue
		}
		return false
	}
	return true
}
