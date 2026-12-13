package agent

// The bodies of the two per-beat health probes (request-stats and
// site-deploy) and the bearer seam they share. report.go keeps the routes,
// timeouts, body types and the exported NewReqStatsProbe/NewSiteDeployProbe;
// the shared HealthToken lives in health_token.go (gh-36474).

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
)

// NewReqStatsProbeFor is NewReqStatsProbe with the agent's shared HealthToken:
// a refused token is re-read, reported loudly and not sent again (gh-36474).
// While no usable token is held the probe makes no request and reports the
// -1 sentinels, as a refusal did.
func NewReqStatsProbeFor(base string, tok *HealthToken, rootCAs *x509.CertPool) func() (float64, int, float64, int, error) {
	if tok == nil {
		return NewReqStatsProbe(base, "", rootCAs)
	}
	return reqStatsProbe(base, tok, rootCAs)
}

func reqStatsProbe(base string, cred bearerSource, rootCAs *x509.CertPool) func() (float64, int, float64, int, error) {
	base = strings.TrimRight(base, "/")
	if base == "" {
		return nil
	}
	url := base + requestStatsPath
	return func() (float64, int, float64, int, error) {
		token, send := cred.bearer(requestStatsPath)
		if !send {
			return -1, -1, -1, -1, errHealthTokenWithheld
		}
		req, err := http.NewRequest(http.MethodGet, url, nil)
		if err != nil {
			return -1, -1, -1, -1, err
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		client := &http.Client{Timeout: reqStatsTimeout}
		if rootCAs != nil {
			tr := http.DefaultTransport.(*http.Transport).Clone()
			tr.TLSClientConfig = &tls.Config{RootCAs: rootCAs}
			client.Transport = tr
		}
		resp, err := client.Do(req)
		if err != nil {
			return -1, -1, -1, -1, err
		}
		defer resp.Body.Close()
		cred.observe(token, resp.StatusCode, requestStatsPath)
		if resp.StatusCode != http.StatusOK {
			return -1, -1, -1, -1, fmt.Errorf("request-stats: status %d", resp.StatusCode)
		}
		var body reqStatsBody
		if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
			return -1, -1, -1, -1, err
		}
		p95 := -1
		if body.P95Ms != nil {
			p95 = *body.P95Ms
		}
		err5xx := float64(-1)
		if body.Err5xxPerS != nil {
			err5xx = *body.Err5xxPerS
		}
		windowS := -1
		if body.WindowS != nil {
			windowS = *body.WindowS
		}
		return body.ReqPerS, p95, err5xx, windowS, nil
	}
}

// bearerSource is what the two health probes ask for their bearer and tell
// what the instance answered. staticBearer is the fixed token the exported
// NewReqStatsProbe/NewSiteDeployProbe take; *HealthToken is the agent's.
type bearerSource interface {
	bearer(route string) (token string, send bool)
	observe(sent string, status int, route string)
}

type staticBearer string

func (s staticBearer) bearer(string) (string, bool) { return string(s), true }
func (staticBearer) observe(string, int, string)    {}

// errHealthTokenWithheld is what a health probe returns when it made no
// request because no usable health token is held (none, or one the instance
// refused). The beat reports the field unmeasured, as a refusal would.
var errHealthTokenWithheld = errors.New("health token withheld: none held, or the instance refused it")

// NewSiteDeployProbeFor is NewSiteDeployProbe with the agent's shared
// HealthToken: a refused token is re-read, reported loudly and not sent again
// (gh-36474). While no usable token is held the probe makes no request and
// the record stays unmeasured, as a refusal left it.
func NewSiteDeployProbeFor(base string, tok *HealthToken, rootCAs *x509.CertPool) func() (*SiteDeployCapability, error) {
	if tok == nil {
		return NewSiteDeployProbe(base, "", rootCAs)
	}
	return siteDeployProbe(base, tok, rootCAs)
}

func siteDeployProbe(base string, cred bearerSource, rootCAs *x509.CertPool) func() (*SiteDeployCapability, error) {
	base = strings.TrimRight(base, "/")
	if base == "" {
		return nil
	}
	url := base + siteDeployPath
	return func() (*SiteDeployCapability, error) {
		token, send := cred.bearer(siteDeployPath)
		if !send {
			return nil, errHealthTokenWithheld
		}
		req, err := http.NewRequest(http.MethodGet, url, nil)
		if err != nil {
			return nil, err
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		client := &http.Client{Timeout: siteDeployTimeout}
		if rootCAs != nil {
			tr := http.DefaultTransport.(*http.Transport).Clone()
			tr.TLSClientConfig = &tls.Config{RootCAs: rootCAs}
			client.Transport = tr
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, err
		}
		defer resp.Body.Close()
		cred.observe(token, resp.StatusCode, siteDeployPath)
		if resp.StatusCode != http.StatusOK {
			// THE 404 ARM. An instance that predates dr-w15-s1 lands here, and it
			// must leave with NOTHING — not &SiteDeployCapability{} (whose nil
			// fields would still put a `site_deploy` key on the wire and invite a
			// reader to treat the record as present), and above all not a
			// fabricated Configured=false.
			return nil, fmt.Errorf("site-deploy: status %d", resp.StatusCode)
		}
		var body SiteDeployCapability
		if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
			return nil, err
		}
		return &body, nil
	}
}
