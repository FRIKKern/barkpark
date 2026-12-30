package cli

import (
	"bytes"
	"os"
	"strings"
	"testing"
)

// What the help must say, written out here and not taken from the code, so that a
// changed text turns the test red.
const (
	wantDeletesUnasked = "Without a terminal on stdin (cron, a pipe, CI) it deletes without asking. -y skips the question."
	wantRefusesUnasked = "Without a terminal on stdin (cron, a pipe, CI) it refuses and deletes nothing, unless you pass -y."
)

// commandsThatAsk has one row for each call of hzConfirmDestroy and
// webhookConfirmDelete, with the commands that reach it.
var commandsThatAsk = [][]string{
	{"cloud instance delete", "cloud azure delete"},
	{"cloud site delete", "sites delete"},
	{"cloud webhook rm"},
	{"cloud hetzner backup prune"},
	{"cloud hetzner server delete"},
	{"cloud hetzner server rebuild"},
	{"cloud hetzner dns zone delete"},
	{"cloud hetzner dns record delete"},
	{"cloud hetzner load-balancer delete"},
	{"cloud hetzner floating-ip delete"},
	{"cloud hetzner primary-ip delete"},
	{"cloud hetzner placement-group delete"},
	{"cloud hetzner certificate delete"},
	{"cloud hetzner volume delete"},
	{"cloud hetzner network delete"},
	{"cloud hetzner firewall delete"},
	{"cloud hetzner ssh-key delete"},
	{"cloud hetzner storage bucket delete"},
	{"cloud hetzner storage object rm"},
}

// pageOf is the help page of a command, with every run of spaces and line breaks
// as one space.
func pageOf(t *testing.T, command string) string {
	t.Helper()
	var stdout, stderr bytes.Buffer
	if !printHelpPage(newWriter(&stdout, &stderr), strings.Fields(command)) {
		t.Fatalf("bp %s has no help page", command)
	}
	return strings.Join(strings.Fields(stdout.String()), " ")
}

// saysAbout is true when page has text under a heading that names verb.
func saysAbout(page, verb, text string) bool {
	for _, section := range strings.Split(page, "BEFORE IT DELETES (")[1:] {
		verbs, rest, _ := strings.Cut(section, ")")
		if strings.Contains(" "+strings.ReplaceAll(verbs, ",", " ")+" ", " "+verb+" ") && strings.Contains(rest, text) {
			return true
		}
	}
	return false
}

func TestDeleteHelpSaysWhatHappensWithoutATerminal(t *testing.T) {
	for _, commands := range commandsThatAsk {
		for _, command := range commands {
			t.Run(command, func(t *testing.T) {
				words := strings.Fields(command)
				if !saysAbout(pageOf(t, command), words[len(words)-1], wantDeletesUnasked) {
					t.Errorf("bp %s --help does not say: %s", command, wantDeletesUnasked)
				}
			})
		}
	}
}

func TestDecommissionHelpSaysItRefusesWithoutATerminal(t *testing.T) {
	for _, command := range []string{"cloud instance decommission", "cloud hetzner instance decommission"} {
		t.Run(command, func(t *testing.T) {
			page := pageOf(t, command)
			if !saysAbout(page, "decommission", wantRefusesUnasked) {
				t.Errorf("bp %s --help does not say: %s", command, wantRefusesUnasked)
			}
			if saysAbout(page, "decommission", wantDeletesUnasked) {
				t.Errorf("bp %s --help says decommission deletes without asking", command)
			}
		})
	}
}

// The page over all the hetzner commands names both.
func TestHetznerHelpSaysWhatHappensWithoutATerminal(t *testing.T) {
	page := pageOf(t, "cloud hetzner")
	for _, verb := range []string{"delete", "rm", "rebuild", "prune"} {
		if !saysAbout(page, verb, wantDeletesUnasked) {
			t.Errorf("bp cloud hetzner --help does not say about %s: %s", verb, wantDeletesUnasked)
		}
	}
	if !saysAbout(page, "decommission", wantRefusesUnasked) {
		t.Errorf("bp cloud hetzner --help does not say about decommission: %s", wantRefusesUnasked)
	}
}

// TestEveryCommandThatAsksIsListed turns red when a command gets the question and
// is not in commandsThatAsk.
func TestEveryCommandThatAsksIsListed(t *testing.T) {
	files, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	calls := 0
	for _, file := range files {
		name := file.Name()
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			continue
		}
		code, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		calls += strings.Count(string(code), "hzConfirmDestroy(hzStdin,")
		calls += strings.Count(string(code), "webhookConfirmDelete(hzStdin,")
	}
	if calls != len(commandsThatAsk) {
		t.Errorf("%d calls ask before they delete, but %d are in commandsThatAsk", calls, len(commandsThatAsk))
	}
}
