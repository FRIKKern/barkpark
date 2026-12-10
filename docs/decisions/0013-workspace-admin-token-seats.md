<!-- doc-tier: agent | canonical-for: workspace-admin-token-seats | budget: 450tok -->
# 0013 — Workspace admin token seats

CI needs to manage schemas and disposable datasets in one workspace.
The instance `admin` permission also opens instance operations.

A stepped-up account session can mint an owned PAT with `seat: "admin"`
for a workspace the account administers. The PAT carries `read` and
`write`, one admin seat, and an explicit expiry within 90 days. The token cannot
change the roster, issue credentials, create another workspace, run document
actions with potential external side effects, or read instance request stats.
Rotation preserves the seat and its scope. The mint is audited in the
workspace.

Workspace admin checks for owned tokens without the global `admin`
permission recheck the owner's current role. Demotion or removal takes
effect on the next request. Tokens carrying the global `admin` permission
keep their existing seat checks.
