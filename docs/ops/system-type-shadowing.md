<!-- doc-tier: agent | canonical-for: system-type-shadowing | budget: 600tok -->
# Customer types may not shadow system types

Barkpark writes some document types itself: the list is
`Barkpark.Content.Writer.system_types/0` (`tag`, `task`, `listener`,
`form_submission`, `form_endpoint`, `ticket`). Customer types share their name
space, so a customer schema named `task` replaced the platform's own `task`
schema (#23079).

`POST /v1/schemas/:dataset` (and `bp schema apply` / `bp schema sync`) now
answers **422 `validation_failed`** for such a name, with `details.name` naming
the system type. `validate_only` gives the same verdict. Platform writers
(`TagRegistry`, plugin bootstrap, workspace provisioning) are unaffected.

## Existing workspaces

Nothing stored changes. A shadowing row a workspace already holds keeps
serving reads, and its documents keep reading and writing. Only re-applying it
is refused. To move off it:

1. Apply the type under a name of your own, e.g. `acme_ticket`.
2. Move the documents: one `POST /v1/data/mutate` batch per page that
   `create`s each document under the new `_type` and `delete`s the old one.
3. Delete the old schema: `bp schema delete ticket`
   (`--force` only if documents are left on purpose).
4. Rename the local schema file so `bp schema sync` stops sending the old name.
