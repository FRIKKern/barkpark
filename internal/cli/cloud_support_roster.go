package cli

// cloud_support_roster.go writes a support box's row in the MAIN's roster, and
// asks before a box is ordered whether the main would take it.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/FRIKKern/barkpark/internal/firstpublish"
)

// rosterDoc is the provisioning row for the MAIN's roster. The self-declared
// status rides in content.status, NEVER top-level (that key is the server's
// own draft/published column).
func (r *supportAddRun) rosterDoc() map[string]any {
	return map[string]any{
		"_id":    "listener-" + r.name,
		"_type":  "listener",
		"_draft": false,
		"content": map[string]any{
			"worker":    r.name,
			"status":    "provisioning",
			"last_seen": supportClock().Format(time.RFC3339),
			"ttl_s":     supportProvisioningTTL,
		},
	}
}

func (r *supportAddRun) rosterTarget() firstpublish.Target {
	return firstpublish.Target{Base: r.base, Dataset: r.dataset,
		Do: func(_ context.Context, method, u string, body []byte) (int, []byte, error) {
			var payload any
			if body != nil {
				payload = json.RawMessage(body)
			}
			return supportMainJSON(method, u, r.token, payload)
		}}
}

// rosterProblem words a failed roster write or check.
func rosterProblem(err error) string {
	var refused *firstpublish.StatusError
	if errors.As(err, &refused) {
		return fmt.Sprintf("main answered %d: %s", refused.Status, supportTrim(refused.Body))
	}
	return "cannot reach the main: " + err.Error()
}

// checkRosterWrite asks the MAIN whether it would take the roster row, before a
// box is ordered and billed. It writes nothing. An older main cannot answer;
// the run then goes on and the roster step finds out.
func (r *supportAddRun) checkRosterWrite() (int, bool) {
	known, err := r.rosterTarget().Check(supportCtx(), r.rosterDoc())
	if err != nil {
		return r.fail("create", "the main would not take the roster row: "+rosterProblem(err),
			"nothing was created and nothing was written",
			"check the active main (`bp use`) and that its token may write, then re-run `bp cloud support add "+r.name+"`",
			exitGeneric)
	}
	if known {
		r.state("create", "the main accepts writes")
	}
	return exitOK, false
}

// stepRosterRow — ONLY now that a box exists (PDF-D56): create and publish the
// provisioning row on the MAIN in one atomic batch. A row that is already there
// is kept: the box's own beats bring it up to date.
func (r *supportAddRun) stepRosterRow() (int, bool) {
	r.state("roster-row", fmt.Sprintf("publishing listener-%s {status:provisioning, ttl_s:%d} on %s (dataset %s)", r.name, supportProvisioningTTL, r.base, r.dataset))
	outcome, err := r.rosterTarget().Publish(supportCtx(), r.rosterDoc())
	if err != nil {
		return r.fail("roster-row", rosterProblem(err),
			fmt.Sprintf("box %s up at %s; NO roster row written", r.host.Name, r.host.IP),
			"check the active main (`bp use`) and that its token may write, then re-run `bp cloud support add "+r.name+"`",
			exitGeneric)
	}
	if outcome == firstpublish.Draft {
		r.done("roster-row", fmt.Sprintf("listener-%s is on the main only as a draft, which the roster does not show; left as it is. Publish it with `%s`",
			r.name, r.rosterTarget().PublishCommand(r.rosterDoc())))
		return exitOK, false
	}
	if outcome != firstpublish.Published {
		r.done("roster-row", fmt.Sprintf("listener-%s is already on the main; left as it is, the box's first beat updates it", r.name))
		return exitOK, false
	}
	r.done("roster-row", fmt.Sprintf("published listener-%s (provisioning, ttl_s=%d)", r.name, supportProvisioningTTL))
	return exitOK, false
}
