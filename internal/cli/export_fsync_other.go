//go:build !unix

package cli

import "errors"

// plainFsync is only asked for on macOS.
func plainFsync(uintptr) error { return errors.ErrUnsupported }
