package cli

import (
	"strings"
	"testing"
)

func TestCreatePublishDuplicateLeavesNoDraftToDiscard(t *testing.T) {
	for _, output := range []string{"json", "table"} {
		code, so, se, kinds := runCommittedScript(t, output, publishAnswer{status: 409, body: duplicateOfOther422})
		if code != exitConflict || len(kinds) != 1 || !strings.Contains(se, "bp task get task-other-1") || strings.Contains(so+se, "drafts.task-950") || strings.Contains(so+se, "bp doc delete") {
			t.Fatalf("expected incumbent and no cleanup: %d %v %s %s", code, kinds, so, se)
		}
		if output == "json" {
			env := decodeWallEnvelope(t, "duplicate", []byte(so))
			if env.Error.Code != "duplicate_of" || !strings.Contains(string(env.Error.Details), "task-other-1") {
				t.Fatalf("%+v", env)
			}
		}
	}
}
