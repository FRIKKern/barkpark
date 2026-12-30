package cli

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// #27947: `bp workspace set-time-zone Europe/Olso` must say WHERE the list of
// valid zone names comes from, so the reader can look the name up instead of
// guessing. The server's refusal names it; the code-keyed fallback hint names
// it too, for a server that sends the bare code (older builds did).

func setTimeZoneCommand() manifest.Command {
	return manifest.Command{
		ID:            "workspace.set-time-zone",
		Noun:          "workspace",
		Verb:          "set-time-zone",
		HTTP:          manifest.HTTP{Method: http.MethodPatch, PathTemplate: "/v1/workspace/time-zone"},
		Args:          []manifest.Arg{{Name: "time_zone", Required: true, Type: "string"}},
		Writes:        true,
		DefaultOutput: "minimal",
	}
}

func TestInvalidTimeZoneHintNamesTheZoneListSource(t *testing.T) {
	h := (apiError{code: "invalid_time_zone"}).hint()
	if !strings.Contains(h, "IANA tz database") || !strings.Contains(h, "tz package") {
		t.Fatalf("invalid_time_zone hint = %q, want it to name the IANA tz database (tzdata in the tz package)", h)
	}
}

func TestSetTimeZoneRefusalPrintsTheZoneListSource(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if serveDevelopmentMeta(w, r) {
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusUnprocessableEntity)
		// The pre-#27947 server body: code + message, no source, no hint.
		_, _ = w.Write([]byte(`{"error":{"code":"invalid_time_zone","message":"time_zone must be an IANA zone name such as \"Europe/Oslo\", or null to clear it"}}`))
	}))
	defer srv.Close()

	var stdout, stderr bytes.Buffer
	out := newWriter(&stdout, &stderr)
	g := globals{output: "table", outputSet: true}
	out.applyGlobals(g)

	code := runCommand(out, g, manifest.Context{Server: srv.URL}, &manifest.Manifest{},
		setTimeZoneCommand(), []string{"Europe/Olso"})

	if code == exitOK {
		t.Fatalf("exit 0 on a 422 refusal; stdout=%q stderr=%q", stdout.String(), stderr.String())
	}
	if !strings.Contains(stderr.String(), "IANA tz database") {
		t.Errorf("refusal does not name the zone list source:\n%s", stderr.String())
	}
}
