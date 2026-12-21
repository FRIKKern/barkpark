package manifest

import "strings"

// SendsBody reports whether bp assembles a request body for c. It is keyed on
// the HTTP METHOD, not on c.Writes (task-50676048afc6a313, #25043).
//
// `writes` means "has side effects": it drives the prod write-guard, the MCP
// ReadOnlyHint/DestructiveHint and the receipts. Whether the request carries a
// body is a different question, and the method answers it. Keying the body on
// `writes` forced every read-only POST — `bulldocs.render` takes a doc and
// stores nothing — to declare `writes: true` just to get its payload on the
// wire, which then made a non-TTY `bp bulldocs render` against prod demand
// --yes and told every MCP client the tool was destructive.
//
// POST, PUT and PATCH carry a body; GET and HEAD never do. Every other method —
// DELETE above all, and an EMPTY method on a hand-built Command — keeps the old
// `writes` reading, so a read-only DELETE (barkifact.delete only asks a human to
// confirm) still goes out bodiless, exactly as before.
func (c Command) SendsBody() bool {
	switch strings.ToUpper(strings.TrimSpace(c.HTTP.Method)) {
	case "POST", "PUT", "PATCH":
		return true
	case "GET", "HEAD":
		return false
	default:
		return c.Writes
	}
}
