//go:build !unix

package minmacs

func readLocal(string) ([]byte, error) { return nil, invalid }
