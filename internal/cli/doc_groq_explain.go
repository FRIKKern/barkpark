package cli

// doc_groq_explain.go prints the answer to `bp doc groq --explain`: the
// server's plan of each top-level *[...] read (Barkpark.Groq.Explain), as the
// whole answer under -o json and -o yaml, or as one line per read on stderr
// after the result under the other outputs.

import (
	"encoding/json"
	"strings"
)

// docGroqPlan is one read of the server's explain list.
type docGroqPlan struct {
	Filter string   `json:"filter"`
	Read   string   `json:"read"`
	SQL    []string `json:"sql"`
	Memory []string `json:"memory"`
	Count  string   `json:"count"`
	Slice  string   `json:"slice"`
}

// docGroqWholeAnswer prints the whole answer, explain list and all, under
// -o json and -o yaml and reports true; under any other output it prints
// nothing and reports false.
func docGroqWholeAnswer(out *writer, body []byte) bool {
	switch out.output {
	case "json":
		out.renderRaw(body)
	case "yaml":
		var v any
		if json.Unmarshal(body, &v) != nil {
			out.outf("%s", string(body))
		} else {
			out.renderYAML(v)
		}
	default:
		return false
	}
	return true
}

// docGroqPlanLines prints one line per planned read on stderr, e.g.
// `plan: *[_type == "post" && title match "x"] read narrowed, sql _type ==
// "post", memory title match "x"`.
func docGroqPlanLines(out *writer, body []byte) {
	var env struct {
		Explain *[]docGroqPlan `json:"explain"`
	}
	if json.Unmarshal(body, &env) != nil || env.Explain == nil {
		out.errf("plan: the server sent no plan")
		return
	}
	if len(*env.Explain) == 0 {
		out.errf("plan: no top-level *[...] read")
		return
	}
	for _, p := range *env.Explain {
		parts := []string{"*[" + p.Filter + "] read " + p.Read}
		if len(p.SQL) > 0 {
			parts = append(parts, "sql "+strings.Join(p.SQL, " && "))
		}
		if len(p.Memory) > 0 {
			parts = append(parts, "memory "+strings.Join(p.Memory, " && "))
		}
		if p.Count != "" {
			parts = append(parts, "count "+p.Count)
		}
		if p.Slice != "" {
			parts = append(parts, "slice "+p.Slice)
		}
		out.errf("plan: %s", strings.Join(parts, ", "))
	}
}
