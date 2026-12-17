package manifest

import "testing"

// prefDefaultScopePath is the path bp sends for every pref verb on the default
// workspace. api/test/barkpark_web/contract/pref_bp_url_mounted_test.exs pins the
// SAME literal against BarkparkWeb.Router, so the two tests together prove the
// URL bp builds is a route the server mounts (#24760).
const prefDefaultScopePath = "/w/default/p/default/v1/prefs/production/recent_searches"

// TestBuildURLPrefDefaultScope pins #24760: on default/default, with no -w/-p
// stated and no ScopedMirror, bp pref get/set/patch/rm must still compose the
// /w/:workspace_slug/p/:project_slug prefix, because the router mounts prefs
// ONLY under it. The rows copy the pref.* core_cmd entries in capabilities.ex.
func TestBuildURLPrefDefaultScope(t *testing.T) {
	m := &Manifest{}
	ctx := Context{
		Server:    "http://localhost:4000",
		Workspace: "default",
		Project:   "default",
		Dataset:   "production",
	}
	prefix := strPtr("/w/:workspace_slug/p/:project_slug")
	args := map[string]string{"key": "recent_searches"}

	for _, c := range []struct{ id, tier, method string }{
		{"pref.get", "scoped_read", "GET"},
		{"pref.set", "scoped_write", "PUT"},
		{"pref.patch", "scoped_write", "PATCH"},
		{"pref.rm", "scoped_write", "DELETE"},
	} {
		cmd := Command{ID: c.id, AuthTier: c.tier, ScopedPrefix: prefix}
		cmd.HTTP.Method = c.method
		cmd.HTTP.PathTemplate = "/v1/prefs/:dataset/:key"

		got, err := m.BuildURL(cmd, ctx, args)
		if err != nil {
			t.Fatalf("%s: BuildURL: %v", c.id, err)
		}
		if want := ctx.Server + prefDefaultScopePath; got != want {
			t.Errorf("%s on default/default:\n got  %s\n want %s (the flat /v1/prefs path is not mounted and 404s)", c.id, got, want)
		}
	}
}

// TestBuildURLPrefFlatTierIsTheBug is the counterfactual: on the global tiers
// pref.* shipped with before #27196 (read / write), BuildURL keeps the flat
// path on default/default — the unmounted /v1/prefs/... that 404'd in #24760.
// If this ever composes the prefix, the test above no longer proves the tier
// is what routes bp to the mounted path.
func TestBuildURLPrefFlatTierIsTheBug(t *testing.T) {
	m := &Manifest{}
	ctx := Context{Server: "http://localhost:4000", Workspace: "default", Project: "default", Dataset: "production"}

	for _, tier := range []string{"read", "write"} {
		cmd := Command{ID: "pref.get", AuthTier: tier, ScopedPrefix: strPtr("/w/:workspace_slug/p/:project_slug")}
		cmd.HTTP.Method = "GET"
		cmd.HTTP.PathTemplate = "/v1/prefs/:dataset/:key"

		got, err := m.BuildURL(cmd, ctx, map[string]string{"key": "recent_searches"})
		if err != nil {
			t.Fatalf("tier %s: BuildURL: %v", tier, err)
		}
		if want := "http://localhost:4000/v1/prefs/production/recent_searches"; got != want {
			t.Errorf("tier %s:\n got  %s\n want %s", tier, got, want)
		}
	}
}
