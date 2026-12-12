<!-- doc-tier: human | canonical-for: barkifact-sandbox | budget: 700tok -->

# Barkifact: sandbox serving

A Barkifact page is someone's HTML, CSS and JS. Barkpark never runs it on
Studio's origin.

- **The shell** `GET /a/:id` checks the viewer: the owner, any member when the
  page is shared with the workspace, or a workspace admin. It then frames one
  version of the page.
- **The frame** comes from the sandbox host `{label}.media.<host>`, under a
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

The Caddy block is ready: `deploy/caddy/barkifact-sandbox.caddy` (paste on
guerrilla) or `CaddyOpts.SandboxCertPath`/`SandboxKeyPath` (`bp setup`).
Its header lists the owner's steps:

1. DNS: `*.media.<host>` and `media.<host>` to the box, not proxied.
2. One cert for both names over DNS-01 (stock Caddy can't issue a wildcard),
   as `deploy/renew-mail-cert.sh` does, at the block's `tls` paths.
3. Validate, reload, and check that `https://media.<host>/` answers 404.

Caddy strips cookies both ways, sends GET and HEAD only, and adds a CSP
capping `sandbox` at the frame's flags. It caches nothing, so unpublishing
takes effect at once.

The opaque-origin fallback (`/a/:id/frame/:token/*path` on Studio) is for
development only. Turn it on with
`config :barkpark, :barkifact_opaque_fallback, true`, as `dev.exs` and
`test.exs` do. It refuses every `Sec-Fetch-Site: same-origin` request except
the shell's iframe, so a script tag on a Studio page can't load a page's file.

## Limits to know

- **The frame token is a bearer capability.**
  - It is not bound to a viewer and can't be revoked. A member removed from
    the workspace keeps an open link for up to one hour, the token's lifetime.
  - Unpublishing or deleting the page, or turning Barkifact off, takes effect
    at once: every request reloads the document.
  - The token is never written to the request log.
- **`connect-src` is not an exfiltration barrier.**
  - It limits `fetch`/XHR to the page's own files.
  - A script can still leak what it sees through popups or CDN URLs.
  - The page sees only its own bytes, never Studio data.
- **Errors inside the frame** are a short fixed text that Studio may frame
  (`frame-ancestors <Studio>`), so an expired link reads as a message rather
  than a blocked frame. A top-level open still gets 403 with
  `frame-ancestors 'none'`.
