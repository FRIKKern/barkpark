//go:build unix

package cli

import (
	"os"
	"syscall"
)

// plainFsync hands the bytes to the drive without asking it to empty its own
// cache, which is what F_FULLFSYNC adds on macOS.
func plainFsync(fd uintptr) error {
	for {
		if err := syscall.Fsync(int(fd)); err != syscall.EINTR {
			return os.NewSyscallError("fsync", err)
		}
	}
}
