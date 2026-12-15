package minmacs

import (
	"time"

	"golang.org/x/sys/unix"
)

// Darwin CLOCK_MONOTONIC includes sleep. Go's time.Since uses uptime,
// which can miss a sleep followed by a wall-clock adjustment.
func continuous() time.Duration {
	var ts unix.Timespec
	if unix.ClockGettime(unix.CLOCK_MONOTONIC, &ts) != nil {
		return -1
	}
	return time.Duration(ts.Nano())
}
