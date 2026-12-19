package pdrender

// The Go leg of the RAW RENDER SHAPES lock (#28351).
//
// BlockOps.normalize_render_shapes/1 (api/lib/barkpark/content/papers/block_ops.ex)
// rewrites a set of stored block shapes, and its doc says what each reader does
// with every one of them BEFORE the rewrite. Four readers check those sentences
// against ONE fixture file, api/test/support/fixtures/raw-render-shapes.json:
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
	Sentinel  string            `json:"sentinel"`
	Raw       map[string]string `json:"raw"`
	Blocks    json.RawMessage   `json:"blocks"`
	Canonical json.RawMessage   `json:"canonical"`
}

func loadRawRenderShapes(t *testing.T) []rawRenderShapeCase {
	t.Helper()
	path := filepath.Join("..", "..", "api", "test", "support", "fixtures", "raw-render-shapes.json")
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
	if len(fixture.Cases) < 40 {
		t.Fatalf("shared fixture shrank to %d cases; expected >= 40", len(fixture.Cases))
	}
	return fixture.Cases
}

func rawRenderShapeOutcome(t *testing.T, blocks json.RawMessage, sentinel string) string {
	t.Helper()
	decoded, err := Decode(blocks)
	if err != nil {
		t.Fatalf("decode blocks: %v", err)
	}
	out := ansi.Strip(DefaultRegistry(DarkTheme()).RenderDoc(decoded, RenderCtx{Width: 80}))
	if strings.Contains(strings.ToLower(out), strings.ToLower(sentinel)) {
		return "shows"
	}
	return "missing"
}

func TestRawRenderShapesMatchTheFixture(t *testing.T) {
	seen := map[string]bool{}
	for _, c := range loadRawRenderShapes(t) {
		want := c.Raw["go"]
		seen[want] = true
		if got := rawRenderShapeOutcome(t, c.Blocks, c.Sentinel); got != want {
			t.Errorf("%s: raw shape %s in Go, fixture says %s", c.Name, got, want)
		}
		if got := rawRenderShapeOutcome(t, c.Canonical, c.Sentinel); got != "shows" {
			t.Errorf("%s: canonical shape %s in Go, want shows", c.Name, got)
		}
	}
	// No skip-pass: this leg must check both kinds of sentence.
	if !seen["shows"] || !seen["missing"] || len(seen) != 2 {
		t.Fatalf("fixture go outcomes = %v; want exactly shows and missing", seen)
	}
}
