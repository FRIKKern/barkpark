package apiclient

import (
	"strings"
	"testing"
	"time"
)

// #27410: the welcome frame carries `eventLogId` and one `replay-finished`
// frame (no `id:` line) follows the replay. The reader passes both through as
// ordinary events, in order, and only `id:` lines move the resume cursor, so a
// reconnect still resumes from the last mutation.
func TestScanListenFramesReplayFinishedLeavesCursor(t *testing.T) {
	stream := "id: 5\nevent: welcome\ndata: {\"type\":\"welcome\",\"eventLogId\":\"0b5c1a52-5a43-4f52-9a43-6c1f0f3f2e11\"}\n\n" +
		"id: 6\nevent: mutation\ndata: {\"eventId\":6}\n\n" +
		"event: replay-finished\ndata: {\"type\":\"replay-finished\",\"lastEventId\":9}\n\n" +
		": keepalive\n\n"

	var cursor string
	var cursors, events []string
	backoff := time.Second
	err := scanListenFrames(strings.NewReader(stream), &cursor, &backoff, time.Second, func(event, _ string) error {
		events = append(events, event)
		return nil
	}, func(c string) { cursors = append(cursors, c) })
	if err != nil {
		t.Fatalf("scan: %v", err)
	}

	if got, want := strings.Join(events, ","), "welcome,mutation,replay-finished"; got != want {
		t.Fatalf("events = %q, want %q", got, want)
	}
	if cursor != "6" {
		t.Fatalf("cursor = %q, want 6: replay-finished has no id: line and must not move it", cursor)
	}
	if got := strings.Join(cursors, ","); got != "5,6" {
		t.Fatalf("cursor advances = %q, want 5,6", got)
	}
}
