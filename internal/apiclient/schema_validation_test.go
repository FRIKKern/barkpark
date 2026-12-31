package apiclient

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestLoadSchemasValidation(t *testing.T) {
	for _, tc := range []struct {
		name, rules string
		required    bool
		pattern     string
	}{
		{"object", `{"required":true,"pattern":"^a"}`, true, "^a"},
		{"legacy object", `{"level":"warning","pattern":"^a"}`, false, "^a"},
		{"list", `[{"required":true},{"pattern":"^b"},{"max":20,"level":"warning"}]`, true, "^b"},
		{"later keys win", `[{"required":true,"pattern":"^a"},{"required":false},{"pattern":"^b"}]`, false, "^b"},
		{"levels", `[{"level":"error","required":true},{"level":"warn","required":false},
			{"level":"warning","pattern":"^x"},{"level":"info","pattern":"^y"}]`, true, ""},
		{"inverted", `[{"pattern":"^x"},{"options":{"invert":true}}]`, false, ""},
		{"inverted with required", `[{"required":true,"pattern":"^x","invert":true}]`, true, ""},
		{"mixed", `[false,null,3,["bad"],{"pattern":42},{"required":true}]`, true, ""},
		{"malformed", `"bad"`, false, ""},
		{"empty", `[]`, false, ""},
		{"null", `null`, false, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				fmt.Fprintf(w, `{"schemas":[
					{"name":"post","fields":[{"name":"title","type":"string","validation":%s}]},
					{"name":"author","fields":[{"name":"name","type":"string","validation":{"required":true}}]}
				]}`, tc.rules)
			}))
			defer srv.Close()

			got, err := New(Config{BaseURL: srv.URL}).LoadSchemas()
			if err != nil {
				t.Fatal(err)
			}
			if len(got) != 2 || got[0].Name != "post" || got[1].Name != "author" || !fieldByName(t, got[1], "name").Required {
				t.Fatalf("expected both schemas with author.name still required, got %+v", got)
			}
			f := fieldByName(t, got[0], "title")
			if f.Required != tc.required || f.Pattern != tc.pattern {
				t.Errorf("got required=%t pattern=%q, want %t and %q", f.Required, f.Pattern, tc.required, tc.pattern)
			}
		})
	}
}
