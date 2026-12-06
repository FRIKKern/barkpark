// Package barkuigen writes internal/barkui/tokens_gen.go from the two files the
// terminal kits share: the BarkUI sheet (api/priv/barkui/tokens.css, emitted
// from design/tokens.json) and the terminal spec (design/barkui-tui.json).
//
// It reads the sheet the way the TypeScript kit's generator does: every
// `--bark-<surface>-<role>: light-dark(hsl(...), hsl(...));` line under a
// `[data-skin="<name>"]` rule, each hsl() turned into #rrggbb with the same
// arithmetic and rounding, so the two kits hold the same hex for every skin,
// surface and role.
package barkuigen

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"go/format"
	"math"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// Surfaces are the sheet's four surfaces, in its order.
var Surfaces = []string{"base", "raised", "sunken", "inverse"}

// Corners are the knit corner styles, in the spec's order of preference.
var Corners = []string{"soft", "stitch", "round", "square"}

var (
	skinLine = regexp.MustCompile(`^(?::root,\s*)?\[data-skin="([\w-]+)"\]`)
	propLine = regexp.MustCompile(`^\s*--bark-(base|raised|sunken|inverse)-([\w-]+):\s*light-dark\((hsl\([^)]*\)),\s*(hsl\([^)]*\))\);`)
	hslForm  = regexp.MustCompile(`^hsl\(\s*([\d.]+)\s+([\d.]+)%\s+([\d.]+)%(?:\s*/\s*([\d.]+))?\s*\)$`)
)

// Pair is one colour in light and dark, with the alpha the sheet gives it (1 when none).
type Pair struct {
	Light, Dark string
	Alpha       float64
}

// Row is a knit row: lead, a run repeated to the width, tail.
type Row [3]string

// Shape is one corner style's silhouette.
type Shape struct {
	Top    Row       `json:"top"`
	Side   [2]string `json:"side"`
	Bottom Row       `json:"bottom"`
}

// Spec is design/barkui-tui.json.
type Spec struct {
	DefaultSkin   string            `json:"defaultSkin"`
	DefaultCorner string            `json:"defaultCorner"`
	Tongue        string            `json:"tongue"`
	Roles         map[string]string `json:"roles"`
	Footer        struct {
		Key       string `json:"key"`
		KeyBold   bool   `json:"keyBold"`
		Words     string `json:"words"`
		Separator string `json:"separator"`
	} `json:"footer"`
	Knit struct {
		Edged  map[string]Shape `json:"edged"`
		Filled map[string]Shape `json:"filled"`
	} `json:"knit"`
}

// HSLToHex turns an hsl() colour into #rrggbb and its alpha, with the TypeScript
// kit's formula: Math.round(c * 255) per channel.
func HSLToHex(text string) (string, float64, error) {
	m := hslForm.FindStringSubmatch(strings.TrimSpace(text))
	if m == nil {
		return "", 0, fmt.Errorf("not an hsl colour: %s", text)
	}
	num := func(s string) float64 { v, _ := strconv.ParseFloat(s, 64); return v }
	h, s, l := num(m[1])/360, num(m[2])/100, num(m[3])/100
	a := 1.0
	if m[4] != "" {
		a = num(m[4])
	}
	f := func(n float64) string {
		k := math.Mod(n+h*12, 12)
		c := l - s*math.Min(l, 1-l)*math.Max(-1, math.Min(math.Min(k-3, 9-k), 1))
		return fmt.Sprintf("%02x", int(math.Floor(c*255+0.5)))
	}
	return "#" + f(0) + f(8) + f(4), a, nil
}

// ReadSheet reads every skin's colours: skin -> surface -> role -> Pair, and the
// skin names in the sheet's order (the default skin first).
func ReadSheet(sheet []byte) (map[string]map[string]map[string]Pair, []string, error) {
	skins := map[string]map[string]map[string]Pair{}
	var order []string
	current := ""
	sc := bufio.NewScanner(bytes.NewReader(sheet))
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	for sc.Scan() {
		line := sc.Text()
		if m := skinLine.FindStringSubmatch(line); m != nil {
			current = m[1]
			if _, seen := skins[current]; !seen {
				skins[current] = map[string]map[string]Pair{}
				order = append(order, current)
			}
			continue
		}
		if strings.HasPrefix(line, "}") {
			current = ""
			continue
		}
		m := propLine.FindStringSubmatch(line)
		if m == nil || current == "" {
			continue
		}
		light, la, err := HSLToHex(m[3])
		if err != nil {
			return nil, nil, fmt.Errorf("%s %s-%s light: %w", current, m[1], m[2], err)
		}
		dark, _, err := HSLToHex(m[4])
		if err != nil {
			return nil, nil, fmt.Errorf("%s %s-%s dark: %w", current, m[1], m[2], err)
		}
		if skins[current][m[1]] == nil {
			skins[current][m[1]] = map[string]Pair{}
		}
		skins[current][m[1]][m[2]] = Pair{Light: light, Dark: dark, Alpha: la}
	}
	if err := sc.Err(); err != nil {
		return nil, nil, err
	}
	if len(order) == 0 {
		return nil, nil, fmt.Errorf("the sheet holds no [data-skin] rule")
	}
	for _, name := range order {
		for _, s := range Surfaces {
			if len(skins[name][s]) == 0 {
				return nil, nil, fmt.Errorf("skin %s has no %s surface", name, s)
			}
		}
	}
	return skins, order, nil
}

