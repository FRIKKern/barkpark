//go:build !darwin

package minmacs

import "time"

// Only fixture readers run on other platforms.
var started = time.Now()

func continuous() time.Duration { return time.Since(started) }
