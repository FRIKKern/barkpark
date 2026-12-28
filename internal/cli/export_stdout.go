package cli

import (
	"errors"
	"io"
	"io/fs"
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
// `bp export | head`, on Windows. The numbers mean this only there, and only
// from a pipe: from a file they are a failed write. macOS and Linux end bp with
// SIGPIPE at that write, so no error comes back there.
func windowsReaderGone(stdout io.Writer, err error) bool {
	if exportGOOS != "windows" {
		return false
	}
	if mode, ok := stdoutMode(stdout); !ok || mode&fs.ModeNamedPipe == 0 {
		return false
	}
	return errors.Is(err, winBrokenPipe) || errors.Is(err, winNoData) || errors.Is(err, winPipeNotConnected)
}

// stdoutMode tells a file from a pipe or a terminal. ok is false when nothing
// is known about stdout.
func stdoutMode(w io.Writer) (mode fs.FileMode, ok bool) {
	f, ok := w.(interface{ Stat() (os.FileInfo, error) })
	if !ok {
		return 0, false
	}
	info, err := f.Stat()
	if err != nil {
		return 0, false
	}
	return info.Mode(), true
}

// syncStdout asks the disk under a redirected stdout whether every byte landed:
// a network drive can take the writes and report the loss only here. A terminal
// or a pipe has no answer to give. When nothing is known about stdout, the sync
// decides. On macOS and Linux an error here is never waved through.
func syncStdout(w io.Writer) error {
	s, ok := w.(interface{ Sync() error })
	if !ok {
		return nil
	}
	if mode, ok := stdoutMode(w); ok && !mode.IsRegular() {
		return nil
	}
	err := s.Sync()
	if syncUnsupported(exportGOOS, err) {
		return nil
	}
	// A Mac drive without F_FULLFSYNC can answer ENOTTY or EINVAL. It may still
	// know a plain fsync, which Go tries by itself only after ENOTSUP.
	if exportGOOS == "darwin" && (errors.Is(err, syscall.ENOTTY) || errors.Is(err, syscall.EINVAL)) {
		if f, ok := w.(interface{ Fd() uintptr }); ok {
			return plainFsync(f.Fd())
		}
	}
	return err
}

// syncUnsupported tells a Windows drive without FlushFileBuffers from one that
// lost data. Its numbers mean something else on macOS and Linux: 1 is EPERM.
func syncUnsupported(goos string, err error) bool {
	return goos == "windows" &&
		(errors.Is(err, winInvalidFunction) || errors.Is(err, winInvalidParameter) || errors.Is(err, errors.ErrUnsupported))
}
