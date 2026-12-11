<!-- doc-tier: human | canonical-for: barkifact-sandbox | budget: 700tok -->

# Barkifact: sandbox serving

A Barkifact page is someone's HTML, CSS and JS. Barkpark never runs it on
Studio's origin.

- **The shell** `GET /a/:id` checks the viewer (owner, any member for a
  workspace page, or an admin) and frames one version of the page.
- **The frame** comes from the sandbox host `{label}.media.<host>`, under a
  `sandbox` CSP without `allow-same-origin`.

Code: `api/priv/plugins/barkifact/lib/{shell,frame}.ex`.

## Rollout

Keep Barkifact off in production workspaces until the DNS and Caddy step
for `*.media.<host>` lands; until then the shell answers 503. The Caddy
block is `deploy/caddy/barkifact-sandbox.caddy` (or `bp setup`); its header
lists the steps: DNS for `*.media.<host>` and `media.<host>`, one DNS-01
cert for both, reload, then `https://media.<host>/` answers 404. Caddy
strips cookies both ways, allows GET and HEAD only and caches nothing.

The opaque-origin fallback (`/a/:id/frame/:token/*path` on Studio) is
dev-only for now (`:barkifact_opaque_fallback`, set in `dev.exs` and
`test.exs`). It refuses every `Sec-Fetch-Site: same-origin` request but the
shell's iframe, so a Studio page can't load a page's file.

## Same-host threats (decision 0015)

`api/test/barkpark_web/barkifact/same_host_threats_test.exs` closes cookie
access, same-origin fetches, top navigation and frame-token leaks. Its
browser test (hosted `studio-browser` job) closes popups, service workers
and storage. Two are gaps; the upgrade for both is a sandbox host, best on
a separate registrable domain:

- **Look-alike Studio.** In both modes the page draws in Studio's shell,
  under Studio's address. The title bar stays and forms are blocked, but a
  viewer may still trust it. Here the frame's own URL is Studio's too; a
  sandbox host on another registrable domain moves it off.
- **Process isolation.** The frame is the same site as Studio, so the
  browser may share Studio's process. `Origin-Agent-Cluster` asks, not
  guarantees. A `*.media.<host>` sandbox is still the same site.

## Limits to know

- **The frame token is a bearer capability**, for one version of one page
  for one hour. It is not bound to a viewer and can't be revoked: a removed
  member keeps an open link for up to that hour. It never enters the
  request log. Unpublishing, deleting or turning Barkifact off takes effect
  at once.
- **`connect-src` is not an exfiltration barrier.** A script can leak what
  it sees through popups or CDN URLs, but it sees only its own bytes.
- **Errors inside the frame** are a short fixed text Studio may frame; a
  top-level open gets 403 with `frame-ancestors 'none'`.
