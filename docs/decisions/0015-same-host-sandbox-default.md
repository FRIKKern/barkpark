<!-- doc-tier: agent | canonical-for: barkifact-sandbox-default | budget: 900tok -->
# 0015 — Barkifact frames from the Studio host by default; a sandbox host is an upgrade

**Status:** Accepted 2026-12-11
**Deciders:** owner, 11 Dec 2026, via the core & add-ons plan v2 (open question 2); lead (drafting)
**Related:** [0004](0004-cloud-boundary.md) · [0012](0012-barkifact-cookie-scope.md) · [barkifact.md](../plugins/barkifact.md) · #36587

## Context

- The shell `GET /a/:id` frames one version of a page. The frame comes from `{label}.media.<host>` under a `sandbox` CSP without `allow-same-origin`. `BARKPARK_SANDBOX_HOST` sets the host (`BarkparkWeb.SandboxHost`).
- barkifact.md says to keep Barkifact off until the owner's DNS and Caddy step lands, and calls the opaque-origin frame on the Studio host development-only. `dev.exs` and `test.exs` turn it on.
- #36587 added the Caddy site, `deploy/caddy/barkifact-sandbox.caddy`, and `bp setup` cert paths. DNS for `*.media.<host>` and a wildcard certificate over DNS-01 stay with the operator. Guerrilla has no `*.media` record.
- Decision 0004 says every plugin works on the free self-host path. A self-hoster without wildcard DNS can't use Barkifact today.
- The ecosystem panel already frames admin-only pages from the Studio host with `sandbox allow-scripts`. User pages with assets are a harder case.
- Studio cookies are host-only `__Host-` with SameSite=Strict (0012).

## Decision

1. When no sandbox host is configured, Barkifact frames pages from the Studio host in an opaque origin. That is the default on every box.
2. A sandbox host, `*.media.<host>` or a separate registrable domain, is an upgrade. The Caddy block from #36587 is its path. Cloud may sell it as operational labour. `bp` and the add-ons panel show which mode a box runs.
3. Before the default ships, each of nine threats is settled: cookie access, same-origin fetches, top navigation, popups, service workers, storage, frame-token leaks through Referer or history, phishing that looks like Studio, and browser process isolation. Settled means closed by a test, or documented in barkifact.md as a reason to use the upgrade, with the upgrade named.
4. barkifact.md is rewritten to say this when the default ships.
5. A fresh box gets a viewer path without SMTP: seating an unconfirmed account keeps its password, and an operator mints a one-time login link with `bp`.

## Consequences

- Barkifact can turn on for guerrilla and every self-hosted box once the threat tests and the viewer path land.
- A default box is less isolated than one with a sandbox host. The docs tell operators with sensitive Studio data to use the upgrade.
- If a threat cannot be closed on the same host and is too serious to document, Barkifact stays off where no sandbox host exists, and the DNS step becomes one `bp` command.
