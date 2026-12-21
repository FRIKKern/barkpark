defmodule Barkpark.Content.Papers.BlockOps do
  @moduledoc """
  Papers — the block-ops / write path, extracted from `Barkpark.Content.Papers`
  (Modularity decomposition: `papers.ex` was a god-module).

  This module owns the five public write functions and their private helpers:

    * `upsert_blocks_doc/3` — whole-doc upsert + whole-HTML broadcast for any
      type in the closed `["paper", "session"]` whitelist, walled by default
      (charter D26 — see the function doc). `upsert_paper/2` is now a thin
      `upsert_blocks_doc("paper", attrs, opts)` wrapper (session-handoff
      Task 2 — the "generalized upsert" off the hardcoded `"paper"` type).
    * `apply_paper_block_op/4` — single portable-doc op + delta broadcast.
    * `apply_paper_block_ops/4` — atomic batch of ops + one delta broadcast.
    * `apply_document_block_op/5` — generalized block-op for any
      Expectation-bearing document (the Beta block editor's write path).

  `Barkpark.Content.Papers` keeps its public API byte-identical by delegating
  these functions here. The read-side helpers (`get_paper/3`, `get_blocks_doc/4`,
  `resolve_blocks_for_edit/3`) stay in `Papers`; this module calls back to them.
  The extraction preserves the former public API. HTML-only papers additionally
  fail closed on BlockOps until an explicit revision-fenced conversion exists.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Repo
  alias Barkpark.Content

  alias Barkpark.Content.{
    AuthoringWall,
    BoundFieldSync,
    Broadcast,
    Document,
    DraftId,
    Encryption,
    Envelope,
    Labels,
    Mutations,
    Sheets,
    Warnings,
    Writer
  }

  alias Barkpark.Content.CallerContext
  alias Barkpark.ManagedRuntime.WriteAdmission.Door

  alias Barkpark.Content.Papers
  alias Barkpark.Content.Papers.BlockOps.FieldPatch
  alias Barkpark.Content.Papers.CanvasRunContext
  alias Barkpark.Content.Papers.ChangeEvents
  alias Barkpark.Content.Papers.ContextualHistory
  alias Barkpark.Content.Papers.Hollow
  alias Barkpark.Content.Papers.IngestTarget
  alias Barkpark.Content.Papers.SavedCheck
  alias Barkpark.PortableDoc.{FieldVocabulary, HtmlSanitizer, Patch, Projection, Render, Slots}
  alias Barkpark.PortableDoc.TableEditing
  alias Barkpark.PortableDoc.Validate.NewErrors
  alias Barkpark.Repo.IdempotencyStore

  @paper_type "paper"
  @paper_default_dataset "production"

  # [blockops-revless-cas] A revision-LESS op (no `:if_rev`) keeps its API: it
  # needs no revision and is never refused for a stale one. It no longer loses a
  # concurrent write: `fenced_or_plain_paper_update/3` compare-and-sets on the row
  # rev the attempt read, and a lost race re-runs the whole op on the fresh row
  # (bounded, `serialize_revless/2`). No lock is taken, so no lock order is added
  # beside the audit-chain locks on a normal retry. On the final plain write,
  # HTTP ops that carry the view check lock the revision before updating.
  @revless_cas :__revless_cas
  @revless_attempts 8
  @html_conversion_message "HTML-only papers are read-only until an explicit revision-fenced conversion preserves the authored HTML preimage."

  # The closed blocks-type whitelist — the SOLE copy (compile-time module
  # attribute, required so `upsert_blocks_doc/3`'s guard clause can pattern
  # against it). `Barkpark.Content.Papers.blocks_types/0` /
  # `Barkpark.Content.blocks_types/0` both delegate here rather than keeping
  # an independent literal, so there is exactly one place to widen the list.
  @blocks_types ["paper", "session"]

  # Process-dictionary key for the deferred blocks-doc tail — see
  # `with_deferred_blocks_doc_tail/1`. Holds a list of queued tail arg tuples
  # while a caller-owned transaction is open; absent (nil) otherwise.
  @blocks_doc_tail_owner_key :barkpark_blocks_doc_tail

  @doc "The closed whitelist of document types that ride the blocks-doc write path."
  def blocks_types, do: @blocks_types

  @doc "Whether `type` is in the blocks-doc whitelist (`blocks_types/0`)."
  def blocks_type?(type), do: type in @blocks_types

  @doc """
  Upsert a blocks-doc keyed by `{dataset, slug}` — `type` must be in the
  closed whitelist `["paper", "session"]` (`Content.blocks_types/0`), else
  `{:error, :not_a_blocks_type}`. Generalized off the original paper-only
  `upsert_paper/2` (session-handoff Task 2); `upsert_paper/2` below is now a
  thin `upsert_blocks_doc("paper", attrs, opts)` wrapper, byte-identical to
  its pre-generalization behavior.

  `attrs` accepts string or atom keys: `slug` (required), and either
  `body_html` OR `blocks` (a "paper" write only — "session" and any future
  non-paper type always normalizes a missing `blocks` to `[]`, no HTML-only
  leg). When `blocks` is given, `body_html` is (re)rendered from it as the
  derived cache. Optionally `dataset`, `source_doc`, `goal_id`, `event_type`,
  and the label spine's `tags` (weighted `[{tag, strength, rationale}]`) +
  `description` — persisted into a PAPER's content so the wall and search
  read them (this fixed allowlist stays paper-only). A non-paper type instead
  merges every OTHER caller-supplied attr straight into content as metadata
  (a session's `status`, `harness`, `session_uuid`, … land as-is). The
  monotonic integer streaming rev (`content["rev"]`) is bumped on every
  write.

  ## The publish wall (authoring-excellence D26)

  This path births PUBLISHED rows via direct Repo writes, so it mounts the
  SAME `Barkpark.Content.AuthoringWall` chain `Lifecycle.publish_document/4`
  runs — on a synthesized in-memory ref, BEFORE the row write. Enforcement is
  ON by default; wall rejections surface RAW (`{:error, {:label_spine, d}}`,
  `{:error, {:unknown_tag, p}}`, `{:error, {:duplicate_of, p}}` — never
  flattened into the plugin `{:halted, _}` shape). Pre-wall papers
  grandfather via the `(slug, dataset)` exemption ledger exactly like
  Lifecycle publishes; fresh papers are never exempt (D6). The wall's own
  `@walled_types` (`~w(paper task)`) scopes label-spine/dedup enforcement — a
  "session" write passes both as a no-op, the same posture any other
  non-walled content type gets.

  `opts`:

    * `:bypass_wall` — `true` skips the wall (AND its main_tag stamp) for an
      AUDITED internal projection that cannot retry (charter D23-b/D26). Every
      bypass call site carries a one-line rationale comment — the grep-able
      ledger of exceptions. Default `false`.

  On success, broadcasts `{:paper_updated, %{slug, dataset, html, rev, …}}` to
  `paper_topic(slug, dataset)` and returns `{:ok, %Document{}}`. Returns
  `{:error, changeset}` on validation/constraint failure.
  """
  def upsert_blocks_doc(type, attrs, opts \\ []),
    do: Door.admit(fn -> admitted_upsert_blocks_doc(type, attrs, opts) end)

  defp admitted_upsert_blocks_doc(type, _attrs, _opts) when type not in @blocks_types,
    do: {:error, :not_a_blocks_type}

  # Papers take their row lock inside the publish transaction.
  defp admitted_upsert_blocks_doc(@paper_type, attrs, opts) when is_map(attrs) and is_list(opts),
    do: do_upsert_blocks_doc(@paper_type, attrs, opts)

  # NON-PAPER leg (today: "session") — SERIALIZED against the OTHER writer of
  # the same row, `Barkpark.Content.Sessions.append_event/5`.
  #
  # The race this closes: `do_upsert_blocks_doc/3` reads `existing` (its
  # pre-write lookup), then builds `content` from `existing.content` as
  # `base_content` and finally persists it. A session's `content["events"]`
  # trail is never sent by an upsert caller ("events" is in
  # `@blocks_doc_reserved_attrs`) — it survives ONLY by riding that
  # `base_content` carry-over. So an `append_event/5` that COMMITS between the
  # read and the write is silently overwritten: the checkpoint publishes and
  # the just-logged milestone vanishes from the trail.
  #
  # `append_event/5` already serializes on `pg_advisory_xact_lock(hashtext(
  # "session:" <> slug))`. Taking the SAME key here, and doing the `existing`
  # read INSIDE that transaction, makes the two writers mutually exclusive: an
  # append either lands before this upsert's read (and is carried over) or
  # waits behind its commit (and appends to the freshly-written content).
  # `pg_advisory_xact_lock` is released at commit/rollback — no unlock path to
  # leak. A slug-less write (no row to race on) skips the lock entirely.
  defp admitted_upsert_blocks_doc(type, attrs, opts) when is_map(attrs) and is_list(opts) do
    case attrs["slug"] || attrs[:slug] do
      slug when is_binary(slug) and slug != "" ->
        # OWNERSHIP OF THE TAIL, not merely of the lock (task-c352740ae6b0f72a).
        # This clause opens a BARE `Repo.transaction`, so the
        # `Broadcast.write_atomically/1` inside `persist_blocks_doc_serialized/9`
        # NESTS and runs its function as is — which means `persist_blocks_doc_tail/7`
        # used to run with this transaction STILL OPEN, exactly the pre-commit
        # posture the comment block above `persist_blocks_doc_serialized/9`
        # enumerates as deliberately avoided (a raw pre-commit
        # `broadcast_paper_update/1`, an `Oban.insert/1` riding the lock).
        # `with_deferred_blocks_doc_tail/1` registers this clause as the tail's
        # owner: the tail is QUEUED while the lock is held and RUN once this
        # transaction has returned, so the tail's own contract — "reached only on
        # a committed row" — is true on this leg too.
        with_deferred_blocks_doc_tail(fn ->
          Repo.transaction(fn ->
            _ = Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["#{type}:#{slug}"])
            do_upsert_blocks_doc(type, attrs, opts)
          end)
          |> case do
            # The inner result IS the return value — errors are NOT rolled back
            # because every failure leg returns before (or IS) the single Repo
            # write, so there is nothing partial to undo, and rolling back would
            # rewrite `{:error, reason}` into `{:error, reason}` via a different
            # code path for no gain.
            {:ok, inner} -> inner
            {:error, reason} -> {:error, reason}
          end
        end)

      _ ->
        do_upsert_blocks_doc(type, attrs, opts)
    end
  end

  # ── THE DEFERRED TAIL (task-c352740ae6b0f72a) ──────────────────────────────
  #
  # A process-dictionary owner flag, shaped exactly like
  # `Broadcast.with_deferred_queue/1`'s: the clause that opens a transaction of
  # its own around the blocks-doc write CLAIMS the tail, `persist_blocks_doc_tail/7`
  # is queued instead of run while an owner is registered, and the owner runs the
  # queue AFTER its transaction has returned.
  #
  # NESTING is a no-op by design, for the same reason `with_deferred_queue/1`'s
  # is: an inner owner that re-claimed would run — or discard — an outer owner's
  # queued tails while the OUTER transaction is still open, which is the bug this
  # closes, one level up.
  #
  # The queue is only drained when the write actually produced a document. Any
  # other term (`{:error, changeset}`, `{:error, {:halted, _}}`) means no row was
  # written, so there is no tail to run; an exception or throw clears it on the
  # way out.
  defp with_deferred_blocks_doc_tail(fun) when is_function(fun, 0) do
    if Process.get(@blocks_doc_tail_owner_key) do
      fun.()
    else
      Process.put(@blocks_doc_tail_owner_key, [])

      try do
        fun.()
      rescue
        e ->
          clear_deferred_blocks_doc_tails()
          reraise e, __STACKTRACE__
      catch
        kind, reason ->
          clear_deferred_blocks_doc_tails()
          :erlang.raise(kind, reason, __STACKTRACE__)
      else
        {:ok, %Document{}} = ok ->
          run_deferred_blocks_doc_tails()
          ok

        other ->
          clear_deferred_blocks_doc_tails()
          other
      end
    end
  end

  defp run_deferred_blocks_doc_tails do
    (Process.delete(@blocks_doc_tail_owner_key) || [])
    |> Enum.reverse()
    |> Enum.each(fn {doc, attrs, type, dataset, slug, existing, opts} ->
      persist_blocks_doc_tail(doc, attrs, type, dataset, slug, existing, opts)
    end)

    :ok
  end

  defp clear_deferred_blocks_doc_tails do
    Process.delete(@blocks_doc_tail_owner_key)
    :ok
  end

  # Run the tail now, or hand it to the registered owner. Deferral requires BOTH
  # an owner AND an open transaction: an owner with no transaction open (nothing
  # on main reaches that shape today) would otherwise postpone a tail that is
  # already safe to run.
  defp run_or_defer_blocks_doc_tail(%Document{} = doc, attrs, type, dataset, slug, existing, opts) do
    case Process.get(@blocks_doc_tail_owner_key) do
      queued when is_list(queued) ->
        if Repo.in_transaction?() do
          Process.put(
            @blocks_doc_tail_owner_key,
            [{doc, attrs, type, dataset, slug, existing, opts} | queued]
          )

          {:ok, doc}
        else
          persist_blocks_doc_tail(doc, attrs, type, dataset, slug, existing, opts)
        end

      nil ->
        persist_blocks_doc_tail(doc, attrs, type, dataset, slug, existing, opts)
    end
  end

  defp do_upsert_blocks_doc(type, attrs, opts) do
    attrs = normalize_paper_attrs(attrs)
    slug = attrs["slug"]
    dataset = attrs["dataset"] || @paper_default_dataset

    # The pre-write lookup MUST be scoped to THIS write's tenant, not unscoped.
    # An unscoped `get_paper(slug, dataset)` resolves the slug across EVERY
    # workspace (slugs are per-workspace), so a same-slug write in workspace B
    # would find workspace A's row and UPDATE it — re-stamping A's row with B's
    # scope and hijacking A's paper. Scoping the lookup to the write's resolved
    # workspace keeps the two papers DISTINCT, matching the per-workspace
    # uniqueness the Wave-2 index flip established (barkpark-w9dg). The scope is
    # the explicit one in attrs, else the seeded Default — identical to the
    # write-stamp fallback below, so the lookup sees exactly the row the write
    # would update.
    existing = slug && get_existing_blocks_doc_for_write(type, slug, dataset, attrs)

    # Tenancy scope for the row stamp, resolved BEFORE the content build so
    # the sheet-embed hydration below can fetch same-scope sheets (M0a). Same
    # contract as the stamp it feeds (W1.5-C, below): an explicit caller
    # scope ALWAYS wins; a brand-new row falls back to the seeded Default; an
    # UPDATE without an explicit scope resolves to `%{}` (nothing stamped, the
    # existing row's scope preserved) and hydration scopes by the existing row.
    scope_opts = IngestTarget.scope_opts(attrs)

    # Fail-closed scope stamp (felix-w26): put_scope_attrs now returns
    # {:ok, attrs} | {:error, reason} — a refused dataset resolution surfaces
    # as the error (this fn is already error-shaped for every caller), never a
    # silent dataset_id=NULL stamp. The UPDATE-without-explicit-scope arm
    # stamps nothing, exactly as before.
    scope_attrs_result =
      cond do
        scope_opts != [] ->
          stamped_scope_attrs(dataset, scope_opts)

        existing ->
          {:ok, %{}}

        true ->
          stamped_scope_attrs(dataset, [])
      end

    with {:ok, scope_attrs} <- scope_attrs_result,
         :ok <- require_new_paper(type, slug, dataset, attrs, opts) do
      upsert_blocks_doc_stamped(type, attrs, opts, dataset, slug, existing, scope_attrs)
    end
  end

  # Stamp a one-key attrs map to harvest ONLY the resolved scope ids — the
  # "dataset" key is the resolver's input, not part of the stamp.
  defp stamped_scope_attrs(dataset, scope_opts) do
    with {:ok, stamped} <- Content.put_scope_attrs(%{"dataset" => dataset}, scope_opts) do
      {:ok, Map.delete(stamped, "dataset")}
    end
  end

  @doc "Prepare a dry run with the same normalization and scoped sheet snapshots as ingest."
  defdelegate validation_target(blocks, dataset, slug, paper, scope), to: IngestTarget

  # The post-stamp tail of do_upsert_blocks_doc/3 — body unchanged, split out
  # so the fail-closed scope stamp above can error before any content build.
  defp upsert_blocks_doc_stamped(type, attrs, opts, dataset, slug, existing, scope_attrs) do
    # R2 fix (Option A): assign a stable per-block id at INGEST so every block
    # has a UNIQUE "id" before storage/render. Id-less blocks otherwise all
    # collapse to the same LiveView stream/DOM id (`blocks-`), so Phoenix's
    # stream dedupes them and only the LAST block renders in the live <article>.
    # `ensure_block_ids/1` ONLY fills a missing/blank id (positional `block-N`,
    # recursing into sections) — it NEVER overwrites an author/op-supplied id, so
    # DocPatchOp block-addressing (ops target blocks by id) stays stable across
    # ops and re-ingests of the same structure.
    #
    # M0a: hydrate `"sheet"` block snapshots from their referenced sheets at
    # ingest, BEFORE the body_html render below — a paper embedding an
    # EXISTING sheet shows its values on the first read.
    #
    # A non-paper type (session, …) carries no legacy HTML-only leg, so a
    # missing "blocks" key on a BRAND-NEW doc is metadata-only content, not an
    # opaque body_html write — it defaults to `[]` and rides the SAME
    # normalization pipeline every paper block list gets. But that default
    # must NOT fire on an UPDATE: a metadata-only upsert against an EXISTING
    # session (e.g. a bare status change) supplies no "blocks" key meaning
    # "leave the blocks alone", not "wipe them to []" — defaulting
    # unconditionally would re-render body_html to "" and blank the stored
    # blocks on every metadata-only save. So the `[]` default is scoped to
    # `existing == nil` only; on an update the missing key stays `nil` and
    # falls through to the `other -> other` branch below, whose carry-over
    # legs (see `write_encrypted_blocks_doc/9`) preserve the existing
    # blocks/body_html byte-for-byte. Papers keep the historical `nil`
    # passthrough unconditionally (their `other -> other` branch is the
    # legacy HTML-only leg, not a session-style carry-over).
    raw_blocks =
      if type != @paper_type and existing == nil,
        do: attrs["blocks"] || [],
        else: attrs["blocks"]

    blocks =
      case raw_blocks do
        list when is_list(list) ->
          # Same chokepoint, two normalizers: `ensure_block_ids` fills id-less
          # blocks; `normalize_list_items` coerces legacy flat-STRING list items
          # to the canonical inline-array shape (the obsidian list-item-crash fix)
          # so the canvas's reconstructed shape matches what is stored (no spurious
          # shape-flip patch on load). Both are additive + idempotent + recurse
          # into sections; both are render-preserving.
          list
          |> maybe_seed_template(type, existing, attrs)
          |> IngestTarget.prepare(slug, dataset, existing, scope_attrs)

        other ->
          other
      end

    # Doctrine (pdd-t4): the row title IS the locked title block's text — one
    # truth. Additive: papers with no role:"title" block keep their given title.
    # Keep the caller's attrs separate so a template title cannot mask an omission.
    input_title = Papers.Template.derive_title(attrs, blocks)["title"]
    attrs = Papers.Template.stamp_article_style(attrs, blocks)

    # Field-encryption CHOKEPOINT (Phase 2). Encrypt bound block values for any
    # schema field marked `encrypted: true` BEFORE they are rendered into the
    # body_html cache / projected into content[fieldName] / persisted — so the
    # paper write path stores ciphertext-at-rest exactly like Writer does. Run
    # here (pre-render) rather than only pre-changeset so the rendered body_html
    # (a stored + broadcast surface) redacts the encrypted field instead of
    # leaking plaintext. Projection then copies the envelope into
    # content[fieldName]. Byte-identical no-op when the "paper" schema marks
    # nothing encrypted (or this is an HTML-only, block-less write); fail closed
    # (HIGH-3) when a marked block cannot be sealed — REJECT, never persist.
    # Direct paper writes bypass plugin hooks, so enforce the template here too.
    # Quality gate (p-quality-gate): a hollow RESULT — nothing beyond the
    # enforced title/featured skeleton — is refused, always. Papers publish
    # in place through this path (ingest/chat/mutate stubs; Studio never
    # calls it), so there is no birth exemption: a machine POSTing a
    # title-only stub gets the honest hard stop instead of a hollow
    # published paper. HTML-only writes (no blocks list) stay exempt.
    with [] <- template_declaration_errors(type, blocks),
         :ok <- validate_render_shapes_for_type(type, blocks),
         :ok <- maybe_reject_hollow_result(type, blocks),
         :ok <- reject_new_field_loss(existing_paper_blocks(existing), blocks),
         :ok <- NewErrors.check(existing && existing.content, NewErrors.document(attrs, blocks)),
         {:ok, blocks} <-
           encrypt_blocks_for_type(
             type,
             blocks,
             dataset,
             scope_attrs["workspace_id"] || (existing && existing.workspace_id)
           ) do
      write_encrypted_blocks_doc(
        type,
        blocks,
        attrs,
        input_title,
        existing,
        dataset,
        slug,
        scope_attrs,
        opts
      )
    else
      errors when is_list(errors) ->
        {:error, {:halted, "paper template violated: " <> Enum.join(errors, "; ")}}

      other ->
        other
    end
  end

  @doc "The paper-only entry point — `upsert_blocks_doc(\"paper\", attrs, opts)`. See its @doc above."
  def upsert_paper(attrs, opts \\ []), do: upsert_blocks_doc(@paper_type, attrs, opts)

  # Paper-only: the locked title-heading template is a paper doctrine concern
  # (D11/pdd-t4), not a generic blocks-doc one. Sessions (and any future
  # non-paper blocks type) keep their caller-supplied block list byte-for-byte
  # — no auto-seeded skeleton.
  defp maybe_seed_template(list, @paper_type, existing, attrs),
    do: Papers.Template.maybe_seed(list, existing, attrs)

  defp maybe_seed_template(list, _type, _existing, _attrs), do: list

  # Paper-only: `Papers.Template.paper_declarations()` (title/featured/ingress)
  # is the paper doctrine's structural vocabulary — irrelevant to a session's
  # blocks. Additive for non-paper types: no declarations, no errors.
  defp template_declaration_errors(@paper_type, blocks), do: Papers.Template.validate(blocks)
  defp template_declaration_errors(_type, _blocks), do: []

  defp validate_render_shapes_for_type(@paper_type, blocks) when is_list(blocks),
    do: validate_render_shapes(blocks)

  defp validate_render_shapes_for_type(_type, _blocks), do: :ok

  # Paper-only: the hollow-result quality gate (p-quality-gate, D3) enforces
  # the PAPER doctrine's "title but no content" copy — not a generic
  # metadata-bearing blocks-doc concern. A metadata-only session (no body
  # blocks) is a legitimate write, not a hollow paper.
  defp maybe_reject_hollow_result(@paper_type, blocks), do: reject_hollow_result(blocks)
  defp maybe_reject_hollow_result(_type, _blocks), do: :ok

  # The persistence tail of upsert_blocks_doc/3, reached ONLY once bound blocks
  # are sealed (or there was nothing to seal). Split out so the encryption
  # chokepoint can fail closed without re-indenting the whole builder.
  defp write_encrypted_blocks_doc(
         type,
         blocks,
         attrs,
         input_title,
         existing,
         dataset,
         slug,
         scope_attrs,
         opts
       ) do
    # Per-doc article marker. An ingest/POST may set `style: "article"` in
    # attrs; otherwise it sticks at whatever the existing doc already carries
    # (so a partial update never silently demotes an article paper). Threaded
    # into render_opts so the body_html cache is rendered in the article palette.
    style = Labels.paper_style(attrs, existing)

    render_opts =
      Labels.paper_render_opts(dataset, style, paper_scope(existing, scope_attrs))

    # A write that sends neither blocks nor body_html (a title or metadata
    # patch) on a doc that already HAS blocks: the cache is re-rendered from
    # those stored blocks instead of carried forward. A carried cache may come
    # from an older renderer, and the `{:paper_updated, …}` frame for this
    # write is built from the row it commits, so a write-capable Studio socket
    # would paint the old bytes (task-0d3b2cd020238663). The stored blocks are
    # already sealed, exactly what the original render saw, so this is the
    # same render a blocks write makes. nil (no stored blocks, or an explicit
    # `clear_blocks`) keeps the byte-for-byte carry-over of an HTML-only doc,
    # whose cache is its only source.
    carried_blocks = carried_blocks(blocks, attrs, existing)

    legacy_id = (existing && existing.doc_id) || slug

    body_html =
      cond do
        is_list(blocks) -> Render.render_blocks(blocks, render_opts)
        # Legacy HTML-only leg: an external producer supplied opaque body_html
        # with no blocks. Scrub it through the strict allowlist BEFORE store so
        # a <script>/onerror= payload never persists (defensive; the reader CSP
        # is the second layer). See Barkpark.PortableDoc.HtmlSanitizer.
        is_binary(attrs["body_html"]) -> HtmlSanitizer.sanitize(attrs["body_html"], id: legacy_id)
        is_list(carried_blocks) -> Render.render_blocks(carried_blocks, render_opts)
        true -> (existing && get_in(existing.content || %{}, ["body_html"])) || ""
      end

    next_rev = Papers.next_rev(existing)

    # Carry forward authored metadata, excluding preview copies of a stale title.
    base_content =
      case existing do
        %Document{type: @paper_type} when not is_map_key(attrs, "title") ->
          Envelope.revision_source(existing, :upsert).content || %{}

        _ ->
          (existing && existing.content) || %{}
      end

    # Stamp the render version ONLY when body_html was freshly rendered from
    # blocks. The other two legs are NOT interchangeable, so they do not share
    # an `else`:
    #
    #   verbatim  — the caller supplied opaque body_html that no renderer of
    #     ours produced. A "body_html_sv" carried over from an earlier rendered
    #     write now describes bytes it never rendered: a stamp that LIES. Delete
    #     it. NEVER a sentinel value — a sentinel is by construction != the
    #     current version, so any reader applying "stamp != digest => drift"
    #     routes it into the OVERWRITE branch and discards the caller's HTML.
    #     Absent is the legacy class readers already fail closed on.
    #
    #   carry-over — a metadata-only update of a doc with NO stored blocks
    #     rewrites the EXISTING body_html byte-for-byte, so an existing stamp
    #     still describes exactly those bytes and stays TRUE. Deleting here
    #     would demote a coherent paper into the fail-closed unknown class and
    #     manufacture false 422s. (With stored blocks the cache is re-rendered
    #     above, so it takes the fresh stamp like a blocks write.)
    content =
      cond do
        is_list(blocks) or is_list(carried_blocks) ->
          put_body_html(base_content, body_html)

        is_binary(attrs["body_html"]) ->
          base_content
          |> Map.put("body_html", body_html)
          |> Map.delete("body_html_sv")

        true ->
          Map.put(base_content, "body_html", body_html)
      end
      |> put_or_clear_blocks(blocks, attrs)
      |> maybe_put_paper("style", style)
      |> maybe_put_paper("source_doc", attrs["source_doc"])
      |> maybe_put_paper("goal_id", attrs["goal_id"])
      |> maybe_put_paper("event_type", attrs["event_type"])
      # Label-spine passthrough (D26): a caller-supplied weighted `tags` array
      # + `description` persist into the paper's content, so a compliant
      # ingest POST can pass the wall below and search/readers see the labels.
      # Absent keys leave any existing content labels untouched (an update
      # without tags never strips a labeled paper).
      # The caller's explicit title (task-4b8770c64ccac487). `paper_title/2`
      # already prefers `content["title"]` over the first heading, but until
      # this line NOTHING wrote it on a paper write from HTTP — the ingest
      # controller's title was dropped and the heading silently won. Placed
      # BEFORE `maybe_project/6` on purpose: a bound title field-block still
      # projects over it (Exp-P2's editor-authored title keeps precedence).
      # nil (absent) leaves any existing content title untouched.
      |> maybe_put_paper("title", input_title)
      |> maybe_put_paper("tags", attrs["tags"])
      |> maybe_put_paper("description", attrs["description"])
      |> maybe_put_paper("dedup_bypass", attrs["dedup_bypass"])
      |> maybe_put_paper("reader_checks", attrs["reader_checks"])
      # Session-handoff Task 2 ("generalized upsert"): the fixed known-key
      # allowlist above stays PAPER-ONLY (byte-identical behavior). Sessions
      # (and any future metadata-bearing blocks type) instead pass through
      # every OTHER caller-supplied attr verbatim — the brief's "blocks body +
      # metadata fields" contract (e.g. a session's status/harness/etc. land
      # in content as-is). Reserved keys already handled explicitly above (or
      # by the surrounding pipeline) are excluded so this never double-writes
      # or clobbers a derived key.
      |> maybe_put_blocks_doc_metadata(type, attrs)
      |> Map.put("rev", next_rev)
      # Project-on-write (Exp-P2): when this write carries a block list, project
      # the bound-field index + content["body"] from it. The SOLE writer of
      # content[fieldName]/content["body"], alongside apply_paper_block_op/3.
      # An HTML-only (legacy) write with no blocks skips projection untouched.
      |> maybe_project(blocks, type, dataset, slug, paper_scope(existing, scope_attrs))

    title = paper_title(content, slug)

    # THE WALL (charter D26) — the fifth and LAST mount. This path births
    # PUBLISHED rows via direct Repo writes below, so the shared AuthoringWall
    # chain runs HERE, on a synthesized in-memory ref, before anything is
    # persisted. The ref's doc_id is the SLUG (papers key `(slug, dataset)`
    # with no `drafts.` prefix), so (a) the exemption ledger grandfathers
    # pre-wall papers exactly like Lifecycle publishes, and (b) the self-id
    # reaches the E4 dedup wall's incumbent exclusion — a paper republish can
    # never near-duplicate ITSELF. Errors return RAW wall tuples (422/422/409
    # via Errors), never flattened into {:halted, _}. On success `content`
    # gains the D7 main_tag stamp — ingest-born papers are denormalized like
    # any lifecycle publish. `bypass_wall: true` (audited call sites only)
    # skips both.
    #
    # `AuthoringWall.enforce/5`'s gates are scoped to `@walled_types = ~w(paper
    # task)` — a non-walled type (e.g. "session") passes the label-spine/dedup
    # gates as a no-op catch-all, exactly like any other non-walled user
    # content type. Threading `type` through here is safe by construction.
    case enforce_blocks_wall(type, content, title, existing, dataset, slug, scope_attrs, opts) do
      {:ok, content} ->
        persist_blocks_doc_serialized(
          type,
          content,
          attrs,
          existing,
          dataset,
          slug,
          scope_attrs,
          title,
          opts
        )

      {:error, _} = error ->
        error
    end
  end

  # ── THE CROSS-doc_id TOCTOU CLOSE, paper-birth leg (acrc-dedup-toctou-serialize) ──
  #
  # `enforce_blocks_wall/8` ran E4 above, OUTSIDE any transaction, so its
  # verdict describes a corpus nothing is holding still. Two paper births with
  # DIFFERENT slugs and near-duplicate titles both pass it (each is excluded
  # from its own candidate scan by `d.doc_id != incumbent`, and neither row
  # exists yet for the other to see) and both then commit the duplicate pair
  # the wall exists to refuse.
  #
  # The per-slug `pg_advisory_xact_lock` on `upsert_blocks_doc/3`'s slug-keyed
  # leg (reached by every non-paper blocks type — papers have their own earlier,
  # unlocked clause) does NOT cover this: two different slugs hash to two different keys, so
  # the two writers never meet. The key here is the SCOPE, not the row —
  # `DedupWall.publish_scope_lock_key/3`, shared byte-for-byte with the
  # lifecycle publish path so a paper born through ingest and one born through
  # a lifecycle publish serialize against EACH OTHER, not merely within their
  # own door.
  #
  # `bypass_wall: true` (audited call sites only) skips the dedup re-check, as it
  # skips `enforce_blocks_wall/8`. It does not skip `Papers.SlugOwner.check_doc/2`
  # (one project owns a public /papers/<slug>), which takes the same scope lock,
  # so a Default-workspace paper write takes that lock even when unwalled.
  defp persist_blocks_doc_serialized(
         type,
         content,
         attrs,
         existing,
         dataset,
         slug,
         scope_attrs,
         title,
         opts
       ) do
    scope = paper_scope(existing, scope_attrs)

    ref = %Document{
      doc_id: slug,
      type: type,
      dataset: dataset,
      title: title,
      content: content,
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id]
    }

    lock_opts =
      opts
      |> Keyword.put(:workspace_id, scope[:workspace_id])
      |> Keyword.put(:project_id, scope[:project_id])

    # ONLY THE ROW WRITE, its history row and a caller's `SavedCheck` are inside
    # the boundary; each tail call runs after commit, for its own reason
    # (lead-api-r4):
    #
    #   * `broadcast_paper_update/1` — a RAW `Phoenix.PubSub.broadcast` that
    #     `write_atomically/1` cannot defer; fired pre-commit, a subscriber that
    #     refetches on the message reads the OLD paper.
    #   * `enqueue_edge_projection/1` — it would ride the transaction, but a job
    #     for state a later arm could still doom is not worth the coupling.
    #   * `maybe_append_paper_event/3` — its own broadcast would be QUEUED by
    #     `maybe_broadcast/2` and then DROPPED, because nothing flushes the
    #     queue of a boundary this function does not own.
    #
    # `Broadcast.write_atomically/1` rather than a bare `Repo.transaction`: it
    # is the house helper that owns the deferred-broadcast queue on any write
    # that DOES route through `maybe_broadcast/2`, it commits on
    # `{:ok, %Document{}}` and returns any other term UNCHANGED after rolling
    # back — so the `{:error, changeset}` arm keeps its exact shape and no
    # longer commits an empty transaction. When a transaction is already open
    # (the non-paper leg's per-slug lock) it runs the function as is.
    written =
      Broadcast.write_atomically(fn ->
        # A blocks-doc row is born and rewritten PUBLISHED (no draft layer),
        # so this is a live write: a draft-only seat is refused before it.
        with :ok <- Barkpark.Content.LiveWriteGate.check(slug, opts),
             :ok <- recheck_dedup(ref, type, slug, dataset, lock_opts, opts),
             :ok <- Papers.SlugOwner.check_doc(ref, dataset),
             :ok <- require_new_paper(type, slug, dataset, attrs, opts) do
          row = if Keyword.get(opts, :create_only, false), do: nil, else: existing

          # The history row is written INSIDE the row write's transaction (Run-4
          # concurrent-writer matrix). In the after-commit tail, a concurrent
          # ingest that committed in between made the revision snapshot differ
          # from the document, the snapshot trigger RAISED ("revision snapshot
          # does not exactly match its document"), and the caller got a 500 for
          # a write that had already landed — with its history row lost. Here
          # the UPDATE still holds the row, so the snapshot is exactly what was
          # written; `save_revision` takes the savepoint path in a transaction.
          # A caller's check of the saved row runs last, so a refusal rolls back
          # the row and its history together (`SavedCheck`).
          with :ok <- prepare_upsert(row, content, title, attrs, opts),
               {:ok, %Document{} = doc} <-
                 write_blocks_doc_row(type, content, row, dataset, slug, scope_attrs, title),
               action = if(row, do: "update", else: "create"),
               :ok <- save_upsert_revision(doc, type, dataset, action, opts),
               doc =
                 if(type == @paper_type,
                   do: ChangeEvents.record_ingest(doc, existing, opts),
                   else: doc
                 ),
               :ok <- SavedCheck.run(opts, doc) do
            {:ok, doc}
          end
        end
      end)

    case written do
      {:ok, %Document{} = doc} ->
        # NOT `persist_blocks_doc_tail/7` directly: when an enclosing clause owns
        # a transaction of its own (the slug-keyed advisory lock on
        # `upsert_blocks_doc/3`), `write_atomically/1` above NESTED and this row
        # is not durable yet. `run_or_defer_blocks_doc_tail/7` hands the tail to
        # that owner, which runs it after its transaction returns.
        run_or_defer_blocks_doc_tail(doc, attrs, type, dataset, slug, existing, opts)

      other ->
        other
    end
  end

  # Content was prepared before the transaction. Fence the source even when
  # there is no BPML view, so a concurrent rename cannot slip past preservation.
  defp prepare_upsert(%Document{type: @paper_type} = row, content, title, attrs, opts)
       when not is_map_key(attrs, "title") do
    with :ok <- fence_view(row, :lock),
         :ok <- check_paper_view(row, content, opts, :locked, attrs) do
      if is_binary(row.title) and row.title != "" and row.title != title and
           not Papers.ReaderTitle.saved_title?(row) and not prior_revision?(row) do
        # The binding trigger requires a snapshot of the still-current row.
        # Only the normal post-save revision should describe the new document.
        save_upsert_revision(row, @paper_type, row.dataset, "preserve", opts)
      else
        :ok
      end
    end
  end

  defp prepare_upsert(row, content, _title, attrs, opts),
    do: check_paper_view(row, content, opts, :lock, attrs)

  # A direct column edit may have left the rev unchanged. Compare the full
  # snapshot in the database, including the source row and its tenant.
  defp prior_revision?(row) do
    Repo.exists?(
      from r in Content.Revision,
        join: d in Document,
        on: r.document_id == d.id,
        where:
          d.id == ^row.id and r.doc_id == d.doc_id and r.type == d.type and
            r.plugin_managed == d.plugin_managed and r.dataset == d.dataset and r.title == d.title and
            r.status == d.status and
            r.content == d.content and
            fragment(
              "ROW(?, ?, ?, ?) IS NOT DISTINCT FROM ROW(?, ?, ?, ?)",
              r.rev,
              r.dataset_id,
              r.workspace_id,
              r.project_id,
              d.rev,
              d.dataset_id,
              d.workspace_id,
              d.project_id
            )
    )
  end

  # The HTTP routes pass :bpml_view even when the client sent no fingerprint.
  # Sync already checked its copy, and internal writers omit the option.
  defp check_paper_view(row, content, opts, fence, attrs \\ %{}) do
    attrs = Map.put(attrs, "ifRev", opts[:if_rev])
    reader = opts[:view_reader] || opts[:caller_context]

    with {:ok, view} <- Keyword.fetch(opts, :bpml_view),
         :ok <- fence_view(row, fence),
         :ok <- Papers.BpmlView.check_target(row, content["blocks"] || [], view, attrs, reader) do
      :ok
    else
      :error -> :ok
      {:refused, body} -> {:error, {:view_refused, body}}
      {:error, _} = error -> error
    end
  end

  # Ingest and plain op updates prepared their content outside the transaction.
  # Hold the same row through the write. A compare-and-set already fences it.
  defp fence_view(nil, _fence), do: :ok
  defp fence_view(_row, fence) when fence in [:cas, :locked], do: :ok

  defp fence_view(row, :lock) do
    case Repo.one(
           from d in Document,
             where: d.id == ^row.id,
             select: {d.rev, d.title},
             lock: "FOR UPDATE"
         ) do
      {rev, title} when rev == row.rev and title == row.title -> :ok
      _ -> {:error, :precondition_failed}
    end
  end

  # Create-only callers never enter the update branch. Recheck after the
  # publish-scope lock as well as before content preparation; the unique row
  # constraint remains the final guard against writers outside that lock.
  defp require_new_paper(type, slug, dataset, attrs, opts) do
    if Keyword.get(opts, :create_only, false) do
      cond do
        not is_binary(slug) or slug == "" or DraftId.draft?(slug) ->
          {:error, :invalid_create_slug}

        get_existing_blocks_doc_for_write(type, slug, dataset, attrs) ||
            get_existing_blocks_doc_for_write(type, DraftId.draft_id(slug), dataset, attrs) ->
          {:error, :paper_exists}

        true ->
          :ok
      end
    else
      :ok
    end
  end

  # `bypass_wall: true` (audited call sites only) skips the re-check exactly as
  # it skips `enforce_blocks_wall/8` — an unwalled write must stay
  # byte-identical to the pre-mount behaviour, and it must not pay for a lock
  # it never needed.
  defp recheck_dedup(ref, type, slug, dataset, lock_opts, opts) do
    if Keyword.get(opts, :bypass_wall, false) do
      :ok
    else
      AuthoringWall.recheck_dedup_under_scope_lock(ref, type, slug, dataset, lock_opts)
    end
  end

  # The Repo write, reached only once the wall passed (or an audited caller
  # bypassed it). Runs INSIDE the publish-scope lock's transaction; everything
  # that used to follow it lives in `persist_blocks_doc_tail/7`, after commit.
  defp write_blocks_doc_row(type, content, existing, dataset, slug, scope_attrs, title) do
    doc_attrs = %{
      "doc_id" => slug,
      "type" => type,
      "dataset" => dataset,
      "title" => title,
      "status" => "published",
      "content" => content,
      "rev" => generate_rev()
    }

    # Stamp tenancy scope on the paper row. W1.5-C: an ingest/Studio caller MAY
    # thread an explicit workspace/project (via `attrs["workspace_id"]` /
    # `["project_id"]`) — when present it ALWAYS wins, so the surface is ready
    # the moment paper ingest starts sending the goal's scope. Absent it, this
    # falls back to the seeded Default workspace/project (same contract as
    # create_document/4) — without that a NULL-workspace paper is invisible to
    # the now-scoped Studio desk (B8/qucz). An UPDATE only re-stamps when the
    # caller asserted an explicit scope; otherwise `scope_attrs` resolved to
    # `%{}` above and the existing row's scope is preserved.
    doc_attrs = Map.merge(doc_attrs, scope_attrs)

    changeset =
      Document.changeset(existing || %Document{}, doc_attrs)

    result =
      if existing do
        Repo.update(changeset)
      else
        Repo.insert(changeset)
      end

    result
  end

  # The broadcast/projection/history tail. Reached ONLY on a committed row —
  # `write_atomically/1` has returned, so `Repo.in_transaction?()` is false here
  # and every one of these runs against durable state, exactly as it did before
  # the publish-scope lock existed.
  #
  # THAT SENTENCE IS LOAD-BEARING AND IT USED TO BE FALSE on the slug-keyed
  # advisory-lock leg of `upsert_blocks_doc/3`, where `write_atomically/1` nested
  # inside a bare `Repo.transaction` and returned with it still open
  # (task-c352740ae6b0f72a). `run_or_defer_blocks_doc_tail/7` now keeps it true
  # on every leg, and the telemetry below makes it MEASURABLE rather than merely
  # asserted: `[:barkpark, :content, :blocks_doc, :tail]` carries the answer
  # `Repo.in_transaction?/0` gives at this exact point, so a future caller that
  # re-opens a transaction around this path reds a test instead of silently
  # firing a pre-commit broadcast. Wrapped: telemetry can never fail a write.
  defp persist_blocks_doc_tail(%Document{} = doc, attrs, type, dataset, slug, existing, opts) do
    emit_tail_boundary_telemetry(type, dataset, slug)
    # The history row is no longer written here: it rides the row write's own
    # transaction in `persist_blocks_doc` (see the note there).
    _ = {existing, opts}
    broadcast_paper_update(doc)
    announce_ingest(doc, type, existing, opts)
    enqueue_edge_projection(doc)
    # P6.U1: append a goal-path lifecycle event ALONGSIDE the paper save,
    # gated strictly on a present `event_type` so ordinary streaming saves
    # never create events. The paper save is the source of truth — an
    # event-insert failure is logged and swallowed, never propagated.
    #
    # W1.5-C: the event FOLLOWS the paper's (goal's) scope — stamp it with
    # the saved doc's resolved workspace/project (Default fallback already
    # applied to the doc above) so a goal's events share the goal's scope.
    maybe_append_paper_event(attrs, slug, doc)
    {:ok, doc}
  end

  # Owner ruling #40: an ingest / BPML sync write of a PAPER is one change
  # event right away (mutation_events row, list/doc frames, webhooks). Other
  # blocks types (sessions) keep their own channels. `existing` tells a
  # create from an update and carries the rev it replaced.
  defp announce_ingest(%Document{} = doc, @paper_type, existing, opts),
    do: ChangeEvents.announce_ingest(doc, existing, opts)

  defp announce_ingest(_doc, _type, _existing, _opts), do: :ok

  defp emit_tail_boundary_telemetry(type, dataset, slug) do
    :telemetry.execute(
      [:barkpark, :content, :blocks_doc, :tail],
      %{count: 1},
      %{type: type, dataset: dataset, slug: slug, in_transaction: Repo.in_transaction?()}
    )
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  # [paper-upsert-unlogged-clobber] Record the version-history row for a paper
  # upsert. THE ASYMMETRY THIS CLOSES: `Content.upsert_document/4` pipes its
  # result through `Broadcast.tap_broadcast/7`, which calls `save_revision/5`
  # UNCONDITIONALLY — every write through the writer path leaves a snapshot. The
  # paper path above instead called only `broadcast_paper_update/1`, a bare
  # PubSub fan-out that saves NO revision. So `upsert_paper/2` replaced a
  # PUBLISHED paper's whole `content` under a fresh opaque `rev` while
  # `bp doc history` stood still, and the state it overwrote was never captured
  # anywhere — not merely hard to find, gone. Every seal citing such a revision
  # became unverifiable, and a legitimate bulk migration became
  # indistinguishable from an accidental clobber.
  #
  # Measured on the live corpus before the fix by lead-corpus (2026-09-02, one
  # `bp doc query paper --all` dump of all 1050 published papers; ledger row
  # `task-45307192c1b0e1ef` — note its ORIGINAL description undercounts by an
  # order of magnitude, having sampled a single 30-paper wave cohort, and was
  # corrected in a later stage note): 485 of 1050 published papers were
  # rewritten inside a 46-second window on 2026-08-17 (15:40:09.987Z →
  # 15:40:55.791Z), with further sweeps on 08-23 (131 + 54), 08-25 (153) and
  # 09-02 (51), and `intuition-atlas-verdict` is live and published with a
  # revision history of count 0 — born here, never logged.
  #
  # NOT one runaway script: `barkpark-changelog-2026-07-17` has history through
  # 2026-08-24T17:12Z and then an unlogged write on 08-25 — a different day and
  # a different batch from the 08-17 sweep. Several callers reach this one
  # low-level write, which is why the fix belongs HERE and not in any caller.
  #
  # STATED PRECISELY, because the stronger claim was never established: what was
  # measured is that this path DID NOT RECORD WHAT IT CHANGED. Whether it was
  # obliged to is a question nobody verified beforehand — this commit decides it
  # by making the path log, rather than asserting an intent it inherited.
  #
  # WHY LOG, NOT FORBID: this is the legitimate Bulldocs ingest / `bp paper`
  # publish entry point. Refusing a republish would break authoring outright. A
  # migration must stay possible — it must just leave a trace. Both legs record:
  # the UPDATE leg as "update" (the clobber), the INSERT leg as "create" (the
  # count-0 case). `attrs` is deliberately NOT consulted for the action — the
  # row's prior existence is the ground truth for which happened.
  #
  # REQUIRED FOR A PAPER (#28410, `Papers.Writers`): a Paper write never
  # commits without its revision. A failed insert rolls back the transaction
  # around the row write (`write_atomically/1`, or a caller's own one it joined)
  # with `Repo.rollback/1`, and that boundary answers `{:error, changeset}`.
  # Other blocks-doc types keep the logged gap of [revision-loss-silent] in
  # broadcast.ex (`Broadcast.revision_required?/1` is the one rule for both).
  defp save_upsert_revision(%Document{} = doc, type, dataset, action, opts) do
    case Broadcast.save_revision(doc, type, dataset, action, Keyword.get(opts, :user_id)) do
      {:ok, _row} ->
        :ok

      {:error, changeset} ->
        if Broadcast.revision_required?(type), do: Repo.rollback(changeset), else: :ok
    end
  end

  # Append a `paper_events` row when this upsert carries a non-empty
  # `event_type`. Decoupled from W7 — pure Postgres via
  # `Barkpark.Plugins.Bulldocs.Events`. Failures are logged, never raised.
  #
  # W1.5-C: the event inherits the saved paper document's workspace/project —
  # the paper already resolved Default-fallback (new rows) or kept its existing
  # scope (updates), so the event always lands in the paper/goal's workspace.
  # It carries the paper's `dataset_id` too (task-36581225afea4b2a).
  defp maybe_append_paper_event(attrs, slug, %Document{} = doc) do
    event_type = attrs["event_type"]

    if is_binary(event_type) and event_type != "" do
      event_attrs = %{
        "goal_id" => attrs["goal_id"],
        "paper_slug" => slug,
        "event_type" => event_type,
        "source_doc" => attrs["source_doc"],
        "payload_html" => attrs["payload_html"],
        "branch" => attrs["branch"] || "main",
        "workspace_id" => doc.workspace_id,
        "project_id" => doc.project_id,
        "dataset_id" => doc.dataset_id
      }

      case Barkpark.Plugins.Bulldocs.Events.create_event(event_attrs) do
        {:ok, _event} ->
          :ok

        {:error, reason} ->
          require Logger
          Logger.warning("paper_events append failed for #{inspect(slug)}: #{inspect(reason)}")
          :ok
      end
    else
      :ok
    end
  end

  @doc """
  Apply a single portable-doc `op` (a DocPatchOp map) to a paper's block list,
  persist the new block list + a refreshed `body_html` cache + a bumped
  streaming rev, then broadcast a **delta** frame.

  Flow mirrors the former `Barkpark.Papers.apply_block_op/3`:

    1. Load the paper. Unknown slug ⇒ `{:error, :not_found}`. An HTML-only
       paper is rejected before patching so opaque authored bytes cannot be
       replaced by an implicit empty block list.
    2. Apply via `Barkpark.PortableDoc.Patch.apply_patch/2`.
    3. Render the affected block + refresh the whole `content["body_html"]`.
    4. Persist `content["blocks"]` + `content["body_html"]` + bumped
       `content["rev"]`.
    5. Broadcast `{:paper_block, %{op_kind, block_id, fragment_html, position,
       rev}}` on the per-doc topic.

  Returns `{:ok, %{block:, fragment_html:, op_kind:, block_id:, position:,
  rev:}}` on success. When `opts[:if_rev]` is present, it must match the
  paper's current streaming revision and the final row update is atomically
  fenced; omitting it needs no revision, and the write compare-and-sets on the
  row it read, re-applying the op on a lost race (`serialize_revless/2`).
  """
  def apply_paper_block_op(slug, op, dataset \\ @paper_default_dataset, opts \\ []),
    do:
      Door.admit(fn ->
        serialize_revless(opts, &admitted_apply_paper_block_op(slug, op, dataset, &1))
      end)

  defp admitted_apply_paper_block_op(slug, op, dataset, opts)
       when is_binary(slug) and is_map(op) do
    with %Document{} = doc <- get_block_op_paper(slug, dataset, opts),
         :ok <- reject_implicit_html_conversion(doc),
         if_rev = Keyword.get(opts, :if_rev),
         :ok <- require_editor_op_revision(op, if_rev),
         :ok <- check_paper_if_rev(doc, if_rev),
         authored_blocks = get_in(doc.content || %{}, ["blocks"]) || [],
         :ok <- preflight_table_editor_ops(authored_blocks, [op]),
         {:ok, blocks} <- project_revision_fenced_ids(authored_blocks, if_rev),
         {:ok, applied_op} <- lower_editor_block_op(blocks, op),
         # Doctrine backstop (pdd-t20): the OP layer enforces the paper
         # constraint VOCABULARY (cardinality + relative order) alongside the
         # locked-placement checks Patch already runs. The PAPER declaration set
         # is passed by the caller (core stays generic, D10); D12's
         # only-when-before-valid guard keeps the legacy corpus untouched (D3).
         {:ok, patched} <-
           Patch.apply_patch(blocks, applied_op,
             constraints: Papers.Template.paper_declarations()
           ),
         # Quality-gate RATCHET (p-quality-gate): an op may not hollow OUT a
         # paper that had real content — papers publish in place, so a
         # hollowed canvas edit would BE a hollow published paper. A fresh,
         # still-hollow paper (seeded title + empty tpl-body) stays freely
         # editable: the ratchet only fires on the non-hollow → hollow edge.
         :ok <- ratchet_hollow(blocks, patched),
         # Field-loss RATCHET (pd-note-block): the same clean → lossy edge for a
         # note/card block whose prose was authored under a key the renderer
         # ignores. An already-lossy block persists; a clean one cannot be edited
         # into the lossy shape.
         :ok <- reject_new_field_loss(blocks, patched),
         # Route the op-applied list through the SAME chokepoint before
         # persisting: a NEW op-inserted block carrying no id (clients normally
         # mint ids, but the op payload is not guaranteed to) would otherwise be
         # stored id-less. `normalize_list_items` likewise canonicalizes any
         # flat-string list item the op carried (the obsidian crash fix). Both are
         # additive + idempotent — they only fill a missing id / coerce a string
         # item, never disturb an op-supplied id or a canonical inline item. Run
         # BEFORE locate so the affected block + fragment_html see the final list.
         normalized =
           patched
           |> restore_optional_tab_id_omissions(authored_blocks)
           |> Papers.KeepUntouched.shapes(authored_blocks, opts),
         # PortableDoc RATCHET (R4.5): the op may not ADD a validation error;
         # report-only until :portable_doc_refuse_new_errors is on (NewErrors).
         # Only the blocks the op touched are validated, and before sheet
         # hydration, as the batch path checks.
         :ok <- NewErrors.check_touched(blocks, normalized, doc.content),
         new_blocks = hydrate_changed_sheet_blocks(normalized, blocks, doc, dataset, slug),
         # Field-encryption CHOKEPOINT (Phase 2): encrypt marked bound block
         # values BEFORE locate/render/project, so the streaming editor stores
         # ciphertext-at-rest and the delta fragment + body_html cache redact the
         # encrypted field. No-op when nothing in the "paper" schema is marked;
         # fail closed (HIGH-3) when a marked block cannot be sealed.
         {:ok, new_blocks} <- encrypt_paper_blocks(new_blocks, dataset, doc.workspace_id),
         {:ok, affected} <- locate_paper_affected(applied_op, new_blocks),
         :ok <- table_write_or_noop(doc, op, blocks, patched, affected) do
      op_kind = Map.get(op, "op")
      rev = Papers.next_rev(doc)
      # Carry the doc's stored article marker into the render so both the
      # body_html cache and the delta fragment match the article palette.
      style = get_in(doc.content || %{}, ["style"])
      scope = [workspace_id: doc.workspace_id, project_id: doc.project_id]
      render_opts = Labels.paper_render_opts(dataset, style, scope)
      body_html = Render.render_blocks(new_blocks, render_opts)

      fragment_html =
        case affected.block do
          nil -> nil
          block -> Render.render_block(block, render_opts)
        end

      content =
        (doc.content || %{})
        |> Map.put("blocks", new_blocks)
        |> put_body_html(body_html)
        |> Map.put("rev", rev)
        # Project-on-write (Exp-P2): the SOLE writer of content[fieldName] and
        # content["body"]. Re-derives the bound-field index + body from the
        # block list we just computed, so Classic queries stay in sync with the
        # blocks and never drift. Threads the PRE-patch `blocks` as old_blocks so
        # an unbind (fieldName→nil) clears the now-orphaned content[fieldName].
        |> Projection.project(blocks, new_blocks, project_opts(render_opts, slug, doc))

      {content, title} = op_title(doc, content, blocks, new_blocks)

      changeset =
        Document.changeset(doc, %{
          "content" => content,
          "title" => title,
          "rev" => generate_rev()
        })

      case fenced_or_plain_paper_update(changeset, doc, opts) do
        {:ok, saved} ->
          # The frame carries the edit actor and whether the reader needs a
          # fresh projection before showing the block.
          frame =
            Map.merge(
              %{
                op_kind: op_kind,
                block_id: affected.block_id,
                fragment_html: fragment_html,
                reader_refetch?: Barkpark.Content.BoundValues.reader_refetch?(affected.block),
                position: affected.position,
                rev: rev
              },
              CallerContext.actor_stamp_from_opts(opts)
            )

          broadcast_paper_block(doc, slug, dataset, frame)
          enqueue_edge_projection(saved)

          # One combined change event once the editing burst settles (#40),
          # or, under `change_event: :immediate`, the frames of the event
          # written with the row.
          ChangeEvents.after_op(saved, doc.rev, doc.rev, opts)

          {:ok,
           %{
             block: affected.block,
             fragment_html: fragment_html,
             op_kind: op_kind,
             block_id: affected.block_id,
             position: affected.position,
             rev: rev
           }}

        {:error, changeset} ->
          {:error, changeset}
      end
    else
      nil -> {:error, :not_found}
      {:table_noop, receipt} -> {:ok, receipt}
      {:error, _reason} = err -> err
    end
  end

  @doc """
  Apply a LIST of portable-doc ops to a paper's block list **atomically** —
  the batch twin of `apply_paper_block_op/4`.

  All-or-nothing: the ops fold over the paper's block list in order; the FIRST
  op that fails halts the fold and the function returns the error with the
  paper **UNCHANGED** (no Repo write, no rev bump, no broadcast). Only when
  every op applies cleanly is the result persisted **once** (one row update,
  one rev bump) and a single delta frame broadcast.

  Flow:

    1. Load the paper (scoped). Unknown slug ⇒ `{:error, :not_found}`. An
       HTML-only paper is rejected before the fold, preserving its authored
       bytes and revision without a write.
    2. Fold the ops through `Barkpark.PortableDoc.Patch.apply_patch/2`,
       collecting each op's affected block id against the intermediate state.
       Halt + return `{:error, reason}` on the first failure (the same tagged
       tuples `apply_paper_block_op/4` surfaces), leaving the paper untouched.
    3. On full success: render the new block list, refresh the `body_html`
       cache, project-on-write, bump `content["rev"]` once, persist once.
    4. Broadcast one `{:paper_block, …}` delta frame carrying the new rev and
       the list of affected block ids.

  Returns `{:ok, %{slug:, op_count:, rev:, block_ids:}}` on success — the
  MINIMAL batch receipt (no per-op fragment_html). An empty `ops` list is a
  no-op that still loads the paper and returns the receipt at the current rev
  with `op_count: 0` and no block_ids, without writing.
  """
  def apply_paper_block_ops(slug, ops, dataset \\ @paper_default_dataset, opts \\ []),
    do:
      Door.admit(fn ->
        serialize_revless(opts, &admitted_apply_paper_block_ops(slug, ops, dataset, &1))
      end)

  defp admitted_apply_paper_block_ops(slug, ops, dataset, opts)
       when is_binary(slug) and is_list(ops) do
    with :ok <- require_editor_ops_revision(ops, Keyword.get(opts, :if_rev)),
         {:ok, opts} <- normalize_canvas_run_opts(opts),
         %Document{} = doc <- get_block_op_paper(slug, dataset, opts),
         {:ok, receipt, effects} <-
           SavedCheck.batch(opts, doc, fn ->
             persist_paper_block_ops(doc, slug, ops, dataset, opts)
           end) do
      run_paper_batch_effects(effects, dataset, opts)
      {:ok, receipt}
    else
      nil -> {:error, :not_found}
      {:error, _reason} = err -> err
    end
  end

  @doc """
  Apply one request-identified paper-op batch once within the idempotency
  store's bounded retention window (24 hours by default; the editor retries for
  at most one hour).

  The request id is scoped to the physical paper row, its complete tenant
  identity, and the authenticated principal. The ops plus `:if_rev` form the
  payload fingerprint. A matching retry returns the original receipt without
  rechecking the now-stale revision and without repeating post-commit effects;
  reuse for different input fails closed. This facade must own its transaction
  boundary so those effects run only after the actual commit; calling it from
  an already-open transaction is rejected before any read, claim, or mutation.
  """
  def apply_paper_block_ops_once(slug, ops, dataset, request_id, principal_key, opts \\ []),
    do:
      Door.admit(fn ->
        admitted_apply_paper_block_ops_once(slug, ops, dataset, request_id, principal_key, opts)
      end)

  defp admitted_apply_paper_block_ops_once(slug, ops, dataset, request_id, principal_key, opts)
       when is_binary(slug) and is_list(ops) and is_binary(dataset) and is_list(opts) do
    with false <- Repo.in_transaction?(),
         {:ok, request_id} <- normalize_paper_ops_request_id(request_id),
         {:ok, principal_key} <- normalize_paper_ops_principal(principal_key),
         :ok <- require_editor_ops_revision(ops, Keyword.get(opts, :if_rev)),
         {:ok, opts} <- normalize_canvas_run_opts(opts),
         %Document{} = doc <- get_block_op_paper(slug, dataset, opts) do
      key_hash = paper_ops_key_hash(doc, request_id, principal_key)
      exact_scope = "paper_ops:v1:" <> paper_ops_payload_fingerprint(ops, opts)

      Repo.transaction(fn ->
        case IdempotencyStore.claim_exact(key_hash, exact_scope) do
          :claimed ->
            maybe_after_idempotency_claim(opts)

            case get_block_op_paper(slug, dataset, opts) do
              %Document{id: current_id} = current_doc when current_id == doc.id ->
                case persist_paper_block_ops(current_doc, slug, ops, dataset, opts) do
                  {:ok, receipt, effects} ->
                    maybe_before_idempotency_complete(opts)

                    with {:ok, receipt} <-
                           SavedCheck.scoped_receipt(opts, current_doc, receipt, effects),
                         :ok <- IdempotencyStore.complete_exact(key_hash, exact_scope, receipt) do
                      {:applied, receipt, effects}
                    else
                      {:error, reason} -> Repo.rollback(reason)
                    end

                  {:error, reason} ->
                    Repo.rollback(reason)
                end

              _ ->
                Repo.rollback(:not_found)
            end

          {:replay, stored_receipt} ->
            case normalize_stored_paper_ops_receipt(stored_receipt, opts[:bpml_view]) do
              {:ok, receipt} -> {:replayed, receipt}
              {:error, reason} -> Repo.rollback(reason)
            end

          :in_progress ->
            Repo.rollback(:idempotency_in_progress)

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, {:applied, receipt, effects}} ->
          run_paper_batch_effects(effects, dataset, opts)
          {:ok, receipt, :applied}

        {:ok, {:replayed, receipt}} ->
          {:ok, receipt, :replayed}

        {:error, reason} ->
          {:error, reason}
      end
    else
      true -> {:error, :paper_ops_nested_transaction_unsupported}
      nil -> {:error, :not_found}
      {:error, _reason} = err -> err
    end
  end

  defp admitted_apply_paper_block_ops_once(
         _slug,
         _ops,
         _dataset,
         _request_id,
         _principal_key,
         _opts
       ),
       do: {:error, :invalid_paper_ops_request}

  @doc """
  Apply one server-authorized contextual history continuation exactly once.

  `history_ref` names a completed Paper mutation receipt in the same physical
  document and principal scope. The stored private continuation is revalidated
  and applied to the current authoritative block tree; no inverse patch is
  accepted from the caller. Each continuation may be consumed only once, while
  an exact retry of the consuming request replays its immutable receipt.
  """
  def apply_paper_contextual_history_once(
        slug,
        history_ref,
        action,
        dataset,
        request_id,
        principal_key,
        opts \\ []
      ),
      do:
        Door.admit(fn ->
          admitted_apply_paper_contextual_history_once(
            slug,
            history_ref,
            action,
            dataset,
            request_id,
            principal_key,
            opts
          )
        end)

  defp admitted_apply_paper_contextual_history_once(
         slug,
         history_ref,
         action,
         dataset,
         request_id,
         principal_key,
         opts
       )
       when is_binary(slug) and is_binary(history_ref) and is_binary(action) and
              is_binary(dataset) and is_binary(request_id) and is_list(opts) do
    with false <- Repo.in_transaction?(),
         {:ok, history_ref} <- normalize_paper_ops_request_id(history_ref),
         {:ok, request_id} <- normalize_paper_ops_request_id(request_id),
         true <- history_ref != request_id,
         {:ok, action} <- normalize_contextual_history_action(action),
         {:ok, principal_key} <- normalize_paper_ops_principal(principal_key),
         :ok <- require_contextual_history_revision(opts),
         {:ok, opts} <- normalize_canvas_run_opts(opts),
         :ok <- reject_contextual_history_canvas_context(opts),
         %Document{} = doc <- get_block_op_paper(slug, dataset, opts) do
      action_hash = paper_ops_key_hash(doc, request_id, principal_key)
      history_hash = paper_ops_key_hash(doc, history_ref, principal_key)

      action_scope =
        "paper_contextual_history:v1:" <>
          contextual_history_payload_fingerprint(history_ref, action, opts)

      consumption_hash = contextual_history_consumption_hash(doc, history_ref, principal_key)
      consumption_scope = "paper_contextual_history_consumption:v1"

      Repo.transaction(fn ->
        case IdempotencyStore.claim_exact(action_hash, action_scope) do
          :claimed ->
            maybe_after_idempotency_claim(opts)

            with {:ok, stored_receipt} <-
                   IdempotencyStore.lookup_completed_exact(
                     history_hash,
                     ["paper_ops:v1:", "paper_block_form:v1:", "paper_contextual_history:v1:"],
                     3_600
                   ),
                 {:ok, predecessor_receipt} <-
                   normalize_stored_paper_ops_receipt(stored_receipt),
                 {:ok, history} <- contextual_history_from_receipt(predecessor_receipt),
                 :ok <- require_contextual_history_action(history, action),
                 :ok <- claim_contextual_history_consumption(consumption_hash, consumption_scope),
                 %Document{} = current_doc <- lock_paper_physical_row(doc.id),
                 true <- same_paper_physical_scope?(current_doc, doc),
                 {:ok, receipt, effects} <-
                   persist_paper_contextual_history(
                     current_doc,
                     slug,
                     history,
                     dataset,
                     opts
                   ) do
              maybe_before_idempotency_complete(opts)

              with :ok <-
                     IdempotencyStore.complete_exact(consumption_hash, consumption_scope, %{
                       history_ref: history_ref
                     }),
                   :ok <- IdempotencyStore.complete_exact(action_hash, action_scope, receipt) do
                {:applied, receipt, effects}
              else
                {:error, reason} -> Repo.rollback(reason)
              end
            else
              false -> Repo.rollback(:not_found)
              nil -> Repo.rollback(:not_found)
              {:error, reason} -> Repo.rollback(reason)
            end

          {:replay, stored_receipt} ->
            case normalize_stored_paper_ops_receipt(stored_receipt) do
              {:ok, receipt} -> {:replayed, receipt}
              {:error, reason} -> Repo.rollback(reason)
            end

          :in_progress ->
            Repo.rollback(:idempotency_in_progress)

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, {:applied, receipt, effects}} ->
          run_paper_batch_effects(effects, dataset, opts)
          {:ok, receipt, :applied}

        {:ok, {:replayed, receipt}} ->
          {:ok, receipt, :replayed}

        {:error, reason} ->
          {:error, reason}
      end
    else
      true -> {:error, :paper_contextual_history_nested_transaction_unsupported}
      false -> {:error, :invalid_paper_contextual_history_request}
      nil -> {:error, :not_found}
      {:error, _reason} = err -> err
    end
  end

  defp admitted_apply_paper_contextual_history_once(
         _slug,
         _history_ref,
         _action,
         _dataset,
         _request_id,
         _principal_key,
         _opts
       ),
       do: {:error, :invalid_paper_contextual_history_request}

  @doc """
  Resolve trusted server-owned block-form source against the revision-accepted
  paper blocks and apply the resulting non-empty op batch exactly once.

  The idempotency payload is the raw form source, not the derived ops. A replay
  therefore returns its stored receipt without invoking the resolver or
  rechecking the now-stale revision.
  """
  def apply_paper_block_form_once(
        slug,
        source_tag,
        source_params,
        dataset,
        request_id,
        principal_key,
        resolver,
        opts \\ []
      ),
      do:
        Door.admit(fn ->
          admitted_apply_paper_block_form_once(
            slug,
            source_tag,
            source_params,
            dataset,
            request_id,
            principal_key,
            resolver,
            opts
          )
        end)

  defp admitted_apply_paper_block_form_once(
         slug,
         source_tag,
         source_params,
         dataset,
         request_id,
         principal_key,
         resolver,
         opts
       )
       when is_binary(slug) and is_binary(source_tag) and source_tag != "" and
              is_map(source_params) and is_binary(dataset) and is_function(resolver, 1) and
              is_list(opts) do
    with false <- Repo.in_transaction?(),
         {:ok, request_id} <- normalize_paper_ops_request_id(request_id),
         {:ok, principal_key} <- normalize_paper_ops_principal(principal_key),
         {:ok, opts} <- normalize_canvas_run_opts(opts),
         %Document{} = doc <- get_block_op_paper(slug, dataset, opts) do
      key_hash = paper_ops_key_hash(doc, request_id, principal_key)

      exact_scope =
        "paper_block_form:v1:" <> block_form_payload_fingerprint(source_tag, source_params, opts)

      Repo.transaction(fn ->
        case IdempotencyStore.claim_exact(key_hash, exact_scope) do
          :claimed ->
            maybe_after_idempotency_claim(opts)

            with %Document{id: current_id} = current_doc <-
                   get_block_op_paper(slug, dataset, opts),
                 true <- current_id == doc.id,
                 {:ok, ops} <- resolve_paper_block_form(current_doc, resolver, opts),
                 {:ok, receipt, effects} <-
                   persist_paper_block_ops(
                     current_doc,
                     slug,
                     ops,
                     dataset,
                     opts,
                     trusted_empty_block_form_op?(ops)
                   ) do
              maybe_before_idempotency_complete(opts)

              case IdempotencyStore.complete_exact(key_hash, exact_scope, receipt) do
                :ok -> {:applied, receipt, effects}
                {:error, reason} -> Repo.rollback(reason)
              end
            else
              false -> Repo.rollback(:not_found)
              nil -> Repo.rollback(:not_found)
              {:error, reason} -> Repo.rollback(reason)
            end

          {:replay, stored_receipt} ->
            case normalize_stored_paper_ops_receipt(stored_receipt) do
              {:ok, receipt} -> {:replayed, receipt}
              {:error, reason} -> Repo.rollback(reason)
            end

          :in_progress ->
            Repo.rollback(:idempotency_in_progress)

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, {:applied, receipt, effects}} ->
          run_paper_batch_effects(effects, dataset, opts)
          {:ok, receipt, :applied}

        {:ok, {:replayed, receipt}} ->
          {:ok, receipt, :replayed}

        {:error, reason} ->
          {:error, reason}
      end
    else
      true -> {:error, :paper_ops_nested_transaction_unsupported}
      nil -> {:error, :not_found}
      {:error, _reason} = err -> err
    end
  end

  defp admitted_apply_paper_block_form_once(
         _slug,
         _source_tag,
         _source_params,
         _dataset,
         _request_id,
         _principal_key,
         _resolver,
         _opts
       ),
       do: {:error, :invalid_block_form_request}

  defp resolve_paper_block_form(%Document{} = doc, resolver, opts) do
    with if_rev = Keyword.get(opts, :if_rev),
         :ok <- check_paper_block_form_rev(doc, if_rev),
         {:ok, blocks} <- resolve_batch_paper_blocks(doc, if_rev),
         {:ok, blocks} <- project_revision_fenced_ids(blocks, if_rev) do
      normalize_paper_block_form_resolution(resolver.(blocks))
    end
  end

  defp normalize_paper_block_form_resolution({:ok, ops})
       when is_list(ops) and ops != [] do
    if Enum.all?(ops, &is_map/1), do: {:ok, ops}, else: {:error, :invalid_block_form_resolution}
  end

  defp normalize_paper_block_form_resolution({:error, reason}), do: {:error, reason}

  defp normalize_paper_block_form_resolution(_other),
    do: {:error, :invalid_block_form_resolution}

  defp check_paper_block_form_rev(_doc, nil), do: {:error, :precondition_failed}
  defp check_paper_block_form_rev(doc, if_rev), do: check_paper_if_rev(doc, if_rev)

  defp trusted_empty_block_form_op?([
         %{"op" => "patch-block", "id" => id, "patch" => patch} = op
       ])
       when is_binary(id) and is_map(patch) and map_size(patch) == 0 do
    map_size(op) == 3 and String.trim(id) != ""
  end

  defp trusted_empty_block_form_op?(_ops), do: false

  defp persist_paper_block_ops(
         %Document{} = doc,
         slug,
         ops,
         dataset,
         opts,
         trusted_form_noop? \\ false
       ) do
    with if_rev = Keyword.get(opts, :if_rev),
         :ok <- require_editor_ops_revision(ops, if_rev),
         :ok <- check_paper_if_rev(doc, if_rev),
         {:ok, authored_blocks} <- resolve_batch_paper_blocks(doc, if_rev),
         :ok <- preflight_table_editor_ops(authored_blocks, ops),
         blocks = project_batch_ids(authored_blocks, if_rev),
         {:ok, folded, block_ids} <- fold_paper_ops_in_context(blocks, ops, opts),
         no_op? =
           ops == [] or
             (folded == blocks and
                (trusted_form_noop? or Enum.all?(ops, &table_editor_op?/1))),
         {:ok, new_blocks, rev, effects} <-
           persist_paper_block_result(
             doc,
             slug,
             blocks,
             folded,
             block_ids,
             dataset,
             opts,
             no_op?,
             false,
             authored_blocks
           ) do
      receipt = %{
        slug: slug,
        op_count: if(no_op?, do: 0, else: length(ops)),
        rev: rev,
        block_ids: if(no_op?, do: [], else: block_ids)
      }

      history_before = restore_optional_tab_id_omissions(blocks, authored_blocks)

      {:ok, maybe_capture_contextual_history(receipt, history_before, new_blocks, ops, opts),
       effects}
    else
      {:error, _reason} = err -> err
    end
  end

  defp persist_paper_contextual_history(doc, slug, history, dataset, opts) do
    with if_rev = Keyword.fetch!(opts, :if_rev),
         :ok <- check_paper_if_rev(doc, if_rev),
         {:ok, blocks} <- resolve_contextual_history_blocks(doc),
         {:ok, folded, next_history} <- ContextualHistory.apply(blocks, history),
         # Only the server can turn a stored continuation into a verified target.
         opts =
           if(opts[:bpml_view] == :history,
             do: Keyword.put(opts, :bpml_view, {:history, {doc.rev, folded}}),
             else: opts
           ),
         block_id = get_in(history, ["target", "id"]),
         {:ok, _new_blocks, rev, effects} <-
           persist_paper_block_result(
             doc,
             slug,
             blocks,
             folded,
             [block_id],
             dataset,
             opts,
             false,
             true
           ) do
      {:ok,
       %{
         slug: slug,
         op_count: 1,
         rev: rev,
         block_ids: [block_id],
         contextual_history: next_history
       }, effects}
    end
  end

  # Shared post-fold persistence spine for ordinary batches and contextual
  # history. In particular, history restoration still crosses every Paper
  # ratchet, normalization/encryption chokepoint, projection, and write fence.
  defp persist_paper_block_result(
         %Document{} = doc,
         slug,
         blocks,
         folded,
         block_ids,
         dataset,
         opts,
         no_op?,
         strict_result?,
         authored_blocks \\ nil
       ) do
    # Same quality-gate RATCHET as the single-op path, applied to the atomic
    # batch RESULT: the whole batch is refused (paper unchanged) when it would
    # hollow out a non-hollow paper.
    with :ok <- ratchet_hollow(blocks, folded),
         # Same field-loss RATCHET as the single-op path, on the atomic batch
         # RESULT: the whole batch is refused (paper unchanged) when it would
         # newly strand a note/card block's prose under an unread key.
         :ok <- reject_new_field_loss(blocks, folded),
         # Same chokepoint as the single-op path: an op-inserted block lacking an
         # id is filled, and any flat-string list item is canonicalized, before
         # persistence. Both additive + idempotent, so a batch of well-formed
         # (id-bearing, canonical-item) ops is byte-identical through it.
         normalized =
           folded
           |> maybe_restore_optional_tab_id_omissions(authored_blocks)
           |> Papers.KeepUntouched.shapes(authored_blocks, opts),
         # Same PortableDoc RATCHET as the single-op path, on the batch RESULT.
         :ok <- NewErrors.check_touched(blocks, normalized, doc.content),
         # Field-encryption CHOKEPOINT (Phase 2): same as the single-op path —
         # encrypt marked bound block values before render/project/persist so the
         # batch write stores ciphertext-at-rest. No-op for an unmarked schema;
         # fail closed (HIGH-3) when a marked block cannot be sealed.
         {:ok, new_blocks} <- encrypt_paper_blocks(normalized, dataset, doc.workspace_id),
         :ok <- require_exact_contextual_history_result(folded, new_blocks, strict_result?) do
      if no_op? do
        # Trusted block forms and private Table intents still pass through
        # revision/context/Patch fences before sharing the empty-batch receipt:
        # current rev, no write or broadcast. Canonical ops keep their semantics.
        with :ok <- check_paper_view(doc, doc.content, opts, :cas),
             do: {:ok, normalized, paper_current_rev(doc), nil}
      else
        new_blocks = hydrate_changed_sheet_blocks(new_blocks, blocks, doc, dataset, slug)
        rev = Papers.next_rev(doc)
        style = get_in(doc.content || %{}, ["style"])
        scope = [workspace_id: doc.workspace_id, project_id: doc.project_id]
        render_opts = Labels.paper_render_opts(dataset, style, scope)
        body_html = Render.render_blocks(new_blocks, render_opts)

        content =
          (doc.content || %{})
          |> Map.put("blocks", new_blocks)
          |> put_body_html(body_html)
          |> Map.put("rev", rev)
          # Pre-patch `blocks` as old_blocks: a batch that unbinds a field
          # clears the orphan content[fieldName]; non-unbind ops ⇒ dropped == [].
          |> Projection.project(blocks, new_blocks, project_opts(render_opts, slug, doc))

        {content, title} = op_title(doc, content, blocks, new_blocks)

        changeset =
          Document.changeset(doc, %{
            "content" => content,
            "title" => title,
            "rev" => generate_rev()
          })

        case fenced_or_plain_paper_update(changeset, doc, opts) do
          {:ok, saved} ->
            :ok = Papers.PushRevision.record(doc, saved, dataset, opts)
            # Same actor stamp as the single-op frame (slice 4), same posture:
            # server-side, additive, ignorable.
            frame =
              Map.merge(
                %{
                  op_kind: :batch,
                  block_id: List.last(block_ids),
                  block_ids: block_ids,
                  fragment_html: nil,
                  position: nil,
                  rev: rev
                },
                CallerContext.actor_stamp_from_opts(opts)
              )

            {:ok, new_blocks, rev, {saved, slug, frame, doc.rev}}

          {:error, _reason} = err ->
            err
        end
      end
    else
      {:error, _reason} = err -> err
    end
  end

  defp maybe_restore_optional_tab_id_omissions(blocks, authored) when is_list(authored),
    do: restore_optional_tab_id_omissions(blocks, authored)

  defp maybe_restore_optional_tab_id_omissions(blocks, _authored),
    do: ensure_persisted_block_ids(blocks)

  defp require_exact_contextual_history_result(blocks, blocks, true), do: :ok

  defp require_exact_contextual_history_result(_folded, _persisted, true),
    do: {:error, :history_conflict}

  defp require_exact_contextual_history_result(_folded, _persisted, false), do: :ok

  # Server-only opt-in. Hosts do not enable this until their reply adapter can
  # expose an opaque reference instead of the private before/after values.
  # Capture uses the actual persisted shapes after normalization/encryption;
  # unsupported history must never turn an accepted ordinary save into failure.
  defp maybe_capture_contextual_history(receipt, before_blocks, after_blocks, ops, opts) do
    if Keyword.get(opts, :contextual_history) == true do
      case ContextualHistory.capture(before_blocks, after_blocks, ops) do
        {:ok, history} when is_map(history) -> Map.put(receipt, :contextual_history, history)
        _ -> receipt
      end
    else
      receipt
    end
  end

  defp run_paper_batch_effects(nil, _dataset, _opts), do: :ok

  defp run_paper_batch_effects(
         {%Document{} = saved, slug, frame, previous_rev},
         dataset,
         opts
       ) do
    broadcast_paper_block(saved, slug, dataset, frame)
    enqueue_edge_projection(saved)

    # task-dba598ed804f02a5: a paper op only ever fanned out on the internal
    # `paper_topic` PubSub frame (`broadcast_paper_block/4` above) plus a
    # SETTLED change event (#40, below) — never the document-list/`doc_topic`
    # frames `Broadcast.broadcast_document_mutation/3` fires, which is what
    # `/v1/data/listen/:dataset` actually subscribes to. For the canvas's own
    # autosave (`apply_paper_block_ops/4`, called every few hundred ms while
    # typing) that settled event is deliberate — one combined event per
    # editing burst, not one per keystroke batch, and the batch frame here
    # does not carry the pre-batch rev, so the job compares against the rev
    # it finds when it fires. A single discrete HTTP call (the `:ops` route,
    # `apply_paper_block_ops_once/6`) is not a keystroke-grade burst, so it
    # opts into an IMMEDIATE event instead — `opts[:change_event] ==
    # :immediate` — matching what any other document write's listen frame
    # does: the editor hits save, the listen stream tells every other viewer
    # right away, not up to `settle_seconds/0` later.
    # barkdown#218: `ChangeEvents.write/3` records that event with the row.
    ChangeEvents.after_op(saved, previous_rev, Keyword.get(opts, :previous_rev), opts)
  end

  defp normalize_paper_ops_request_id(request_id) when is_binary(request_id) do
    case Ecto.UUID.cast(request_id) do
      {:ok, canonical} -> {:ok, canonical}
      :error -> {:error, :invalid_request_id}
    end
  end

  defp normalize_paper_ops_request_id(_), do: {:error, :invalid_request_id}

  defp normalize_paper_ops_principal(principal_key) when is_binary(principal_key) do
    case String.trim(principal_key) do
      "" -> {:error, :missing_principal}
      canonical -> {:ok, canonical}
    end
  end

  defp normalize_paper_ops_principal(_), do: {:error, :missing_principal}

  defp normalize_contextual_history_action(action) when action in ["undo", "redo"],
    do: {:ok, action}

  defp normalize_contextual_history_action(_action), do: {:error, :invalid_history_action}

  defp require_contextual_history_revision(opts) do
    case Keyword.get(opts, :if_rev) do
      revision when is_integer(revision) and revision >= 0 -> :ok
      _invalid -> {:error, :invalid_paper_contextual_history_request}
    end
  end

  # Contextual history v1 resolves its target from server-owned receipt
  # authority across the full Paper. It must not borrow a caller-provided
  # canvas run to influence echo partitioning or retained ownership without a
  # proof that the receipt target belongs to that run.
  defp reject_contextual_history_canvas_context(opts) do
    case Keyword.get(opts, :canvas_run_context) do
      nil -> :ok
      _context -> {:error, :invalid_canvas_run_context}
    end
  end

  defp contextual_history_from_receipt(%{contextual_history: history}) do
    case ContextualHistory.validate(history) do
      :ok -> {:ok, history}
      {:error, :invalid_history} -> {:error, :invalid_history}
    end
  end

  defp contextual_history_from_receipt(_receipt), do: {:error, :invalid_history}

  # Unlike an ordinary revision-fenced batch, history is not a conversion
  # door. It may change only the guarded field in an already-canonical Paper;
  # promoting legacy content.body.blocks would be an unrelated structural
  # mutation hidden inside undo/redo.
  defp resolve_contextual_history_blocks(%Document{content: %{"blocks" => blocks}})
       when is_list(blocks),
       do: {:ok, blocks}

  defp resolve_contextual_history_blocks(_doc), do: {:error, :history_conflict}

  defp require_contextual_history_action(%{"action" => action}, action), do: :ok

  defp require_contextual_history_action(_history, _action),
    do: {:error, :history_action_mismatch}

  defp claim_contextual_history_consumption(hash, scope) do
    case IdempotencyStore.claim_exact(hash, scope) do
      :claimed -> :ok
      {:replay, _receipt} -> {:error, :history_ref_consumed}
      :in_progress -> {:error, :history_ref_consumed}
      {:error, _reason} -> {:error, :history_ref_consumed}
    end
  end

  defp normalize_canvas_run_opts(opts) when is_list(opts) do
    context = Keyword.get(opts, :canvas_run_context)

    with {:ok, normalized} <- CanvasRunContext.normalize(context),
         :ok <- require_canvas_run_revision(normalized, Keyword.get(opts, :if_rev)) do
      if is_nil(normalized) do
        {:ok, Keyword.delete(opts, :canvas_run_context)}
      else
        {:ok, Keyword.put(opts, :canvas_run_context, normalized)}
      end
    end
  end

  defp require_canvas_run_revision(nil, _if_rev), do: :ok
  defp require_canvas_run_revision(_context, if_rev) when is_integer(if_rev), do: :ok
  defp require_canvas_run_revision(_context, _if_rev), do: {:error, :invalid_canvas_run_context}

  # Internal contention seam: the unboxed two-connection regression pauses the
  # winning transaction after INSERT so the losing INSERT is forced to observe
  # a genuinely in-flight Postgres uniqueness conflict. No host passes it.
  defp maybe_after_idempotency_claim(opts) do
    case Keyword.get(opts, :after_idempotency_claim) do
      fun when is_function(fun, 0) -> fun.()
      _ -> :ok
    end
  end

  # Test-only fault seam: lets the transaction regression remove/corrupt the
  # pending receipt after the document UPDATE, proving completion failure rolls
  # the document back too. Production hosts never set this option.
  defp maybe_before_idempotency_complete(opts) do
    case Keyword.get(opts, :before_idempotency_complete) do
      fun when is_function(fun, 0) -> fun.()
      _ -> :ok
    end
  end

  defp paper_ops_key_hash(%Document{} = doc, request_id, principal_key) do
    {
      "paper_ops:v1",
      doc.id,
      doc.workspace_id,
      doc.project_id,
      doc.dataset_id,
      doc.dataset,
      principal_key,
      request_id
    }
    |> deterministic_hash()
  end

  defp same_paper_physical_scope?(%Document{} = current, %Document{} = original) do
    {
      current.id,
      current.doc_id,
      current.type,
      current.workspace_id,
      current.project_id,
      current.dataset_id,
      current.dataset
    } ===
      {
        original.id,
        original.doc_id,
        original.type,
        original.workspace_id,
        original.project_id,
        original.dataset_id,
        original.dataset
      }
  end

  defp lock_paper_physical_row(id) do
    Repo.one(from(d in Document, where: d.id == ^id, lock: "FOR UPDATE"))
  end

  defp paper_ops_payload_fingerprint(ops, opts) do
    case Keyword.get(opts, :canvas_run_context) do
      nil -> {ops, Keyword.get(opts, :if_rev)}
      context -> {ops, Keyword.get(opts, :if_rev), context}
    end
    |> deterministic_hash()
  end

  defp contextual_history_payload_fingerprint(history_ref, action, opts) do
    case Keyword.get(opts, :canvas_run_context) do
      nil -> {history_ref, action, Keyword.fetch!(opts, :if_rev)}
      context -> {history_ref, action, Keyword.fetch!(opts, :if_rev), context}
    end
    |> deterministic_hash()
  end

  defp contextual_history_consumption_hash(%Document{} = doc, history_ref, principal_key) do
    {
      "paper_contextual_history_consumption:v1",
      doc.id,
      doc.workspace_id,
      doc.project_id,
      doc.dataset_id,
      doc.dataset,
      principal_key,
      history_ref
    }
    |> deterministic_hash()
  end

  defp document_op_key_hash(
         %Document{} = doc,
         target_doc_id,
         type,
         request_id,
         principal_key
       ) do
    {
      "document_op:v1",
      target_doc_id,
      type,
      doc.workspace_id,
      doc.project_id,
      doc.dataset_id,
      doc.dataset,
      principal_key,
      request_id
    }
    |> deterministic_hash()
  end

  defp document_op_payload_fingerprint(op, opts) do
    {op, Keyword.get(opts, :if_rev)}
    |> deterministic_hash()
  end

  defp block_form_payload_fingerprint(source_tag, source_params, opts) do
    case Keyword.get(opts, :canvas_run_context) do
      nil -> {source_tag, source_params, Keyword.get(opts, :if_rev)}
      context -> {source_tag, source_params, Keyword.get(opts, :if_rev), context}
    end
    |> deterministic_hash()
  end

  defp deterministic_hash(term) do
    term
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp normalize_stored_paper_ops_receipt(stored, view \\ nil)

  defp normalize_stored_paper_ops_receipt(
         %{
           "slug" => slug,
           "op_count" => op_count,
           "rev" => rev,
           "block_ids" => block_ids
         } = stored,
         view
       )
       when is_binary(slug) and is_integer(op_count) and is_integer(rev) and
              is_list(block_ids) do
    receipt = %{slug: slug, op_count: op_count, rev: rev, block_ids: block_ids}

    # The idempotency key already binds the ops and ifRev. A retry without
    # the original read may recover the write outcome, never its proof.
    receipt =
      if is_binary(view) and stored["bpml_read"] == view do
        Map.merge(receipt, %{bpml_read: view, bpml_view: stored["bpml_view"]})
      else
        receipt
      end

    case Map.fetch(stored, "contextual_history") do
      :error ->
        {:ok, receipt}

      {:ok, history} ->
        case ContextualHistory.validate(history) do
          :ok -> {:ok, Map.put(receipt, :contextual_history, history)}
          _ -> {:error, :idempotency_receipt_invalid}
        end
    end
  end

  defp normalize_stored_paper_ops_receipt(_, _),
    do: {:error, :idempotency_receipt_invalid}

  defp normalize_stored_document_op_receipt(
         %{
           "block" => block,
           "block_id" => block_id,
           "op_kind" => op_kind,
           "position" => position,
           "written_doc_id" => written_doc_id,
           "written_row_id" => written_row_id,
           "rev" => rev
         } = stored
       )
       when (is_map(block) or is_nil(block)) and (is_binary(block_id) or is_nil(block_id)) and
              is_binary(op_kind) and (is_integer(position) or is_nil(position)) and
              is_binary(written_doc_id) and is_binary(written_row_id) and is_binary(rev) do
    receipt = %{
      block: block,
      block_id: block_id,
      op_kind: op_kind,
      position: position,
      written_doc_id: written_doc_id,
      written_row_id: written_row_id,
      rev: rev
    }

    receipt = put_document_snapshot_order(receipt, stored["snapshot_order"])

    case Map.get(stored, "no_op", false) do
      false -> {:ok, receipt}
      true -> {:ok, Map.put(receipt, :no_op, true)}
      _other -> {:error, :idempotency_receipt_invalid}
    end
  end

  defp normalize_stored_document_op_receipt(_),
    do: {:error, :idempotency_receipt_invalid}

  defp complete_document_op(key_hash, exact_scope, receipt, row_id, opts) do
    maybe_before_idempotency_complete(opts)
    receipt = put_document_snapshot_order(receipt, opts[:snapshot_order])

    case IdempotencyStore.complete_exact(key_hash, exact_scope, receipt) do
      :ok -> document_op_applied_result(receipt, row_id)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp put_document_snapshot_order(receipt, nil), do: receipt
  defp put_document_snapshot_order(receipt, order), do: Map.put(receipt, :snapshot_order, order)

  defp finish_document_op_transaction(
         {:ok, {:applied, receipt, {{:ok, %Document{} = saved}, payload}}},
         _dataset,
         _previous_doc,
         _opts
       ) do
    Broadcast.flush_deferred_broadcasts()
    _ = Writer.finish_deferred_after_save({:ok, saved}, payload)
    {:ok, receipt, :applied}
  end

  defp finish_document_op_transaction(
         {:ok, {:applied, %{no_op: true} = receipt, nil}},
         _dataset,
         _previous_doc,
         _opts
       ) do
    Broadcast.clear_deferred_broadcasts()
    Writer.clear_deferred_after_save()
    {:ok, receipt, :applied}
  end

  defp finish_document_op_transaction(
         {:ok, {:replayed, receipt}},
         _dataset,
         _previous_doc,
         _opts
       ) do
    Broadcast.clear_deferred_broadcasts()
    Writer.clear_deferred_after_save()
    {:ok, receipt, :replayed}
  end

  defp finish_document_op_transaction({:error, reason}, _dataset, _previous_doc, _opts) do
    Broadcast.clear_deferred_broadcasts()
    Writer.clear_deferred_after_save()
    {:error, reason}
  end

  defp document_op_applied_result(
         %{no_op: true, written_row_id: row_id} = receipt,
         current_row_id
       )
       when row_id == current_row_id do
    case Writer.take_deferred_after_save() do
      nil -> {:applied, receipt, nil}
      _unexpected -> Repo.rollback(:document_after_save_effect_unexpected)
    end
  end

  defp document_op_applied_result(%{no_op: true}, _current_row_id),
    do: Repo.rollback(:idempotency_target_replaced)

  defp document_op_applied_result(receipt, _current_row_id) do
    case Writer.take_deferred_after_save() do
      {{:ok, %Document{id: row_id}}, _payload} = deferred
      when row_id == receipt.written_row_id ->
        {:applied, receipt, deferred}

      _ ->
        Repo.rollback(:document_after_save_effect_missing)
    end
  end

  # Atomic fold: thread the block list through each op via Patch.apply_patch/2,
  # collecting the affected block id per op against the post-op state. Halts on
  # the first failure (returning that op's tagged error) so a partial batch is
  # never persisted. Affected ids are de-duped while preserving first-seen order.
  defp fold_paper_ops_in_context(blocks, ops, opts) do
    case Keyword.get(opts, :canvas_run_context) do
      nil ->
        fold_paper_ops(blocks, ops)

      %{container_kind: "document"} = context ->
        # The segment owns local ordering, but locks and declarations belong to
        # the whole Paper. Check the spliced result before any write can occur.
        with {:ok, folded, ids} <-
               CanvasRunContext.map_run(blocks, context, &fold_paper_ops(&1, ops, [])),
             {:ok, folded} <-
               Patch.validate_result(blocks, folded, %{"op" => "canvas-run"},
                 constraints: Papers.Template.paper_declarations()
               ) do
          {:ok, folded, ids}
        end

      context ->
        CanvasRunContext.map_run(blocks, context, fn run_blocks ->
          fold_paper_ops(run_blocks, ops, [])
        end)
    end
  end

  # The editor addresses legacy rows through the same deterministic projection
  # it renders. Resolve those IDs only after the stored revision has passed its
  # fence. Projection is pure; refusal and empty batches still write nothing.
  defp project_revision_fenced_ids(blocks, if_rev) when not is_nil(if_rev),
    do: project_block_ids_for_edit_safely(blocks)

  defp project_revision_fenced_ids(blocks, _if_rev), do: {:ok, blocks}

  defp project_batch_ids(blocks, nil), do: blocks

  defp project_batch_ids(blocks, _if_rev), do: project_block_ids_for_edit(blocks)

  defp fold_paper_ops(blocks, ops, constraints \\ Papers.Template.paper_declarations()) do
    # Doctrine backstop (pdd-t20): thread the PAPER constraint declarations into
    # every op of the atomic fold, so a batch op that breaks a cardinality /
    # relative-order rule halts the fold exactly like a locked-block op (the
    # paper stays UNCHANGED). Same declaration set as the single-op path.
    Enum.reduce_while(ops, {:ok, blocks, [], []}, fn op, {:ok, acc, ids, applied} ->
      # HOIST (PDS-D458): `ensure_block_ids` runs PER OP, inside the fold, not
      # once after it. Two defects share this one root — the batch used to read
      # its receipt one step BEFORE the id existed, and to thread a still-id-less
      # block into the next op:
      #
      #   1. RECEIPT. `locate_paper_affected` reads the id out of the post-op
      #      list. Minting after the fold meant an id-less append/insert-after
      #      located a `nil` block_id, the `nil -> ids` clause below dropped it,
      #      and the batch answered `{"ok":true,…,"block_ids":[]}` about a block
      #      it HAD minted and persisted — `ok: true` withholding the only
      #      addressable identifier it created. The single-op path (:582) always
      #      minted before locate and reported it correctly; the two shapes of
      #      one route disagreed.
      #   2. COLLISION. `Patch`'s duplicate guard is `id_exists?(blocks, block_id
      #      (block))`, and `block_id/1` is a bare `Map.get` — so an id-less
      #      block asks "does any block have id nil?". With minting deferred, the
      #      FIRST id-less append left a nil-id block in the accumulator and the
      #      SECOND one collided with it: 422 `duplicate_id` on a batch with no
      #      duplicates. Minting per op leaves no nil-id block in `acc`, so the
      #      real duplicate check (a literal id already present) still fires and
      #      the phantom one cannot.
      #
      # Additive + idempotent, exactly as at the other chokepoints: a batch of
      # id-bearing ops is byte-identical through it, and the post-fold
      # `ensure_block_ids` at the caller is then a no-op that stays as the
      # belt-and-braces chokepoint.
      with {:ok, applied_op} <- lower_editor_block_op(acc, op),
           {:ok, patched} <-
             Patch.apply_patch(acc, applied_op,
               constraints: constraints,
               duplicates: {:batch, blocks}
             ),
           next = ensure_block_ids(patched),
           {:ok, affected} <- locate_paper_affected(applied_op, next) do
        new_ids =
          case affected.block_id do
            nil -> ids
            id -> if id in ids, do: ids, else: ids ++ [id]
          end

        {:cont, {:ok, next, new_ids, [applied_op | applied]}}
      else
        {:error, _reason} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, folded, ids, applied} ->
        with :ok <- Patch.refuse_new_duplicates(blocks, folded, Enum.reverse(applied)) do
          {:ok, folded, ids}
        end

      {:error, _reason} = err ->
        err
    end
  end

  # The CURRENT streaming rev (no bump) — used by the empty-batch no-op receipt.
  defp paper_current_rev(%Document{content: content}) when is_map(content) do
    case Map.get(content, "rev") do
      n when is_integer(n) -> n
      _ -> 0
    end
  end

  defp paper_current_rev(_), do: 0

  defp reject_implicit_html_conversion(%Document{content: content}) when is_map(content) do
    case {Map.get(content, "blocks"), Map.get(content, "body_html")} do
      {blocks, _html} when is_list(blocks) -> :ok
      {_no_blocks, html} when is_binary(html) -> {:error, {:halted, @html_conversion_message}}
      _ -> :ok
    end
  end

  defp reject_implicit_html_conversion(_doc), do: :ok

  # A small legacy cohort stores its authoritative PortableDoc list under
  # content.body.blocks while also carrying the rendered body_html cache. That
  # is block-bearing content, not opaque HTML-only authorship. Permit its
  # one-time promotion to content.blocks only on the atomic batch path and only
  # when the caller supplied an optimistic revision fence. True HTML-only rows
  # remain read-only, and the single-op path remains unable to convert either
  # legacy shape implicitly.
  defp resolve_batch_paper_blocks(%Document{content: content}, if_rev) when is_map(content) do
    top_blocks = Map.get(content, "blocks")
    nested_blocks = get_in(content, ["body", "blocks"])

    cond do
      is_list(top_blocks) ->
        {:ok, top_blocks}

      is_list(nested_blocks) and not is_nil(if_rev) ->
        {:ok, nested_blocks}

      is_list(nested_blocks) ->
        {:error,
         {:halted,
          "Legacy body.blocks papers require an explicit revision-fenced batch conversion."}}

      is_binary(Map.get(content, "body_html")) ->
        {:error, {:halted, @html_conversion_message}}

      true ->
        {:ok, []}
    end
  end

  defp resolve_batch_paper_blocks(_doc, _if_rev), do: {:ok, []}

  # PROVENANCE tap for attributed batch writes (lvw-t2 accept-baseline, D4).
  # [blockops-unfenced-cas] Fenced batch persist — the write-path mirror of
  # `Writer.fenced_or_plain_update/3`. `check_paper_if_rev/2` validated the
  # client's `ifRev` against the row it READ, but a plain `Repo.update` then
  # issues `UPDATE … WHERE id = pk` (last-write-wins). Two concurrent batches
  # both holding the same base rev both pass the check; the second silently
  # CLOBBERS the first despite a satisfied precondition (lost update). When the
  # client asserted a precondition (`opts[:if_rev]` present), fence the persist
  # on the row's OPAQUE rev read at load (`doc.rev`): the write lands only if the
  # row's rev is STILL that value; otherwise 0 rows change and we surface
  # `{:error, :precondition_failed}` (→ 412) exactly as `check_paper_if_rev`
  # would. With NO `ifRev` the write is compare-and-set too (inside
  # `serialize_revless/2`, which retries the op on a lost race) and only the
  # last bounded attempt falls back to the plain `Repo.update`.
  # Desk locks cover the resulting title in both paths. Otherwise editing a
  # heading could change a locked title indirectly.
  defp fenced_or_plain_paper_update(changeset, %Document{rev: rev} = doc, opts) do
    ChangeEvents.write(doc, opts, fn ->
      attrs = Map.new(changeset.changes, fn {key, value} -> {Atom.to_string(key), value} end)

      fence =
        if is_binary(rev) and rev != "" and (opts[:if_rev] != nil or opts[@revless_cas] == true),
          do: :cas,
          else: :lock

      with :ok <- Barkpark.Content.LiveWriteGate.check(doc.doc_id, opts),
           :ok <-
             Barkpark.Content.ReadOnlyFields.check_desk(doc.type, doc, attrs, doc.dataset, opts),
           :ok <- check_paper_view(doc, attrs["content"] || doc.content, opts, fence) do
        case {fence, opts[:if_rev]} do
          # Let serialize_revless retry a lost race against the fresh row.
          {:cas, nil} ->
            case fenced_paper_update(changeset, doc, rev, opts) do
              {:error, :precondition_failed} -> {:error, :revless_conflict}
              other -> other
            end

          {:cas, _present} ->
            fenced_paper_update(changeset, doc, rev, opts)

          {:lock, _} ->
            Repo.update(changeset)
        end
      end
    end)
  end

  defp serialize_revless(opts, attempt) do
    if Keyword.get(opts, :if_rev) != nil do
      attempt.(opts)
    else
      retry_revless(attempt, Keyword.put(opts, @revless_cas, true), @revless_attempts)
    end
  end

  defp retry_revless(attempt, opts, 1), do: attempt.(Keyword.delete(opts, @revless_cas))

  # A lost race replays the attempt: its queued advisories (the PortableDoc
  # ratchet's report-only warning) go back to the snapshot so they are not
  # reported twice, nor from the losing base.
  defp retry_revless(attempt, opts, left) do
    queued = Warnings.snapshot()

    case attempt.(opts) do
      {:error, :revless_conflict} ->
        Warnings.restore(queued)
        retry_revless(attempt, opts, left - 1)

      other ->
        other
    end
  end

  defp fenced_paper_update(%Ecto.Changeset{valid?: false} = changeset, _doc, _expected, _opts),
    do: {:error, changeset}

  defp fenced_paper_update(%Ecto.Changeset{} = changeset, %Document{} = doc, expected, opts) do
    # Test seam: a 0-arity fun under `opts[:before_fenced_write]` simulates a
    # concurrent writer committing in the window between the guard read
    # (`check_paper_if_rev`) and this fenced UPDATE — the same race
    # `WriterFenceTest` drives via a `before_save` hook. No production caller
    # sets it (the ingest controller threads only `:if_rev`).
    case Keyword.get(opts, :before_fenced_write) do
      fun when is_function(fun, 0) -> fun.()
      _ -> :ok
    end

    # Set from the changeset's computed changes (encrypted content, the freshly
    # generated rev, projected title). `updated_at` is stamped here since
    # `update_all` bypasses the schema's autogenerated timestamp. The
    # `WHERE rev = expected` clause is the fence: a concurrent batch that bumped
    # the rev — already committed OR still in-flight (Postgres row-locks the
    # UPDATE until that txn commits, then re-evaluates the WHERE) — leaves 0 rows
    # matched, so a stale batch can never clobber the newer one.
    set =
      changeset.changes
      |> Map.to_list()
      |> Keyword.put_new(:updated_at, DateTime.utc_now())

    query =
      from(d in Document,
        where: d.id == ^doc.id and d.rev == ^expected,
        select: d
      )

    case Repo.update_all(query, set: set) do
      {1, [saved]} -> {:ok, saved}
      {0, _} -> {:error, :precondition_failed}
    end
  end

  # M3 optimistic-concurrency guard. When the caller supplies an `ifRev`, reject
  # the batch BEFORE applying any op unless it matches the paper's current rev.
  # Absent `ifRev` (nil) keeps the prior behaviour (always proceed). The expected
  # value may arrive as an integer or a stringified integer (the wire shape);
  # both are compared against the integer `content["rev"]`.
  defp check_paper_if_rev(doc, expected), do: Papers.check_op_rev(doc, expected)

  @doc """
  Apply a single portable-doc `op` to ANY Expectation-bearing document's block
  list (Exp-P3.2 — the generalization of `apply_paper_block_op/3` off the
  hardcoded `"paper"` type onto an arbitrary `{doc_id, type}`).

  This is the Beta block editor's write path for a non-paper document (a post):
  the same DocPatchOps the paper pane emits (`patch-block`, `insert-after`,
  `append-block`, `remove-block`, `move-block`, `replace-block`) apply to the
  document's `content["blocks"]`, then the content is re-projected
  (`Projection.project/3` — bound blocks → `content[fieldName]`, free blocks →
  `content["body"]`) and persisted through the canonical `upsert_document/4`
  path, which broadcasts `{:doc_updated,…}` + fires lifecycle hooks exactly
  like a Classic save.

  Synthesis-on-first-edit (Exp-P2/P3.1): a document with no stored
  `content["blocks"]` synthesizes its block list in memory via
  `resolve_blocks_for_edit/3`, applies the op to that, and the write persists
  the result — the first Beta edit is what materializes the blocks on disk.

  The block list is the SAME one Classic reads through projection — never a
  separate copy. Returns `{:ok, %{block, block_id, op_kind, position}}` on
  success, mirroring `apply_paper_block_op/3`'s result shape (minus the
  paper-only streaming `rev`/`fragment_html`, which the document editor does
  not stream). `opts` is forwarded to `upsert_document/4` for hook context.
  """
  @spec apply_document_block_op(String.t(), String.t(), map(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def apply_document_block_op(doc_id, type, op, dataset, opts \\ []),
    do:
      Door.admit(fn ->
        document_revless(
          opts,
          &with_document_ops_lock(doc_id, type, dataset, &1, fn opts ->
            admitted_apply_document_block_op(doc_id, type, op, dataset, opts)
          end)
        )
      end)

  # [document-revless-cas] (Run-4 concurrent-writer matrix) — the document twin
  # of [blockops-revless-cas]. A revision-LESS document block op read the row,
  # patched its block list and wrote the WHOLE content back unfenced, so two ops
  # on DIFFERENT fields of one document raced and one was silently lost (20/20
  # rounds). It keeps its API — no revision needed, never refused for a stale
  # one — but now writes fenced on the rev it read and, on a lost race, re-runs
  # on the fresh row (bounded). The last attempt falls back to the legacy plain
  # write: a pathologically hot document degrades to last-writer-wins, never to
  # an error. An op that carries `:if_rev` is untouched (it already 412s).
  @document_revless_attempts 8

  defp document_revless(opts, fun) do
    if Keyword.get(opts, :if_rev) in [nil, ""] do
      document_revless_attempt(opts, fun, @document_revless_attempts)
    else
      fun.(opts)
    end
  end

  defp document_revless_attempt(opts, fun, 1), do: fun.(opts)

  defp document_revless_attempt(opts, fun, attempts) do
    queued = Warnings.snapshot()

    case fun.(Keyword.put(opts, :document_revless_cas, true)) do
      {:error, {:rev_mismatch, _}} ->
        Warnings.restore(queued)
        document_revless_attempt(opts, fun, attempts - 1)

      other ->
        other
    end
  end

  # [document-ops-lock] task-6dd00e5b6b33c3c3 — the three document op paths
  # (single, batch, field) read the row, compare `ifRev`, fold the ops and only
  # then write. Nothing held the document between the compare and the write, so
  # two batches fenced on the same rev of a PUBLISHED document both passed the
  # compare and both inserted `drafts.<id>`: the second hit the unique index
  # and surfaced as a 422 `invalid_op` instead of a 412 with `actual`. The
  # writer's rev-fenced UPDATE only covers a draft that already exists.
  #
  # Each op now runs in one transaction that first takes a transaction-scoped
  # advisory lock keyed on the document leaf (draft and published share it), so
  # the read and the `ifRev` compare happen after any earlier op on the same
  # document has committed. The loser reads the winner's row and is refused
  # with `{:rev_mismatch, %{actual: <winner's rev>}}`.
  #
  # Discard and settlement take this same lock first. A caller that already
  # owns a transaction (`apply_document_block_op_once/7` row-locks the base
  # first) keeps its own atomicity and is not re-locked here.
  #
  # Broadcasts and `:after_save` hooks are deferred to after the commit, as in
  # `apply_document_block_op_once/7`.
  @doc false
  def with_document_ops_lock(doc_id, type, dataset, opts, fun) do
    if Repo.in_transaction?() do
      fun.(opts)
    else
      Broadcast.claim_deferred_queue()
      Writer.clear_deferred_after_save()

      try do
        Repo.transaction(fn ->
          Barkpark.Content.DocumentOpsLock.lock!(doc_id, type, dataset)

          case fun.(Keyword.put(opts, :defer_after_save, true)) do
            {:ok, result} -> {result, Writer.take_deferred_after_save()}
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
      rescue
        exception ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          reraise exception, __STACKTRACE__
      catch
        kind, reason ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          :erlang.raise(kind, reason, __STACKTRACE__)
      else
        {:ok, {result, deferred}} ->
          Broadcast.flush_deferred_broadcasts()
          finish_document_ops_after_save(deferred)
          {:ok, result}

        {:error, reason} ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          {:error, draft_forked_under(reason, doc_id, type, dataset, opts)}
      end
    end
  end

  # task-128cda41162676e3 — the mutate door forks `drafts.<id>` without this lock, so a
  # batch that read the published row can lose the draft INSERT to a mutate (the studio's
  # field save and its body batch go at once after a reconnect). The document moved under
  # the fence: answer as any stale `ifRev` is answered, with the draft's rev, not the
  # changeset error the controller can only call a 422 `invalid_op`.
  @doc false
  def draft_forked_under(
        %Ecto.Changeset{errors: errors} = changeset,
        doc_id,
        type,
        dataset,
        opts
      ) do
    with {_, meta} <- Keyword.get(errors, :doc_id),
         :unique <- Keyword.get(meta, :constraint),
         draft_id = DraftId.draft_id(DraftId.published_id(doc_id)),
         {:ok, %Document{rev: actual}} <- Content.get_document(draft_id, type, dataset, opts) do
      {:rev_mismatch, %{expected: Keyword.get(opts, :if_rev), actual: actual}}
    else
      _ -> changeset
    end
  end

  def draft_forked_under(reason, _doc_id, _type, _dataset, _opts), do: reason

  defp finish_document_ops_after_save(nil), do: :ok

  defp finish_document_ops_after_save({saved, payload}) do
    _ = Writer.finish_deferred_after_save(saved, payload)
    :ok
  end

  defp admitted_apply_document_block_op(doc_id, type, op, dataset, opts)
       when is_binary(doc_id) and is_binary(type) and is_map(op) do
    with {:ok, %Document{} = doc} <- Content.get_document(doc_id, type, dataset, opts),
         :ok <- reject_implicit_html_conversion(doc),
         if_rev = Keyword.get(opts, :if_rev),
         :ok <- require_editor_op_revision(op, if_rev),
         :ok <- check_document_if_rev(doc, if_rev),
         {:ok, authored_blocks} <- resolve_document_blocks_for_edit(doc, type, dataset),
         :ok <- preflight_table_editor_ops(authored_blocks, [op]),
         {:ok, blocks} <- project_document_op_ids(authored_blocks, if_rev),
         {:ok, applied_op} <- lower_editor_block_op(blocks, op),
         {:ok, patched} <- Patch.apply_patch(blocks, applied_op),
         # HOIST (PDS, document surface): mint ids BEFORE `locate_paper_affected`,
         # exactly as `apply_paper_block_op/4` (:816) and the batch fold (:1932)
         # already do. `locate_paper_affected` reads the affected block out of the
         # post-op list, so an id-less append/insert-after handed the RAW patched
         # list reports `block_id: nil` for a block that `upsert_document`'s own
         # chokepoint then mints and persists — the receipt withholding the id it
         # created. `ensure_block_ids/1` is idempotent and only fills a
         # missing/blank id, so the downstream chokepoint stays a byte-identical
         # no-op over this list. The no-op comparison deliberately stays on
         # `patched` (pre-mint) so a revision-fenced op over a list that was
         # ALREADY id-less on disk keeps reporting `no_op` instead of being
         # promoted to a write by the minting alone.
         new_blocks = restore_optional_tab_id_omissions(patched, authored_blocks),
         {:ok, affected} <- locate_paper_affected(applied_op, new_blocks) do
      if not is_nil(if_rev) and patched == blocks do
        document_receipt(document_no_op_receipt(doc, op, affected), doc, opts)
      else
        persist_document_block_op(
          doc,
          doc_id,
          type,
          op,
          blocks,
          new_blocks,
          affected,
          dataset,
          opts
        )
      end
    else
      {:error, :not_found} -> {:error, :not_found}
      {:error, _reason} = err -> err
    end
  end

  defp persist_document_block_op(
         doc,
         doc_id,
         type,
         op,
         blocks,
         new_blocks,
         affected,
         dataset,
         opts
       ) do
    with {:ok, saved, written_doc_id} <-
           persist_document_blocks(doc, doc_id, type, blocks, new_blocks, dataset, opts) do
      document_receipt(
        %{
          block: affected.block,
          block_id: affected.block_id,
          op_kind: Map.get(op, "op"),
          position: affected.position,
          written_doc_id: written_doc_id,
          written_row_id: saved.id,
          rev: saved.rev
        },
        saved,
        opts
      )
    end
  end

  # The one write behind both document op paths: store the new block list,
  # re-project it into the bound fields and upsert the draft.
  defp persist_document_blocks(doc, doc_id, type, blocks, new_blocks, dataset, opts) do
    content =
      (doc.content || %{})
      |> Map.put("blocks", new_blocks)
      |> Projection.project(blocks, new_blocks, doc_project_opts(dataset, type, doc))

    attrs = %{
      "doc_id" => DraftId.draft_id(DraftId.published_id(doc_id)),
      "title" => blank_to_nil(Map.get(content, "title")) || doc.title,
      "status" => doc.status,
      "content" => content
    }

    # [document-revless-cas]: fence the write on the row this attempt read —
    # only when that row IS the write target (the draft); a first fork from the
    # published row inserts the draft and has no row to fence on.
    {cas?, opts} = Keyword.pop(opts, :document_revless_cas, false)

    opts =
      if cas? and doc.doc_id == attrs["doc_id"] and is_binary(doc.rev),
        do: Keyword.put(opts, :if_rev, doc.rev),
        else: opts

    # Owner ruling #35 item 4: a bound block can set any content field, so the
    # op answers to the mutate door's guards (claim, close, plugin fences)
    # before it writes. See `Content.Mutations.ensure_content_write_guards/5`.
    # PortableDoc RATCHET (R4.5): the ops may not ADD a validation error, as on
    # the paper op paths; only the blocks they touched are validated.
    with :ok <- NewErrors.check_touched(blocks, new_blocks, doc.content),
         :ok <- Mutations.ensure_content_write_guards(type, doc, content, dataset, opts),
         {:ok, saved} <-
           Content.upsert_document(type, attrs, dataset, Keyword.put(opts, :forked_from, doc)) do
      {:ok, saved, attrs["doc_id"]}
    end
  end

  # Render the row this operation actually saved. A second read could observe
  # a later write and pair its field revisions with this receipt's older rev.
  defp document_receipt(receipt, doc, opts) do
    if schema = opts[:field_revs_schema] do
      visible = Envelope.render(doc, schema, opts[:caller_context])
      {:ok, Envelope.with_field_revs(receipt, doc, :v0_2, visible)}
    else
      {:ok, receipt}
    end
  end

  defp document_no_op_receipt(doc, op, affected) do
    %{
      block: affected.block,
      block_id: affected.block_id,
      op_kind: Map.get(op, "op"),
      position: affected.position,
      written_doc_id: doc.doc_id,
      written_row_id: doc.id,
      rev: doc.rev,
      no_op: true
    }
  end

  @doc """
  Apply an ordered batch of block ops to a document's block list in one write
  — the batch twin of `apply_document_block_op/5`.

  The ops fold in memory, each over the result of the one before, exactly as
  `apply_paper_block_ops` folds a paper batch. Any op that fails stops the
  fold and nothing is written, so the batch applies whole or not at all. The
  revision fence, draft target, re-projection and the mutate door's guards are
  the single-op path's.

  Returns `{:ok, %{results, written_doc_id, written_row_id, rev}}`, where
  `results` holds one `%{block, block_id, op_kind, position}` per op in order,
  plus `no_op: true` when a fenced batch changed nothing.
  """
  @spec apply_document_block_ops(String.t(), String.t(), [map()], String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def apply_document_block_ops(doc_id, type, ops, dataset, opts \\ []),
    do:
      Door.admit(fn ->
        document_revless(
          opts,
          &with_document_ops_lock(doc_id, type, dataset, &1, fn opts ->
            admitted_apply_document_block_ops(doc_id, type, ops, dataset, opts)
          end)
        )
      end)

  defp admitted_apply_document_block_ops(doc_id, type, ops, dataset, opts)
       when is_binary(doc_id) and is_binary(type) and is_list(ops) and ops != [] do
    with {:ok, %Document{} = doc} <- Content.get_document(doc_id, type, dataset, opts),
         :ok <- reject_implicit_html_conversion(doc),
         if_rev = Keyword.get(opts, :if_rev),
         :ok <- require_editor_ops_revision(ops, if_rev),
         :ok <- check_document_if_rev(doc, if_rev),
         {:ok, authored_blocks} <- resolve_document_blocks_for_edit(doc, type, dataset),
         :ok <- preflight_table_editor_ops(authored_blocks, ops),
         {:ok, blocks} <- project_document_op_ids(authored_blocks, if_rev),
         {:ok, folded, results} <- fold_document_ops(blocks, ops),
         no_op? = folded == blocks,
         new_blocks = restore_optional_tab_id_omissions(folded, authored_blocks) do
      if not is_nil(if_rev) and no_op? do
        document_receipt(
          %{
            results: results,
            written_doc_id: doc.doc_id,
            written_row_id: doc.id,
            rev: doc.rev,
            no_op: true
          },
          doc,
          opts
        )
      else
        with {:ok, saved, written_doc_id} <-
               persist_document_blocks(doc, doc_id, type, blocks, new_blocks, dataset, opts) do
          document_receipt(
            %{
              results: results,
              written_doc_id: written_doc_id,
              written_row_id: saved.id,
              rev: saved.rev
            },
            saved,
            opts
          )
        end
      end
    end
  end

  defp admitted_apply_document_block_ops(_doc_id, _type, _ops, _dataset, _opts),
    do: {:error, :invalid_op}

  # Ids are minted per op, as in `fold_paper_ops/3`, so each receipt names the
  # id its block was stored with and the next op never meets an id-less block.
  defp fold_document_ops(blocks, ops) do
    Enum.reduce_while(ops, {:ok, blocks, []}, fn op, {:ok, acc, results} ->
      with {:ok, applied_op} <- lower_editor_block_op(acc, op),
           {:ok, patched} <- Patch.apply_patch(acc, applied_op, duplicates: {:batch, blocks}),
           next = ensure_block_ids(patched),
           {:ok, affected} <- locate_paper_affected(applied_op, next) do
        result = %{
          block: affected.block,
          block_id: affected.block_id,
          op_kind: Map.get(op, "op"),
          position: affected.position
        }

        {:cont, {:ok, next, [{result, applied_op} | results]}}
      else
        {:error, _reason} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, folded, results} ->
        {results, applied} = results |> Enum.reverse() |> Enum.unzip()

        with :ok <- Patch.refuse_new_duplicates(blocks, folded, applied) do
          {:ok, folded, results}
        end

      {:error, _reason} = err ->
        err
    end
  end

  defp project_document_op_ids(blocks, nil), do: {:ok, blocks}
  defp project_document_op_ids(blocks, _if_rev), do: project_block_ids_for_edit_safely(blocks)

  @doc """
  Apply one request-identified Beta document block operation exactly once.

  The request identity is bound to the stable draft target, tenancy, principal,
  operation payload, and optimistic revision. The completed receipt also binds
  the physical row UUID, so deleting and recreating the same document leaf can
  never inherit an old success. Matching retries return the original receipt
  without repeating the write. This facade also owns the generic writer's
  deferred effect queue and flushes it only after commit.

  `apply_document_block_op/5` remains the compatible keyless API.
  """
  @spec apply_document_block_op_once(
          String.t(),
          String.t(),
          map(),
          String.t(),
          String.t(),
          String.t(),
          keyword()
        ) :: {:ok, map(), :applied | :replayed} | {:error, term()}
  def apply_document_block_op_once(
        doc_id,
        type,
        op,
        dataset,
        request_id,
        principal_key,
        opts \\ []
      ),
      do:
        Door.admit(fn ->
          admitted_apply_document_block_op_once(
            doc_id,
            type,
            op,
            dataset,
            request_id,
            principal_key,
            opts
          )
        end)

  defp admitted_apply_document_block_op_once(
         doc_id,
         type,
         op,
         dataset,
         request_id,
         principal_key,
         opts
       )
       when is_binary(doc_id) and is_binary(type) and is_map(op) and is_binary(dataset) and
              is_list(opts) do
    with false <- Repo.in_transaction?(),
         {:ok, request_id} <- normalize_paper_ops_request_id(request_id),
         {:ok, principal_key} <- normalize_paper_ops_principal(principal_key),
         target_doc_id = DraftId.draft_id(DraftId.published_id(doc_id)),
         {:ok, %Document{} = doc} <-
           get_document_op_base(target_doc_id, doc_id, type, dataset, opts) do
      key_hash = document_op_key_hash(doc, target_doc_id, type, request_id, principal_key)
      exact_scope = "document_op:v1:" <> document_op_payload_fingerprint(op, opts)

      # CLAIM, not merely clear: this path opens its own transaction and flushes
      # by hand in `finish_document_op_transaction/4`, so it must register as the
      # queue's owner or every webhook it defers reads as orphaned.
      Broadcast.claim_deferred_queue()
      Writer.clear_deferred_after_save()

      try do
        Repo.transaction(fn ->
          case IdempotencyStore.claim_exact(key_hash, exact_scope) do
            :claimed ->
              maybe_after_idempotency_claim(opts)

              case lock_document_op_base(target_doc_id, doc_id, type, dataset, opts) do
                {:ok, %Document{id: current_id}} when current_id == doc.id ->
                  write_opts = Keyword.put(opts, :defer_after_save, true)

                  case apply_document_block_op(doc.doc_id, type, op, dataset, write_opts) do
                    {:ok, receipt} ->
                      complete_document_op(key_hash, exact_scope, receipt, current_id, opts)

                    {:error, reason} ->
                      Repo.rollback(reason)
                  end

                _ ->
                  Repo.rollback(:not_found)
              end

            {:replay, stored_receipt} ->
              with {:ok, %Document{id: current_row_id}} <-
                     lock_document_op_base(target_doc_id, doc_id, type, dataset, opts),
                   {:ok, %{written_row_id: written_row_id} = receipt} <-
                     normalize_stored_document_op_receipt(stored_receipt) do
                if written_row_id == current_row_id do
                  {:replayed, receipt}
                else
                  Repo.rollback(:idempotency_target_replaced)
                end
              else
                {:error, reason} -> Repo.rollback(reason)
              end

            :in_progress ->
              Repo.rollback(:idempotency_in_progress)

            {:error, reason} ->
              Repo.rollback(reason)
          end
        end)
        |> finish_document_op_transaction(dataset, doc, opts)
      rescue
        exception ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          reraise exception, __STACKTRACE__
      catch
        kind, reason ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          :erlang.raise(kind, reason, __STACKTRACE__)
      end
    else
      true -> {:error, :document_op_nested_transaction_unsupported}
      {:error, _reason} = err -> err
    end
  end

  defp admitted_apply_document_block_op_once(
         _doc_id,
         _type,
         _op,
         _dataset,
         _request_id,
         _principal_key,
         _opts
       ),
       do: {:error, :invalid_document_op_request}

  @doc """
  Resolve trusted server-owned block-form source against the current generic
  document blocks and apply the derived op exactly once.

  Matching replays are keyed by the raw source and return before revision or
  resolver validation. The resolver never receives client-supplied replacement
  blocks; it receives the authoritative list reloaded inside the claim
  transaction.
  """
  def apply_document_block_form_once(
        doc_id,
        type,
        source_tag,
        source_params,
        dataset,
        request_id,
        principal_key,
        resolver,
        opts \\ []
      ),
      do:
        Door.admit(fn ->
          admitted_apply_document_block_form_once(
            doc_id,
            type,
            source_tag,
            source_params,
            dataset,
            request_id,
            principal_key,
            resolver,
            opts
          )
        end)

  defp admitted_apply_document_block_form_once(
         doc_id,
         type,
         source_tag,
         source_params,
         dataset,
         request_id,
         principal_key,
         resolver,
         opts
       )
       when is_binary(doc_id) and is_binary(type) and is_binary(source_tag) and
              source_tag != "" and is_map(source_params) and is_binary(dataset) and
              is_function(resolver, 1) and is_list(opts) do
    with false <- Repo.in_transaction?(),
         {:ok, request_id} <- normalize_paper_ops_request_id(request_id),
         {:ok, principal_key} <- normalize_paper_ops_principal(principal_key),
         {:ok, opts} <- normalize_block_form_context_opts(opts),
         target_doc_id = DraftId.draft_id(DraftId.published_id(doc_id)),
         {:ok, %Document{} = doc} <-
           get_document_op_base(target_doc_id, doc_id, type, dataset, opts) do
      key_hash = document_op_key_hash(doc, target_doc_id, type, request_id, principal_key)

      exact_scope =
        "document_block_form:v1:" <>
          block_form_payload_fingerprint(source_tag, source_params, opts)

      # CLAIM, not merely clear: this path opens its own transaction and flushes
      # by hand in `finish_document_op_transaction/4`, so it must register as the
      # queue's owner or every webhook it defers reads as orphaned.
      Broadcast.claim_deferred_queue()
      Writer.clear_deferred_after_save()

      try do
        Repo.transaction(fn ->
          case IdempotencyStore.claim_exact(key_hash, exact_scope) do
            :claimed ->
              maybe_after_idempotency_claim(opts)

              with {:ok, %Document{id: current_id} = current_doc} <-
                     lock_document_op_base(target_doc_id, doc_id, type, dataset, opts),
                   true <- current_id == doc.id,
                   if_rev = Keyword.get(opts, :if_rev),
                   :ok <- check_document_block_form_rev(current_doc, if_rev),
                   {:ok, blocks} <-
                     resolve_document_blocks_for_edit(current_doc, type, dataset),
                   {:ok, blocks} <- project_document_op_ids(blocks, if_rev),
                   {:ok, op} <- normalize_document_block_form_resolution(resolver.(blocks)) do
                write_opts = Keyword.put(opts, :defer_after_save, true)

                case apply_document_block_op(current_doc.doc_id, type, op, dataset, write_opts) do
                  {:ok, receipt} ->
                    complete_document_op(key_hash, exact_scope, receipt, current_id, opts)

                  {:error, reason} ->
                    Repo.rollback(reason)
                end
              else
                false -> Repo.rollback(:idempotency_target_replaced)
                {:error, reason} -> Repo.rollback(reason)
              end

            {:replay, stored_receipt} ->
              with {:ok, %Document{id: current_row_id}} <-
                     lock_document_op_base(target_doc_id, doc_id, type, dataset, opts),
                   {:ok, %{written_row_id: written_row_id} = receipt} <-
                     normalize_stored_document_op_receipt(stored_receipt) do
                if written_row_id == current_row_id do
                  {:replayed, receipt}
                else
                  Repo.rollback(:idempotency_target_replaced)
                end
              else
                {:error, reason} -> Repo.rollback(reason)
              end

            :in_progress ->
              Repo.rollback(:idempotency_in_progress)

            {:error, reason} ->
              Repo.rollback(reason)
          end
        end)
        |> finish_document_op_transaction(dataset, doc, opts)
      rescue
        exception ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          reraise exception, __STACKTRACE__
      catch
        kind, reason ->
          Broadcast.clear_deferred_broadcasts()
          Writer.clear_deferred_after_save()
          :erlang.raise(kind, reason, __STACKTRACE__)
      end
    else
      true -> {:error, :document_op_nested_transaction_unsupported}
      {:error, _reason} = err -> err
    end
  end

  defp admitted_apply_document_block_form_once(
         _doc_id,
         _type,
         _source_tag,
         _source_params,
         _dataset,
         _request_id,
         _principal_key,
         _resolver,
         _opts
       ),
       do: {:error, :invalid_block_form_request}

  defp resolve_document_blocks_for_edit(doc, type, dataset) do
    case Papers.resolve_blocks_for_edit(doc, type, dataset) do
      {:error, _reason} = error -> error
      {blocks, _synth?} when is_list(blocks) -> {:ok, blocks}
    end
  end

  defp normalize_document_block_form_resolution({:ok, op}) when is_map(op), do: {:ok, op}

  defp normalize_document_block_form_resolution({:error, reason}), do: {:error, reason}

  defp normalize_document_block_form_resolution(_other),
    do: {:error, :invalid_block_form_resolution}

  defp normalize_block_form_context_opts(opts) do
    case CanvasRunContext.normalize(Keyword.get(opts, :canvas_run_context)) do
      {:ok, nil} -> {:ok, Keyword.delete(opts, :canvas_run_context)}
      {:ok, context} -> {:ok, Keyword.put(opts, :canvas_run_context, context)}
      {:error, _reason} -> {:error, :invalid_canvas_run_context}
    end
  end

  defp check_document_block_form_rev(%Document{rev: current}, nil),
    do: {:error, {:rev_mismatch, %{expected: nil, actual: current}}}

  defp check_document_block_form_rev(doc, if_rev), do: check_document_if_rev(doc, if_rev)

  defp check_document_if_rev(_doc, nil), do: :ok

  defp check_document_if_rev(%Document{rev: current}, expected)
       when is_binary(expected) and expected != "" do
    if expected == current,
      do: :ok,
      else: {:error, {:rev_mismatch, %{expected: expected, actual: current}}}
  end

  defp check_document_if_rev(%Document{rev: current}, expected),
    do: {:error, {:rev_mismatch, %{expected: expected, actual: current}}}

  defp get_document_op_base(target_doc_id, requested_doc_id, type, dataset, opts) do
    case Content.get_document(target_doc_id, type, dataset, opts) do
      {:ok, %Document{} = draft} -> {:ok, draft}
      {:error, :not_found} -> Content.get_document(requested_doc_id, type, dataset, opts)
      {:error, _reason} = err -> err
    end
  end

  defp lock_document_op_base(target_doc_id, requested_doc_id, type, dataset, opts) do
    case get_document_op_base(target_doc_id, requested_doc_id, type, dataset, opts) do
      {:ok, %Document{} = current} ->
        query =
          from(d in Document,
            where:
              d.id == ^current.id and d.doc_id == ^current.doc_id and d.type == ^current.type and
                d.dataset == ^current.dataset,
            lock: "FOR SHARE"
          )
          |> nullable_identity_filter(:dataset_id, current.dataset_id)
          |> nullable_identity_filter(:workspace_id, current.workspace_id)
          |> nullable_identity_filter(:project_id, current.project_id)

        case Repo.one(query) do
          %Document{} = locked -> {:ok, locked}
          nil -> {:error, :idempotency_target_replaced}
        end

      {:error, _reason} = err ->
        err
    end
  end

  defp nullable_identity_filter(query, field_name, nil),
    do: from(d in query, where: is_nil(field(d, ^field_name)))

  defp nullable_identity_filter(query, field_name, value),
    do: from(d in query, where: field(d, ^field_name) == ^value)

  @doc """
  Apply an ordered batch of block ops to ONE FIELD's block array — the write
  path of a schema `richText` field that opted into the block editor
  (`"editor": "blocks"`, Gyldendal parity stage E1).

  The field's stored value is the shape `Projection.project_body/2` writes:
  `%{"blocks" => [...], "html" => rendered}` — so the Classic reader
  (`Forms.classic_form_value/1`) and every renderer keep working unchanged. A
  legacy plain string is upgraded to one paragraph block on first edit; an
  absent value starts empty.

  On a document with a PortableDoc block list, `body` edits its free blocks
  and bound fields write through to their source blocks. The writer regenerates
  the projections, including the derived preview. Standalone fields keep their
  own block arrays. A batch with no net change returns the current revision.

  The batch is checked against the field's declared vocabulary
  (`FieldVocabulary.validate/2`) BEFORE anything is written — the client
  vetoes the same vocabulary calmly, this is the truth. ONLY the blocks this
  batch inserts or modifies are checked (`Patch.touched_block_ids/1`,
  task-bbd13e5a46240cc1) — not the field's whole block list. A field can
  carry a block outside today's declared vocabulary that no op here ever
  wrote (seeded by another producer — e.g. a Sanity inline object type
  nothing has decided on yet, task-85fee859cf3bfef6 is the owner question on
  deciding inline objects generally); such a block round-trips
  byte-identical on a batch that never touches it, and is still refused the
  moment a batch tries to insert or edit it.

  `opts[:if_rev]` fences the batch: a document whose `rev` differs answers
  `{:error, {:rev_mismatch, %{expected, actual}}}` before any op runs, and the
  same value fences the UPDATE itself (`Writer`'s rev-fenced update). The ops
  fold in memory and land in one write, so a batch applies whole or not at all.

  Returns `{:ok, %{field, blocks, written_doc_id, rev}}` or `{:error, reason}`.
  """
  @spec apply_field_block_ops(String.t(), String.t(), String.t(), [map()], String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def apply_field_block_ops(doc_id, type, field, ops, dataset, opts \\ []),
    do:
      Door.admit(fn ->
        with_document_ops_lock(doc_id, type, dataset, opts, fn opts ->
          admitted_apply_field_block_ops(doc_id, type, field, ops, dataset, opts)
        end)
      end)

  defp admitted_apply_field_block_ops(doc_id, type, field, ops, dataset, opts)
       when is_binary(doc_id) and is_binary(type) and is_binary(field) and is_list(ops) do
    # The batch writes the draft, so it reads and fences the draft when one exists (#28388).
    target_doc_id = DraftId.draft_id(DraftId.published_id(doc_id))

    with {:ok, %Document{} = doc} <-
           get_document_op_base(target_doc_id, doc_id, type, dataset, opts),
         {:ok, doc} <- hold_fields_fenced_row(doc, opts),
         {:ok, opts} <- field_ops_fence(doc, field, ops, dataset, opts),
         {:ok, field_def, schema} <- field_definition(type, dataset, field, opts),
         content = doc.content || %{},
         {:ok, blocks, new_blocks, updated_top} <- FieldPatch.apply(content, schema, field, ops),
         :ok <-
           FieldVocabulary.validate(
             FieldVocabulary.from_field(field_def),
             touched_vocabulary_targets(new_blocks, ops)
           ),
         :ok <- NewErrors.check_touched(blocks, new_blocks, content[field]) do
      if new_blocks == blocks do
        document_receipt(
          %{field: field, blocks: blocks, written_doc_id: doc.doc_id, rev: doc.rev, no_op: true},
          doc,
          opts
        )
      else
        persist_field_blocks(doc, target_doc_id, field, new_blocks, updated_top, dataset, opts)
      end
    end
  end

  defp persist_field_blocks(doc, target_doc_id, field, blocks, top, dataset, opts) do
    scope = [workspace_id: doc.workspace_id, project_id: doc.project_id]
    render_opts = Map.put(Labels.render_opts(dataset, scope), :style, :article)

    # Projection owns only blocks and html in the body map.
    prior = doc.content[field]

    base =
      if field == "body" and is_map(prior), do: prior, else: NewErrors.document(prior, blocks)

    projected = Map.merge(base, Projection.project_body(blocks, render_opts))
    content = Map.put(doc.content || %{}, field, projected)

    content =
      if is_list(top) do
        Map.put(content, "blocks", BoundFieldSync.sync_field(top, field, projected))
      else
        content
      end

    attrs = %{
      "doc_id" => target_doc_id,
      "title" => doc.title,
      "status" => doc.status,
      "content" => content
    }

    write_opts = Keyword.put(opts, :forked_from, doc)

    with {:ok, saved} <- Content.upsert_document(doc.type, attrs, dataset, write_opts) do
      # Check the exact draft inside the write transaction, before releasing its lock.
      # A writer transform that discarded the field must also lose its revision.
      rev = saved.rev

      case Repo.reload(saved) do
        %Document{rev: ^rev, content: %{^field => ^projected}} = stored ->
          document_receipt(
            %{
              field: field,
              blocks: stored.content[field]["blocks"],
              written_doc_id: stored.doc_id,
              rev: rev
            },
            stored,
            opts
          )

        _ ->
          {:error, :field_not_persisted}
      end
    end
  end

  # The rev fence of a field batch. `fence: :blocks` (the caller's opt-in, `"fence":
  # "blocks"` on the route) narrows a stale `ifRev` to the blocks the batch depends on:
  # when every block it patches, replaces, removes or moves, and every anchor it inserts
  # or moves after, reads the same at `ifRev` (its revision snapshot) as now (what else it
  # reads is listed in `BlockOps.BlockFence`), the batch
  # applies to the current field and the write is fenced on the current rev. Ops are
  # id-keyed, so another writer's blocks and every other field stay as they are.
  # Five editors on one document (studio task-86f75846c256e3b4): two writing in
  # different paragraphs, with three more writing other fields, failed most batches on
  # a stale document rev and fell back to asking. Without the opt-in, or when a block
  # the batch depends on did change, or no snapshot of `ifRev` exists: the 412 as before.
  #
  # `fence: :fields` (`"fence": "fields"` on the route, decision record 0022) narrows a
  # stale `ifRev` to the one field, as a mutate patch's field fence does: the field
  # unchanged since `ifRev` applies on the current rev, a changed field is
  # `{:field_conflict, …}` naming it (422), and no snapshot of `ifRev` is the 412.
  defp field_ops_fence(doc, field, ops, dataset, opts) do
    if_rev = Keyword.get(opts, :if_rev)

    case check_document_if_rev(doc, if_rev) do
      :ok ->
        {:ok, opts}

      {:error, {:rev_mismatch, details}} = mismatch ->
        case Keyword.get(opts, :fence) do
          :blocks ->
            if blocks_unchanged_since?(doc, field, ops, if_rev, dataset, opts),
              do: {:ok, Keyword.put(opts, :if_rev, doc.rev)},
              else: mismatch

          :fields ->
            case field_unchanged_since(doc, field, if_rev, dataset, opts) do
              true ->
                {:ok, Keyword.put(opts, :if_rev, doc.rev)}

              false ->
                {:error,
                 {:field_conflict, Map.merge(details, %{fields: [field], id: doc.doc_id})}}

              :no_snapshot ->
                mismatch
            end

          _ ->
            mismatch
        end
    end
  end

  # The field fence holds the row it compares from here to COMMIT
  # (task-826d977bfd0a6ad8): the document-ops lock orders field batches, but not a writer
  # that skips it, which could otherwise commit between this read and the rev-fenced
  # write and turn a field check into a bare 412. Re-read by primary key, inside the
  # batch transaction, so the scope checks of the first read stand.
  defp hold_fields_fenced_row(%Document{id: pk} = doc, opts) do
    if Keyword.get(opts, :fence) == :fields do
      case Repo.one(from(d in Document, where: d.id == ^pk, lock: "FOR UPDATE")) do
        %Document{} = held -> {:ok, held}
        nil -> {:error, :not_found}
      end
    else
      {:ok, doc}
    end
  end

  defp field_unchanged_since(doc, field, if_rev, dataset, opts) do
    # The snapshot is read with the caller's own opts: the owner rule on history applies.
    with {:ok, %{doc_id: snap_id, content: %{} = snap}} <-
           Content.get_revision_by_rev(if_rev, dataset, opts),
         true <- DraftId.published_id(snap_id) == DraftId.published_id(doc.doc_id) do
      # A missing field is not a `null` one, and `1` is not `1.0`.
      Map.fetch(snap, field) === Map.fetch(doc.content || %{}, field)
    else
      _ -> :no_snapshot
    end
  end

  defp blocks_unchanged_since?(doc, field, ops, if_rev, dataset, opts) do
    # The snapshot is read with the caller's own opts: the owner rule on history applies.
    with {:ok, %{doc_id: snap_id, content: %{} = snap}} <-
           Content.get_revision_by_rev(if_rev, dataset, opts),
         true <- DraftId.published_id(snap_id) == DraftId.published_id(doc.doc_id) do
      now = doc.content || %{}

      __MODULE__.BlockFence.unchanged?(
        Map.fetch(snap, field),
        Map.fetch(now, field),
        field_blocks(Map.get(snap, field)),
        field_blocks(Map.get(now, field)),
        ops
      )
    else
      _ -> false
    end
  end

  # The subset of `new_blocks` the vocabulary check actually needs to look at
  # (task-bbd13e5a46240cc1): the blocks `ops` inserted or modified, per
  # `Patch.touched_block_ids/1`. A block whose id is NOT in that set is
  # exactly as it was stored before this batch ran — this function never
  # reads its content, only its id — so it is dropped here rather than handed
  # to `FieldVocabulary.validate/2`, which cannot tell "always been this way"
  # from "this batch just wrote this".
  defp touched_vocabulary_targets(new_blocks, ops) do
    touched = Patch.touched_block_ids(ops)
    Enum.filter(new_blocks, &MapSet.member?(touched, Map.get(&1, "id")))
  end

  # The field's raw schema map — the vocabulary rides on it. A field that did
  # not opt into the block editor is refused: the Classic form owns it.
  defp field_definition(type, dataset, field, opts) do
    with {:ok, schema} <-
           Content.resolve_schema(type, dataset, Keyword.take(opts, [:workspace_id, :project_id])),
         %{} = f <- Enum.find(schema.fields || [], &(Map.get(&1, "name") == field)),
         true <- FieldVocabulary.blocks_field?(f) do
      {:ok, f, schema}
    else
      :error -> {:error, :not_found}
      nil -> {:error, {:no_such_field, field}}
      false -> {:error, {:not_a_blocks_field, field}}
      other -> other
    end
  end

  @doc """
  The block array behind a field value, in every shape a `richText` field has
  ever stored: the projected body map, a BARE list (task-839f9bebf5628c03 —
  found alongside the Validation.walk_field/4 gap this mirrors: a raw `set`
  patch, or any write that bypasses this field's own op path, can leave the
  field holding a plain array rather than the `%{"blocks", "html"}` wrapper
  this module itself always writes; a block op applied afterward used to read
  that array as EMPTY via the catch-all and silently DISCARD it instead
  of extending it), a legacy plain string (one paragraph), or nothing.
  """
  @spec field_blocks(term()) :: [map()]
  defdelegate field_blocks(value), to: FieldPatch

  # ── Papers — internal ──────────────────────────────────────────────────────

  # The AuthoringWall mount for the direct blocks-doc write path (charter
  # D26). Synthesizes an in-memory `%Document{}` ref carrying exactly what the
  # wall reads — doc_id (the slug = the published id), title, the FINAL
  # content (labels included), dataset and the resolved tenancy scope (the E3
  # registry read scopes workspace-or-global) — and runs the SAME chain
  # Lifecycle delegates to. Returns `{:ok, content}` with the main_tag stamp
  # applied, or a raw wall error tuple. `bypass_wall: true` short-circuits
  # BOTH (an unwalled write must stay byte-identical to the pre-mount
  # behaviour — no stamp, no ledger touch).
  #
  # `type` threads straight into `AuthoringWall.enforce/5`, whose gates are
  # scoped to its own `@walled_types = ~w(paper task)` — passing "session"
  # here hits that module's catch-all clauses (no label-spine requirement, no
  # dedup check), the same no-op posture every other non-walled content type
  # gets. Only "paper" (and, elsewhere, "task") is ever actually walled.
  defp enforce_blocks_wall(type, content, title, existing, dataset, slug, scope_attrs, opts) do
    if Keyword.get(opts, :bypass_wall, false) do
      {:ok, content}
    else
      scope = paper_scope(existing, scope_attrs)

      ref = %Document{
        doc_id: slug,
        type: type,
        dataset: dataset,
        title: title,
        content: content,
        workspace_id: scope[:workspace_id],
        project_id: scope[:project_id]
      }

      AuthoringWall.enforce(ref, type, slug, dataset,
        workspace_id: scope[:workspace_id],
        project_id: scope[:project_id]
      )
    end
  end

  # Quality gate, whole-write seam (p-quality-gate): a block-bearing upsert
  # whose RESULT is hollow (skeleton-only, Hollow.hollow?/1) is refused with
  # the same {:error, {:halted, msg}} shape as a plugin veto, so every caller
  # (ingest, chat, bp, mutate stubs) renders the honest copy identically.
  # Non-list blocks (HTML-only / carried-over writes) are exempt.
  defp reject_hollow_result(blocks) when is_list(blocks) do
    if Hollow.hollow?(blocks) do
      {:error, {:halted, Hollow.message()}}
    else
      :ok
    end
  end

  defp reject_hollow_result(_no_blocks_list), do: :ok

  # Sheet-embed hydration on the op paths (sheets-engine.md §Embed pipeline):
  # a paper save that adds a `{"type":"sheet","ref":…}` block, or retargets
  # one, fills its snapshot from the referenced sheet. `upsert_blocks_doc`
  # hydrates every sheet block; the canvas op paths hydrate only a sheet block
  # that is NEW (id absent before the op) or whose ref/tab CHANGED, so an
  # ordinary typing batch never queries sheets. The chip retarget clears the
  # old snapshot and relies on this to draw the new grid. The batch path runs
  # it after the contextual-history exactness check.
  defp hydrate_changed_sheet_blocks(new_blocks, old_blocks, %Document{} = doc, dataset, slug)
       when is_list(new_blocks) and is_list(old_blocks) do
    before =
      for %{"type" => "sheet", "id" => id} = block <- old_blocks,
          into: %{},
          do: {id, {block["ref"], block["tab"]}}

    changed? = fn
      %{"type" => "sheet", "ref" => ref} = block when is_binary(ref) and ref != "" ->
        Map.get(before, block["id"]) != {ref, block["tab"]}

      _ ->
        false
    end

    case Enum.filter(new_blocks, changed?) do
      [] ->
        new_blocks

      changed ->
        scope = %{
          "dataset" => dataset,
          "dataset_id" => doc.dataset_id,
          "workspace_id" => doc.workspace_id
        }

        hydrated =
          changed
          |> Sheets.hydrate_sheet_blocks(scope, slug)
          |> Map.new(&{&1["id"], &1})

        Enum.map(new_blocks, fn block ->
          if changed?.(block), do: Map.get(hydrated, block["id"], block), else: block
        end)
    end
  end

  defp hydrate_changed_sheet_blocks(new_blocks, _old_blocks, _doc, _dataset, _slug),
    do: new_blocks

  # Quality gate, op-path RATCHET (p-quality-gate): halt only on the
  # non-hollow → hollow edge. Fresh hollow papers (seeded title + empty
  # tpl-body paragraph) stay freely editable; a paper that HAS content can
  # never be edited back down to the bare skeleton.
  defp ratchet_hollow(prev_blocks, new_blocks) do
    if not Hollow.hollow?(prev_blocks) and Hollow.hollow?(new_blocks) do
      {:error, {:halted, Hollow.ratchet_message()}}
    else
      :ok
    end
  end

  # Silent-content-loss RATCHET (pd-note-block-silent-content-loss). A note/card
  # block in the lossy shape (`Slots.lossy_shape?/1`: renders no prose while an
  # unknown key holds authored text) is refused with the plugin-veto halt shape —
  # but ONLY when it is NEWLY lossy. Ratchet by block id: a block already lossy in
  # `prev_blocks` may persist (the existing live losses stay editable, so their
  # next save does not brick, and they get repaired deliberately), while a clean
  # block edited into the lossy shape — or a fresh lossy block — is rejected. Runs
  # on EVERY paper write with NO locked-block precondition (unlike
  # Papers.Template.validate/1, which 416/419 papers skip). Non-list blocks
  # (HTML-only writes) flatten to [] and are exempt.
  defp reject_new_field_loss(prev_blocks, new_blocks) do
    already_lossy = lossy_block_ids(prev_blocks)

    new_blocks
    |> flatten_typed_blocks()
    |> Enum.find(fn block ->
      Slots.lossy_shape?(block) and not MapSet.member?(already_lossy, Map.get(block, "id"))
    end)
    |> case do
      nil -> :ok
      block -> {:error, {:halted, field_loss_message(block)}}
    end
  end

  # The ids of blocks ALREADY in the lossy shape, so the ratchet never bricks an
  # existing loss (an id-less lossy block is treated as new — it cannot be matched).
  defp lossy_block_ids(blocks) do
    blocks
    |> flatten_typed_blocks()
    |> Enum.filter(&Slots.lossy_shape?/1)
    |> Enum.map(&Map.get(&1, "id"))
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
  end

  # Flatten a block list to every typed block, recursing through `section`
  # containers (their child list under `"blocks"`), so a note/card nested in a
  # section is checked too. A non-list input yields [].
  defp flatten_typed_blocks(blocks) when is_list(blocks) do
    Enum.flat_map(blocks, fn
      %{"blocks" => children} = block when is_list(children) ->
        [block | flatten_typed_blocks(children)]

      block ->
        [block]
    end)
  end

  defp flatten_typed_blocks(_), do: []

  defp field_loss_message(block) do
    type = Map.get(block, "type", "block")

    "This #{type} block would render empty — its text is authored under a key " <>
      "the renderer ignores. Move the prose into the block's content field."
  end

  @doc "The paper an ingest would replace, using the write's tenant scope."
  def paper_for_write(slug, dataset, scope_attrs) when is_binary(slug),
    do: get_existing_blocks_doc_for_write(@paper_type, slug, dataset, scope_attrs)

  @doc "The stored blocks and packs used by the PortableDoc ratchet."
  def stored_paper_doc(slug, dataset, scope_attrs) when is_binary(slug) do
    case paper_for_write(slug, dataset, scope_attrs) do
      %Document{content: content} when is_map(content) -> Map.take(content, ["blocks", "packs"])
      _ -> %{}
    end
  end

  def stored_paper_blocks(slug, dataset, scope_attrs),
    do: stored_paper_doc(slug, dataset, scope_attrs)["blocks"] || []

  # The stored blocks of the existing paper row (the prev side of the upsert
  # ratchet), or [] for a brand-new paper / an HTML-only row.
  defp existing_paper_blocks(nil), do: []

  defp existing_paper_blocks(%Document{} = existing),
    do: get_in(existing.content || %{}, ["blocks"]) || []

  @doc """
  Lower one editor op to the `Patch` op every block-op write applies: the table
  preflight, then the intent lowering (`patch-card-body`, `patch-table-cells` and
  `patch-table-structure` become a `patch-block`; every other op passes through).
  Pure, over raw authored blocks. The golden pack's op fixtures pin it.
  """
  def lower_editor_op(blocks, op) do
    with :ok <- preflight_table_editor_ops(blocks, [op]), do: lower_editor_block_op(blocks, op)
  end

  # Resolve which block an op affected (post-apply) plus its top-level position.
  # Identical to the former Barkpark.Papers.locate_affected/2, except the
  # append/insert clauses now read the STORED block out of `new_blocks` rather
  # than trusting the op payload — so an op whose `block` carried no id reports
  # the id `ensure_block_ids` just minted, keeping the broadcast frame's block_id
  # and the persisted block in sync.
  #
  # CALLER CONTRACT (was falsified until PDS-D458, and this comment asserted the
  # false half): a caller that wants a non-nil `block_id` for an id-less
  # append/insert-after MUST run `ensure_block_ids` over `new_blocks` BEFORE
  # calling this. `apply_paper_block_op/4` does so at :582; the BATCH fold did
  # NOT — it minted once AFTER the fold, so this function was handed a list
  # whose freshly-appended block was still id-less, which is exactly how the
  # batch receipt came to withhold the id it had minted and persisted.
  # `fold_paper_ops/2` now mints per op, so both paper paths honour it.
  # `apply_document_block_op/5` (:2218) now honours it too — it minted downstream
  # in `upsert_document` only, so an id-less block op on a DOCUMENT reported
  # block_id nil for a block it had persisted with a minted id. Every caller of
  # this function now mints first.
  defp lower_editor_block_op(
         blocks,
         %{"op" => "patch-card-body", "id" => id, "content" => content} = op
       )
       when is_binary(id) and id != "" and is_list(content) do
    if Map.keys(op) |> MapSet.new() |> MapSet.subset?(MapSet.new(~w(op id content))) and
         valid_card_editor_inline?(content) do
      case paper_blocks_with_id(blocks, id) do
        [] ->
          {:error, {:block_not_found, id, "patch-card-body"}}

        [%{"type" => "card"} = card] ->
          with {:ok, slots, body} <- strict_card_slots_and_body(card) do
            body =
              case body do
                nil -> %{"type" => "paragraph", "content" => content}
                paragraph -> Map.put(paragraph, "content", content)
              end

            {:ok,
             %{
               "op" => "patch-block",
               "id" => id,
               "patch" => %{"slots" => Map.put(slots, "body", [body])}
             }}
          else
            :error -> {:error, {:invalid_op, op}}
          end

        [_not_card] ->
          {:error, {:type_mismatch, id, "patch-card-body"}}

        _duplicates ->
          {:error, {:duplicate_id, id, "patch-card-body"}}
      end
    else
      {:error, {:invalid_op, op}}
    end
  end

  defp lower_editor_block_op(_blocks, %{"op" => "patch-card-body"} = op),
    do: {:error, {:invalid_op, op}}

  defp lower_editor_block_op(blocks, %{"op" => kind, "id" => id, "shape" => shape} = op)
       when kind in ["patch-table-cells", "patch-table-structure"] and is_binary(id) do
    payload_key = if kind == "patch-table-cells", do: "cells", else: "action"

    if exact_map_keys?(op, ["op", "id", "shape", payload_key]) do
      case paper_blocks_with_id(blocks, id) do
        [%{"type" => "table"} = table] ->
          with :ok <- table_normalization_safe(blocks),
               {:ok, updated} <- merge_table_editor_op(table, shape, kind, op[payload_key]) do
            # Only the owned grid fields can change. Preserve head absence on
            # cell edits; explicit removal is represented by head: [].
            patch = Map.take(updated, ["rows", "head"])
            {:ok, %{"op" => "patch-block", "id" => id, "patch" => patch}}
          else
            {:error, _reason} -> {:error, {:invalid_op, op}}
          end

        [] ->
          {:error, {:block_not_found, id, kind}}

        [_other_type] ->
          {:error, {:type_mismatch, id, kind}}

        _duplicates ->
          {:error, {:duplicate_id, id, kind}}
      end
    else
      {:error, {:invalid_op, op}}
    end
  end

  defp lower_editor_block_op(_blocks, %{"op" => kind} = op)
       when kind in ["patch-table-cells", "patch-table-structure"],
       do: {:error, {:invalid_op, op}}

  defp lower_editor_block_op(_blocks, op), do: {:ok, op}

  defp merge_table_editor_op(table, shape, "patch-table-cells", cells),
    do: TableEditing.merge_cells(table, shape, cells)

  defp merge_table_editor_op(table, shape, "patch-table-structure", action),
    do: TableEditing.apply_action(table, shape, action)

  # Private Table intents address already-authored Tables, never IDs synthesized
  # by the general legacy editor projection. Run this on the full raw document
  # before narrowing a canvas context or minting any IDs. A newly added Table
  # must first settle its normal creation operation before these intents apply.
  defp preflight_table_editor_ops(blocks, ops) do
    table_ops = Enum.filter(ops, &table_editor_op?/1)

    if table_ops == [] do
      :ok
    else
      with {:ok, eligible_ids} <- table_editor_target_ids(blocks) do
        Enum.reduce_while(table_ops, :ok, fn op, :ok ->
          if MapSet.member?(eligible_ids, op["id"]),
            do: {:cont, :ok},
            else: {:halt, {:error, {:invalid_op, op}}}
        end)
      end
    end
  end

  @doc false
  # UI callers must supply raw authored blocks, before editor ID projection.
  # This is the same gate used by persistence, not a separate HEEx grammar.
  def table_editor_target_ids(blocks) when is_list(blocks) do
    with {:ok, _projected} <- project_block_ids_safely(blocks),
         :ok <- table_normalization_safe(blocks) do
      ids =
        blocks
        |> table_snapshot([])
        |> Enum.reduce(MapSet.new(), fn {_path, table}, ids ->
          id = table["id"]

          if is_binary(id) and id != "" and String.trim(id) == id and
               paper_blocks_with_id(blocks, id) == [table] and
               match?({:ok, _}, TableEditing.project(table)),
             do: MapSet.put(ids, id),
             else: ids
        end)

      {:ok, ids}
    end
  end

  def table_editor_target_ids(_blocks), do: {:error, :invalid_blocks}

  @doc false
  # Echo every authored Table identity, including explicit nil projections when
  # an external update makes a mounted editor unsafe. Never send raw carriers
  # as though they were the editor's canonical inline grid.
  def table_editor_projections(blocks) when is_list(blocks) do
    eligible_ids =
      case table_editor_target_ids(blocks) do
        {:ok, ids} -> ids
        {:error, _} -> MapSet.new()
      end

    blocks
    |> table_snapshot([])
    |> Enum.reduce(%{}, fn {_path, table}, projections ->
      id = table["id"]

      if is_binary(id) and id != "" and String.trim(id) == id do
        projection =
          with true <- MapSet.member?(eligible_ids, id),
               [authored] <- paper_blocks_with_id(blocks, id),
               {:ok, grid} <- TableEditing.project(authored) do
            Map.merge(grid, %{id: id, type: "table"})
          else
            _ -> nil
          end

        Map.put(projections, id, projection)
      else
        projections
      end
    end)
  end

  def table_editor_projections(_blocks), do: %{}

  # The write pipeline normalizes the entire document. A Table edit must not
  # silently migrate a different, legacy Table. Compare exact Table terms at
  # authored paths, including descendants traversed by the normalizer but not
  # addressed by today's editor. Opaque metadata is harmless if unchanged.
  defp table_normalization_safe(blocks) do
    persisted_shape = blocks |> ensure_block_ids() |> normalize_render_shapes()

    if table_snapshot(blocks, []) == table_snapshot(persisted_shape, []),
      do: :ok,
      else: {:error, :table_normalization_would_change_authored_data}
  end

  defp table_snapshot(value, path) when is_map(value) do
    own = if value["type"] == "table", do: [{path, value}], else: []

    own ++
      (value
       |> Enum.sort_by(&elem(&1, 0))
       |> Enum.flat_map(fn {key, child} -> table_snapshot(child, path ++ [key]) end))
  end

  defp table_snapshot(value, path) when is_list(value) do
    value
    |> Enum.with_index()
    |> Enum.flat_map(fn {child, index} -> table_snapshot(child, path ++ [index]) end)
  end

  defp table_snapshot(_value, _path), do: []

  defp table_editor_op?(%{"op" => kind}),
    do: kind in ["patch-table-cells", "patch-table-structure"]

  defp table_editor_op?(_op), do: false

  defp table_write_or_noop(doc, op, before, after_blocks, affected) do
    if table_editor_op?(op) and before == after_blocks do
      {:table_noop,
       %{
         block: affected.block,
         block_id: affected.block_id,
         position: affected.position,
         op_kind: op["op"],
         fragment_html: nil,
         rev: paper_current_rev(doc),
         no_op: true
       }}
    else
      :ok
    end
  end

  # Authoritative Card/Table read/merge/write operations require a revision fence
  # before payload parsing. Table coordinates cannot be safely rebased, and Card
  # slots must not overwrite newer chrome or bypass safe identity projection.
  defp require_editor_op_revision(%{"op" => op}, nil)
       when op in ["patch-card-body", "patch-table-cells", "patch-table-structure"],
       do: {:error, :precondition_failed}

  defp require_editor_op_revision(_op, _if_rev), do: :ok

  defp require_editor_ops_revision(ops, if_rev) when is_list(ops) do
    Enum.reduce_while(ops, :ok, fn op, :ok ->
      case require_editor_op_revision(op, if_rev) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp strict_card_slots_and_body(card) do
    with true <- optional_binary_or_nil?(card, "tone"),
         {:ok, slots} <- strict_card_slots(card),
         {:ok, _title} <- strict_card_slot(slots, "title", &strict_card_title?/1),
         {:ok, body} <- strict_card_slot(slots, "body", &strict_card_body?/1),
         {:ok, _media} <- strict_card_slot(slots, "media", &strict_card_media?/1),
         {:ok, _action} <- strict_card_slot(slots, "action", &strict_card_action?/1) do
      {:ok, slots, body}
    else
      _ -> :error
    end
  end

  defp strict_card_slots(card) do
    case Map.fetch(card, "slots") do
      :error -> {:ok, %{}}
      {:ok, nil} -> {:ok, %{}}
      {:ok, slots} when is_map(slots) -> {:ok, slots}
      _ -> :error
    end
  end

  defp strict_card_slot(slots, name, validator) do
    case Map.fetch(slots, name) do
      :error -> {:ok, nil}
      {:ok, nil} -> {:ok, nil}
      {:ok, []} -> {:ok, nil}
      {:ok, [%{} = element]} -> if validator.(element), do: {:ok, element}, else: :error
      _ -> :error
    end
  end

  defp strict_card_title?(element),
    do: element["type"] == "heading" and optional_binary_or_nil?(element, "text")

  defp strict_card_body?(element),
    do:
      element["type"] == "paragraph" and
        (not Map.has_key?(element, "content") or is_nil(element["content"]) or
           valid_card_editor_source_inline?(element["content"]))

  defp valid_card_editor_source_inline?([%{"type" => "text", "value" => ""} = node]),
    do: exact_map_keys?(node, ~w(type value))

  defp valid_card_editor_source_inline?(nodes), do: valid_card_editor_inline?(nodes)

  defp strict_card_media?(element),
    do:
      element["type"] in [nil, "image"] and optional_binary_or_nil?(element, "src") and
        optional_binary_or_nil?(element, "alt")

  defp strict_card_action?(element),
    do:
      element["type"] == "action" and optional_binary_or_nil?(element, "label") and
        optional_binary_or_nil?(element, "href") and optional_binary_or_nil?(element, "priority")

  defp optional_binary_or_nil?(map, key),
    do: not Map.has_key?(map, key) or is_nil(map[key]) or is_binary(map[key])

  defp valid_card_editor_inline?(nodes) when is_list(nodes),
    do: Enum.all?(nodes, &valid_card_editor_inline_node?(&1, 0))

  defp valid_card_editor_inline?(_nodes), do: false

  defp valid_card_editor_inline_node?(%{"type" => "text", "value" => value} = node, _rank)
       when is_binary(value) and value != "",
       do: exact_map_keys?(node, ~w(type value))

  defp valid_card_editor_inline_node?(%{"type" => "code", "value" => value} = node, rank)
       when is_binary(value) and value != "",
       do: card_inline_rank("code") >= rank and exact_map_keys?(node, ~w(type value))

  defp valid_card_editor_inline_node?(%{"type" => type, "children" => [child]} = node, rank)
       when type in ["strong", "em", "underline", "strikethrough"] do
    node_rank = card_inline_rank(type)

    node_rank >= rank and exact_map_keys?(node, ~w(type children)) and
      valid_card_editor_inline_node?(child, node_rank)
  end

  defp valid_card_editor_inline_node?(
         %{"type" => "link", "href" => href, "children" => [child]} = node,
         rank
       )
       when is_binary(href),
       do:
         card_inline_rank("link") >= rank and exact_map_keys?(node, ~w(type href children)) and
           valid_card_editor_inline_node?(child, card_inline_rank("link"))

  defp valid_card_editor_inline_node?(
         %{"type" => "wikilink", "target" => target, "children" => [child]} = node,
         rank
       )
       when is_binary(target) do
    allowed = ~w(type target children alias docId)

    card_inline_rank("wikilink") >= rank and subset_map_keys?(node, allowed) and
      required_map_keys?(node, ~w(type target children)) and
      optional_non_nil?(node, "alias") and optional_non_nil?(node, "docId") and
      valid_card_editor_inline_node?(child, card_inline_rank("wikilink"))
  end

  defp valid_card_editor_inline_node?(
         %{"type" => "blockref", "target" => target, "anchor" => anchor} = node,
         rank
       )
       when is_binary(target) and is_binary(anchor),
       do:
         card_inline_rank("blockref") >= rank and
           exact_map_keys?(node, ~w(type target anchor))

  defp valid_card_editor_inline_node?(%{"type" => "tag", "name" => name} = node, rank)
       when is_binary(name),
       do: card_inline_rank("tag") >= rank and exact_map_keys?(node, ~w(type name))

  defp valid_card_editor_inline_node?(
         %{"type" => "valueref", "target" => target, "field" => field} = node,
         rank
       )
       when is_binary(target) and is_binary(field) do
    allowed = ~w(type target field as fallback label children)

    card_inline_rank("valueref") >= rank and subset_map_keys?(node, allowed) and
      required_map_keys?(node, ~w(type target field)) and
      Enum.all?(~w(as fallback label children), &optional_non_nil?(node, &1))
  end

  defp valid_card_editor_inline_node?(_node, _rank), do: false

  defp card_inline_rank("link"), do: 0
  defp card_inline_rank("wikilink"), do: 1
  defp card_inline_rank("strong"), do: 2
  defp card_inline_rank("em"), do: 3
  defp card_inline_rank("underline"), do: 4
  defp card_inline_rank("strikethrough"), do: 5
  defp card_inline_rank("code"), do: 6
  defp card_inline_rank("blockref"), do: 7
  defp card_inline_rank("tag"), do: 8
  defp card_inline_rank("valueref"), do: 9

  defp exact_map_keys?(map, keys), do: MapSet.new(Map.keys(map)) == MapSet.new(keys)

  defp subset_map_keys?(map, keys),
    do: MapSet.subset?(MapSet.new(Map.keys(map)), MapSet.new(keys))

  defp required_map_keys?(map, keys), do: Enum.all?(keys, &Map.has_key?(map, &1))
  defp optional_non_nil?(map, key), do: not Map.has_key?(map, key) or not is_nil(map[key])

  defp locate_paper_affected(%{"op" => "append-block", "block" => block}, new_blocks) do
    position = length(new_blocks) - 1
    stored = Enum.at(new_blocks, position) || block
    {:ok, %{block: stored, block_id: Map.get(stored, "id"), position: position}}
  end

  defp locate_paper_affected(%{"op" => "insert-after", "afterId" => after_id} = op, new_blocks) do
    block = Map.get(op, "block") || %{}

    case Map.get(block, "id") do
      id when is_binary(id) and id != "" ->
        {:ok, %{block: block, block_id: id, position: paper_top_level_index(new_blocks, id)}}

      _ ->
        # The op block carried no id — `ensure_block_ids` minted one in
        # `new_blocks`. The inserted block sits directly after `afterId`.
        position =
          case paper_top_level_index(new_blocks, after_id) do
            nil -> nil
            anchor_idx -> anchor_idx + 1
          end

        stored = position && Enum.at(new_blocks, position)

        {:ok,
         %{block: stored || block, block_id: stored && Map.get(stored, "id"), position: position}}
    end
  end

  defp locate_paper_affected(%{"op" => kind, "id" => id}, new_blocks)
       when kind in ["patch-block", "replace-block"] do
    block = paper_find_block(new_blocks, id)
    {:ok, %{block: block, block_id: id, position: paper_top_level_index(new_blocks, id)}}
  end

  defp locate_paper_affected(%{"op" => "remove-block", "id" => id}, _new_blocks) do
    {:ok, %{block: nil, block_id: id, position: nil}}
  end

  # move-block: the moved block kept its id + content; report it at its NEW
  # top-level index so the View-pane stream can re-place it correctly.
  defp locate_paper_affected(%{"op" => "move-block", "id" => id}, new_blocks) do
    block = paper_find_block(new_blocks, id)
    {:ok, %{block: block, block_id: id, position: paper_top_level_index(new_blocks, id)}}
  end

  defp locate_paper_affected(op, blocks), do: __MODULE__.LayoutVerbs.locate(op, blocks)

  defp paper_top_level_index(blocks, id) do
    Enum.find_index(blocks, fn b -> Map.get(b, "id") == id end)
  end

  defp paper_find_block(blocks, id) do
    Enum.find_value(blocks, fn
      block when is_map(block) ->
        if Map.get(block, "id") == id,
          do: block,
          else: Enum.find_value(paper_child_lists(block), &paper_find_block(&1, id))

      _ ->
        nil
    end)
  end

  defp paper_blocks_with_id(blocks, id) do
    Enum.flat_map(blocks, fn
      block when is_map(block) ->
        own = if Map.get(block, "id") == id, do: [block], else: []
        own ++ Enum.flat_map(paper_child_lists(block), &paper_blocks_with_id(&1, id))

      _ ->
        []
    end)
  end

  defp paper_child_lists(%{"type" => "section", "blocks" => children}) when is_list(children),
    do: [children]

  defp paper_child_lists(%{"type" => "expandable"} = block), do: visible_body_lists(block)

  defp paper_child_lists(%{"type" => "steps", "steps" => rows}) when is_list(rows),
    do: Enum.flat_map(rows, &visible_body_lists/1)

  defp paper_child_lists(%{"type" => "tabs", "tabs" => rows}) when is_list(rows) do
    Enum.flat_map(rows, fn
      %{"blocks" => children} when is_list(children) -> [children]
      _row -> []
    end)
  end

  defp paper_child_lists(%{"type" => "columns", "columns" => columns})
       when is_list(columns),
       do: Enum.filter(columns, &is_list/1)

  defp paper_child_lists(%{"type" => "figure", "child" => child}) when is_map(child),
    do: [[child]]

  defp paper_child_lists(_), do: []

  defp visible_body_lists(container) when is_map(container) do
    case visible_body_key(container) do
      nil -> []
      key -> [Map.fetch!(container, key)]
    end
  end

  defp visible_body_lists(_), do: []

  @doc "Assign stable block identities through the shared PortableDoc kernel."
  @spec ensure_block_ids(list()) :: list()
  defdelegate ensure_block_ids(blocks), to: Barkpark.PortableDoc.BlockIds

  @spec ensure_persisted_block_ids(list()) :: list()
  defdelegate ensure_persisted_block_ids(blocks), to: Barkpark.PortableDoc.BlockIds

  @spec restore_optional_tab_id_omissions(list(), list()) :: list()
  defdelegate restore_optional_tab_id_omissions(blocks, authored),
    to: Barkpark.PortableDoc.BlockIds

  @doc "Project stable ids only when authored identities are unambiguous."
  @spec project_block_ids_safely(list()) :: {:ok, list()} | {:error, {:duplicate_id, String.t()}}
  defdelegate project_block_ids_safely(blocks), to: Barkpark.PortableDoc.BlockIds

  @doc false
  @spec project_block_ids_for_edit_safely(list()) ::
          {:ok, list()} | {:error, {:duplicate_id, String.t()}}
  defdelegate project_block_ids_for_edit_safely(blocks), to: Barkpark.PortableDoc.BlockIds

  @doc false
  @spec project_block_ids_for_edit(list()) :: list()
  defdelegate project_block_ids_for_edit(blocks), to: Barkpark.PortableDoc.BlockIds

  defp visible_body_key(container) do
    case Map.get(container, "children") do
      children when is_list(children) ->
        "children"

      absent when absent in [nil, false] ->
        if is_list(Map.get(container, "blocks")), do: "blocks"

      _ ->
        nil
    end
  end

  @doc """
  Normalize legacy FLAT-STRING list items to the canonical inline-ARRAY shape
  (the obsidian list-item-crash corpus fix).

  ## Why

  The canonical `list` block stores each item as an INLINE ARRAY —
  `%{"type" => "list", "items" => [[%{"type" => "text", "value" => "…"}], …]}`.
  But 7 legacy papers (webhook-* / qstash-* / ga4-* specs) store list items as
  FLAT STRINGS — `"items" => ["text one", "text two"]`. The continuous canvas
  (and the per-block editor) project a list through `convert.js`'s
  `inlineArrayToTiptap`, which runs `.forEach` on each item — a flat string
  THROWS ("forEach is not a function"), crashing BOTH editors the moment such a
  paper opens. `convert.js` now coerces a string item defensively so it never
  throws; this normalizer fixes the STORED data so the editor's reconstructed
  (inline-array) shape matches what is on disk — no spurious shape-flip patch on
  the first canvas load (the same churn the id-less backfill prevents).

  ## Contract

    * **Render-IDENTICAL** — a string item `"x"` becomes
      `[%{"type" => "text", "value" => "x"}]`. `compose.ex` renders BOTH the same
      (`compose_inline_children("x") == compose_inline_children([%{…value=>"x"}])`
      → `["x"]`), so `content["body_html"]` is byte-identical before and after.
      The change is item SHAPE only; item CONTENT (the text) is unchanged.
    * **Additive + idempotent** — a canonical inline-ARRAY item is left BYTE-
      IDENTICAL (the fast path), so re-running over an already-normalized list
      writes nothing. Only a non-array (string / scalar) item is coerced.
    * **Recurses into sections** — exactly like `ensure_block_ids`, it recurses
      into a block's `"blocks"` list (sections) so a list nested in a section is
      normalized too.

  Coverage (the item shapes a list can carry):

    * STRING — `"text"` → `[%{"type" => "text", "value" => "text"}]`.
      A JSON-encoded nonempty inline-object array is decoded instead, matching
      the readers; wrapping it as text would expose JSON syntax after saving.
    * INLINE ARRAY — `[%{"type" => "text", …}]` → unchanged (canonical).
    * other scalar (number) → its string form as one text node.
    * `nil` item → `[]` (an empty list item), never a crash.

  This is routed through the SAME write chokepoints `ensure_block_ids` uses (the
  paper upsert path, the document write path, the op-fold paths, the scaffold),
  so a flat-string list item can never reach storage from a fresh write; the
  backfill Mix task repairs the EXISTING corpus.
  """
  @spec normalize_list_items(list()) :: list()
  def normalize_list_items(blocks) when is_list(blocks) do
    Enum.map(blocks, &normalize_block_list_items/1)
  end

  def normalize_list_items(other), do: other

  @doc """
  Rewrite stored block dialects into the canonical wire shape at the write
  chokepoint (pe-w1-write-path-normalizer). Conservative (wrappers carrying
  metadata are kept byte-for-byte), recursive and idempotent.

  What each reader — Elixir `Render.render_blocks/1`, React
  `renderPortableDocument`, Go `RenderDoc`, mobile `renderBlockNative` — does
  with the RAW shape today. "Shows" = its text is in the output, "misses" = it
  is not, "as head" = in a table header cell. Every rewritten shape shows (a
  head as head) in all four. Each line is a case in
  `test/support/fixtures/raw-render-shapes.json`, rendered in all four readers
  (`raw_render_shapes_test.exs` also checks each case is this rewrite).

    * List items that are not inline arrays (bare string, JSON-encoded inline
      array, number, `{content}`/`{text}` wrapper, also in a section) become
      inline arrays: all four show them. A `nil` item becomes `[]`: all four
      already draw it as an empty item (the case counts items).
    * A `paragraph` node inside a list item's inline array is unwrapped:
      Elixir, React and Go show it; mobile misses it.
    * The nine legacy list types, and a `list` with `content`, become `list` +
      `items` from `items`, `content` or `children`. String items in
      `bullet_list`, `bulleted_list`, `bulleted-list`, `ordered-list`: all
      four show them; in `bullet-list`, `bulletedList`, `ordered_list`: all
      four miss them. TipTap `bulletList`/`orderedList` + `content`,
      `bulletList` + `children`, `list` + `content`: all four miss them.
    * A table with `content` (TipTap rows, where only the FIRST row becomes
      the head, if marked `header: true` or all header cells; or a
      `{head|header, rows}` map) or a `headers` head: all four miss them.
    * A head from string `columns`: Elixir shows it as head; React, Go and
      mobile miss it. `columns` labels, `{text}` columns, bare string head
      cells: all four show them as head; record rows, `{cells}` rows, bare
      string and `{content: [paragraph]}` cells: all four show them. A first
      `{cells}` row marked `header: true`, or with every cell marked: all
      four show it as head. Table `header: true` lifts the first row: Elixir
      and Go show it as head; React and mobile show it as a body row.
    * A `callout` with only `text` gets `content`: all four show it.
    * `notes` items given as a string or inline array become `text` maps: Go
      shows them; Elixir, React and mobile miss them (live:
      `heggemsnes-act`). `cards` items, same rewrite: all four miss them.
      `pipeline` nodes become `title` maps: all four miss them. An inline
      array also keeps its structure under `inline`. TYPE-KEYED: `byline`
      string items are the designed shape and pass through byte-identical.
    * text-keyed leaves (`%{"type" => "text", "text" => …}`, or `value: nil`
      beside `text`) become value-keyed, in paragraphs, headings, list items,
      table cells and heads (as head), sections and marks: Elixir, React and
      Go show them; mobile misses them. A STRING `value` leaf is left byte-identical.
  """
  @spec normalize_render_shapes(list()) :: list()
  def normalize_render_shapes(blocks) when is_list(blocks) do
    blocks
    |> normalize_list_items()
    |> Enum.map(&normalize_render_block/1)
    |> Enum.map(&normalize_inline_leaf_dialect/1)
  end

  def normalize_render_shapes(other), do: other

  @doc """
  Reject a block list holding an ELEMENT that is not an object, at any nesting
  level the render walk descends.

  ## Why this exists next to `validate_render_shapes/1`

  `validate_render_shapes/1` is the PAPER publish gate: it is deliberately
  strict (list items, table rows/cells, legacy list dialects) and only runs for
  `@paper_type`. This one is the TYPE floor every document write needs, and it
  refuses exactly ONE shape — a non-map element — because that shape is the only
  one that CRASHES:

      Render.render_blocks/2   # `when is_list(blocks)` — the LIST is guarded
      |> Enum.map(&render_block(&1, opts))
      # render_block/2 is `when is_map(block)` — the ELEMENT is not

  so `["notamap"]` clears the list guard and then raises `FunctionClauseError`
  inside the write projection (`Content.Writer` → `Projection.project/4` →
  `Projection.project_body/2` → `Render.render_blocks/2`), which reaches the
  client as an uncaught 500 with an HTML body instead of the v1 JSON envelope.
  Every OTHER malformed shape the corpus produces already renders to `""`
  (`Compose.block_to_html/2` and `Compose.figure_html/3` both carry a non-map
  catch-all), so widening this beyond the element type would REJECT writes that
  are accepted today.

  ## Descent

  This walk, `normalize_render_shapes/1` and `render_shape_errors/2` all descend
  through ONE owner — `reduce_child_block_lists/4` — so the three agree on what
  a nested block list is BY CONSTRUCTION rather than by three hand-kept key
  lists. That owner reaches:

    * `"blocks"` and `"children"` on any block (the generic arm), and
    * the container bodies whose block list is NOT under either key:
      `steps[].blocks|children` (a step ROW is not a block — its body is two
      levels down), `tabs[].blocks`, and each `columns[]` entry, which IS a
      block list rather than a block.

  Before #11621 only the first line was descended, so nothing inside
  `steps`/`tabs`/`columns` was normalized or error-walked by ANY arm. Still not
  descended: `figure`'s single `"child"` map, which is not a list.

  A nested non-map is not itself a crash (the compose bridge renders it as
  `""`), but it is silent content LOSS behind a 200, so it is refused at the
  same door.

  Returns `:ok`, or `{:error, {:malformed_blocks, %{"blocks" => [path, …]}}}`,
  which `Barkpark.Content.Errors` renders as a 400 `malformed` envelope.
  """
  @spec validate_block_elements(term(), String.t()) ::
          :ok | {:error, {:malformed_blocks, map()}}
  def validate_block_elements(blocks, path \\ "blocks")

  def validate_block_elements(blocks, path) when is_list(blocks) and is_binary(path) do
    case block_element_errors(blocks, path) do
      [] -> :ok
      errors -> {:error, {:malformed_blocks, %{"blocks" => errors}}}
    end
  end

  # A non-list block root never reaches `render_blocks/2` (its `is_list` guard
  # holds) — the scaffold falls back to an empty paragraph and the projection
  # skips it. Nothing to refuse.
  def validate_block_elements(_blocks, _path), do: :ok

  defp block_element_errors(blocks, path) do
    blocks
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {block, index} when is_map(block) ->
        {_block, errors} =
          reduce_child_block_lists(block, "#{path}[#{index}]", [], fn children, child_path, acc ->
            {children, acc ++ block_element_errors(children, child_path)}
          end)

        errors

      {_block, index} ->
        ["#{path}[#{index}] must be an object"]
    end)
  end

  @doc """
  Reject a Paper block tree that still contains a reader-incompatible shape
  after normalization. Metadata-bearing wrappers are accepted when every
  reader has a lossless fallback for their content field.
  """
  @spec validate_render_shapes(term()) :: :ok | {:error, {:invalid_paper_structure, map()}}
  def validate_render_shapes(blocks) when is_list(blocks) do
    case render_shape_errors(blocks, "blocks") do
      [] -> :ok
      errors -> {:error, {:invalid_paper_structure, structure_refusal_details(blocks, errors)}}
    end
  end

  def validate_render_shapes(_),
    do:
      {:error,
       {:invalid_paper_structure,
        %{"blocks" => ["must be an array when a Paper declares a block body"]}}}

  # The refusal's registered hint tells the author to "Fix the listed block
  # paths", and the `blocks` messages do carry a POSITIONAL one
  # (`blocks[12].rows[0].cells[1] has no renderable inline content`). What they
  # never carried is the authored block ID — the token an author greps their own
  # document for, and the one the reporter of this wall had to BISECT a
  # 105-block Paper to recover ("the first rejecting block was b12"). A
  # positional index is only as good as the caller's copy of the list; the id
  # survives an insert above it. `block_ids` names the offending blocks
  # directly, deduplicated, in first-refusal order.
  #
  # Purely ADDITIVE: `blocks` stays byte-identical, and the key is OMITTED (not
  # emitted empty) when no offending block carries an id, so a block list
  # without ids refuses exactly as it always did.
  defp structure_refusal_details(blocks, errors) do
    ids =
      errors
      |> Enum.map(&leading_block_index/1)
      |> Enum.uniq()
      |> Enum.flat_map(fn
        nil ->
          []

        index ->
          case Enum.at(blocks, index) do
            %{"id" => id} when is_binary(id) and id != "" -> [id]
            _ -> []
          end
      end)

    case ids do
      [] -> %{"blocks" => errors}
      ids -> %{"blocks" => errors, "block_ids" => ids}
    end
  end

  defp leading_block_index(message) when is_binary(message) do
    case Regex.run(~r/^blocks\[(\d+)\]/, message) do
      [_, index] -> String.to_integer(index)
      _ -> nil
    end
  end

  defp leading_block_index(_), do: nil

  defp render_shape_errors(blocks, prefix) do
    blocks
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {block, index} when is_map(block) ->
        render_block_errors(block, "#{prefix}[#{index}]")

      {_block, index} ->
        ["#{prefix}[#{index}] must be an object"]
    end)
  end

  defp render_block_errors(%{"type" => "list"} = block, path) do
    case Map.get(block, "items") do
      items when is_list(items) ->
        items
        |> Enum.with_index()
        |> Enum.flat_map(fn
          {item, _index} when is_list(item) ->
            []

          {%{"content" => content}, _index} when is_list(content) ->
            []

          {%{"text" => text}, _index} when is_binary(text) ->
            []

          {_item, index} ->
            ["#{path}.items[#{index}] has no renderable inline content"]
        end)

      _ ->
        ["#{path}.items must be an array"]
    end
  end

  defp render_block_errors(%{"type" => type}, path)
       when type in [
              "bulletList",
              "bullet_list",
              "bullet-list",
              "bulletedList",
              "bulleted_list",
              "bulleted-list",
              "orderedList",
              "ordered_list",
              "ordered-list"
            ],
       do: ["#{path}.type must be list before the block reaches readers"]

  defp render_block_errors(%{"type" => "table"} = block, path) do
    rows = Map.get(block, "rows")

    cond do
      not is_list(rows) ->
        ["#{path}.rows must be an array"]

      valid_record_table?(block, rows) ->
        []

      true ->
        row_errors =
          rows
          |> Enum.with_index()
          |> Enum.flat_map(fn {row, index} ->
            render_table_row_errors(row, "#{path}.rows[#{index}]")
          end)

        head_errors =
          case Map.get(block, "head") || Map.get(block, "header") do
            nil ->
              []

            [] ->
              []

            # `head: true` (either spelling) is the PROMOTE-ROW-0 dialect the
            # renderer already speaks: compose.ex matches `{true, [first |
            # rest]}` and lifts row 0 into the head row, and renders `{true,
            # []}` as a headless table. The gate spoke neither — the flag fell
            # through to `render_table_row_errors(true, path)`, whose catch-all
            # refused a block its own reader composes end to end. The promoted
            # cells are `rows[0]`, which `row_errors` above has already
            # validated, so there is nothing left for this arm to check.
            true ->
              []

            head ->
              render_table_row_errors(head, "#{path}.head")
          end

        head_errors ++ row_errors
    end
  end

  defp render_block_errors(block, path) do
    {_block, errors} =
      reduce_child_block_lists(block, path, [], fn children, child_path, acc ->
        {children, acc ++ render_shape_errors(children, child_path)}
      end)

    errors
  end

  defp render_table_row_errors(%{"cells" => cells}, path) when is_list(cells),
    do: render_table_cell_errors(cells, path)

  defp render_table_row_errors(cells, path) when is_list(cells),
    do: render_table_cell_errors(cells, path)

  defp render_table_row_errors(_row, path), do: ["#{path} has no renderable cells"]

  defp render_table_cell_errors(cells, path) do
    cells
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {cell, _index} when is_list(cell) ->
        []

      {%{"content" => content}, _index} when is_list(content) ->
        []

      {%{"text" => text}, _index} when is_binary(text) ->
        []

      {_cell, index} ->
        ["#{path}.cells[#{index}] has no renderable inline content"]
    end)
  end

  defp valid_record_table?(%{"columns" => columns}, rows)
       when is_list(columns) and columns != [] do
    keys =
      if Enum.all?(columns, &is_map/1),
        do: Enum.map(columns, &Map.get(&1, "key")),
        else: []

    Enum.all?(columns, &is_map/1) and
      Enum.all?(keys, &(is_binary(&1) and &1 != "")) and
      Enum.uniq(keys) == keys and
      Enum.all?(columns, fn column ->
        label = Map.get(column, "label")
        is_nil(label) or is_binary(label)
      end) and
      Enum.all?(rows, fn row ->
        is_map(row) and Map.keys(row) -- keys == [] and
          Enum.all?(Map.values(row), &record_table_scalar?/1)
      end)
  end

  defp valid_record_table?(_block, _rows), do: false

  # ── the ONE owner of "where a block keeps nested block lists" ──────────────
  #
  # Every walk in this module that descends into a block's children routes
  # through here — `normalize_render_block/1` (WRITE), `block_element_errors/2`
  # and `render_block_errors/2` (READ) — so the three walkers agree on what a
  # nested block list is BY CONSTRUCTION, not by three hand-kept key lists that
  # drift the day one of them grows.
  #
  # It is TYPE-KEYED, not a generic reduce over a key set, because the container
  # shapes genuinely differ and a generic reduce reaches NONE of them:
  #
  #   * `steps` holds ROWS (`%{"title" => …, "blocks" => […]}`) — the block list
  #     is TWO levels down, and a row is not a block (`PortableDoc.BlockIds`
  #     says so in as many words and projects the row's selected body only).
  #   * `tabs` holds `%{"label" => …, "blocks" => […]}` rows — same two levels.
  #   * `columns` holds a list of LISTS: each column IS a block list
  #     (`Compose.compose_block/2` calls `render_blocks(List.wrap(col), …)`), so
  #     a reduce treating `columns` as a block list hands a LIST to the
  #     map-guarded normalizer clause, which returns it untouched.
  #
  # `EpicQuality.nested_keys/0` is deliberately NOT reused. That set is the
  # authoring wall's MAP CENSUS (every map anywhere), not a statement about
  # where block LISTS live. Swapping this owner for a generic reduce over it
  # reds 7 tests in `ContainerDescentTest`: `columns` is reached by none of the
  # three walkers, an opaque `%{"columns" => [...]}` body is coerced instead of
  # left alone, and a steps row carrying both `children` and `blocks` has the
  # hidden `blocks` alias rewritten — the rewrite `PortableDoc.BlockIds`
  # refuses by name. It also carries `panels`, a key no block type here emits.
  #
  # STILL NOT DESCENDED, on purpose: `figure`'s single `"child"` map (not a
  # list) and `expandable`'s alias body, which the generic `blocks`/`children`
  # arm below already reaches for every shape that stores one.
  defp reduce_child_block_lists(%{"type" => "steps", "steps" => rows} = block, path, acc, fun)
       when is_list(rows) do
    {rows, acc} =
      rows
      |> Enum.with_index()
      |> Enum.map_reduce(acc, fn {row, index}, acc ->
        reduce_visible_body(row, "#{path}.steps[#{index}]", acc, fun)
      end)

    {Map.put(block, "steps", rows), acc}
  end

  defp reduce_child_block_lists(%{"type" => "tabs", "tabs" => rows} = block, path, acc, fun)
       when is_list(rows) do
    {rows, acc} =
      rows
      |> Enum.with_index()
      |> Enum.map_reduce(acc, fn
        {row, index}, acc when is_map(row) ->
          case Map.get(row, "blocks") do
            children when is_list(children) ->
              {children, acc} = fun.(children, "#{path}.tabs[#{index}].blocks", acc)
              {Map.put(row, "blocks", children), acc}

            _opaque ->
              {row, acc}
          end

        {row, _index}, acc ->
          {row, acc}
      end)

    {Map.put(block, "tabs", rows), acc}
  end

  defp reduce_child_block_lists(
         %{"type" => "columns", "columns" => columns} = block,
         path,
         acc,
         fun
       )
       when is_list(columns) do
    {columns, acc} =
      columns
      |> Enum.with_index()
      |> Enum.map_reduce(acc, fn
        {column, index}, acc when is_list(column) ->
          fun.(column, "#{path}.columns[#{index}]", acc)

        {column, _index}, acc ->
          {column, acc}
      end)

    {Map.put(block, "columns", columns), acc}
  end

  defp reduce_child_block_lists(block, path, acc, fun) when is_map(block) do
    Enum.reduce(["blocks", "children"], {block, acc}, fn key, {block, acc} ->
      case Map.get(block, key) do
        children when is_list(children) ->
          {children, acc} = fun.(children, "#{path}.#{key}", acc)
          {Map.put(block, key, children), acc}

        _ ->
          {block, acc}
      end
    end)
  end

  defp reduce_child_block_lists(block, _path, acc, _fun), do: {block, acc}

  # A steps ROW keeps its body under the SAME `children`-then-`blocks` alias
  # discipline every other container here uses (`visible_body_key/1`), so a row
  # carrying both never has the hidden compatibility alias rewritten.
  defp reduce_visible_body(container, path, acc, fun) when is_map(container) do
    case visible_body_key(container) do
      nil ->
        {container, acc}

      key ->
        {children, acc} = fun.(Map.fetch!(container, key), "#{path}.#{key}", acc)
        {Map.put(container, key, children), acc}
    end
  end

  defp reduce_visible_body(container, _path, acc, _fun), do: {container, acc}

  defp normalize_render_block(%{"type" => type} = block)
       when type in [
              "bulletList",
              "bullet_list",
              "bullet-list",
              "bulletedList",
              "bulleted_list",
              "bulleted-list",
              "orderedList",
              "ordered_list",
              "ordered-list"
            ] do
    normalize_legacy_list_shape(block, type in ["orderedList", "ordered_list", "ordered-list"])
  end

  defp normalize_render_block(%{"type" => "list", "content" => content} = block)
       when is_list(content) do
    normalize_legacy_list_shape(block, Map.get(block, "ordered") == true)
  end

  defp normalize_render_block(%{"type" => "list", "items" => items} = block)
       when is_list(items) do
    Map.put(block, "items", Enum.map(items, &normalize_wrapped_list_item/1))
  end

  defp normalize_render_block(%{"type" => "table", "content" => content} = block)
       when is_list(content) or is_map(content) do
    normalize_legacy_table_shape(block)
  end

  defp normalize_render_block(%{"type" => "table"} = block) do
    block
    |> canonicalize_table_headers_key()
    |> normalize_table_shape()
  end

  defp normalize_render_block(%{"type" => "callout", "text" => text} = block)
       when is_binary(text) do
    content = Map.get(block, "content")
    slots = Map.get(block, "slots")

    if String.trim(text) != "" and content in [nil, []] and slots in [nil, %{}] do
      block
      |> Map.delete("text")
      |> Map.put("content", [%{"type" => "text", "value" => text}])
    else
      block
    end
  end

  # `notes`/`cards` items are addressed as MAPS (`components.ex` reads
  # `label`/`title`/`text` through `get/2`, which is nil on a binary) — an
  # agent raised on prose blocks hands them bare strings (or inline arrays)
  # and the row's text is missing behind a 200 in every reader except Go's
  # `notes` (raw-render-shapes.json has the per-reader rows). Rescue the two
  # derivable shapes into the text-map dialect; canonical map items pass
  # byte-identical (idempotent).
  # TYPE-KEYED on purpose: `byline` string items are the DESIGNED shape
  # (compose.ex:231-245 joins stringish items; 215 live papers = 28% of the
  # corpus) — a generic items-must-be-maps arm is forbidden.
  defp normalize_render_block(%{"type" => type, "items" => items} = block)
       when type in ["notes", "cards"] and is_list(items) do
    Map.put(block, "items", Enum.map(items, &normalize_widget_item/1))
  end

  # Pipeline nodes get their OWN rescue key: every pipeline reader renders
  # `title` (components.ex pipeline_html, pdrender stageRenderer, the web
  # projection's `title`/`detail`) and NONE reads `text` — a `%{"text" => s}`
  # rescue here would rewrite stored bytes into a shape that still renders an
  # empty node (proven against Components.pipeline_html/1 in the independent
  # second review of #11616).
  defp normalize_render_block(%{"type" => "pipeline", "nodes" => nodes} = block)
       when is_list(nodes) do
    Map.put(block, "nodes", Enum.map(nodes, &normalize_pipeline_node/1))
  end

  defp normalize_render_block(block) when is_map(block) do
    {normalized, _acc} =
      reduce_child_block_lists(block, "", nil, fn children, _child_path, acc ->
        {normalize_render_shapes(children), acc}
      end)

    normalized
  end

  defp normalize_render_block(block), do: block

  # ONE widget item/node → the text-map dialect the readers understand. A map
  # (the canonical shape) is untouched; a bare string becomes `%{"text" => s}`;
  # an inline ARRAY gets its plain text under `text` for today's readers. An
  # inline array with NO derivable text — or any other scalar — is left as-is:
  # this is a rescue arm, never a destroyer.
  #
  # POLICY for inline-array items and nodes (task-95e93702fdae9fd6, F4): the
  # author's structure is NEVER flattened away. The plain text is ADDED under
  # the key every reader renders (`text`, or `title` for pipeline nodes), and
  # the original inline array — leaf dialect normalized, marks, links,
  # wikilinks and code intact — is KEPT under the sibling key `inline`. No
  # reader in either engine reads `inline` today, so render bytes are exactly
  # what the flattening produced; a reader that learns rich item rendering
  # reads `inline` and gets the markup back. Writing only the flattened text
  # (the old behaviour) was one-way: the markup could never return.
  @widget_inline_key "inline"

  defp normalize_widget_item(item) when is_binary(item), do: %{"text" => item}

  defp normalize_widget_item(item) when is_list(item), do: rescue_inline_array(item, "text")

  defp normalize_widget_item(item), do: item

  # ONE pipeline node → the title-map dialect the pipeline readers render.
  # Same rescue discipline as normalize_widget_item, different key.
  defp normalize_pipeline_node(node) when is_binary(node), do: %{"title" => node}

  defp normalize_pipeline_node(node) when is_list(node), do: rescue_inline_array(node, "title")

  defp normalize_pipeline_node(node), do: node

  defp rescue_inline_array(inline, text_key) do
    case inline_plain_text(inline) do
      "" -> inline
      text -> %{text_key => text, @widget_inline_key => normalize_inline_nodes(inline)}
    end
  end

  # Flatten an inline array (or one inline node) to concatenated PLAIN text,
  # marks dropped: a leaf contributes its `value` (or TipTap `text`), a mark
  # node its flattened `children`/`content`, a bare string itself.
  defp inline_plain_text(nodes) when is_list(nodes),
    do: nodes |> Enum.map(&inline_plain_text/1) |> Enum.join()

  defp inline_plain_text(s) when is_binary(s), do: s
  defp inline_plain_text(n) when is_number(n), do: to_string(n)

  defp inline_plain_text(%{} = node) do
    cond do
      is_binary(Map.get(node, "value")) -> Map.get(node, "value")
      is_binary(Map.get(node, "text")) -> Map.get(node, "text")
      is_list(Map.get(node, "children")) -> inline_plain_text(Map.get(node, "children"))
      is_list(Map.get(node, "content")) -> inline_plain_text(Map.get(node, "content"))
      true -> ""
    end
  end

  defp inline_plain_text(_), do: ""

  # ── inline-leaf dialect (TipTap `text` → canonical `value`) ────────────────
  #
  # The canonical text leaf carries `value`. `Render.Inline.compose_inline/2`
  # has dual-read `value || text` since 2026-08-23 (and its Go twin through
  # `attrStrFirst(n, "value", "text")`), so a TipTap-dialect leaf no longer
  # renders as "" — but that tolerance is a SAFETY NET at one reader, not a
  # contract every consumer honours, and this is the chokepoint whose job is to
  # store ONE shape. Normalize at the write
  # chokepoint over every inline-bearing surface: block `content`, list
  # `items`, table `rows`/`head` cells, and nested `blocks`/`children`
  # containers. A leaf already carrying `value` is left byte-identical
  # (`value` wins at render), as is everything that is not a text leaf.
  defp normalize_inline_leaf_dialect(%{} = block) do
    block
    |> normalize_inline_under("content")
    |> normalize_list_item_leaves()
    |> normalize_table_leaves()
    |> normalize_nested_block_leaves()
  end

  defp normalize_inline_leaf_dialect(other), do: other

  defp normalize_inline_under(%{} = block, key) do
    case Map.get(block, key) do
      nodes when is_list(nodes) -> Map.put(block, key, normalize_inline_nodes(nodes))
      _ -> block
    end
  end

  defp normalize_list_item_leaves(%{"type" => "list", "items" => items} = block)
       when is_list(items) do
    Map.put(
      block,
      "items",
      Enum.map(items, fn
        item when is_list(item) -> item |> unwrap_block_wrappers() |> normalize_inline_nodes()
        item -> item
      end)
    )
  end

  defp normalize_list_item_leaves(block), do: block

  # A list item's entry is an ARRAY OF INLINE NODES. A block-level node sitting
  # in it — `{"type":"paragraph","content":[…]}` or the `"list-item"` twin —
  # carries its text one level too deep. #15701 taught the READER to unwrap it
  # (render/inline.ex `unwrap_block_wrappers/1`); this is the WRITE half, so
  # stored documents converge on the canonical inline array instead of relying
  # on every reader being forgiving forever. Measured 2026-09-02: 75 items
  # across 4 published papers (56 `paragraph`-wrapped, 19 `list-item`-wrapped)
  # rendered as `<li><span></span></li>`, and NOTHING on the write path caught
  # it — `render_block_errors/2` accepts the item because the item IS a list and
  # it never looks at the leaves, and `normalize_wrapped_list_item/1` only
  # unwraps an ITEM-level map of `map_size == 1`, so a two-key
  # `{"type","content"}` node inside the array falls straight through.
  #
  # SAME PREDICATE AND SAME DEPTH AS THE RENDERER, deliberately: a non-empty
  # `content` list, exactly ONE level, no recursion. That makes the rewrite
  # RENDER-PRESERVING — the reader would have unwrapped precisely these nodes
  # anyway, so normalizing on write can never change what a paper displays.
  #
  # SCOPED TO LIST ITEMS, not to every inline array on the write path. The
  # reader can afford the shared walk because unwrapping there is a display
  # choice it re-makes on every request; a WRITE is permanent, and a block's
  # `content` is not always an inline array (nested-block containers put real
  # blocks there), so a generic write-side unwrap could flatten authored
  # structure. A list item's entry always IS an inline array, so this arm is
  # unambiguous. The non-list contexts stay covered by the reader's unwrap.
  defp unwrap_block_wrappers(nodes) when is_list(nodes) do
    Enum.flat_map(nodes, fn
      %{"content" => [_ | _] = inner} -> inner
      node -> [node]
    end)
  end

  defp normalize_table_leaves(%{"type" => "table"} = block) do
    block =
      case Map.get(block, "rows") do
        rows when is_list(rows) ->
          Map.put(block, "rows", Enum.map(rows, &normalize_table_row_leaves/1))

        _ ->
          block
      end

    # BOTH head spellings. `header` is first-class at the gate
    # (`render_block_errors/2` reads `head || header`) and at the renderer
    # (compose.ex `declared_head` falls back to `header`), but this rescue only
    # ever reached `head` — so a TipTap text-keyed leaf inside a `header` cell
    # got no dialect normalization and rendered as the empty string forever,
    # exactly the failure #11616 closed on every other inline-bearing surface.
    Enum.reduce(["head", "header"], block, fn key, acc ->
      case Map.get(acc, key) do
        cells when is_list(cells) -> Map.put(acc, key, normalize_table_cells_leaves(cells))
        _ -> acc
      end
    end)
  end

  defp normalize_table_leaves(block), do: block

  defp normalize_table_row_leaves(row) when is_list(row), do: normalize_table_cells_leaves(row)

  defp normalize_table_row_leaves(%{"cells" => cells} = row) when is_list(cells),
    do: Map.put(row, "cells", normalize_table_cells_leaves(cells))

  defp normalize_table_row_leaves(row), do: row

  defp normalize_table_cells_leaves(cells) do
    Enum.map(cells, fn
      cell when is_list(cell) ->
        normalize_inline_nodes(cell)

      %{"content" => content} = cell when is_list(content) ->
        Map.put(cell, "content", normalize_inline_nodes(content))

      cell ->
        cell
    end)
  end

  defp normalize_nested_block_leaves(block) do
    Enum.reduce(["blocks", "children"], block, fn key, acc ->
      case Map.get(acc, key) do
        children when is_list(children) ->
          Map.put(acc, key, Enum.map(children, &normalize_inline_leaf_dialect/1))

        _ ->
          acc
      end
    end)
  end

  defp normalize_inline_nodes(nodes), do: Enum.map(nodes, &normalize_inline_node/1)

  # A STRING `value` already wins at render and is left byte-identical. Any
  # other value — an explicit `null` from a JSON producer, which the renderer
  # coerces to "" — is no value at all, so the real `text` is rescued into it
  # (task-40529c5ad14ae43e; a `Map.has_key?` guard read the null as canonical).
  defp normalize_inline_node(%{"type" => "text", "text" => text} = leaf) when is_binary(text) do
    if is_binary(Map.get(leaf, "value")) do
      leaf
    else
      leaf |> Map.delete("text") |> Map.put("value", text)
    end
  end

  defp normalize_inline_node(%{} = node) do
    Enum.reduce(["children", "content"], node, fn key, acc ->
      case Map.get(acc, key) do
        list when is_list(list) -> Map.put(acc, key, normalize_inline_nodes(list))
        _ -> acc
      end
    end)
  end

  defp normalize_inline_node(other), do: other

  defp normalize_wrapped_list_item(%{"content" => content} = item)
       when is_list(content) and map_size(item) == 1,
       do: content

  defp normalize_wrapped_list_item(%{"text" => text} = item)
       when is_binary(text) and map_size(item) == 1,
       do: [%{"type" => "text", "value" => text}]

  defp normalize_wrapped_list_item(item), do: item

  defp normalize_legacy_list_shape(block, ordered_default) do
    source =
      Enum.find_value(["items", "content", "children"], fn key ->
        case Map.get(block, key) do
          items when is_list(items) -> items
          _ -> nil
        end
      end)

    with items when is_list(items) <- source,
         {:ok, normalized_items} <- map_legacy_inline_items(items) do
      style =
        String.downcase(to_string(Map.get(block, "style") || Map.get(block, "listStyle") || ""))

      ordered =
        ordered_default or Map.get(block, "ordered") == true or
          style in ~w(ordered number numbered decimal)

      block
      |> Map.drop(["content", "children", "items", "style", "listStyle"])
      |> Map.put("type", "list")
      |> Map.put("ordered", ordered)
      |> Map.put("items", normalized_items)
    else
      _ -> block
    end
  end

  defp map_legacy_inline_items(items) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case normalize_legacy_list_item(item) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      :error -> :error
    end
  end

  defp normalize_legacy_list_item(%{"id" => id} = item) when is_binary(id) do
    if Map.keys(item) -- ["id", "content", "text"] == [] and
         (is_list(Map.get(item, "content")) or is_binary(Map.get(item, "text"))) do
      {:ok, item}
    else
      normalize_legacy_inline(item)
    end
  end

  defp normalize_legacy_list_item(item), do: normalize_legacy_inline(item)

  defp normalize_legacy_inline(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_list(decoded) or is_map(decoded) ->
        normalize_legacy_inline(decoded)

      _ ->
        {:ok, [%{"type" => "text", "value" => value}]}
    end
  end

  defp normalize_legacy_inline(nil), do: {:ok, []}

  defp normalize_legacy_inline(value) when is_number(value) or is_boolean(value),
    do: {:ok, [%{"type" => "text", "value" => to_string(value)}]}

  defp normalize_legacy_inline(values) when is_list(values) do
    Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
      case normalize_legacy_inline(value) do
        {:ok, inline} -> {:cont, {:ok, acc ++ inline}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp normalize_legacy_inline(%{"type" => "text", "value" => value} = node)
       when is_binary(value),
       do: {:ok, [Map.delete(node, "text")]}

  defp normalize_legacy_inline(%{"type" => type, "content" => content})
       when type in [
              "paragraph",
              "listItem",
              "list_item",
              "tableCell",
              "table_cell",
              "tableHeader",
              "table_header"
            ] and is_list(content),
       do: normalize_legacy_inline(content)

  defp normalize_legacy_inline(%{"content" => content} = wrapper)
       when is_list(content) and map_size(wrapper) == 1,
       do: normalize_legacy_inline(content)

  defp normalize_legacy_inline(%{"text" => text} = wrapper)
       when is_binary(text) and map_size(wrapper) == 1,
       do: {:ok, [%{"type" => "text", "value" => text}]}

  defp normalize_legacy_inline(%{"type" => type} = inline) when is_binary(type) and type != "",
    do: {:ok, [inline]}

  defp normalize_legacy_inline(_value), do: :error

  defp normalize_legacy_table_shape(%{"content" => content} = block) do
    {head, rows} =
      case content do
        content when is_map(content) ->
          {Map.get(content, "head") || Map.get(content, "header"), Map.get(content, "rows")}

        content when is_list(content) ->
          {nil, content}

        _ ->
          {nil, nil}
      end

    with rows when is_list(rows) <- rows,
         {:ok, normalized_rows, header_flags} <- normalize_legacy_table_rows(rows),
         {:ok, explicit_head} <- normalize_optional_legacy_head(head) do
      {resolved_head, resolved_rows} =
        cond do
          is_list(explicit_head) -> {explicit_head, normalized_rows}
          normalized_rows != [] and hd(header_flags) -> {hd(normalized_rows), tl(normalized_rows)}
          true -> {nil, normalized_rows}
        end

      normalized =
        block
        |> Map.drop(["content", "head", "header", "rows"])
        |> Map.put("type", "table")
        |> Map.put("rows", resolved_rows)

      if is_list(resolved_head), do: Map.put(normalized, "head", resolved_head), else: normalized
    else
      _ -> block
    end
  end

  defp normalize_legacy_table_shape(block), do: block

  defp normalize_legacy_table_rows(rows) do
    Enum.reduce_while(rows, {:ok, [], []}, fn row, {:ok, row_acc, flag_acc} ->
      case normalize_legacy_table_row(row) do
        {:ok, cells, header?} ->
          {:cont, {:ok, [cells | row_acc], [header? | flag_acc]}}

        :error ->
          {:halt, :error}
      end
    end)
    |> case do
      {:ok, reversed_rows, reversed_flags} ->
        {:ok, Enum.reverse(reversed_rows), Enum.reverse(reversed_flags)}

      :error ->
        :error
    end
  end

  defp normalize_legacy_table_row(row) when is_list(row),
    do: normalize_legacy_table_cells(row, false)

  defp normalize_legacy_table_row(row) when is_map(row) do
    cells =
      if is_list(Map.get(row, "content")),
        do: Map.get(row, "content"),
        else: Map.get(row, "cells")

    if is_list(cells) do
      cell_headers =
        Enum.map(cells, fn
          %{"header" => true} -> true
          %{"type" => type} when type in ["tableHeader", "table_header"] -> true
          _ -> false
        end)

      header? = Map.get(row, "header") == true or (cells != [] and Enum.all?(cell_headers))
      normalize_legacy_table_cells(cells, header?)
    else
      :error
    end
  end

  defp normalize_legacy_table_row(_row), do: :error

  defp normalize_legacy_table_cells(cells, header?) do
    case map_legacy_inline_values(cells) do
      {:ok, normalized} -> {:ok, normalized, header?}
      :error -> :error
    end
  end

  defp normalize_optional_legacy_head(nil), do: {:ok, nil}

  defp normalize_optional_legacy_head(head) when is_list(head),
    do: map_legacy_inline_values(head)

  defp normalize_optional_legacy_head(_head), do: :error

  defp map_legacy_inline_values(values) do
    Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
      case normalize_legacy_inline(value) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      :error -> :error
    end
  end

  defp normalize_table_shape(%{"rows" => rows} = block) when is_list(rows) do
    case normalize_record_table(block, rows) do
      {:ok, record_table} ->
        record_table

      :not_record_table ->
        normalize_array_table(block, rows)
    end
  end

  defp normalize_table_shape(block), do: block

  defp normalize_record_table(%{"columns" => columns} = block, rows)
       when is_list(columns) and columns != [] do
    keys =
      if Enum.all?(columns, &is_map/1),
        do: Enum.map(columns, &Map.get(&1, "key")),
        else: []

    valid? =
      Enum.all?(columns, &is_map/1) and
        Enum.all?(keys, &(is_binary(&1) and &1 != "")) and
        Enum.uniq(keys) == keys and
        Enum.all?(columns, fn column ->
          label = Map.get(column, "label")
          is_nil(label) or is_binary(label)
        end) and
        Enum.all?(rows, fn row ->
          is_map(row) and Map.keys(row) -- keys == [] and
            Enum.all?(Map.values(row), &record_table_scalar?/1)
        end)

    if valid? do
      head =
        Enum.map(columns, fn column ->
          [%{"type" => "text", "value" => Map.get(column, "label") || Map.get(column, "key")}]
        end)

      normalized_rows =
        Enum.map(rows, fn row ->
          Enum.map(keys, fn key ->
            [%{"type" => "text", "value" => record_table_text(Map.get(row, key))}]
          end)
        end)

      {:ok,
       block
       |> Map.delete("columns")
       |> Map.put("head", head)
       |> Map.put("rows", normalized_rows)}
    else
      :not_record_table
    end
  end

  defp normalize_record_table(_block, _rows), do: :not_record_table

  defp record_table_scalar?(value),
    do: is_nil(value) or is_binary(value) or is_number(value) or is_boolean(value)

  defp record_table_text(nil), do: ""
  defp record_table_text(value), do: to_string(value)

  # The `headers` (PLURAL) head spelling — the one dialect that reached exactly
  # ONE reader. The Bulldocs BPML printer has always accepted it
  # (`printer.ex` — `alias_get(b, ["head", "header", "headers", "columns"])`),
  # so a BPML export printed the header row. Nothing else did: compose.ex
  # resolves `head` / `header` / `columns` / a legacy header ROW and drops
  # `headers` on the floor, so the authored header row rendered as NOTHING
  # behind a 200; `render_block_errors/2` reads `head || header`, so its cells
  # were never validated (an unrenderable one published clean, and the wall
  # named no path because it never looked); and neither the inline-leaf rescue
  # nor the bare-string cell rescue keys on it. That is what makes a `bp doc
  # get` of a `headers`-keyed table un-round-trippable: the bytes come back and
  # go back in, and the head is silently not there.
  #
  # Canonicalize the key ONCE, here at the write chokepoint, and all three
  # surfaces inherit the dialect for free. Renaming only — cell bytes are
  # untouched. A block that already declares a non-empty `head` keeps BOTH keys
  # verbatim: `head` wins in every reader, and dropping the twin would delete
  # authored content this function has no mandate to judge.
  defp canonicalize_table_headers_key(block) do
    with cells when is_list(cells) and cells != [] <- Map.get(block, "headers"),
         head when head in [nil, []] <- Map.get(block, "head") do
      block |> Map.delete("headers") |> Map.put("head", cells)
    else
      _ -> block
    end
  end

  defp table_head_or_header(block) do
    case Map.get(block, "head") do
      nil -> Map.get(block, "header")
      [] -> Map.get(block, "header")
      head -> head
    end
  end

  defp normalize_array_table(block, rows) do
    block =
      if is_list(Map.get(block, "head")) and Map.get(block, "head") != [] and
           Map.get(block, "header") == true,
         do: Map.delete(block, "header"),
         else: block

    block =
      case {table_head_or_header(block), Map.get(block, "columns")} do
        {head, columns} when head in [nil, []] and is_list(columns) and columns != [] ->
          cond do
            Enum.all?(columns, fn
              %{"text" => text} = column when is_binary(text) -> map_size(column) == 1
              _ -> false
            end) ->
              block
              |> Map.delete("columns")
              |> Map.put(
                "head",
                Enum.map(columns, fn %{"text" => text} ->
                  [%{"type" => "text", "value" => text}]
                end)
              )

            Enum.all?(columns, &record_table_scalar?/1) ->
              block
              |> Map.delete("columns")
              |> Map.put(
                "head",
                Enum.map(columns, fn value ->
                  [%{"type" => "text", "value" => record_table_text(value)}]
                end)
              )

            true ->
              block
          end

        _ ->
          block
      end

    {block, rows} =
      case {table_head_or_header(block), rows} do
        {true, [first | rest]} ->
          case normalize_legacy_table_row(first) do
            {:ok, cells, _header?} ->
              {block |> Map.delete("header") |> Map.put("head", cells), rest}

            :error ->
              {block, rows}
          end

        {head, [%{"header" => true, "cells" => cells} = row | rest]}
        when head in [nil, []] and is_list(cells) and map_size(row) == 2 ->
          {Map.put(block, "head", Enum.map(cells, &normalize_wrapped_table_cell/1)), rest}

        {head, [%{"cells" => cells} | rest]}
        when head in [nil, []] and is_list(cells) ->
          if cells != [] and Enum.all?(cells, &(is_map(&1) and Map.get(&1, "header") == true)) do
            {Map.put(block, "head", Enum.map(cells, &normalize_header_table_cell/1)), rest}
          else
            {block, rows}
          end

        _ ->
          {block, rows}
      end

    rows = Enum.map(rows, &normalize_wrapped_table_row/1)
    block = Map.put(block, "rows", rows)

    # An explicit `head` (one row of cells) gets the same per-cell rescue the
    # body rows get — a bare-string head cell (`"head" => ["Name", "Age"]`)
    # would otherwise refuse at the gate while its body twin publishes.
    case Map.get(block, "head") do
      head when is_list(head) ->
        Map.put(block, "head", Enum.map(head, &normalize_wrapped_table_cell/1))

      _ ->
        block
    end
  end

  defp normalize_wrapped_table_row(%{"cells" => cells} = row)
       when is_list(cells) and map_size(row) == 1,
       do: Enum.map(cells, &normalize_wrapped_table_cell/1)

  defp normalize_wrapped_table_row(%{"cells" => cells, "header" => header} = row)
       when is_list(cells) and header != true and map_size(row) == 2,
       do: Enum.map(cells, &normalize_wrapped_table_cell/1)

  defp normalize_wrapped_table_row(row) when is_list(row),
    do: Enum.map(row, &normalize_wrapped_table_cell/1)

  # A cells-map row carrying EXTRA keys (id, header flags, …) keeps its wrapper
  # — the gate accepts the shape — but its CELLS still get the per-cell rescue,
  # so a bare-string cell inside it publishes instead of refusing.
  defp normalize_wrapped_table_row(%{"cells" => cells} = row) when is_list(cells),
    do: Map.put(row, "cells", Enum.map(cells, &normalize_wrapped_table_cell/1))

  defp normalize_wrapped_table_row(row), do: row

  defp normalize_wrapped_table_cell(%{"content" => content} = cell)
       when is_list(content) and map_size(cell) == 1,
       do: flatten_table_cell_content(content)

  defp normalize_wrapped_table_cell(%{"text" => text} = cell)
       when is_binary(text) and map_size(cell) == 1,
       do: [%{"type" => "text", "value" => text}]

  # A bare-string cell becomes ONE canonical inline array — the renderer
  # already tolerates the bare binary (render/inline.ex scalar clause), but the
  # gate refused it ("has no renderable inline content") even though its text
  # is fully derivable. Truly unrescuable cells (textless maps, numbers, nil)
  # still fall through to the gate's existing refusal.
  defp normalize_wrapped_table_cell(cell) when is_binary(cell),
    do: [%{"type" => "text", "value" => cell}]

  defp normalize_wrapped_table_cell(cell), do: cell

  defp normalize_header_table_cell(%{"content" => content}) when is_list(content),
    do: flatten_table_cell_content(content)

  defp normalize_header_table_cell(%{"text" => text}) when is_binary(text),
    do: [%{"type" => "text", "value" => text}]

  defp normalize_header_table_cell(cell), do: cell

  defp flatten_table_cell_content(content) do
    Enum.flat_map(content, fn
      %{"type" => "paragraph", "content" => inline} when is_list(inline) -> inline
      item -> [item]
    end)
  end

  # Normalize ONE block. A `list` block has its `items` coerced item-by-item to
  # canonical inline arrays; every other block is untouched EXCEPT for recursion
  # into a nested `"blocks"` container (sections), mirroring ensure_block_ids.
  defp normalize_block_list_items(%{"type" => "list", "items" => items} = block)
       when is_list(items) do
    Map.put(block, "items", Enum.map(items, &normalize_list_item/1))
  end

  defp normalize_block_list_items(block) when is_map(block) do
    case Map.get(block, "blocks") do
      children when is_list(children) ->
        Map.put(block, "blocks", normalize_list_items(children))

      _ ->
        block
    end
  end

  defp normalize_block_list_items(block), do: block

  # Coerce ONE list item to a canonical inline ARRAY. A list (already an inline
  # array) is returned BYTE-IDENTICAL — the idempotent fast path. A binary becomes
  # a single text inline node, unless readers recognize an encoded inline array.
  # Decoding that array preserves rendered content and its opaque fields. Any other
  # scalar coerces to its string form; nil → an empty item.
  defp normalize_list_item(item) when is_list(item), do: item

  defp normalize_list_item(item) when is_binary(item) do
    case Jason.decode(item) do
      {:ok, [%{} | _] = inline} -> inline
      _ -> [%{"type" => "text", "value" => item}]
    end
  end

  defp normalize_list_item(nil), do: []

  defp normalize_list_item(item) when is_number(item),
    do: [%{"type" => "text", "value" => to_string(item)}]

  defp normalize_list_item(item), do: item

  # Projection gives a bound title precedence over a template or explicit title.
  # Without one, use the first printable heading, then the slug.
  @doc """
  The title a Paper write stores: the content title, else the first printable
  heading, else the slug. The stale-title census compares stored titles with
  this rule (`Barkpark.Content.Papers.ReaderTitle.save_title/2`).
  """
  def paper_title(content, slug) when is_map(content) do
    blank_to_nil(Map.get(content, "title")) || heading_title(Map.get(content, "blocks")) || slug
  end

  defp title_block_text(blocks), do: Papers.Template.derive_title(%{}, blocks)["title"]

  defp op_title(doc, content, before, after_blocks) do
    text = title_block_text(after_blocks)
    prior = Map.put(doc.content || %{}, "blocks", before)
    slug = DraftId.published_id(doc.doc_id)

    cond do
      text != nil and text != title_block_text(before) ->
        content =
          if Map.has_key?(content, "title"), do: Map.put(content, "title", text), else: content

        {content, text}

      bound_title(before) != bound_title(after_blocks) ->
        {content, blank_to_nil(content["title"]) || doc.title}

      # Follow the first printable heading only while the row still matches
      # the save rule. A separate rename can leave the old heading in place.
      doc.title == paper_title(prior, slug) ->
        {content, paper_title(content, slug)}

      true ->
        {content, doc.title}
    end
  end

  defp bound_title(blocks),
    do: Enum.find_value(blocks, &(&1["fieldName"] == "title" && &1["value"]))

  @doc """
  The first heading block's PLAIN text, or `nil` when there is no heading with
  printable text.

  Public so the ingest controller's create-precheck twin (`create_title/3` in
  `BulldocsIngestController`) derives the title the SAME way the authoritative
  upsert wall does — the two derivations must move in lockstep or a dry-run
  passes under one title and the write stores another.

  Reads BOTH authored heading forms (bp-paper-ingest-title-trap): the flat
  `"text"` key (legacy heading-driven papers) and the normal PortableDoc inline
  `"content"` array. Matching only `"text"` made an array-authored heading miss
  the fallback entirely, so the row title fell silently to the slug.
  """
  def heading_title(blocks) when is_list(blocks) do
    Enum.find_value(blocks, fn b ->
      if is_map(b) and Map.get(b, "type") == "heading" do
        blank_to_nil(Map.get(b, "text")) || heading_content_text(b)
      end
    end)
  end

  def heading_title(_), do: nil

  defp heading_content_text(b) do
    case Map.get(b, "content") do
      nodes when is_list(nodes) -> nodes |> inline_plain_text() |> String.trim() |> blank_to_nil()
      _ -> nil
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(s) when is_binary(s), do: s
  defp blank_to_nil(_), do: nil

  # NET-NEW reprojection wiring (wire §7.5 — portabledoc-inline-liveref-taskchip-wire).
  # The three paper writers (`upsert_paper` via `write_encrypted_paper`,
  # `apply_paper_block_op`, `apply_paper_block_ops`) persist via raw
  # `Repo.insert`/`Repo.update` — they bypass `Content.fire_after/3`, so without
  # this call no valueref/wikilink-creating paper edit would EVER reproject the
  # content graph. Fires the SAME lifecycle entry point `fire_after` wires
  # (`EdgeProjector.Lifecycle.enqueue_rebuild`), UN-gated on a link diff: every
  # ordinary Content save already enqueues un-gated, and the worker debounces
  # (schedule_in 5s + a 30s Oban unique window on `(rebuild, scope)`), so a
  # streaming-edit op storm collapses into one per-scope rebuild. Contract:
  # always `:ok` — an enqueue failure is logged inside Lifecycle and must never
  # fail the paper write. (`apply_document_block_op` is NOT wired here: it
  # persists through `upsert_document/4`, which already fires `fire_after`.)
  defp enqueue_edge_projection(%Document{} = doc) do
    Barkpark.EdgeProjector.Lifecycle.enqueue_rebuild(%{
      event: :after_save,
      doc: doc,
      dataset: doc.dataset,
      ctx: nil
    })
  end

  defp broadcast_paper_update(%Document{} = doc) do
    content = doc.content || %{}

    msg =
      {:paper_updated,
       %{
         slug: doc.doc_id,
         dataset: doc.dataset,
         html: Map.get(content, "body_html"),
         rev: Map.get(content, "rev"),
         source_doc: Map.get(content, "source_doc"),
         goal_id: Map.get(content, "goal_id"),
         event_type: Map.get(content, "event_type"),
         project_id: doc.project_id,
         # The writing process' pid, so a subscriber that is ALSO the writer
         # (a Studio LiveView editing its own paper) can skip the redundant
         # self-refetch — see the `sender == self()` guards in
         # StudioLive lifecycle handlers. Unknown to other consumers (ignored).
         sender: self()
       }}

    # Workspace-scope the topic (barkpark-n56v): stamp the doc's own
    # workspace_id so the frame only reaches subscribers of THIS tenant. nil
    # (legacy) normalizes to the Default ws inside paper_topic, matching the
    # public viewer's resolved workspace.
    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      Broadcast.paper_topic(doc.doc_id, doc.workspace_id, doc.dataset),
      msg
    )
  end

  defp broadcast_paper_block(%Document{} = doc, slug, dataset, frame) do
    # The writer's pid: the writer's own socket skips the self-echo refetch
    # (it re-reads in `paper_ops/2`), as the document `sender` guards do. The
    # row's project, here and in `broadcast_paper_update/1`: the topic names
    # the workspace only, shared by a sibling project's same-slug paper
    # (task-62ff63f43817eb08).
    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      Broadcast.paper_topic(slug, doc.workspace_id, dataset),
      {:paper_block, Map.merge(frame, %{sender: self(), project_id: doc.project_id})}
    )
  end

  # Allow callers to pass atom OR string keys (controller params are strings,
  # internal callers/tests may use atoms). Stringify, dropping nils.
  defp normalize_paper_attrs(attrs) do
    Enum.reduce(attrs, %{}, fn {k, v}, acc ->
      key = if is_atom(k), do: Atom.to_string(k), else: k
      if is_nil(v), do: acc, else: Map.put(acc, key, v)
    end)
  end

  defp maybe_put_paper(map, _key, nil), do: map
  defp maybe_put_paper(map, key, value), do: Map.put(map, key, value)

  # The stored block list a body-less write re-renders its cache from (see
  # `write_encrypted_blocks_doc/9`). nil when the write carries its own body,
  # drops the blocks, or the doc has no non-empty stored block list — an
  # HTML-only doc's cache is its source and must not be re-rendered to "".
  # Reads the stored list shapes only (`Projection.read_blocks/1` minus its
  # markdown arm); a markdown `body` string is not a block list.
  defp carried_blocks(blocks, _attrs, _existing) when is_list(blocks), do: nil
  defp carried_blocks(_blocks, _attrs, nil), do: nil

  defp carried_blocks(_blocks, attrs, %Document{} = existing) do
    content = existing.content || %{}

    stored =
      case content do
        %{"blocks" => list} when is_list(list) -> list
        %{"body" => %{"blocks" => list}} when is_list(list) -> list
        %{"body" => list} when is_list(list) -> list
        _ -> nil
      end

    cond do
      is_binary(attrs["body_html"]) -> nil
      clear_blocks?(attrs["clear_blocks"]) -> nil
      stored in [nil, []] -> nil
      true -> stored
    end
  end

  # Blocks on the way into `content`, with ONE new arm.
  #
  # A block list always wins — that is the historical
  # `maybe_put_paper("blocks", …)` behaviour, byte-for-byte.
  #
  # Absent blocks normally means "leave the row's blocks alone" (a
  # metadata-only update, or the legacy HTML-only leg). `clear_blocks: true`
  # is the EXPLICIT exception: the caller is demoting a blocks-backed paper to
  # HTML-only on purpose, so the canonical block tree AND its projected body
  # are dropped and the supplied `body_html` becomes the real source instead of
  # a derived cache the reader rewrites on the next read.
  #
  # Opt-in only, and it exists because the mixed-write refusal at the ingest
  # boundary (`Barkpark.Content.Papers.MixedWriteGuard` —
  # pe-w2-verbatim-html-overwrite-hazard) is required to name what to do
  # instead. Before it there was NO way to make such a row HTML-only: this
  # function's absent-blocks arm preserved them, and the ops route cannot reach
  # an empty block list either because `ratchet_hollow/2` refuses every
  # non-hollow → hollow edit. `content["body"]` goes with them — it is the
  # projection OF those blocks (see `maybe_project/6`), so leaving it behind
  # would keep `Projection.read_blocks/1` returning a block list for a row that
  # just declared itself HTML-only.
  defp put_or_clear_blocks(content, blocks, attrs) when is_list(blocks),
    do: content |> Map.delete("packs") |> Map.merge(NewErrors.document(attrs, blocks))

  defp put_or_clear_blocks(content, _blocks, attrs) do
    if clear_blocks?(attrs["clear_blocks"]),
      do: Map.drop(content, ["blocks", "body", "packs"]),
      else: content
  end

  @doc """
  Did the caller EXPLICITLY opt in to dropping a paper's canonical blocks?

  `true` and the string `"true"` (the spelling any form-encoded or loosely
  typed client sends) mean yes. Everything else — a missing key (`nil`), `""`,
  `"false"`, `false`, `1`, `"1"`, `"TRUE"` — means no.

  Public, and shared, ON PURPOSE. This one truthiness rule gates a DESTRUCTIVE
  opt-in, and it is read in two places: here, where the blocks are actually
  dropped, and in `Barkpark.Content.Papers.MixedWriteGuard.check/1`, which
  must let exactly the same write past the ingest 422. Those were two
  hand-written copies until now, and the divergence is INVISIBLE to the suite:
  narrowing this side alone to `[true]` — so that the guard waves a
  `"clear_blocks": "true"` POST through while the write silently declines to
  clear — compiled and ran 672 tests with 0 failures. The mixed-write hazard
  this whole slice exists to close would have been restored in full, behind a
  200. Two copies of one rule cannot be kept honest by review, so there is now
  only one, and the ingest guard delegates to it.

  Both readers live in core `Content.Papers` ON PURPOSE. The guard was briefly
  filed under `Barkpark.Plugins.Bulldocs` — next to the controller that calls
  it — and that made HOST code (`BulldocsIngestController`) reach into a
  REMOVABLE plugin, which `plugin_free_boot_test.exs` correctly refuses: with
  all plugins off, Barkpark still works. The subject is papers, not bulldocs,
  so the module moved rather than taking the allowlist waiver.
  """
  @spec clear_blocks?(term()) :: boolean()
  def clear_blocks?(true), do: true
  def clear_blocks?("true"), do: true
  def clear_blocks?(_), do: false

  # Keys the surrounding `write_encrypted_blocks_doc/9` pipeline already reads
  # explicitly (as an upsert attr, a paper-only allowlisted content field, or a
  # pipeline control opt) — excluded from the generic session-metadata
  # passthrough below so it can never double-write or clobber a derived key.
  # NOTE: "title" is deliberately NOT reserved here. For a paper, `title`
  # never reaches `content` through THIS path (the paper clause below is a
  # full no-op) — it is written by the explicit `maybe_put_paper("title", …)`
  # in `write_encrypted_blocks_doc/9` (a caller-supplied title, honoured since
  # task-4b8770c64ccac487) and by a PROJECTED bound title field-block, which
  # still wins; absent both, the first heading (see `paper_title/2`). For a non-paper
  # type there is no such projection, so `content["title"]` — and therefore
  # the Document row's `title` (`paper_title/2` reads `content["title"]`
  # first) — has NO OTHER writer; reserving "title" here would silently drop
  # every session's title on every write.
  # "events" is reserved too (session-handoff Task 4 fix): a session's
  # `content["events"]` trail is written ONLY through
  # `Barkpark.Content.Sessions.append_event/5`'s advisory-lock + CAS path —
  # never through this generic metadata passthrough. Without this reservation
  # an in-process `upsert_blocks_doc("session", %{"events" => [...]})` (or a
  # caller merely echoing a session's own read payload back as an update body)
  # would silently overwrite the append-only trail via the same merge this
  # function performs for every other unreserved key.
  #
  # "conversations" is reserved for the same reason (session-conversations
  # slice): the harness-conversation registry is written ONLY through
  # `Barkpark.Content.Sessions.touch_conversation/5`'s advisory-lock + CAS
  # path — never through this generic metadata passthrough.
  @blocks_doc_reserved_attrs ~w(
    slug dataset blocks workspace_id project_id template style
    source_doc goal_id event_type tags description body_html payload_html
    branch bypass_wall dedup_bypass events conversations clear_blocks
  )

  # Session-handoff Task 2 ("generalized upsert"): `write_encrypted_blocks_doc`'s
  # known-key allowlist (`maybe_put_paper("source_doc", …)` etc.) stays
  # PAPER-ONLY — byte-identical to the pre-Task-2 behavior, per the brief. A
  # session (or any future metadata-bearing blocks type) instead gets every
  # OTHER caller-supplied attr merged into content verbatim — the task's
  # "blocks body + metadata fields" contract (a session's `status`,
  # `harness`, `session_uuid`, … land in content as-is, no fixed allowlist to
  # maintain per field).
  defp maybe_put_blocks_doc_metadata(content, @paper_type, _attrs), do: content

  defp maybe_put_blocks_doc_metadata(content, _type, attrs) do
    attrs
    |> Map.drop(@blocks_doc_reserved_attrs)
    |> Enum.reduce(content, fn {k, v}, acc -> Map.put(acc, k, v) end)
  end

  # Write a FRESHLY-rendered body_html into the content map along with the
  # renderer's version stamp (`body_html_sv`). Only the sites that render
  # body_html FROM blocks call this — a verbatim / carried-over HTML write has
  # unknown provenance and must NOT claim a version (see upsert_paper's
  # block-less branch, which preserves any existing stamp). The stamp lets
  # `mix barkpark.rehydrate_body_html` detect a cache frozen by an older renderer.
  defp put_body_html(content, html) do
    content
    |> Map.put("body_html", html)
    |> Map.put("body_html_sv", Render.body_html_render_version())
  end

  # The pre-write existing-doc lookup, SCOPED to this write's tenant so a
  # same-slug write in workspace B never finds (and clobbers) workspace A's row
  # (barkpark-w9dg). The scope mirrors the write-stamp fallback: an explicit
  # workspace in attrs wins; absent it, the seeded Default workspace — so the
  # flat, unscoped ingest keeps upserting its own Default-scoped row.
  #
  # `type`-generalized (session-handoff Task 2, off `Papers.get_paper/3`'s
  # hardcoded "paper"): a session write must find its OWN prior session row,
  # never a same-slug PAPER's — `Papers.get_blocks_doc/4` scopes the lookup by
  # `type` exactly like `get_paper/3` did for the paper-only case.
  defp get_existing_blocks_doc_for_write(type, slug, dataset, attrs) do
    case IngestTarget.scope_opts(attrs) do
      [_ | _] = opts ->
        Papers.get_blocks_doc(slug, type, dataset, opts)

      [] ->
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: ws_id} when is_binary(ws_id) ->
            Papers.get_blocks_doc(slug, type, dataset, workspace_id: ws_id)

          # No seeded Default (fresh sandbox) — fall back to the prior unscoped
          # lookup so the very first single-tenant write still self-locates.
          _ ->
            Papers.get_blocks_doc(slug, type, dataset)
        end
    end
  end

  # The block-op doc load, SCOPED so a streaming op never resolves (and mutates)
  # a same-slug paper in another workspace (barkpark-af50). Mirrors the
  # write-side scope contract (get_existing_blocks_doc_for_write /
  # get_public_paper): an explicit workspace in opts wins; absent it, the
  # seeded Default workspace — the deterministic public/ingest tenant. Only
  # when no Default is seeded (fresh sandbox) does it fall back to the prior
  # unscoped lookup so a first single-tenant op still self-locates. Paper-only
  # — the streaming block-op functions (`apply_paper_block_op/4` and friends)
  # are out of session-handoff Task 2's scope.
  defp get_block_op_paper(slug, dataset, opts) do
    case Keyword.get(opts, :workspace_id) do
      ws when is_binary(ws) and ws != "" ->
        Papers.get_paper(slug, dataset,
          workspace_id: ws,
          project_id: Keyword.get(opts, :project_id)
        )

      _ ->
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: ws_id} when is_binary(ws_id) ->
            Papers.get_paper(slug, dataset, workspace_id: ws_id)

          _ ->
            Papers.get_paper(slug, dataset)
        end
    end
  end

  # Project-on-write only when this write actually carries a block list. An
  # HTML-only legacy paper write (no blocks) leaves content[fieldName]/body
  # untouched — projection is the SOLE writer, so a no-block write must not
  # invent an empty body.
  defp maybe_project(content, blocks, type, dataset, slug, scope) when is_list(blocks) do
    # task-c46967eb3dc49e77 — A FIFTH style-less site, found by this row's
    # census and NOT in its filing. `write_encrypted_blocks_doc/9` renders
    # `content["body_html"]` through `Labels.paper_render_opts/3` (`:article`
    # since #16037) and then projects `content["body"]["html"]` through THESE
    # opts, which carried no `:style` — so `Render.render_block/2`'s
    # `Map.get(opts, :style, :email)` default decided and one paper row stored
    # its body twice, on TWO DIFFERENT SURFACES. Measured on b2529b02c via
    # `Content.upsert_paper/1` with a plain paragraph and no `content["style"]`:
    #
    #     body_html      => "<p>probe copy</p>"
    #     body["html"]   => "<p style=\"margin:0 0 16px;font-family:'Iowan Old
    #                        Style',…;font-size:17px;line-height:1.55;
    #                        color:#15211d\">probe copy</p>"
    #
    # This path persists via direct Repo writes (`persist_blocks_doc/9`), so
    # unlike the document leg it is NOT rescued downstream by
    # `Writer.maybe_project_document_content/2` — the email bytes really landed.
    render_opts =
      Labels.render_opts(dataset, scope)
      |> Map.put(:preview, blocks_doc_preview_opts(type, slug, scope))
      |> Map.put(:style, :article)

    Projection.project(content, blocks, render_opts)
  end

  defp maybe_project(content, _blocks, _type, _dataset, _slug, _scope), do: content

  # Paper-only preview shape (a reader URL exists) vs. the generic non-paper
  # blocks-doc shape (no canonical reader page — mirrors `doc_project_opts/3`,
  # the same split `apply_document_block_op/5` already draws for arbitrary
  # Expectation-bearing documents).
  defp blocks_doc_preview_opts(@paper_type, slug, scope), do: paper_preview_opts(slug, scope)

  defp blocks_doc_preview_opts(type, _slug, scope) do
    %{media_scope: scope, doc_type: type}
  end

  # The :preview sub-map injected into render_opts so Projection.project derives a
  # rich content["preview"] card for a paper: the media SCOPE (this paper's
  # tenancy, which `Projection.bind_media_resolver/1` binds into the resolver
  # closure, so it never resolves another tenant's blob — and so the kernel never
  # names `Barkpark.Preview`; task-1e93b1d801ff4696 edge 1), the reader
  # url, and the raw doctype. Render.render_blocks ignores the extra key.
  defp paper_preview_opts(slug, scope) do
    %{
      media_scope: scope,
      # The reader serves the PUBLISHED id; a body edit lands on the draft row,
      # so the raw slug here was `drafts.<slug>` and the stored share card
      # pointed at a page that never resolves (task-27265c623ef901d2). Same
      # normalisation as Writer.maybe_put_preview_url/3.
      url: "/papers/#{DraftId.published_id(slug)}",
      doc_type: @paper_type
    }
  end

  # Add the paper :preview sub-map to an already-built render_opts (the streaming
  # block-op paths, where `doc` carries the tenancy scope).
  defp project_opts(render_opts, slug, %Document{} = doc) do
    scope = [workspace_id: doc.workspace_id, project_id: doc.project_id]
    Map.put(render_opts, :preview, paper_preview_opts(slug, scope))
  end

  # The :preview sub-map for a generic (non-paper) block-bearing document — the
  # raw doctype + the media scope the resolver is bound from. No reader url (arbitrary doctypes
  # have no canonical public page); Preview leaves manifest["url"] nil.
  defp doc_project_opts(dataset, type, %Document{} = doc) do
    scope = [workspace_id: doc.workspace_id, project_id: doc.project_id]

    # task-c46967eb3dc49e77: names `:article` rather than letting
    # `Render.render_block/2`'s `Map.get(opts, :style, :email)` default pick.
    # Defence in depth on THIS leg — `apply_document_block_op/5` finishes
    # through `Content.upsert_document/4`, whose
    # `Writer.maybe_project_document_content/2` re-projects the same keys on
    # the already-`:article` `doc_render_opts/3`, so nothing persisted here was
    # ever wrong. The paper leg above (`maybe_project/6`) is the one that was.
    Labels.render_opts(dataset, scope)
    |> Map.put(:preview, %{
      media_scope: scope,
      doc_type: type
    })
    |> Map.put(:style, :article)
  end

  # Tenancy scope for the media resolver: an explicit caller scope wins, else the
  # existing row's scope, else global (nil) — matching how the paper row itself
  # resolves its workspace/project.
  defp paper_scope(existing, scope_attrs) do
    [
      workspace_id: scope_attrs["workspace_id"] || (existing && existing.workspace_id),
      project_id: scope_attrs["project_id"] || (existing && existing.project_id)
    ]
  end

  # Field-encryption CHOKEPOINT, `type`-generalized (session-handoff Task 2)
  # off the original paper-only `encrypt_paper_blocks/3`. Encrypt the bound
  # block values of any schema field marked `encrypted: true` by routing the
  # block list through `Encryption.encrypt_marked/4` (its `encrypt_bound_blocks`
  # half), against `type`'s OWN schema — a session write checks the SESSION
  # schema's `encrypted: true` fields (today: none — a byte-identical no-op),
  # never silently checking the paper schema. This is the SAME chokepoint
  # Writer uses; running it on the block list BEFORE render+projection means:
  # (a) the body_html cache and delta fragments redact the encrypted field
  # (Render redacts envelope values) instead of leaking plaintext, and (b)
  # Projection copies the resulting envelope into content[fieldName], so
  # content is ciphertext-at-rest by the changeset. Idempotent (re-encrypting
  # an envelope is a no-op) and a byte-identical no-op when `type`'s schema
  # marks nothing encrypted or this is an HTML-only (block-less) write.
  # Returns `{:ok, blocks}` (the encrypted block list) or `{:error, reason}` when
  # a marked-encrypted bound block cannot be sealed (HIGH-3, fail closed) — the
  # blocks-doc write paths surface the error instead of persisting
  # plaintext-at-rest. `workspace_id` attributes the DEK (charter D51-D54): it
  # MUST be the row's workspace so a later `reveal_fields` resolves the same
  # (workspace_id, scope) DEK that sealed the bound block. `nil` (an unscoped
  # write) → the NULL-workspace DEK.
  #
  # Owner ruling #21 (task-9a7298f03aad0c42) rides the same chokepoint: before
  # sealing, a block list that binds a field the schema keeps private is
  # refused (`BoundFieldGuard`), because the body is the public artifact.
  defp encrypt_blocks_for_type(type, blocks, dataset, workspace_id)
       when is_list(blocks) and is_binary(dataset) do
    with :ok <- Barkpark.Content.BoundFieldGuard.check(blocks, type, dataset, workspace_id) do
      case Encryption.encrypt_marked(%{"blocks" => blocks}, type, dataset, workspace_id) do
        {:ok, %{"blocks" => encrypted}} -> {:ok, encrypted}
        {:ok, _} -> {:ok, blocks}
        {:error, _} = err -> err
      end
    end
  end

  defp encrypt_blocks_for_type(_type, blocks, _dataset, _workspace_id), do: {:ok, blocks}

  # Paper-only alias, kept for the streaming block-op paths
  # (`apply_paper_block_op/4`, `apply_paper_block_ops/4` — both out of this
  # task's scope) that still call it by its original name/arity.
  defp encrypt_paper_blocks(blocks, dataset, workspace_id),
    do: encrypt_blocks_for_type(@paper_type, blocks, dataset, workspace_id)

  # The document's opaque string `rev` (mutation-spine version), distinct from
  # the integer streaming `content["rev"]`. Pure helper duplicated here so the
  # Papers module owns its own row-rev generation without coupling to the hub's
  # private `generate_rev/0` (concern E, Step 13).
  defp generate_rev do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end
end
