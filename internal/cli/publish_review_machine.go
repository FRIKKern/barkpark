package cli

// publish_review_machine.go prints a publish review (publish_review.go) as json
// or yaml, for a program or a file. A person reads these too, so they show what
// the text view shows: every digit of a number as the server wrote it, and an
// escape for every character that would not be seen.

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"
	"unicode/utf16"

	"github.com/FRIKKern/barkpark/internal/docdiff"
)

func renderReview(out *writer, raw []byte, as string) error {
	v, err := docdiff.Decode(raw)
	if err != nil {
		return err
	}
	if as == "yaml" {
		out.renderYAML(quoteHidden(v))
		return nil
	}
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return err
	}
	fmt.Fprintln(out.stdout, escapeHidden(strings.TrimSuffix(b.String(), "\n")))
	return nil
}

// escapeHidden writes each hidden character in JSON text as its JSON escape. In
// JSON text such a character can only stand inside a string, so the value that
// is read back is the same.
func escapeHidden(s string) string {
	var out strings.Builder
	for _, r := range s {
		switch {
		case docdiff.Visible(string(r)) == string(r):
			out.WriteRune(r)
		case r > 0xffff:
			hi, lo := utf16.EncodeRune(r)
			fmt.Fprintf(&out, "\\u%04x\\u%04x", hi, lo)
		default:
			fmt.Fprintf(&out, "\\u%04x", r)
		}
	}
	return out.String()
}

// quotedYAML is a scalar that is quoted and escaped already.
type quotedYAML string

// quoteHidden quotes the texts that hold a hidden character: only a quoted YAML
// text can hold an escape.
func quoteHidden(v any) any {
	switch t := v.(type) {
	case map[string]any:
		for k, x := range t {
			t[k] = quoteHidden(x)
		}
	case []any:
		for i, x := range t {
			t[i] = quoteHidden(x)
		}
	case string:
		if docdiff.Visible(t) != t {
			return quotedYAML(escapeHidden(jsonQuote(t)))
		}
	}
	return v
}
