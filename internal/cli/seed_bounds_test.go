package cli

import (
	"encoding/json"
	"regexp"
	"testing"
	"unicode/utf8"
)

// boundRules builds a validation map from a JSON object literal.
func boundRules(t *testing.T, js string) map[string]json.RawMessage {
	t.Helper()
	var m map[string]json.RawMessage
	if err := json.Unmarshal([]byte(js), &m); err != nil {
		t.Fatalf("bad rules %s: %v", js, err)
	}
	return m
}

// numberBreaks mirrors Content.Validation's number checks: min/max inclusive,
// greaterThan/lessThan strict, positive lets 0 pass, negative refuses 0.
func numberBreaks(rules map[string]json.RawMessage, v float64) string {
	if b, ok := ruleNumber(rules, "min"); ok && v < b {
		return "min"
	}
	if b, ok := ruleNumber(rules, "max"); ok && v > b {
		return "max"
	}
	if b, ok := ruleNumber(rules, "greaterThan"); ok && v <= b {
		return "greaterThan"
	}
	if b, ok := ruleNumber(rules, "lessThan"); ok && v >= b {
		return "lessThan"
	}
	if ruleTrue(rules, "positive") && v < 0 {
		return "positive"
	}
	if ruleTrue(rules, "negative") && v >= 0 {
		return "negative"
	}
	return ""
}

// stringBreaks mirrors the string checks, which count characters.
func stringBreaks(rules map[string]json.RawMessage, v string) string {
	l := float64(utf8.RuneCountInString(v))
	if b, ok := ruleNumber(rules, "min"); ok && l < b {
		return "min"
	}
	if b, ok := ruleNumber(rules, "max"); ok && l > b {
		return "max"
	}
	if b, ok := ruleNumber(rules, "length"); ok && l != b {
		return "length"
	}
	return ""
}

func toFloat(t *testing.T, v any) float64 {
	t.Helper()
	switch x := v.(type) {
	case int:
		return float64(x)
	case float64:
		return x
	}
	t.Fatalf("number value %v is a %T", v, v)
	return 0
}

// bp seed ignored every bound but pattern: a number was n and a string
// "Name n", so a field with min 1000 or length 13 seeded documents that break
// their own rules and the desk would not save.
func TestFakeValueMeetsNumberBounds(t *testing.T) {
	for _, tc := range []struct {
		js       string
		distinct int // how many of n=1..3 the range has room for
	}{
		{`{"min": 1000}`, 3},
		{`{"greaterThan": 5, "lessThan": 10}`, 3},
		{`{"negative": true}`, 3},
		{`{"max": -50}`, 3},
		{`{"min": 2, "max": 3}`, 2},
		{`{"positive": true, "max": 0.5}`, 1},
	} {
		rules := boundRules(t, tc.js)
		f := seedField{Name: "count", Type: "number", Validation: rules}
		seen := map[float64]bool{}
		for n := 1; n <= 3; n++ {
			v := toFloat(t, fakeValue(f, n))
			if rule := numberBreaks(rules, v); rule != "" {
				t.Errorf("%s n=%d: %v breaks %s", tc.js, n, v, rule)
			}
			seen[v] = true
		}
		if len(seen) != tc.distinct {
			t.Errorf("%s: %d distinct values for n=1..3, want %d", tc.js, len(seen), tc.distinct)
		}
	}
}

// A range holding no whole number gets a value inside it.
func TestFakeValueNumberRangeWithNoWholeNumber(t *testing.T) {
	rules := boundRules(t, `{"greaterThan": 0, "lessThan": 1}`)
	v := toFloat(t, fakeValue(seedField{Name: "ratio", Type: "number", Validation: rules}, 1))
	if rule := numberBreaks(rules, v); rule != "" {
		t.Errorf("%v breaks %s", v, rule)
	}
}

func TestFakeValueNumberWithoutBoundsIsN(t *testing.T) {
	f := seedField{Name: "rank", Type: "number", Validation: boundRules(t, `{"required": true, "min": null}`)}
	if v := fakeValue(f, 7); v != 7 {
		t.Errorf("fakeValue = %v, want 7", v)
	}
}

func TestFakeValueMeetsStringLengthRules(t *testing.T) {
	for _, tc := range []struct{ typ, js string }{
		{"string", `{"max": 4}`},
		{"string", `{"min": 20}`},
		{"string", `{"length": 13}`},
		{"string", `{"max": 1}`},
		{"text", `{"max": 20}`},
	} {
		rules := boundRules(t, tc.js)
		f := seedField{Name: "isbn code", Type: tc.typ, Validation: rules}
		seen := map[string]bool{}
		for n := 1; n <= 3; n++ {
			v, ok := fakeValue(f, n).(string)
			if !ok {
				t.Fatalf("%s %s: value is not a string", tc.typ, tc.js)
			}
			if rule := stringBreaks(rules, v); rule != "" {
				t.Errorf("%s %s n=%d: %q breaks %s", tc.typ, tc.js, n, v, rule)
			}
			seen[v] = true
		}
		if len(seen) != 3 {
			t.Errorf("%s %s: values not distinct for n=1..3: %v", tc.typ, tc.js, seen)
		}
	}
}

// A patterned value that the length fit would break keeps its pattern.
func TestFakeValueKeepsPatternOverLength(t *testing.T) {
	rules := boundRules(t, `{"pattern": "^\\d{13}$", "max": 10}`)
	v := fakeValue(seedField{Name: "isbn", Type: "string", Validation: rules}, 2).(string)
	if !regexp.MustCompile(`^\d{13}$`).MatchString(v) {
		t.Errorf("fakeValue = %q, want the 13-digit patterned value", v)
	}
}
