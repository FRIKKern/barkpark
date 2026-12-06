package pdrender

import (
	"strings"
	"testing"
)

// TestFieldImageValueMirrorsMediaFieldURL pins the terminal field-image value
// to the web render's media_field_url (compose.ex): stored asset JSON shows its
// url, a non-string value shows "No image", JSON without a url keeps the
// trimmed raw text, and a plain URL is unchanged.
func TestFieldImageValueMirrorsMediaFieldURL(t *testing.T) {
	ctx := RenderCtx{Width: 80, Theme: DarkTheme(), Profile: NoColor}

	cases := []struct {
		name    string
		value   any
		want    string
		notWant string
	}{
		{"asset JSON shows its url", `{"url":"https://x/a.jpg","assetId":"a1"}`, "🖼 https://x/a.jpg", "assetId"},
		{"padded asset JSON shows its url", "  {\"url\":\"https://x/a.jpg\"}\n", "🖼 https://x/a.jpg", "{"},
		{"map value shows No image", map[string]any{"url": "https://x/a.jpg"}, "No image", "map["},
		{"list value shows No image", []any{"https://x/a.jpg"}, "No image", "["},
		{"JSON without url keeps trimmed raw text", `  {"assetId":"a1"}  `, `🖼 {"assetId":"a1"}`, ""},
		{"JSON with empty url keeps raw text", `{"url":""}`, `🖼 {"url":""}`, ""},
		{"broken JSON keeps raw text", `{"url":`, `🖼 {"url":`, ""},
		{"plain URL is unchanged", " https://x/b.png ", "🖼 https://x/b.png", ""},
		{"empty string shows No image", "  ", "No image", "🖼"},
		{"absent value shows No image", nil, "No image", "🖼"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			b := Block{Type: "field-image", Attrs: map[string]any{"label": "Cover", "value": c.value}}
			out := strings.Join(fieldImageRenderer{}.Render(b, ctx), "\n")
			if !strings.Contains(out, c.want) {
				t.Fatalf("value %#v: want %q in output, got:\n%s", c.value, c.want, out)
			}
			if c.notWant != "" && strings.Contains(out, c.notWant) {
				t.Fatalf("value %#v: did not want %q in output, got:\n%s", c.value, c.notWant, out)
			}
		})
	}
}
