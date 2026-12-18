package cli

// A publish wall refusal rolls back the exclusive insert. Earlier attempts
// that never reached a wall can still leave the outcome ambiguous.
import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

const duplicateOfOther422 = `{"error":{"code":"duplicate_of","message":"this document near-duplicates an already-published document","details":{"duplicate_of":"task-other-1","similar":[{"id":"task-other-1","similarity":0.9}]}}}`

func sentDiscard(kinds []string) bool {
	for _, k := range kinds {
		if k == "discardDraft" {
			return true
		}
	}
	return false
}

func TestTaskCreatePublishWallRefusalOnAResendIsARefusalJSON(t *testing.T) {
	code, so, se, kinds := runScriptedPublish(t, [2]string{"500", fault500}, [2]string{"422", duplicateOfOther422})
	if code != exitConflict {
		t.Fatalf("exit = %d, want exitConflict (%d)\nstdout=%s\nstderr=%s", code, exitConflict, so, se)
	}
	var env struct {
		Error struct {
			Code    string `json:"code"`
			Details struct {
				DuplicateOf string `json:"duplicate_of"`
			} `json:"details"`
		} `json:"error"`
	}
	if err := json.Unmarshal([]byte(so), &env); err != nil {
		t.Fatalf("stdout is not one envelope: %v\n%s", err, so)
	}
	if env.Error.Code != "duplicate_of" {
		t.Fatalf("error.code = %q, want duplicate_of\n%s", env.Error.Code, so)
	}
	if env.Error.Details.DuplicateOf != "task-other-1" {
		t.Fatalf("details.duplicate_of = %q, want task-other-1\n%s", env.Error.Details.DuplicateOf, so)
	}
	if sentDiscard(kinds) {
		t.Fatalf("unexpected discard after a definite wall refusal: %v", kinds)
	}
}

func TestTaskCreatePublishWallRefusalOnAResendPrintsTheResumeBlock(t *testing.T) {
	noResendSleep(t)
	ts, kinds := publishScriptDoor(t, [2]string{"500", fault500}, [2]string{"422", duplicateOfOther422})
	var so, se bytes.Buffer
	w := &writer{stdout: &so, stderr: &se}
	ctx := manifest.Context{Server: ts.URL, Dataset: "production", Token: "tok"}
	code := runTaskCreate(w, globals{yes: true}, ctx, createArgs("A publish whose resend met the wall", "--publish"))

	if code != exitConflict {
		t.Fatalf("exit = %d, want exitConflict (%d)\nstderr=%s", code, exitConflict, se.String())
	}
	if !strings.Contains(se.String(), "THE ROW ALREADY EXISTS: task-other-1") {
		t.Fatalf("the resume block is missing:\n%s", se.String())
	}
	if strings.Contains(se.String(), "may have landed") {
		t.Fatalf("a wall refusal was called may-have-landed:\n%s", se.String())
	}
	if sentDiscard(kinds()) {
		t.Fatalf("unexpected discard: %v", kinds())
	}
}

// Pins: not_found and the pre-handler refusals stay may-have-landed on a resend.
func TestTaskCreatePublishResendStillAmbiguousForNotFoundAndPreHandlerRefusals(t *testing.T) {
	for _, step := range [][2]string{
		{"404", notFound404},
		{"401", `{"error":{"code":"unauthorized","message":"token expired"}}`},
		{"403", `{"error":{"code":"forbidden","message":"no"}}`},
		{"429", `{"error":{"code":"rate_limited","message":"slow down"}}`},
	} {
		code, so, se, kinds := runScriptedPublish(t, [2]string{"500", fault500}, step)
		if code != exitAmbiguous {
			t.Errorf("%s: exit = %d, want exitAmbiguous\nstdout=%s\nstderr=%s", step[0], code, so, se)
		}
		if sentDiscard(kinds) {
			t.Errorf("%s: discarded the draft of a publish that may have landed: %v", step[0], kinds)
		}
	}
}

// #26871 review: the definite set is CLOSED. On a resend only the named wall
// codes are definite; 402, an unknown code, anything else may have landed.
func TestTaskCreatePublishResendOutsideTheWallListMayHaveLanded(t *testing.T) {
	for _, step := range [][2]string{
		{"402", `{"error":{"code":"quota_exceeded","message":"quota exceeded"}}`},
		{"422", `{"error":{"code":"a_rule_this_binary_predates","message":"refused"}}`},
	} {
		code, so, se, kinds := runScriptedPublish(t, [2]string{"500", fault500}, step)
		if code != exitAmbiguous {
			t.Errorf("%s: exit = %d, want exitAmbiguous\nstdout=%s\nstderr=%s", step[1], code, so, se)
		}
		if sentDiscard(kinds) {
			t.Errorf("%s: discarded the draft of a publish that may have landed: %v", step[1], kinds)
		}
		checkFirst(t, step[1], se, "task-950")
	}
}
