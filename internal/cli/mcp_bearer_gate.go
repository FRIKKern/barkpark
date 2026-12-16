package cli

import (
	"net/http"
	"regexp"
	"strings"
)

// mcpProtectedResourcePath is where the box publishes RFC 9728 metadata for
// the /mcp door (BarkparkWeb.ProtectedResourceController). RFC 9728 §3 inserts
// the well-known segment before the resource path, so /mcp → this path.
const mcpProtectedResourcePath = "/.well-known/oauth-protected-resource/mcp"

// mcpBearerGate checks a PRESENTED bearer before the Streamable-HTTP handler
// serves anything. A request that carries an
// Authorization header is asked about at GET /v1/auth/token on the Barkpark
// the door fronts:
//
//   - 401 there (unknown, revoked, expired), or a header that is not a
//     well-formed `Bearer <token>` → 401 here, with
//     `WWW-Authenticate: Bearer error="invalid_token", resource_metadata="…"`
//     naming the RFC 9728 document, so an MCP client can discover how to
//     present a credential (RFC 9728 §5.1).
//   - 2xx (a live token or login session) or 403 (a real credential that
//     route declines) → served as before; the tools still forward the same
//     bearer and the API stays the choke point for what it may do.
//   - anything else (API unreachable, 5xx) → 503: never serve on a check
//     that did not answer.
//
// A request with NO Authorization header is served unchanged: the
// forward-through design already fails every tool call closed downstream with
// the ordinary 401, and anonymous paper reads stay a supported surface.
//
// The gate is armed only for the curated toolsets (tasks, chat — the box's
// default). A wider toolset can expose ingest-tier tools, whose bearer is the
// shared ingest secret that /v1/auth/token cannot vouch for; those keep the
// downstream check alone.
func mcpBearerGate(server string, next http.Handler) http.Handler {
	verifyURL := strings.TrimRight(server, "/") + "/v1/auth/token"
	return http.HandlerFunc(func(rw http.ResponseWriter, req *http.Request) {
		if req.Header.Get("Authorization") == "" {
			next.ServeHTTP(rw, req)
			return
		}
		token := bearerFromRequest(req)
		if token == "" {
			mcpRefuseBearer(rw, req)
			return
		}
		status, _, err := doRequest("GET", verifyURL, map[string]string{
			"Authorization": "Bearer " + token,
			"Accept":        "application/json",
		}, nil)
		switch {
		case err != nil:
			mcpGateUnavailable(rw)
		case status == http.StatusUnauthorized:
			mcpRefuseBearer(rw, req)
		case (status >= 200 && status < 300) || status == http.StatusForbidden:
			next.ServeHTTP(rw, req)
		default:
			mcpGateUnavailable(rw)
		}
	})
}

// mcpGateArmed reports whether the toolset gets the bearer gate (see
// mcpBearerGate): only the curated sets, which carry no ingest-tier tools.
func mcpGateArmed(toolset string) bool {
	return toolset == mcpToolsetTasksBestEffort || toolset == mcpToolsetChatBestEffort
}

func mcpRefuseBearer(rw http.ResponseWriter, req *http.Request) {
	challenge := `Bearer error="invalid_token"`
	if u := mcpResourceMetadataURL(req); u != "" {
		challenge += `, resource_metadata="` + u + `"`
	}
	rw.Header().Set("WWW-Authenticate", challenge)
	rw.Header().Set("Content-Type", "application/json")
	rw.WriteHeader(http.StatusUnauthorized)
	_, _ = rw.Write([]byte(`{"error":{"code":"unauthorized","message":"invalid or missing bearer token"}}`))
}

func mcpGateUnavailable(rw http.ResponseWriter) {
	rw.Header().Set("Content-Type", "application/json")
	rw.Header().Set("Retry-After", "5")
	rw.WriteHeader(http.StatusServiceUnavailable)
	_, _ = rw.Write([]byte(`{"error":{"code":"unavailable","message":"could not check the bearer token; try again"}}`))
}

// mcpHostPattern is what may go into the challenge's URL: a host name, IPv4 or
// bracketed IPv6, with an optional port. Anything else (quotes, commas,
// spaces) would let a caller shape the header, so the parameter is left out.
var mcpHostPattern = regexp.MustCompile(`^(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+)(:[0-9]{1,5})?$`)

// mcpResourceMetadataURL is the absolute URL of the RFC 9728 document on the
// host the caller reached. Behind the box's Caddy route the Host header is the
// public name and X-Forwarded-Proto the public scheme.
func mcpResourceMetadataURL(req *http.Request) string {
	host := req.Host
	if !mcpHostPattern.MatchString(host) {
		return ""
	}
	scheme := "http"
	if req.TLS != nil {
		scheme = "https"
	}
	switch strings.ToLower(strings.TrimSpace(strings.Split(req.Header.Get("X-Forwarded-Proto"), ",")[0])) {
	case "https":
		scheme = "https"
	case "http":
		scheme = "http"
	}
	return scheme + "://" + host + mcpProtectedResourcePath
}
