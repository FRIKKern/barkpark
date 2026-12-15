package main

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"

	"github.com/FRIKKern/barkpark/internal/chathost"
)

// serverFixture is the capabilities literal the server's tests send through
// enrollment and heartbeat: api/test/barkpark/chat_hosts/go_host_capabilities_test.exs.
// The server once refused a key this binary sent (chat_runtime), and every real
// enrollment failed as "credential revoked" (task-c02eefeb0ed7381c). This test
// fails when capabilities() emits a key, a JSON type or a fixed value the
// fixture does not have. Change the fixture, the server check in
// api/lib/barkpark/chat_hosts/registered_host.ex and this binary together.
//
// The fixture is the shape with providers.claude.attachments (admitted from
// task-066530e5560942ff) and providers.claude.bot_folders, which the server
// admits from the release that knows the key (task-ed93b8c0ab2b44b8). A host
// that sends it to an older server has its heartbeats refused, so this binary
// ships only after that server release is live.
const serverFixture = "../../api/test/support/fixtures/chat_host_go_capabilities_bot_folders.json"

func TestCapabilitiesShapeMatchesServerFixture(t *testing.T) {
	raw, err := os.ReadFile(serverFixture)
	if err != nil {
		t.Fatalf("read server fixture: %v", err)
	}
	var fixture map[string]any
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatalf("parse server fixture: %v", err)
	}

	encoded, err := json.Marshal(capabilities())
	if err != nil {
		t.Fatalf("marshal capabilities: %v", err)
	}
	var emitted map[string]any
	if err := json.Unmarshal(encoded, &emitted); err != nil {
		t.Fatalf("parse capabilities: %v", err)
	}

	assertShapeWithin(t, "capabilities", emitted, fixture)

	// Values the server checks against a fixed set, not only by type.
	for _, key := range []string{"protocol_version", "chat_runtime"} {
		if !reflect.DeepEqual(emitted[key], fixture[key]) {
			t.Errorf("capabilities.%s = %#v, server fixture has %#v", key, emitted[key], fixture[key])
		}
	}
	emittedProviders, _ := emitted["providers"].(map[string]any)
	fixtureProviders, _ := fixture["providers"].(map[string]any)
	for name, provider := range emittedProviders {
		got, _ := provider.(map[string]any)
		want, _ := fixtureProviders[name].(map[string]any)
		if !reflect.DeepEqual(got["operations"], want["operations"]) {
			t.Errorf("%s operations = %#v, server fixture has %#v", name, got["operations"], want["operations"])
		}
		// The attachment types are a fixed list per provider: claude's four
		// pictures and two file types, in the fixture's order, and no key at
		// all for codex.
		if !reflect.DeepEqual(got["attachments"], want["attachments"]) {
			t.Errorf("%s attachments = %#v, server fixture has %#v", name, got["attachments"], want["attachments"])
		}
		// bot_folders is true for claude and absent for codex: the server
		// refuses it under codex.
		if !reflect.DeepEqual(got["bot_folders"], want["bot_folders"]) {
			t.Errorf("%s bot_folders = %#v, server fixture has %#v", name, got["bot_folders"], want["bot_folders"])
		}
	}
	// The fixture has nothing the binary never sends: the same providers, and
	// for each the same keys once "version" (sent only when the CLI is
	// installed) is set aside.
	if len(emittedProviders) != len(fixtureProviders) {
		t.Errorf("capabilities has %d providers, server fixture has %d", len(emittedProviders), len(fixtureProviders))
	}
	for name, provider := range fixtureProviders {
		want, _ := provider.(map[string]any)
		got, _ := emittedProviders[name].(map[string]any)
		for key := range want {
			if _, present := got[key]; !present && key != "version" {
				t.Errorf("%s.%s: in the server fixture, but not emitted", name, key)
			}
		}
	}
}

// Needs no fixture: claude lists the four picture types and the two file
// types, codex has no such key.
func TestOnlyClaudeAdvertisesAttachments(t *testing.T) {
	providers, _ := capabilities()["providers"].(map[string]any)
	claude, _ := providers["claude"].(map[string]any)
	want := []string{"image/png", "image/jpeg", "image/gif", "image/webp", "text/plain", "application/pdf"}
	if !reflect.DeepEqual(claude["attachments"], want) {
		t.Errorf("claude attachments = %#v, want %#v", claude["attachments"], want)
	}
	codex, _ := providers["codex"].(map[string]any)
	if _, present := codex["attachments"]; present || codex == nil {
		t.Errorf("codex = %#v; want a provider with no attachments key", codex)
	}
}

