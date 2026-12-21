package minmacs

import "golang.org/x/sys/unix"

// ProcessStart returns the kernel's Unix-microsecond start time for a
// session PID. Sampling the wall clock at acquisition would defeat the
// probe's PID reuse check.
func ProcessStart(pid int) (uint64, error) {
	if pid <= 1 || int(int32(pid)) != pid {
		return 0, ErrEvidence
	}
	info, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if err != nil {
		return 0, err
	}
	tv := info.Proc.P_starttime
	if int(info.Proc.P_pid) != pid || tv.Sec <= 0 {
		return 0, ErrEvidence
	}
	return uint64(tv.Sec)*1_000_000 + uint64(tv.Usec), nil
}
