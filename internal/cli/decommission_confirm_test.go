package cli

// decommission_confirm_test.go pins the decommission confirm contract (#27669):
// `bp cloud instance decommission` destroys a whole tenant (server + DNS +
// registry row), so — unlike the single-resource hetzner deletes — a non-TTY
// stdin without --yes REFUSES before any call that changes state, and
// --dry-run lists what would go without changing anything.

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/cli/cloud"
)

// decommFakeHetzner stands up one managed box (okey.barkpark.cloud on
// 192.0.2.9) with its A record, plus delete handlers, and returns the fake.
func decommFakeHetzner(t *testing.T) *fakeHzAPI {
	t.Helper()
	instTestTuning(t)
	f := newFakeHzAPI(t)
	deleted := false
	f.mux.HandleFunc("GET /servers", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("name") != "" || deleted {
			hzWriteJSON(w, 200, `{"servers":[]}`)
			return
		}
		hzWriteJSON(w, 200, `{"servers":[`+instServerJSON(9, "bp-okey-1", "192.0.2.9", "okey.barkpark.cloud")+`]}`)
	})
	f.mux.HandleFunc("POST /servers/9/actions/create_image", func(w http.ResponseWriter, r *http.Request) {
		hzWriteJSON(w, 201, `{"image":{"id":777,"type":"snapshot"},"action":{"id":31,"status":"success","progress":100}}`)
	})
	f.mux.HandleFunc("DELETE /servers/9", func(w http.ResponseWriter, r *http.Request) {
		deleted = true
		hzWriteJSON(w, 200, `{"action":{"id":90,"status":"success","progress":100}}`)
	})
	rrsetDeleted := false
	f.mux.HandleFunc("DELETE /zones/barkpark.cloud/rrsets/okey/A", func(w http.ResponseWriter, r *http.Request) {
		rrsetDeleted = true
		hzWriteJSON(w, 200, `{"action":{"id":91,"status":"success","progress":100}}`)
	})
	f.mux.HandleFunc("GET /zones/barkpark.cloud/rrsets", func(w http.ResponseWriter, r *http.Request) {
		if rrsetDeleted {
			hzWriteJSON(w, 200, `{"rrsets":[]}`)
			return
		}
		hzWriteJSON(w, 200, `{"rrsets":[{"id":"okey/A","name":"okey","type":"A","records":[{"value":"192.0.2.9"}]}]}`)
	})
	f.mux.HandleFunc("GET /actions", func(w http.ResponseWriter, r *http.Request) {
		hzWriteJSON(w, 200, `{"actions":[{"id":31,"status":"success"},{"id":90,"status":"success"},{"id":91,"status":"success"}]}`)
	})
	return f
}

// hzMutations lists every request to the fake that is not a read.
func hzMutations(f *fakeHzAPI) []string {
	var muts []string
	for _, r := range f.requests() {
		if r.Method != http.MethodGet {
			muts = append(muts, r.Method+" "+r.Path)
		}
	}
	return muts
}

// cpMutations lists every control-plane request that is not a read.
func cpMutations(cp *fakeCP) []string {
	var muts []string
	for _, r := range cp.requests() {
		if !strings.HasPrefix(r, "GET ") {
			muts = append(muts, r)
		}
	}
	return muts
}

func TestDecommissionNonTTYWithoutYesRefuses(t *testing.T) {
	for _, tc := range []struct {
		name string
		args []string
	}{
		{"neutral", []string{"instance", "decommission", "--provider", "hetzner", "okey.barkpark.cloud"}},
		{"hetzner escape hatch", []string{"hetzner", "instance", "decommission", "okey.barkpark.cloud"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := decommFakeHetzner(t)
			cp := newFakeCP(t, []cpBarkpark{{ID: "row-1", Slug: "okey", Host: "192.0.2.9", DNSLabel: "okey", URL: "https://okey.barkpark.cloud", Mode: "managed"}})
			swapHzStdin(t, strings.NewReader("")) // a pipe, not a terminal
			args := append(append([]string(nil), tc.args...), "--control-url", cp.srv.URL, "--worker-token", "wtok")
			stdout, stderr, code := runHzCLI(t, "json", args...)
			if code == exitOK {
				t.Fatalf("non-TTY decommission without --yes exited 0 — it must refuse; stderr=%s", stderr)
			}
			if m := hzMutations(f); len(m) != 0 {
				t.Errorf("refused decommission still changed hetzner state: %v", m)
			}
			if m := cpMutations(cp); len(m) != 0 {
				t.Errorf("refused decommission still changed the registry: %v", m)
			}
			if !strings.Contains(stdout, "--yes") || !strings.Contains(stdout, "not a terminal") {
				t.Errorf("refusal should say stdin is not a terminal and name --yes; stdout=%s", stdout)
			}
		})
	}
}

func TestDecommissionYesStillTearsDown(t *testing.T) {
	f := decommFakeHetzner(t)
	swapHzStdin(t, strings.NewReader(""))
	stdout, stderr, code := runHzCLI(t, "json", "instance", "decommission", "okey.barkpark.cloud", "--yes")
	if code != exitOK {
		t.Fatalf("decommission --yes exit=%d stderr=%s stdout=%s", code, stderr, stdout)
	}
	if _, ok := f.find("DELETE", "/servers/9"); !ok {
		t.Error("decommission --yes never deleted the server")
	}
	if _, ok := f.find("DELETE", "/zones/barkpark.cloud/rrsets/okey/A"); !ok {
		t.Error("decommission --yes never deleted the A record")
	}
}

