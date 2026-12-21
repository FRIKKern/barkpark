package chathost

import (
	"os"
	"strings"
	"testing"
)

func TestClaudePulseOptIn(t *testing.T) {
	for _, enabled := range []bool{false, true} {
		h := NewLocalHandler([]string{t.TempDir()})
		path := installRecordingClaude(t)
		const line = "MinMacs phase=sprint"
		first := true
		if enabled {
			h.Pulse = func(session, request string) string {
				if session != "session-images" || request != "question" {
					t.Fatalf("wrong turn %q %q", session, request)
				}
				if first {
					first = false
					return line
				}
				return ""
			}
		}
		cmd := leasedTurn(t, "claude", h.ApprovedRoots[0], "question")
		for turn := range 2 {
			if err := h.Handle(t.Context(), cmd, func(map[string]any) error { return nil }); err != nil {
				t.Fatal(err)
			}
			raw, err := os.ReadFile(path)
			if err != nil || !strings.Contains(string(raw), "question") || strings.Contains(string(raw), "MinMacs") {
				t.Fatalf("frame %s: %v", raw, err)
			}
			data, err := os.ReadFile(path + ".args")
			if err != nil {
				t.Fatal(err)
			}
			args := string(data)
			want := enabled && turn == 0
			if strings.Contains(args, "--append-system-prompt\n"+line) != want || strings.Contains(args, "MinMacs") != want || strings.Contains(args, "--append-system-prompt") != want {
				t.Fatalf("turn %d args %s", turn, args)
			}
			if turn == 0 {
				_, tail, ok := strings.Cut(args, "--session-id\n")
				if !ok {
					t.Fatal(args)
				}
				cmd.Command["provider_session_id"] = strings.Split(tail, "\n")[0]
			} else if !strings.Contains(args, "--resume\n"+cmd.Command["provider_session_id"].(string)) {
				t.Fatal(args)
			}
		}
	}
}