// Needs no fixture: claude says its turns run in a session's bot folder, codex
// has no such key, so the server never leases codex a bot folder turn.
func TestOnlyClaudeAdvertisesBotFolders(t *testing.T) {
	providers, _ := capabilities()["providers"].(map[string]any)
	claude, _ := providers["claude"].(map[string]any)
	if claude["bot_folders"] != true {
		t.Errorf("claude bot_folders = %#v, want true", claude["bot_folders"])
	}
	codex, _ := providers["codex"].(map[string]any)
	if _, present := codex["bot_folders"]; present || codex == nil {
		t.Errorf("codex = %#v; want a provider with no bot_folders key", codex)
	}
}

// The handler fetches a turn's images with the client that leased the command.
func TestNewRunnerGivesTheHandlerTheRunnersClient(t *testing.T) {
	runner := newRunner(t.Context(), chathost.State{ServerURL: "https://example.invalid", Credential: "host-secret"})
	handler, ok := runner.Handler.(*chathost.LocalHandler)
	if !ok {
		t.Fatalf("handler is %T", runner.Handler)
	}
	if handler.Images != chathost.ImageFetcher(runner.Client) || runner.Client.Credential != "host-secret" {
		t.Fatalf("handler.Images = %#v; want the runner's client", handler.Images)
	}
}

// assertShapeWithin fails for every path in emitted that the fixture lacks or
// holds with another JSON type. Keys the binary emits only sometimes (version,
// when the provider CLI is installed) must be in the fixture, so the server
// test covers them.
func assertShapeWithin(t *testing.T, path string, emitted, fixture any) {
	t.Helper()
	switch got := emitted.(type) {
	case map[string]any:
		want, ok := fixture.(map[string]any)
		if !ok {
			t.Errorf("%s: emitted an object, server fixture has %T", path, fixture)
			return
		}
		for key, value := range got {
			expected, present := want[key]
			if !present {
				t.Errorf("%s.%s: emitted, but absent from the server fixture", path, key)
				continue
			}
			assertShapeWithin(t, path+"."+key, value, expected)
		}
	case []any:
		want, ok := fixture.([]any)
		if !ok || len(want) == 0 {
			t.Errorf("%s: emitted a list, server fixture has %#v", path, fixture)
			return
		}
		for _, value := range got {
			assertShapeWithin(t, path+"[]", value, want[0])
		}
	default:
		if reflect.TypeOf(emitted) != reflect.TypeOf(fixture) {
			t.Errorf("%s: emitted %T, server fixture has %T", path, emitted, fixture)
		}
	}
}

func TestRunnerSharesPulseOnlyWithExplicitOptIn(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	t.Setenv("MINMACS_SHARE_PULSE", "1")
	t.Setenv("MINMACS_HOST_BINDING", "")
	t.Setenv("MINMACS_HOST_ID", "daemon01")
	t.Setenv("MINMACS_PULSE_PATH", t.TempDir()+"/missing")
	state := chathost.State{Host: chathost.HostInfo{ID: "host_air_01"}}
	if newRunner(t.Context(), state).Handler.(*chathost.LocalHandler).Pulse != nil {
		t.Fatal("sharing with an unbound daemon ID")
	}
	t.Setenv("MINMACS_HOST_BINDING", "host_air_01=daemon01")
	for _, flag := range []string{"", "true", "1"} {
		t.Setenv("MINMACS_SHARE_PULSE", flag)
		runner := newRunner(t.Context(), state)
		if got := runner.Handler.(*chathost.LocalHandler).Pulse != nil; got != (flag == "1") {
			t.Errorf("sharing=%t with flag %q", got, flag)
		}
	}
	state.Host.ID = "host_air_02"
	if newRunner(t.Context(), state).Handler.(*chathost.LocalHandler).Pulse != nil {
		t.Fatal("sharing with the previous enrollment's binding")
	}
	t.Setenv("MINMACS_HOST_BINDING", "")
	t.Setenv("MINMACS_HOST_ID", "")
	if newRunner(t.Context(), state).Handler.(*chathost.LocalHandler).Pulse == nil {
		t.Fatal("missing same-ID reader")
	}
}
