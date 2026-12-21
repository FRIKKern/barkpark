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
is refused. To move off it without losing published state or breaking
references:

1. Apply the type under a name of your own, e.g. `acme_ticket`.
2. Copy the documents under the new `_type` via
   `POST /v1/data/mutate/:dataset` (or the workspace-scoped route
   `POST /w/:workspace/p/:project/v1/data/mutate/:dataset`):
   - `create` each copy as a draft under the new `_type` (using a new `_id`),
     and publish every copy whose source document was published so live
     published content does not disappear.
   - Update any incoming references on other documents to point to the new
     document IDs before deleting originals (active incoming references block
     deletion).
3. Verify the copied documents (published state, counts, and references) before
   deleting the originals via `POST /v1/data/mutate/:dataset` (or the
   workspace-scoped mutate route).
4. Delete the old schema: `bp schema delete ticket`
   (`--force` only if documents are left on purpose).
5. Rename the local schema file so `bp schema sync` stops sending the old name.
