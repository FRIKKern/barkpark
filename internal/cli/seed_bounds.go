package cli

import (
	"encoding/json"
	"math"
	"regexp"
	"strconv"
	"strings"
)

// maxSeedPad caps how far a string is padded to meet its `min` or `length`
// rule, so a mistyped huge bound cannot make bp seed build a giant value.
const maxSeedPad = 4096

// boundedNumber returns a seed value for a number field that meets the bounds
// Content.Validation checks: min, max, greaterThan, lessThan (strict), positive
// (0 passes) and negative (0 fails). With no bound it is n, as before. With
// bounds it walks the whole numbers in range from the low end (or down from the
// high end), so documents 1, 2, 3 get distinct values while the range allows.
// A range with no whole number in it (greaterThan 0, lessThan 1) gets its
// midpoint.
func boundedNumber(rules map[string]json.RawMessage, n int) any {
	lo, hi := math.Inf(-1), math.Inf(1)         // whole-number bounds, inclusive
	realLo, realHi := math.Inf(-1), math.Inf(1) // the bounds as written
	if v, ok := ruleNumber(rules, "min"); ok {
		lo, realLo = math.Max(lo, math.Ceil(v)), math.Max(realLo, v)
	}
	if v, ok := ruleNumber(rules, "greaterThan"); ok {
		lo, realLo = math.Max(lo, math.Floor(v)+1), math.Max(realLo, v)
	}
	if ruleTrue(rules, "positive") {
		lo, realLo = math.Max(lo, 0), math.Max(realLo, 0)
	}
	if v, ok := ruleNumber(rules, "max"); ok {
		hi, realHi = math.Min(hi, math.Floor(v)), math.Min(realHi, v)
	}
	if v, ok := ruleNumber(rules, "lessThan"); ok {
		hi, realHi = math.Min(hi, math.Ceil(v)-1), math.Min(realHi, v)
	}
	if ruleTrue(rules, "negative") {
		hi, realHi = math.Min(hi, -1), math.Min(realHi, 0)
	}
	step := float64(n - 1)
	var v float64
	switch {
	case math.IsInf(lo, -1) && math.IsInf(hi, 1):
		return n
	case lo > hi:
		return (realLo + realHi) / 2
	case math.IsInf(hi, 1):
		v = lo + step
	case math.IsInf(lo, -1):
		v = hi - step
	default:
		v = lo + math.Mod(step, hi-lo+1)
	}
	if math.Abs(v) < 1<<53 {
		return int(v)
	}
	return v
}

// boundedString fits a seed string to the field's length rules, which
// Content.Validation counts in characters: `length` exactly, else at least
// `min` and at most `max`. A short value is padded with x after its number; a
// long one keeps its head and ends in n, so values stay distinct per document.
// A value that matched the field's pattern and would stop matching once fitted
// is kept as it was: the pattern usually fixes the length already.
func boundedString(rules map[string]json.RawMessage, v string, n int) string {
	out := fitLength(rules, v, n)
	if out == v {
		return v
	}
	var pattern string
	if raw, ok := rules["pattern"]; ok && json.Unmarshal(raw, &pattern) == nil && pattern != "" {
		if re, err := regexp.Compile(pattern); err == nil && re.MatchString(v) && !re.MatchString(out) {
			return v
		}
	}
	return out
}

func fitLength(rules map[string]json.RawMessage, v string, n int) string {
	r := []rune(v)
	lo, hi := -1, -1
	if l, ok := ruleNumber(rules, "length"); ok && l == math.Trunc(l) && l >= 0 {
		lo, hi = int(l), int(l)
	} else {
		if m, ok := ruleNumber(rules, "min"); ok {
			lo = int(math.Ceil(m))
		}
		if m, ok := ruleNumber(rules, "max"); ok && m >= 0 {
			hi = int(math.Floor(m))
		}
	}
	switch {
	case hi >= 0 && len(r) > hi:
		digits := []rune(strconv.Itoa(n))
		if hi <= len(digits) {
			return string(digits[len(digits)-hi:])
		}
		return string(r[:hi-len(digits)]) + string(digits)
	case lo > len(r) && lo <= maxSeedPad:
		return v + strings.Repeat("x", lo-len(r))
	}
	return v
}

// ruleNumber reads a numeric rule; a missing, null or non-number rule is
// absent, as the server's is_number guards treat it.
func ruleNumber(rules map[string]json.RawMessage, key string) (float64, bool) {
	raw, ok := rules[key]
	if !ok {
		return 0, false
	}
	var v *float64 // a pointer, so a JSON null reads as absent rather than 0
	if json.Unmarshal(raw, &v) != nil || v == nil {
		return 0, false
	}
	return *v, true
}

func ruleTrue(rules map[string]json.RawMessage, key string) bool {
	var b bool
	return json.Unmarshal(rules[key], &b) == nil && b
}
