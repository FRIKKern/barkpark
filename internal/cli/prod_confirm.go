package cli

import (
	"bytes"
	"encoding/json"
	"net/http"
	"strings"
	"sync"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Decide once per action, before the first write. A tunnel can change targets
// while the command manifest is still fresh. Only the current server can say
// it is safe to skip the question. Seed has its own rule.
func needsProdConfirm(out *writer, ctx manifest.Context, yes bool) bool {
	if yes {
		return false
	}
	if isProdServer(ctx.Server) {
		return !serverDeclaredNonProd(ctx.Server)
	}
	production := localProduction(ctx.Server)
	if production == nil {
		out.userErr("target not confirmed — check the address and /v1/meta before proceeding. Treating this write as production.")
		return true
	}
	return *production
}

// Several deletes or a landing retried without its criterion form one
// action. Remember both yes and no, starting at the first actual write.
// Keep the prompt visible even when the first receipt is buffered.
func localBatchConfirmation(out *writer, g globals, ctx manifest.Context, cmd manifest.Command) func() bool {
	if !isLocalHost(ctx.Server) {
		return nil
	}
	prompt := *out
	return sync.OnceValue(func() bool {
		return !needsProdConfirm(&prompt, ctx, g.yes) || confirmProdWrite(&prompt, cmd, ctx)
	})
}

// Ask the local address directly, without credentials, redirects, retries
// or a cached response. Missing and malformed answers mean unknown.
func localProduction(server string) *bool {
	client := &http.Client{
		Timeout: dispatchClientTimeout,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	url := strings.TrimRight(server, "/") + "/v1/meta"
	headers := map[string]string{"Cache-Control": "no-cache, no-store"}
	status, body, _, _, err := doRequestUsing(client, http.MethodGet, url, headers, nil)
	if err != nil || status != http.StatusOK || !json.Valid(body) {
		return nil
	}
	// A struct decode would accept a differently cased key or silently
	// take the last of two contradictory production flags.
	dec := json.NewDecoder(bytes.NewReader(body))
	if start, err := dec.Token(); err != nil || start != json.Delim('{') {
		return nil
	}
	var production *bool
	for dec.More() {
		key, err := dec.Token()
		var value json.RawMessage
		if err != nil || dec.Decode(&value) != nil || key == "error" {
			return nil
		}
		if key == "production" {
			if production != nil || json.Unmarshal(value, &production) != nil || production == nil {
				return nil
			}
		}
	}
	return production
}
