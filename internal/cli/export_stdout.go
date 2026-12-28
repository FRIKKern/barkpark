package cli

import (
	"errors"
	"io"
	"os"
	"runtime"
	"syscall"
)

// exportGOOS is the system whose rules the export follows. Only tests change it.
var exportGOOS = runtime.GOOS

// Windows API error numbers that package syscall does not name on every system.
const (
	winInvalidFunction  = syscall.Errno(1)
	winInvalidParameter = syscall.Errno(87)
	winBrokenPipe       = syscall.Errno(109)
	winNoData           = syscall.Errno(232)
	winPipeNotConnected = syscall.Errno(233)
)

// windowsReaderGone reports a write into a pipe nobody reads any more, as in
// `bp export | head`, on Windows. macOS and Linux end bp with SIGPIPE at that
// write, so no error comes back there, and no write to a file, pipe or terminal
// on those systems fails with these numbers.
func windowsReaderGone(err error) bool {
	return errors.Is(err, winBrokenPipe) || errors.Is(err, winNoData) || errors.Is(err, winPipeNotConnected)
}

// syncStdout asks the disk under a redirected stdout whether every byte landed:
// a network drive can take the writes and report the loss only here. A
// terminal, a pipe, and a drive that cannot sync have no answer to give. When
// Stat fails nothing is known about stdout, so the sync decides.
func syncStdout(w io.Writer) error {
	s, ok := w.(interface{ Sync() error })
	if !ok {
		return nil
	}
	if f, ok := w.(*os.File); ok {
		if info, err := f.Stat(); err == nil && !info.Mode().IsRegular() {
			return nil
		}
	}
	if err := s.Sync(); !syncUnsupported(exportGOOS, err) {
		return err
	}
	return nil
}

// syncUnsupported tells a drive that cannot sync from one that lost data. macOS
// answers ENOTTY where a drive has no F_FULLFSYNC. A Windows drive without
// FlushFileBuffers answers with a number that means something else elsewhere: 1
// is EPERM on macOS and Linux.
func syncUnsupported(goos string, err error) bool {
	if goos == "windows" && (errors.Is(err, winInvalidFunction) || errors.Is(err, winInvalidParameter)) {
		return true
	}
	return errors.Is(err, errors.ErrUnsupported) || errors.Is(err, syscall.EINVAL) || errors.Is(err, syscall.ENOTTY)
}
