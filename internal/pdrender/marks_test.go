package pdrender

import "testing"

// TestEveryMarkHasADrawArm: every mark in the generated table (marks_gen.go,
// emitted from the block spec) has an entry in markArms, and markArms draws no
// mark the spec does not name. A mark added to the spec and not drawn here, or
// an arm removed, reds this test by the mark's name.
func TestEveryMarkHasADrawArm(t *testing.T) {
	if len(genMarkNames) == 0 {
		t.Fatal("the generated mark table is empty")
	}
	for _, name := range genMarkNames {
		if _, ok := markArms[name]; !ok {
			t.Errorf("mark %q is in the spec (marks_gen.go) but has no draw arm in markArms (inline.go)", name)
		}
	}
	for name := range markArms {
		if _, ok := genMarkKind[name]; !ok {
			t.Errorf("markArms draws %q, which is not a mark in the spec (marks_gen.go)", name)
		}
	}
	for spelling, target := range genMarkAliases {
		if canonicalMark(spelling) != target {
			t.Errorf("alias %q resolves to %q, want %q", spelling, canonicalMark(spelling), target)
		}
	}
}