func TestDecommissionDryRunListsAndChangesNothing(t *testing.T) {
	f := decommFakeHetzner(t)
	cp := newFakeCP(t, []cpBarkpark{{ID: "row-1", Slug: "okey", Host: "192.0.2.9", DNSLabel: "okey", URL: "https://okey.barkpark.cloud", Mode: "managed"}})
	swapHzStdin(t, strings.NewReader(""))
	stdout, stderr, code := runHzCLI(t, "json", "instance", "decommission", "okey.barkpark.cloud", "--dry-run",
		"--control-url", cp.srv.URL, "--worker-token", "wtok")
	if code != exitOK {
		t.Fatalf("decommission --dry-run exit=%d stderr=%s stdout=%s", code, stderr, stdout)
	}
	if m := hzMutations(f); len(m) != 0 {
		t.Errorf("dry run changed hetzner state: %v", m)
	}
	if m := cpMutations(cp); len(m) != 0 {
		t.Errorf("dry run changed the registry: %v", m)
	}
	var report map[string]any
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("dry-run report not JSON: %v: %s", err, stdout)
	}
	if report["dry_run"] != true {
		t.Errorf("report.dry_run = %v, want true", report["dry_run"])
	}
	for _, want := range []string{"bp-okey-1", "192.0.2.9", "row-1", "archive"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("dry-run report does not name %q:\n%s", want, stdout)
		}
	}

	// The human shape lists the same plan.
	stdout, stderr, code = runHzCLI(t, "table", "hetzner", "instance", "decommission", "okey.barkpark.cloud", "--dry-run", "--no-archive")
	if code != exitOK {
		t.Fatalf("table dry run exit=%d stderr=%s", code, stderr)
	}
	for _, want := range []string{"dry run", "bp-okey-1", "okey.barkpark.cloud A 192.0.2.9"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("table dry run does not show %q:\n%s", want, stdout)
		}
	}
	if strings.Contains(stdout, "archive") {
		t.Errorf("--no-archive dry run still promises an archive:\n%s", stdout)
	}
	if m := hzMutations(f); len(m) != 0 {
		t.Errorf("table dry run changed hetzner state: %v", m)
	}
}

// decommFakeAzure seeds the azure seam with one VM and the shared DNS zone.
func decommFakeAzure(t *testing.T) (*fakeHzAPI, cloud.CloudProvider) {
	t.Helper()
	instTestTuning(t)
	f := newFakeHzAPI(t)
	azFake := cloud.NewFakeProvider()
	if _, err := azFake.Create(context.Background(), cloud.ServerSpec{Name: "web-1"}); err != nil {
		t.Fatalf("seed fake vm: %v", err)
	}
	old := azureProviderBuilder
	azureProviderBuilder = func(map[string]string) (cloud.CloudProvider, error) { return azFake, nil }
	t.Cleanup(func() { azureProviderBuilder = old })
	f.mux.HandleFunc("GET /zones/barkpark.cloud/rrsets", func(w http.ResponseWriter, r *http.Request) {
		hzWriteJSON(w, 200, `{"rrsets":[{"id":"web-1/A","name":"web-1","type":"A","records":[{"value":"20.0.0.9"}]}]}`)
	})
	return f, azFake
}

func TestAzureDecommissionNonTTYWithoutYesRefuses(t *testing.T) {
	f, azFake := decommFakeAzure(t)
	swapHzStdin(t, strings.NewReader(""))
	_, stderr, code := runHzCLI(t, "json", "instance", "decommission", "--provider", "azure", "web-1.barkpark.cloud", "--direct")
	if code == exitOK {
		t.Fatalf("non-TTY azure decommission without --yes exited 0 — it must refuse; stderr=%s", stderr)
	}
	if _, err := azFake.IP(context.Background(), "web-1"); err != nil {
		t.Errorf("refused azure decommission still deleted the VM: %v", err)
	}
	if m := hzMutations(f); len(m) != 0 {
		t.Errorf("refused azure decommission still changed DNS: %v", m)
	}
}

func TestAzureDecommissionDryRunChangesNothing(t *testing.T) {
	f, azFake := decommFakeAzure(t)
	swapHzStdin(t, strings.NewReader(""))
	stdout, stderr, code := runHzCLI(t, "json", "instance", "decommission", "--provider", "azure", "web-1.barkpark.cloud", "--direct", "--dry-run")
	if code != exitOK {
		t.Fatalf("azure dry run exit=%d stderr=%s stdout=%s", code, stderr, stdout)
	}
	if _, err := azFake.IP(context.Background(), "web-1"); err != nil {
		t.Errorf("azure dry run deleted the VM: %v", err)
	}
	if m := hzMutations(f); len(m) != 0 {
		t.Errorf("azure dry run changed DNS: %v", m)
	}
	for _, want := range []string{`"dry_run":true`, "web-1", "20.0.0.9", "UNRECOVERABLE"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("azure dry-run report does not name %q:\n%s", want, stdout)
		}
	}
}
