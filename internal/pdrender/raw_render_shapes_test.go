package pdrender

// The Go leg of the RAW RENDER SHAPES lock (#28351).
//
// BlockOps.normalize_render_shapes/1 (api/lib/barkpark/content/papers/block_ops.ex)
// rewrites a set of stored block shapes, and its doc says what each reader does
// with every one of them BEFORE the rewrite. Four readers check those sentences
// against ONE fixture file, api/priv/portable_doc/spec/raw-render-shapes.json:
//
//	Elixir  Render.render_blocks/1   api/test/barkpark/portable_doc/render/raw_render_shapes_test.exs
//	React   renderPortableDocument   js/packages/react/tests/raw-render-shapes.parity.test.ts
//	Go      RenderDoc                tested HERE
//	mobile  renderBlockNative        apps/mobile/__tests__/rawRenderShapes.test.tsx
//
// The match is case-insensitive in every leg: this reader uppercases table heads.

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

type rawRenderShapeCase struct {
	Name      string            `json:"name"`
	Check     string            `json:"check"`
	Sentinel  string            `json:"sentinel"`
	Raw       map[string]string `json:"raw"`
	Blocks    json.RawMessage   `json:"blocks"`
	Canonical json.RawMessage   `json:"canonical"`
}

func loadRawRenderShapes(t *testing.T) []rawRenderShapeCase {
	t.Helper()
	path := filepath.Join("..", "..", "api", "priv", "portable_doc", "spec", "raw-render-shapes.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read shared fixture %s: %v", path, err)
	}
	var fixture struct {
		Cases []rawRenderShapeCase `json:"cases"`
	}
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatalf("decode shared fixture: %v", err)
	}
	if len(fixture.Cases) < 51 {
		t.Fatalf("shared fixture shrank to %d cases; expected >= 51", len(fixture.Cases))
	}
	return fixture.Cases
}

// rawRenderShapeOutcome is what this reader does with a case, measured by its
// check (the fixture's contract defines each outcome).
func rawRenderShapeOutcome(t *testing.T, c rawRenderShapeCase, blocks json.RawMessage) (outcome string) {
	t.Helper()
	decoded, err := Decode(blocks)
	if err != nil {
		t.Fatalf("decode blocks: %v", err)
	}
	if c.Check == "items" {
		defer func() {
			if recover() != nil {
				outcome = "crash"
			}
		}()
	}
	out := ansi.Strip(DefaultRegistry(DarkTheme()).RenderDoc(decoded, RenderCtx{Width: 80}))
	shows := strings.Contains(strings.ToLower(out), strings.ToLower(c.Sentinel))
	switch c.Check {
	case "head":
		// Only a table head is uppercased by this reader.
		switch {
		case strings.Contains(out, strings.ToUpper(c.Sentinel)):
			return "head"
		case shows:
			return "body"
		}
		return "missing"
	case "items":
		var fixture []struct {
			Items []any `json:"items"`
		}
		if err := json.Unmarshal(c.Blocks, &fixture); err != nil || len(fixture) != 1 {
			t.Fatalf("%s: an items case holds one list block", c.Name)
		}
		drawn := 0
		for _, line := range strings.Split(out, "\n") {
			if strings.HasPrefix(strings.TrimSpace(line), "•") {
				drawn++
			}
		}
		switch stored := len(fixture[0].Items); drawn {
		case stored:
			return "kept"
		case stored - 1:
			return "dropped"
		}
		return itoa(drawn) + " items"
	}
	if shows {
		return "shows"
	}
	return "missing"
}

func TestRawRenderShapesMatchTheFixture(t *testing.T) {
	seen := map[string]bool{}
	checks := map[string]bool{}
	canonicalWant := map[string]string{"": "shows", "head": "head", "items": "kept"}
	for _, c := range loadRawRenderShapes(t) {
		want := c.Raw["go"]
		checks[c.Check] = true
		if c.Check == "" {
			seen[want] = true
		}
		if got := rawRenderShapeOutcome(t, c, c.Blocks); got != want {
			t.Errorf("%s: raw shape %s in Go, fixture says %s", c.Name, got, want)
		}
		if got := rawRenderShapeOutcome(t, c, c.Canonical); got != canonicalWant[c.Check] {
			t.Errorf("%s: canonical shape %s in Go, want %s", c.Name, got, canonicalWant[c.Check])
		}
	}
	// No skip-pass: this leg must check both kinds of text sentence, and the
	// head and item checks must each have a case.
	if !seen["shows"] || !seen["missing"] || len(seen) != 2 {
		t.Fatalf("fixture go text outcomes = %v; want exactly shows and missing", seen)
	}
	if !checks["head"] || !checks["items"] {
		t.Fatalf("fixture checks = %v; want head and items cases", checks)
	}
}
