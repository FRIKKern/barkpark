<!-- doc-tier: agent | canonical-for: graph-routes-owner | budget: 600tok -->
# 0021 — /v1/graph is core and is served by a core controller

**Status:** Accepted 2026-12-14
**Deciders:** owner (Barkpark 2 order, ADR-B20 core wall: every plugin removable with 0 leftovers); O2 (drafting)
**Related:** [0019](0019-tasks-as-the-agent-ledger.md) · [0020](0020-enforce-the-written-core-boundary.md) · `api/test/barkpark/plugin_removal_boot_test.exs`

## Context

- With Tasks removed, the per-plugin boot test (0020, plugin test 4) still found five Tasks routes: `GET /v1/graph`, `/v1/graph/:id`, `/v1/graph/:id/tasks`, `/v1/graph/dangling` and `/v1/graph/orphans`.
- Core mounts them by hand in `router.ex` (`scope "/v1"`, `[:api, :require_token]`). Their actions lived in `BarkparkWeb.TasksController`, which the Tasks plugin's `register_routes/1` names, so the test counted them as Tasks routes.
- The code already treats them as core. The router comment says the graph roots on any content document, not only tasks. `Barkpark.Plugins.Capabilities.core_commands/0` lists all five paths. `plugin_free_boot_test.exs` requires `GET /v1/graph` and `GET /v1/graph/:id` to answer with every plugin off. The finder, the JS SDK (`graph.ts`) and the SSR health check read them.
- `/v1/graph/:id/tasks` lists the tasks that cite a document. It reads `Barkpark.Tasks.driven_tasks/2`, the task machinery 0019 keeps in core until its seams are cut through hooks.

## Decision

1. The five /v1/graph routes are core. They stay mounted by core and keep answering with Tasks off.
2. Their actions move from `BarkparkWeb.TasksController` into a core `BarkparkWeb.GraphController`. Tasks' `register_routes/1` never names it. The move changes no paths, pipeline, auth, response bodies or errors.
3. With Tasks removed, no Tasks route answers. `@known_leftovers` in the boot test is empty, and every plugin is in `@clean`.

## Why not the alternative

Registering the routes through Tasks' `register_routes/1`, behind the kill-switch guard, would make them 404 with Tasks off. That breaks the plugin-free boot invariant, the finder's landing graph and the SSR health check, all for a feature that roots on any content document.

## Consequences

- `/v1/graph/:id/tasks` still answers with Tasks off, reading whatever task documents cite the root, as it did before this move. When 0019's hook seams land, it should read tasks through the criteria hook instead of `Barkpark.Tasks` by name.
- `GraphController` still reads `BarkparkWeb.TasksController.Params` for the depth, direction and list parsers. That is a core module by file, so it is no boundary edge.
