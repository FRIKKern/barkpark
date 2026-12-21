//go:build !unix || aix

package minmacs

import "errors"

func readLocal(string) ([]byte, error) { return nil, invalid }

type directory struct{}

var errUnsupported = errors.New("MinMacs worktree evidence requires Unix directory locks")

func (*Worktree) withFiles(func(records) error) error { return errUnsupported }
func (directory) read(string) ([]byte, error)         { return nil, errUnsupported }
func (directory) write(string, any) error             { return errUnsupported }
func (directory) remove(string) error                 { return errUnsupported }
