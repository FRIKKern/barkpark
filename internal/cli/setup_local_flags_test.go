package cli

import "testing"

// TestParseSetupLocalFlags: --port, --db-name and --drop-existing reach the
// plan; a bad --port is a usage error before anything runs.
func TestParseSetupLocalFlags(t *testing.T) {
	plan, seen, _, err := parseSetupFlags([]string{
		"--target", "local", "--port", "4100", "--db-name=barkpark_local", "--drop-existing",
	})
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if plan.Port != 4100 || plan.DBName != "barkpark_local" || !plan.DropExisting {
		t.Fatalf("plan = port %d db %q drop %v", plan.Port, plan.DBName, plan.DropExisting)
	}
	if !seen["port"] || !seen["db-name"] || !seen["drop-existing"] {
		t.Fatalf("seen = %v", seen)
	}
	for _, bad := range [][]string{
		{"--target", "local", "--port", "http"},
		{"--target", "local", "--port", "0"},
		{"--target", "local", "--port"},
	} {
		if _, _, _, err := parseSetupFlags(bad); err == nil {
			t.Errorf("parseSetupFlags(%q) = nil error", bad)
		}
	}
}