// ReadSpec reads design/barkui-tui.json and checks it against the sheet: every
// role names a token the base surface holds, and every corner has both shapes.
func ReadSpec(raw []byte, skins map[string]map[string]map[string]Pair) (Spec, error) {
	var spec Spec
	if err := json.Unmarshal(raw, &spec); err != nil {
		return spec, err
	}
	base, ok := skins[spec.DefaultSkin]
	if !ok {
		return spec, fmt.Errorf("defaultSkin %q is not in the sheet", spec.DefaultSkin)
	}
	for role, token := range spec.Roles {
		if _, ok := base["base"][token]; !ok {
			return spec, fmt.Errorf("role %s names %q, which the sheet does not hold", role, token)
		}
	}
	for _, k := range []string{spec.Footer.Key, spec.Footer.Words} {
		if _, ok := spec.Roles[k]; !ok {
			return spec, fmt.Errorf("footer names role %q, which roles does not hold", k)
		}
	}
	for _, c := range Corners {
		if _, ok := spec.Knit.Edged[c]; !ok {
			return spec, fmt.Errorf("knit.edged has no %s corner", c)
		}
		if _, ok := spec.Knit.Filled[c]; !ok {
			return spec, fmt.Errorf("knit.filled has no %s corner", c)
		}
	}
	if _, ok := spec.Knit.Edged[spec.DefaultCorner]; !ok {
		return spec, fmt.Errorf("defaultCorner %q is no corner", spec.DefaultCorner)
	}
	if !regexp.MustCompile(`^#[0-9a-f]{6}$`).MatchString(spec.Tongue) {
		return spec, fmt.Errorf("tongue %q is not #rrggbb", spec.Tongue)
	}
	return spec, nil
}

// Generate returns tokens_gen.go for the sheet and the spec.
func Generate(sheet, specJSON []byte) ([]byte, error) {
	skins, order, err := ReadSheet(sheet)
	if err != nil {
		return nil, err
	}
	spec, err := ReadSpec(specJSON, skins)
	if err != nil {
		return nil, err
	}
	var b strings.Builder
	w := func(format string, a ...any) { fmt.Fprintf(&b, format, a...) }
	w("// Code generated by internal/barkui/gen from api/priv/barkui/tokens.css and design/barkui-tui.json. DO NOT EDIT.\n")
	w("// Regenerate: go generate ./internal/barkui\n\n")
	w("package barkui\n\n")
	w("// DefaultSkin is the skin a screen draws when it names none.\n")
	w("const DefaultSkin = %q\n\n", spec.DefaultSkin)
	w("// DefaultCorner is the knit corner a box takes when it names none.\n")
	w("const DefaultCorner Corner = %q\n\n", spec.DefaultCorner)
	w("// Tongue is the dog mark's tongue, the one colour outside data and state.\n")
	w("const Tongue = %q\n\n", spec.Tongue)
	w("// SkinNames lists every skin in the sheet's order, the default first.\n")
	w("var SkinNames = []string{")
	for i, n := range order {
		if i > 0 {
			w(", ")
		}
		w("%q", n)
	}
	w("}\n\n")
	w("// skins: skin -> surface -> token -> colour.\n")
	w("var skins = map[string]map[string]map[string]pair{\n")
	for _, n := range order {
		w("\t%q: {\n", n)
		for _, s := range Surfaces {
			w("\t\t%q: {\n", s)
			roles := make([]string, 0, len(skins[n][s]))
			for r := range skins[n][s] {
				roles = append(roles, r)
			}
			sort.Strings(roles)
			for _, r := range roles {
				p := skins[n][s][r]
				if p.Alpha < 1 {
					w("\t\t\t%q: {%q, %q, %s},\n", r, p.Light, p.Dark, strconv.FormatFloat(p.Alpha, 'f', -1, 64))
				} else {
					w("\t\t\t%q: {%q, %q, 1},\n", r, p.Light, p.Dark)
				}
			}
			w("\t\t},\n")
		}
		w("\t},\n")
	}
	w("}\n\n")
	w("// roles: a terminal screen's role -> the sheet token it paints with.\n")
	w("var roles = map[Role]string{\n")
	keys := make([]string, 0, len(spec.Roles))
	for k := range spec.Roles {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		w("\t%q: %q,\n", k, spec.Roles[k])
	}
	w("}\n\n")
	w("// footerRule: the key's role and weight, the words' role, the separator.\n")
	w("var footerRule = footerSpec{Key: %q, KeyBold: %t, Words: %q, Separator: %q}\n\n", spec.Footer.Key, spec.Footer.KeyBold, spec.Footer.Words, spec.Footer.Separator)
	shapes := func(name string, m map[string]Shape) {
		w("var %s = map[Corner]shape{\n", name)
		for _, c := range Corners {
			s := m[c]
			w("\t%q: {Top: row{%q, %q, %q}, Side: [2]string{%q, %q}, Bottom: row{%q, %q, %q}},\n",
				c, s.Top[0], s.Top[1], s.Top[2], s.Side[0], s.Side[1], s.Bottom[0], s.Bottom[1], s.Bottom[2])
		}
		w("}\n\n")
	}
	w("// The knit silhouettes, per corner (design/barkui-tui.json knit).\n")
	shapes("edgedShapes", spec.Knit.Edged)
	shapes("filledShapes", spec.Knit.Filled)
	return format.Source([]byte(b.String()))
}
