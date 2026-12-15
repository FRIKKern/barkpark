//go:build unix

package minmacs

import (
	"os"
	"syscall"
	"testing"
)

func TestReadLocalRejectsSpecialFiles(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(dir+"/pulse", []byte(golden(t)), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(dir+"/pulse", dir+"/link"); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(dir+"/fifo", 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dir+"/big", make([]byte, limit+1), 0600); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{dir, dir + "/link", dir + "/fifo", dir + "/big"} {
		if _, err := readLocal(name); err == nil {
			t.Error(name)
		}
	}
}
