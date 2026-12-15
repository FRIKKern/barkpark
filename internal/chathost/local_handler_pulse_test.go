package chathost

import (
	"context"
	"os"
	"strings"
	"testing"
)

func TestClaudePulseOptIn(t *testing.T) {
	h := NewLocalHandler([]string{t.TempDir()})
	for _, enabled := range []bool{false, true} {
		path := installRecordingClaude(t)
		if enabled {
			h.Pulse = func(session, request string) string {
				if session != "session-images" || request != "question" {
					t.Fatalf("wrong turn %q %q", session, request)
				}
				return "MinMacs phase=sprint"
			}
		}
		cmd := leasedTurn(t, "claude", h.ApprovedRoots[0], "question")
		if err := h.Handle(context.Background(), cmd, func(map[string]any) error { return nil }); err != nil {
			t.Fatal(err)
		}
		raw, err := os.ReadFile(path)
		if err != nil || !strings.Contains(string(raw), "question") || strings.Contains(string(raw), "MinMacs phase=sprint\\nquestion") != enabled {
			t.Fatalf("frame %s, error %v", raw, err)
		}
	}
}
