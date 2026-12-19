package cli

// A key refusal after an earlier attempt cannot prove rollback. Check the
// known id before a new invocation (task-babfa19b991a8d8a).
import (
	"bytes"
	"encoding/json"

	"net/http/httptest"
	"strings"

	"testing"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// Every attempt must carry the same atomic pair. A separate discard
// would risk deleting a draft created after the transaction ended.
func publishScriptDoor(t *testing.T, script ...[2]string) (*httptest.Server, func() []string) {
	t.Helper()
	var answers []publishAnswer
	for _, step := range script {
		answers = append(answers, publishAnswer{status: scriptStatus[step[0]], body: step[1]})
	}
	return committedScriptDoor(t, answers...)
}

var scriptStatus = map[string]int{"200": 200, "500": 500, "401": 401, "402": 402, "403": 403, "404": 404, "409": 409, "422": 422, "429": 429}

func runScriptedPublish(t *testing.T, script ...[2]string) (int, string, string, []string) {
	t.Helper()
	noResendSleep(t)
	ts, kinds := publishScriptDoor(t, script...)
	var so, se bytes.Buffer
	w := &writer{stdout: &so, stderr: &se, output: "json"}
	ctx := manifest.Context{Server: ts.URL, Dataset: "production", Token: "tok"}
	code := runTaskCreate(w, globals{yes: true}, ctx, createArgs("A publish whose resend met its own key", "--publish"))
	return code, so.String(), se.String(), kinds()
}

func assertPublishKeptAndAmbiguous(t *testing.T, code int, stdout, stderr string, kinds []string) {
	t.Helper()
	for _, k := range kinds {
		if k != "create" && k != "publish" {
			t.Fatalf("bp sent a %q mutation after an ambiguous publish — the draft must be kept: %v", k, kinds)
		}
	}
	if code != exitAmbiguous {
		t.Fatalf("exit = %d, want exitAmbiguous (%d)\nstdout=%s\nstderr=%s", code, exitAmbiguous, stdout, stderr)
	}
	if !strings.Contains(stderr, "may have landed") {
		t.Fatalf("stderr does not say the publish may have landed:\n%s", stderr)
	}
	var env struct {
		Error struct {
			Details struct {
				Class string `json:"class"`
			} `json:"details"`
		} `json:"error"`
	}
	if err := json.Unmarshal([]byte(stdout), &env); err != nil {
		t.Fatalf("stdout is not one envelope: %v\n%s", err, stdout)
	}
	if env.Error.Details.Class != residuePublishResendKeyRefused {
		t.Fatalf("class = %q, want %q", env.Error.Details.Class, residuePublishResendKeyRefused)
	}
}

func TestTaskCreatePublishResendRefusedAsKeyReusedIsAmbiguous(t *testing.T) {
	code, so, se, kinds := runScriptedPublish(t, [2]string{"500", fault500}, [2]string{"422", keyReused422})
	assertPublishKeptAndAmbiguous(t, code, so, se, kinds)
}

func TestTaskCreatePublishKeyStillInUseAfterEveryResendIsAmbiguous(t *testing.T) {
	code, so, se, kinds := runScriptedPublish(t, [2]string{"409", keyInUse409})
	assertPublishKeptAndAmbiguous(t, code, so, se, kinds)
}

func TestTaskCreatePublishKeyReusedOnFirstSendRollsBack(t *testing.T) {
	code, _, se, kinds := runScriptedPublish(t, [2]string{"422", keyReused422})
	if code != exitGeneric || strings.Contains(se, "may have landed") || len(kinds) != 1 {
		t.Fatalf("expected one refused batch, got %d %v %s", code, kinds, se)
	}
}
