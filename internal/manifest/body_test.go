package manifest

import "testing"

// TestSendsBodyKeysOnMethod pins the rule: POST/PUT/PATCH always carry a body,
// GET/HEAD never do, and DELETE (or no method) keeps the `writes` reading.
func TestSendsBodyKeysOnMethod(t *testing.T) {
	for _, tc := range []struct {
		method string
		writes bool
		want   bool
	}{
		{"POST", false, true},
		{"post", false, true},
		{"PUT", false, true},
		{"PATCH", false, true},
		{"POST", true, true},
		{"GET", false, false},
		{"GET", true, false},
		{"HEAD", false, false},
		{"DELETE", true, true},
		{"DELETE", false, false},
		{"", true, true},
		{"", false, false},
	} {
		c := Command{Writes: tc.writes, HTTP: HTTP{Method: tc.method}}
		if got := c.SendsBody(); got != tc.want {
			t.Errorf("SendsBody(method=%q, writes=%v) = %v, want %v", tc.method, tc.writes, got, tc.want)
		}
	}
}
