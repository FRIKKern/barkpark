package cli

import (
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf8"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// barkifact_dir.go: `bp barkifact publish --dir <folder>` publishes a folder
// as a page. index.html becomes `entry`, every other file rides in `files`
// with its type, decoded size and text or base64, and `replaceFiles: true`
// makes an update drop the files the folder no longer has. The server checks
// every file again; this only saves the user from writing that JSON by hand.
//
// What the folder may hold is kept narrow on purpose, because publishing
// uploads it: hidden entries (.git, .env, .DS_Store) are skipped, a symlink
// is refused rather than followed out of the folder, and a file the page
// frame would not serve is refused by name instead of uploaded unseen.

const barkifactPublishID = "barkifact.publish"

// The server's caps (files.ex, endpoint.ex), checked here before a file is
// read so a stray video or a huge tree fails by name instead of filling memory.
// index.html rides as `entry`, outside the 255 `files` one publish may name.
const (
	barkifactMaxFiles   = 255
	barkifactTextBytes  = 16 << 20
	barkifactBinBytes   = 15 << 20
	barkifactBodyBytes  = 100_000_000
	barkifactBodyMargin = 1 << 20
)

// barkifactTypes is the frame's served types (frame_policy.ex), by extension.
var barkifactTypes = map[string]string{
	".html": "text/html", ".htm": "text/html", ".css": "text/css",
	".js": "text/javascript", ".mjs": "text/javascript", ".json": "application/json",
	".txt": "text/plain", ".md": "text/markdown", ".csv": "text/csv",
	".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg",
	".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp",
	".avif": "image/avif", ".ico": "image/x-icon", ".woff": "font/woff",
	".woff2": "font/woff2", ".ttf": "font/ttf", ".otf": "font/otf",
	".mp3": "audio/mpeg", ".ogg": "audio/ogg", ".wav": "audio/wav",
	".weba": "audio/webm", ".mp4": "video/mp4", ".webm": "video/webm",
}

// localPathFlag reports whether a flag names a path on this machine: such a
// flag never rides the query string, and a remote MCP caller may not use it.
func localPathFlag(f manifest.Flag) bool {
	return f.Type == "file" || f.Type == "dir"
}

// barkifactDirBody returns the publish body read from --dir, or nil when the
// command is not barkifact publish or --dir is absent.
func barkifactDirBody(cmd manifest.Command, flags map[string][]string) (map[string]any, error) {
	dirs := flags["dir"]
	if cmd.ID != barkifactPublishID || len(dirs) == 0 {
		return nil, nil
	}
	for _, other := range []string{"file", "entry"} {
		if len(flags[other]) > 0 {
			return nil, fmt.Errorf("--dir and --%s both give the page; use one", other)
		}
	}
	return readBarkifactDir(dirs[len(dirs)-1])
}

func readBarkifactDir(root string) (map[string]any, error) {
	info, err := os.Stat(root)
	if err != nil {
		return nil, fmt.Errorf("read --dir %q: %w", root, err)
	}
	if !info.IsDir() {
		return nil, fmt.Errorf("read --dir %q: not a folder", root)
	}
	var entry *string
	files := []map[string]any{}
	sent := 0
	err = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if p == root {
			return nil
		}
		if strings.HasPrefix(d.Name(), ".") {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		rel, err := filepath.Rel(root, p)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
		switch {
		case d.Type()&fs.ModeSymlink != 0:
			return fmt.Errorf("%s is a symlink; copy the file into the folder instead", rel)
		case d.IsDir():
			return nil
		case !d.Type().IsRegular():
			return fmt.Errorf("%s is not a regular file", rel)
		}
		contentType, ok := barkifactTypes[strings.ToLower(path.Ext(rel))]
		if !ok {
			return fmt.Errorf("%s: the page frame does not serve this file type; remove it or move it out of the folder", rel)
		}
		if rel != "index.html" && len(files) == barkifactMaxFiles {
			return fmt.Errorf("the folder holds more than %d files besides index.html; one publish carries at most %d", barkifactMaxFiles, barkifactMaxFiles)
		}
		data, err := readBarkifactFile(p, d, rel, barkifactTextType(contentType))
		if err != nil {
			return err
		}
		textual := barkifactText(contentType, data)
		if !textual && len(data) > barkifactBinBytes {
			return fmt.Errorf("%s is too large: files sent as binary may hold at most %d MB", rel, barkifactBinBytes>>20)
		}
		if textual {
			sent += len(data)
		} else {
			sent += base64.StdEncoding.EncodedLen(len(data))
		}
		if sent > barkifactBodyBytes-barkifactBodyMargin {
			return fmt.Errorf("the folder is more than %d MB to send; one publish carries at most %d MB", barkifactBodyBytes/1_000_000, barkifactBodyBytes/1_000_000)
		}
		if rel == "index.html" {
			if !textual {
				return errors.New("index.html must be UTF-8 text")
			}
			text := string(data)
			entry = &text
			return nil
		}
		file := map[string]any{"path": rel, "contentType": contentType, "size": len(data)}
		if textual {
			file["text"] = string(data)
		} else {
			file["base64"] = base64.StdEncoding.EncodeToString(data)
		}
		files = append(files, file)
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("read --dir %q: %w", root, err)
	}
	if entry == nil {
		return nil, fmt.Errorf("read --dir %q: the folder needs an index.html at its top", root)
	}
	sort.Slice(files, func(i, j int) bool { return files[i]["path"].(string) < files[j]["path"].(string) })
	return map[string]any{"entry": *entry, "files": files, "replaceFiles": true}, nil
}

// readBarkifactFile reads the regular file the walk saw, at most its cap. The
// opened file must be the one the walk listed: a file swapped for a symlink or
// another file between the walk and the read is refused, not followed.
func readBarkifactFile(p string, d fs.DirEntry, rel string, textType bool) ([]byte, error) {
	limit, kind := int64(barkifactBinBytes), "binary files"
	if textType {
		limit, kind = barkifactTextBytes, "text files"
	}
	tooLarge := fmt.Errorf("%s is too large: %s may hold at most %d MB", rel, kind, limit>>20)
	walked, err := d.Info()
	if err != nil {
		return nil, err
	}
	if walked.Size() > limit {
		return nil, tooLarge
	}
	f, err := os.Open(p)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !opened.Mode().IsRegular() || !os.SameFile(walked, opened) {
		return nil, fmt.Errorf("%s changed while the folder was read; publish again", rel)
	}
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, tooLarge
	}
	return data, nil
}

func barkifactTextType(contentType string) bool {
	return strings.HasPrefix(contentType, "text/") || contentType == "application/json" || contentType == "image/svg+xml"
}

// barkifactText reports whether a file goes as text: a text type whose bytes
// are UTF-8 with no NUL, which the server refuses in text.
func barkifactText(contentType string, data []byte) bool {
	return barkifactTextType(contentType) && utf8.Valid(data) && !strings.ContainsRune(string(data), 0)
}
