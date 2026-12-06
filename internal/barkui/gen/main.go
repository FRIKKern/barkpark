// Command gen writes internal/barkui/tokens_gen.go. Run it from internal/barkui
// (go generate ./internal/barkui does that).
package main

import (
	"fmt"
	"os"

	"github.com/FRIKKern/barkpark/internal/barkui/barkuigen"
)

func main() {
	sheet, err := os.ReadFile("../../api/priv/barkui/tokens.css")
	if err != nil {
		fail(err)
	}
	spec, err := os.ReadFile("../../design/barkui-tui.json")
	if err != nil {
		fail(err)
	}
	out, err := barkuigen.Generate(sheet, spec)
	if err != nil {
		fail(err)
	}
	if err := os.WriteFile("tokens_gen.go", out, 0o644); err != nil {
		fail(err)
	}
	fmt.Println("gen: wrote internal/barkui/tokens_gen.go")
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "gen:", err)
	os.Exit(1)
}
