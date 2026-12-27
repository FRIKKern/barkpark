package cli

import "github.com/FRIKKern/barkpark/internal/manifest"

// needsProdConfirm is true when a write must be confirmed before it is sent.
// The commands from the manifest and the write commands bp has built in ask
// through it, so they ask on the same servers: one that is not local (isProd),
// and a local one, a tunnel for example, that is named prod or production. yes
// answers it, and so does a server that says production:false on /v1/meta.
//
// m is the manifest the command came from. A built-in has none and passes nil.
// Then the name is looked up, but only for a local address: any other address
// is enough by itself. A local server that sends no manifest has told bp no
// name, and the built-ins work there without asking, as they always have.
//
// `bp seed` does not ask on the name (seed_cmd.go), and that is deliberate.
func needsProdConfirm(g globals, ctx manifest.Context, m *manifest.Manifest, yes bool) bool {
	if yes {
		return false
	}
	if m == nil {
		m = &manifest.Manifest{}
		if !isProdServer(ctx.Server) {
			named, err := loadManifest(g, ctx)
			if err != nil {
				return false
			}
			m = named
		}
	}
	return isProd(ctx, m) && !serverDeclaredNonProd(ctx.Server)
}
