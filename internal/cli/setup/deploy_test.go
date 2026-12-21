package setup

import (
	"strings"
	"testing"

	"github.com/FRIKKern/barkpark/internal/cli/setup/assets"
)

// The deploy path threads BARKPARK_CLOUD_URL — the CONTROL-PLANE ORIGIN CONSTANT
// https://barkpark.cloud — into the ssh env prefix so deploy.sh persists it onto
// boxes provisioned before caddy.go's go-live step started stamping it. These
// tests pin the value to the constant and pin that it is NOT derived from
// PHX_SCHEME://DOMAIN (charter D40 refutes the D31 self-referential derivation).

func TestBuildDeployPlanThreadsCloudURL(t *testing.T) {
	plan := SetupPlan{
		Target:  TargetDeploy,
		SSHHost: "root@1.2.3.4",
		Domain:  "gyldendal.barkpark.cloud",
		Scheme:  "https",
	}
	p, err := buildDeployPlan(plan, Options{})
	if err != nil {
		t.Fatalf("buildDeployPlan: %v", err)
	}

	got := p.Env["BARKPARK_CLOUD_URL"]
	if got != "https://barkpark.cloud" {
		t.Errorf("Env[BARKPARK_CLOUD_URL] = %q, want the control-plane origin constant https://barkpark.cloud", got)
	}

	// It must NOT be the self-referential PHX_SCHEME://DOMAIN deep-link.
	if selfRef := plan.Scheme + "://" + plan.Domain; got == selfRef {
		t.Errorf("BARKPARK_CLOUD_URL derived as %q (PHX_SCHEME://DOMAIN) — must be the fixed control-plane origin, not the instance's own host", selfRef)
	}

	// The rendered installer step must carry the env in its command line so the
	// remote bash actually receives it.
	var seen bool
	for _, s := range p.Steps {
		if strings.Contains(s.Command, "BARKPARK_CLOUD_URL=https://barkpark.cloud") {
			seen = true
			break
		}
	}
	if !seen {
		t.Errorf("no plan step carries BARKPARK_CLOUD_URL=https://barkpark.cloud in its command; steps=%+v", p.Steps)
	}
}

// The deploy path sets the operator list on a fresh box: deploy.sh resolves the
// setup token's id on the box and writes BARKPARK_OPERATOR_TOKEN_IDS before the
// first start. The plan names that step, and the embedded installer bp streams
// carries it. No id is ever part of a plan.

func TestBuildDeployPlanNamesTheOperatorListStep(t *testing.T) {
	plan := SetupPlan{Target: TargetDeploy, SSHHost: "root@1.2.3.4", Domain: "box.example.test"}
	p, err := buildDeployPlan(plan, Options{})
	if err != nil {
		t.Fatalf("buildDeployPlan: %v", err)
	}
	var titles []string
	idx := -1
	for i, s := range p.Steps {
		titles = append(titles, s.Description)
		if strings.Contains(s.Description, "set the operator list (BARKPARK_OPERATOR_TOKEN_IDS) to the setup token's id") {
			idx = i
		}
	}
	if idx < 0 {
		t.Fatalf("no plan step sets the operator list; steps=%q", titles)
	}
	if !strings.Contains(p.Steps[idx].Description, "never shown") || !strings.Contains(p.Steps[idx].Description, "a box installed earlier keeps its list") {
		t.Errorf("operator list step = %q, want it to say the id is never shown and an earlier box keeps its list", p.Steps[idx].Description)
	}
	if idx == 0 || !strings.HasPrefix(p.Steps[idx-1].Description, "installer script:") {
		t.Errorf("operator list step at %d, want it right after the installer script; steps=%q", idx, titles)
	}
	if _, ok := p.Env["BARKPARK_OPERATOR_TOKEN_IDS"]; ok {
		t.Errorf("plan env carries BARKPARK_OPERATOR_TOKEN_IDS; the id is resolved on the box, never by bp")
	}
}

func TestBuildDeployPlanDemoLeavesTheOperatorListUnset(t *testing.T) {
	plan := SetupPlan{Target: TargetDeploy, SSHHost: "root@1.2.3.4", Domain: "box.example.test", Profile: ProfileDemo}
	p, err := buildDeployPlan(plan, Options{})
	if err != nil {
		t.Fatalf("buildDeployPlan: %v", err)
	}
	for _, s := range p.Steps {
		if strings.Contains(s.Description, "BARKPARK_OPERATOR_TOKEN_IDS") {
			if !strings.Contains(s.Description, "left unset") {
				t.Errorf("demo operator list step = %q, want it left unset (no setup token)", s.Description)
			}
			return
		}
	}
	t.Errorf("demo plan does not say what happens to the operator list")
}

func TestDeployDryRunNamesTheOperatorListStep(t *testing.T) {
	var out strings.Builder
	plan := SetupPlan{Target: TargetDeploy, SSHHost: "root@1.2.3.4", Domain: "box.example.test"}
	if err := executeDeploy(plan, Options{DryRun: true, Out: &out}); err != nil {
		t.Fatalf("executeDeploy dry run: %v", err)
	}
	got := out.String()
	for _, want := range []string{
		"  4. fresh box: set the operator list (BARKPARK_OPERATOR_TOKEN_IDS) to the setup token's id",
		"  5. verify https://box.example.test/v1/capabilities",
		"  6. connect bp to https://box.example.test",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("dry run lacks %q:\n%s", want, got)
		}
	}
}

// The installer bp streams is the embedded copy. It must resolve the setup
// token's id by hash in a read-only session, set the list only on a fresh .env,
// and print the seed's output with ids masked.
func TestEmbeddedDeployScriptSetsTheOperatorList(t *testing.T) {
	script := string(assets.DeployScript)
	for _, want := range []string{
		"bp_setup_token_id() {",
		"BEGIN READ ONLY;",
		"log_statement=none",
		"default_transaction_read_only=on",
		`if [ -n "$FRESH_ENV" ]; then`,
		`elif _list_id="$(bp_setup_token_id)"; then`,
		`| tee "$SEED_LOG" | bp_mask_ids`,
		`printf '%s\n' "$_mint_out" | bp_mask_ids`,
		"# ── end operator list ──",
	} {
		if !strings.Contains(script, want) {
			t.Errorf("embedded deploy.sh lacks %q", want)
		}
	}
	for _, banned := range []string{
		`echo ">> Added admin token id $ADMIN_TOKEN_ID`,
		`echo "  Admin token id: $(cat "$ADMIN_TOKEN_ID_FILE")`,
	} {
		if strings.Contains(script, banned) {
			t.Errorf("embedded deploy.sh still prints a token id: %q", banned)
		}
	}
}
