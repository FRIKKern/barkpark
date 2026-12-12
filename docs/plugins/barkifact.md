<!-- doc-tier: human | canonical-for: barkifact-sandbox | budget: 700tok -->

# Barkifact: sandbox serving

Barkifact serves user HTML, CSS and JS off Studio's origin.

- **Shell** `GET /a/:id` frames one version for the owner, workspace admins,
  or workspace members if the page is shared with them.
- **Frame** uses the sandbox host `{label}.media.<host>`, under a
  `sandbox` CSP without `allow-same-origin`.

Code: `api/priv/plugins/barkifact/lib/{shell,frame}.ex`.

## Publish a folder

`bp barkifact publish --dir ./site` sends `index.html` as the page and every
other file with its type and size. It skips hidden entries, refuses symlinks
and types the frame won't serve, and replaces the files on an update
(`--id`, `--ifRev`). It checks the server's caps before reading a file: 255
files besides `index.html`, 16 MB of text or 15 MB of binary per file, and
100 MB per publish. Remote MCP callers can't use `dir`.

## Rollout

Keep Barkifact off in production workspaces until the owner's DNS and Caddy
step for `*.media.<host>` lands. Without a sandbox host, the shell answers 503
«Barkifact pages need the sandbox host».

The Caddy block is `deploy/caddy/barkifact-sandbox.caddy` (paste on guerrilla).
With `bp setup`, use `CaddyOpts.SandboxCertPath`/`SandboxKeyPath`. The block’s
header lists the rollout steps.

1. DNS: `*.media.<host>` and `media.<host>` to the box, not proxied.
2. One cert for both names over DNS-01 (stock Caddy can't issue a wildcard),
   as in `deploy/renew-mail-cert.sh`. Use the block's `tls` paths.
3. Validate, reload, and check that `https://media.<host>/` answers 404.

Caddy strips cookies both ways, allows only GET and HEAD, and caps CSP
`sandbox` at the frame's flags. No cache delays unpublishing.

Dev-only opaque-origin fallback on Studio (`/a/:id/frame/:token/*path`):
`config :barkpark, :barkifact_opaque_fallback, true`, as `dev.exs` and
`test.exs` do. Only the shell's iframe can use `Sec-Fetch-Site: same-origin`,
so Studio script tags can't load page files.

## Limits to know

- **The frame token is a bearer capability.**
  It belongs to no viewer and cannot be revoked. Removed workspace members
  keep open links until expiry (up to one hour). Each request reloads the
  document, so unpublishing or deleting the page or disabling Barkifact
  takes effect immediately. The request log omits the token.
- **`connect-src` is not an exfiltration barrier.**
  - It limits `fetch`/XHR to the page's own files.
  - A script can still leak what it sees through popups or CDN URLs.
  - The page sees only its own bytes, never Studio data.
- **Frame errors** show short, fixed text Studio can frame
  (`frame-ancestors <Studio>`), including for expired links. Opening the
  frame directly returns 403 with `frame-ancestors 'none'`.
