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
(`--id`, `--ifRev`). Caps, checked before reading: 255 files besides
`index.html`, 16 MB text or 15 MB binary per file, 100 MB per publish.
Remote MCP callers can't use `dir`.

## Rollout

Keep Barkifact off in production workspaces until the DNS and Caddy step
for `*.media.<host>` lands; until then the shell answers 503. The Caddy
block is `deploy/caddy/barkifact-sandbox.caddy` (or `bp setup`); its header
lists the steps. Caddy strips cookies both ways, allows GET and HEAD only
and caches nothing.

The opaque-origin fallback (`/a/:id/frame/:token/*path` on Studio) is
dev-only (`:barkifact_opaque_fallback` in `dev.exs` and `test.exs`). Only
the shell's iframe may send `Sec-Fetch-Site: same-origin`.

## Same-host threats (decision 0015)

`api/test/barkpark_web/barkifact/same_host_threats_test.exs` closes cookie
access, same-origin fetches, top navigation and frame-token leaks. Its
browser test (hosted `studio-browser` job) closes popups, service workers
and storage. Two are gaps; the upgrade for both is a sandbox host, best on
a separate registrable domain:

- **Look-alike Studio.** In both modes the page draws in Studio's shell,
  under Studio's address. Forms are blocked, but a viewer may still trust
  it. Here the frame's own URL is Studio's too; a sandbox host on another
  registrable domain moves it off.
- **Process isolation.** The frame is the same site as Studio, so the
  browser may share Studio's process. `*.media.<host>` is still that site.

## Limits to know

- **The frame token is a bearer capability**: one version, one page, one
  hour, no viewer, no revoking: a removed member keeps an open link for up
  to that hour. It never enters the request log.
  Unpublishing, deleting or turning Barkifact off takes effect at once.
- **`connect-src` is not an exfiltration barrier.** A script can leak what
  it sees through popups or CDN URLs, but it sees only its own bytes.
- **Frame errors** are short fixed text Studio may frame; a top-level open
  gets 403 with `frame-ancestors 'none'`.
