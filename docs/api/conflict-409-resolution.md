<!-- doc-tier: agent | canonical-for: v1-409-conflict-resolution | budget: 250tok -->
# Resolving a v1 409

Read the discriminator before retrying. Codes: [error-codes.md](error-codes.md); this file owns what each hands back.

- `export_already_running` — one workspace export runs at a time on a node; `reason`: `workspace_export_in_flight` (the caller's workspace) or `export_capacity_reached` (another holds the slot); `Retry-After` says when to come back.
- `ambiguous_dataset` — task GET/verbs: the id is in >1 dataset here and the caller named none; `details.datasets` names them, `?dataset=` picks.
- `dataset_twin` — task birth into a dataset whose id already exists in a sibling; `content.dataset_twin_intended: true` states the intent.
- `document_referenced` — `delete` of a doc others `_ref` (`details.referrers`); repoint them or send `"force": true` (audited).
- `session_conflict` — a session draft and its published row cannot be combined; the draft is kept. Follow `hint`.
