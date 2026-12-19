package minmacs

import (
	"os"
	"testing"
	"time"
)

func TestProcessStart(t *testing.T) {
	start, err := ProcessStart(os.Getpid())
	checkErr(t, err, nil)
	again, err := ProcessStart(os.Getpid())
	checkErr(t, err, nil)
	if start != again || start > uint64(time.Now().UnixMicro()) || start < 1_000_000_000_000_000 {
		t.Fatalf("invalid process start in microseconds: %d, %d", start, again)
	}
}
