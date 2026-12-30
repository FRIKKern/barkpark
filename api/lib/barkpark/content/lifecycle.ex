defmodule Barkpark.Content.Lifecycle do
  @moduledoc """
  The publish-lifecycle concern (F) — publish / unpublish / discard-draft /
  delete. Each fires its halt-capable `:before_*` hook, performs the draft⇄
  published row moves, and fires the async `:after_*` hook.

  Extracted from `Barkpark.Content` (decomposition Step 13, concern F).
  `Barkpark.Content` keeps facade delegations so every external caller is
  unchanged; reads (`get_document`) are called back through
  `Barkpark.Content.*`, rev generation through `Content.Writer`.

  ## Atomicity + rev-fenced deletes

  The two-row moves (publish/unpublish) and the multi-row delete run inside a
  single `Repo.transaction/1` so a crash between the upsert and the row delete
  can no longer strand a phantom "pending changes" draft. Every row delete is
  **rev-fenced** (`fenced_delete/1`): it only removes the row if its `rev` still
  matches the one READ at the top of the operation. A bare
  `stale_error_field: :doc_id` delete only fires when the row is GONE, so a
  concurrent write (Studio canvas per-op writes, autosave, a `mutate` patch)
  that bumped the draft between the read and the delete would still succeed —
  silently destroying the newer edits while the stale snapshot published. The
  fence turns that race into a clean `{:error, {:rev_mismatch, %{expected,
  actual}}}` (412) instead: the loser re-fetches and retries. A row that
  vanished entirely (a concurrent delete already consumed it) still resolves to
  `{:error, :not_found}`, preserving the prior loser semantics. Broadcasts fire
  AFTER the transaction commits (never inside — see `Broadcast`'s
  deferred-broadcast protocol), preserving the exact `tap_broadcast` argument
  tuples the surfaces depend on.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Barkpark.Audit
  alias Barkpark.Repo
  alias Barkpark.Content
  alias Barkpark.ManagedRuntime.WriteAdmission.Door

  alias Barkpark.Content.{
    AuthoringWall,
    Broadcast,
    Derived,
    Document,
    DraftId,
    EmptyListMembers,
    InsertOnly,
    PrePublishFences,
    PublishApproval,
    ReferenceIntegrity,
    SessionPublish,
    Sheets,
    StaleDraft,
    StrengthenOnPublish,
    Validation,
    Writer,
    WriteScope
  }

  alias Barkpark.Content.{DocumentOpsLock, DocumentSaveRequest}
  alias Barkpark.Content.Papers.{BlockOps, SlugOwner}
  alias Barkpark.Content.Validation.{ApiPublish, ReadableFindings}
  alias Barkpark.Content.Writer.{CollectionShare, CreateDestination}
  alias Barkpark.PortableDoc.Projection

  # TIMED: the publish/lifecycle hot path had ZERO telemetry, so "what is p95 of
  # a publish?" was unanswerable. `:telemetry.span` emits
  # `[:barkpark, :content, :lifecycle, :start | :stop | :exception]` with a
  # `:duration`; BarkparkWeb.Telemetry subscribes a Prometheus histogram to
  # `:stop`, tagged by `:op`, so p95-per-operation (publish/unpublish/
  # discard_draft/delete) is derivable via histogram_quantile. Wraps the whole
  # op — before-hook, transaction, and after-hook — the true caller-visible cost.
  # `workspace_id` tags the span so per-workspace publish/lifecycle volume is
  # derivable (perfect-plan-build W1, D12). The value rides `opts` via
  # `scope_opts(conn)`; nil (unscoped caller) coerces to "global" so the
  # Prometheus tag is always present and never crashes the reporter handler.
  defp span_write(op, opts, fun) do
    meta = %{op: op, workspace_id: Keyword.get(opts, :workspace_id) || "global"}

    # Every lifecycle door passes through write admission here (C083); the
    # span still measures the caller-visible cost including that wait.
    :telemetry.span([:barkpark, :content, :lifecycle], meta, fn ->
      {Door.admit(fun), meta}
    end)
  end

  @doc """
  Publish a document: copy draft content to published ID, delete draft.
  If no draft exists, returns error.

  `opts` accepts `:source` and `:user_id` for lifecycle-hook context.
  `:implicit_patch` uses the patch writer's schema verdict, including dataset enforcement.
  `:api_shape_checks` also checks URL and legacy flat number fields on explicit API publishes.
  `:publish_approval` confirms the full signed review for a caller publishing a stored draft.
  `:expected_draft_rev` publishes only a draft at that rev; any other rev is a
  `{:rev_mismatch, _}` (412) and nothing is written. `nil` or `""` checks nothing.
  Fires `:before_publish` (halt-capable) and `:after_publish` (async).
  """
  def publish_document(published_doc_id, type, dataset, opts \\ []) do
    with :ok <- Writer.refuse_repeated_draft_prefix(published_doc_id),
         :ok <- ensure_may_publish(opts) do
      span_write(:publish, opts, fn ->
        do_publish_document(published_doc_id, type, dataset, opts)
      end)
    end
  end

  # Studio names an initially generated tag on first publication. Lock both
  # identities and retire the approved source only if its destination commits.
  def publish_named_tag(id, name, dataset, opts) do
    publish_atomically(fn ->
      with {:ok, {ws, _}} <- WriteScope.resolve_write_scope(opts),
           :ok <- InsertOnly.lock!(id, dataset, ws),
           :ok <- InsertOnly.lock!(name, dataset, ws),
           {:ok, draft} <-
             Content.get_document(
               DraftId.draft_id(id),
               "tag",
               dataset,
               [for_update: true] ++ opts
             ),
           true <- is_nil(read_incumbent(id, "tag", dataset, opts)),
           {:ok, checked} <- PublishApproval.check(draft, nil, [name_tag: true] ++ opts),
           true <- match?(%{public_id: ^name}, checked[:reviewed]),
           attrs = %{"doc_id" => name, "title" => draft.title, "content" => draft.content},
           insert = [insert_only: true, implicit_patch: true] ++ opts,
           {:ok, built} <- Writer.build_document("tag", attrs, dataset, insert),
           {:ok, published} <- publish_built_draft(%{built | id: nil}, "tag", dataset, insert),
           {:ok, _} <- discard_draft(id, "tag", dataset, [expected_rev: draft.rev] ++ opts) do
        PublishApproval.record!(draft, nil, published, checked)
        {:ok, published}
      else
        false -> {:error, :publish_review_stale}
        other -> other
      end
    end)
  end

  @doc false
  def write_and_publish(id, type, dataset, opts, build) do
    publish_atomically(fn ->
      with {:ok, {workspace_id, _}} <- WriteScope.resolve_write_scope(opts),
           :ok <- InsertOnly.lock!(DraftId.published_id(id), dataset, workspace_id),
           {:ok, %Document{} = built} <- build.(),
           {:ok, published} <-
             publish_built_draft(
               %{built | id: nil},
               type,
               dataset,
               [implicit_patch: true] ++ opts
             ) do
        case opts[:in_txn_after_publish] do
          nil ->
            {:ok, published}

          callback ->
            case callback.(published) do
              {:error, reason} -> Repo.rollback(reason)
              _ -> {:ok, published}
            end
        end
      end
    end)
  end

  @doc """
  Write a draft with `save` (it returns `{:ok, %Document{}}`, the stored
  draft) and publish it in the same transaction, with every publish gate,
  the draft-only seat gate included. A refused publish rolls the draft write
  back, so no draft is left behind. The Desk's save of a live-edit type
  (`Content.LiveEdit.write/4`, gh-27014) writes through here. `:save_id` names
  the document `save` writes, when it exists: a session is locked before that.
  """
  @spec save_and_publish(String.t(), String.t(), keyword(), (-> {:ok, Document.t()} | term())) ::
          {:ok, Document.t()} | {:error, term()} | term()
  def save_and_publish(type, dataset, opts, save) do
    publish_atomically(fn ->
      if id = opts[:save_id], do: SessionPublish.lock!(type, id)

      with {:ok, %Document{} = draft} <- save.() do
        publish_document(
          DraftId.published_id(draft.doc_id),
          type,
          dataset,
          [implicit_patch: true] ++ opts
        )
      end
    end)
  end

  # One transaction around a write that ends in a publish: after-hooks,
  # broadcasts and audit rows go out on commit only.
  defp publish_atomically(inner) do
    Door.admit(fn ->
      # Broadcast.write_atomically/1 leaves rollback to the caller when it joins a transaction.
      nested? = Repo.in_transaction?()
      audit_owner? = Audit.defer_emits() == :owner

      try do
        WriteScope.with_deferred_after_hooks(fn ->
          Broadcast.write_atomically(fn ->
            result = inner.()

            case result do
              {:ok, _} ->
                if audit_owner?, do: Audit.flush_deferred!()
                result

              {:error, reason} when nested? ->
                Repo.rollback(reason)

              other when nested? ->
                Repo.rollback(other)

              other ->
                other
            end
          end)
        end)
      catch
        kind, reason ->
          if audit_owner?, do: Audit.finish_deferred(:rolled_back)
          :erlang.raise(kind, reason, __STACKTRACE__)
      else
        {:ok, _} = result ->
          if audit_owner?, do: Audit.finish_deferred(:committed)
          result

        other ->
          if audit_owner?, do: Audit.finish_deferred(:rolled_back)
          other
      end
    end)
  end

  # THE DRAFT-ONLY SEAT GATE (owner decision 2026-10-10, task-348a4fbe24feede6).
  # A `contributor` seat writes drafts and may not change the published row:
  # publish, unpublish, and delete of a document that has a published version
  # all ask here. Every door (mutate batch, bp CLI, Studio buttons, a task's
  # published-first patch, a scheduled publish) reaches these functions with
  # the caller's context in `opts`, so the refusal holds for each of them. A
  # call with no caller context (an internal job) is unchanged.
  defp ensure_may_publish(opts), do: Barkpark.Content.LiveWriteGate.check_seat(opts)

  @doc """
  Publish a draft that was BUILT, not stored: the unsaved `%Document{}`
  `Writer.build_document/4` returns. Every publish gate runs exactly as in
  `publish_document/4`. The published row is written once, with one revision,
  event and audit row. When `draft.id` names an existing draft row, that row is
  deleted, as a publish deletes its draft. Called by the mutate door's direct
  publish (task-6e2552cdeb223fa2).

  With `:insert_only`, an existing published row returns `{:noop, existing}`
  and a draft twin causes a refusal. Both rows are preserved.
  """
  @spec publish_built_draft(Document.t(), String.t(), String.t(), keyword()) ::
          {:ok, Document.t()} | {:noop, Document.t()} | {:error, term()}
  def publish_built_draft(%Document{} = draft, type, dataset, opts \\ []) do
    opts = Keyword.put(opts, :built_draft, true)

    # The draft-only seat gate, as publish_document/4 runs it: a direct
    # publish changes the published row too (task-0d5ac677450d4c8c).
    with :ok <- Writer.refuse_repeated_draft_prefix(draft.doc_id),
         :ok <- ensure_may_publish(opts) do
      span_write(:publish, opts, fn ->
        publish_draft(draft, DraftId.published_id(draft.doc_id), type, dataset, opts)
      end)
    end
  end

  defp do_publish_document(published_doc_id, type, dataset, opts) do
    did = DraftId.draft_id(published_doc_id)
    pid = DraftId.published_id(published_doc_id)
    expected_rev = Keyword.get(opts, :expected_draft_rev)

    case Content.get_document(did, type, dataset, opts) do
      {:ok, draft} ->
        # `:expected_draft_rev` (the publish op's `ifRevisionID`, gh-28265)
        # publishes only the draft the caller read. It is compared with the
        # draft read here, and the draft delete below is fenced on that same
        # rev, so a write that lands in between still answers 412 and rolls
        # the publish back. No lock and no extra revision.
        with :ok <- ensure_expected_draft_rev(draft, expected_rev),
             do: publish_draft(draft, pid, type, dataset, opts)

      {:error, :not_found} ->
        {:error, :not_found}
    end
  end

  defp ensure_expected_draft_rev(_draft, nil), do: :ok
  defp ensure_expected_draft_rev(_draft, ""), do: :ok
  defp ensure_expected_draft_rev(%Document{rev: rev}, rev), do: :ok

  defp ensure_expected_draft_rev(%Document{rev: actual, doc_id: id}, expected),
    do: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}

  defp publish_draft(%Document{} = draft, pid, type, dataset, opts) do
    # THE INCUMBENT, READ ONCE (task-c1f155da34d3338f). The published row
    # this publish is about to replace — `nil` when there is none, which is
    # the definition of a FIRST publish (a birth). It was already being read
    # here, inside the task publish-door gate (now
    # `Barkpark.Tasks.PublishGuards.door_gate/4`), purely to decide the same
    # question ("First publish — a birth" — see its `_ ->` clause);
    # hoisting the read makes that fact available to the `:before_publish`
    # payload as well, and costs no extra query.
    # A direct publish read the incumbent already (`:incumbent`).
    published =
      case Keyword.fetch(opts, :incumbent) do
        {:ok, incumbent} -> incumbent
        :error -> read_incumbent(pid, type, dataset, opts)
      end

    # Plugin pre-publish fences (`Barkpark.Plugin.pre_publish_fences/0`,
    # task-8273f2f1b24a6de1), resolved ONCE here in load order and run at
    # two positions: `:door` below, `:in_transaction` after the incumbent
    # is locked inside the publish transaction. `[]` with plugins off, and
    # then this publish runs no plugin gate at either position.
    fences = PrePublishFences.list()

    # The publish-door gates — immediately after the draft read, BEFORE the
    # wall and the :before_publish hook fire, so a refusal is side-effect-free
    # (the Writer-seam gate-position precedent). The `:door` fences run after
    # the empty-list guard and return each refusal verbatim.
    #
    # A reference picked before its target was published waits as
    # `_weak` + `_strengthenOnPublish`; it turns strong here when the target
    # now has a published version, so the gates and the published row see the
    # strong form (task-3fa8b7a435a9ed83).
    with {:ok, opts} <- review_stored(draft, published, opts),
         {:ok, draft} <- Content.CommentState.project(draft, opts),
         {:ok, draft} <- prepare_paper_render_shapes(draft, type),
         original = draft,
         draft = StrengthenOnPublish.strengthen(draft, dataset, opts),
         :ok <- ensure_bound_title_agrees(draft),
         {:ok, schema} <- check_publish_list_members(draft, type, dataset, opts),
         :ok <- check_publish_slugs(draft, type, pid, schema, opts),
         :ok <- PrePublishFences.run(fences, :door, [type, draft, published, opts]) do
      publish_after_gate(draft, pid, type, dataset, opts, published, fences, schema, original)
    end
  end

  defp review_stored(draft, published, opts) do
    if opts[:built_draft], do: {:ok, opts}, else: PublishApproval.check(draft, published, opts)
  end

  @doc "The candidate values, including the same derived fields as the publish write."
  def public_result(draft, base, opts) do
    with {:ok, draft} <- Content.CommentState.project(draft, opts),
         {:ok, normalized} <- prepare_paper_render_shapes(draft, draft.type) do
      candidate = StrengthenOnPublish.strengthen(normalized, draft.dataset, opts)
      content = AuthoringWall.stamp_main_tag(candidate.content, draft.type)

      with {:ok, attrs} <- merge_base(%{"content" => content}, draft, base, opts) do
        attrs = Barkpark.Content.Envelope.drop_reserved_from_content(attrs)
        {:ok, %{candidate | content: attrs["content"]}}
      end
    end
  end

  defp check_publish_list_members(draft, type, dataset, opts) do
    scope = Keyword.take(opts, [:workspace_id, :project_id])
    implicit_patch? = Keyword.get(opts, :implicit_patch, false)

    with {:ok, schema} <- Content.resolve_schema(type, dataset, scope),
         [] <-
           EmptyListMembers.findings(draft.content, schema,
             include_mixed_references: implicit_patch?
           ) do
      {:ok, schema}
    else
      :error -> {:ok, nil}
      findings -> {:error, {:empty_list_members, EmptyListMembers.error_map(findings)}}
    end
  end

  # A slug another document holds (#23893). A direct publish (`built_draft`)
  # and an implicit republish (`implicit_patch`) were asked at published
  # severity by the writer moments ago; the publish verb on a stored draft is
  # asked here, since that draft was only flagged when it was written.
  defp check_publish_slugs(draft, type, pid, schema, opts) do
    if Keyword.get(opts, :built_draft, false) or Keyword.get(opts, :implicit_patch, false),
      do: :ok,
      else: Writer.check_publish_slugs(type, draft, pid, schema, opts)
  end

  # Implicit republishes already use the writer's schema verdict.
  defp validate_publish_schema(_draft, nil, _opts), do: :ok

  defp validate_publish_schema(draft, schema, opts) do
    cond do
      Keyword.get(opts, :implicit_patch, false) ->
        :ok

      Keyword.get(opts, :api_shape_checks, false) ->
        draft.content
        |> ApiPublish.check(draft.title, schema)
        |> publish_verdict(draft, schema, opts)

      true ->
        case Validation.validate(draft.content, draft.title, schema) do
          {:ok, _content} -> :ok
          {:error, errors} -> publish_verdict({errors, []}, draft, schema, opts)
        end
    end
  end

  # A refused publish answers as a refused save does (`Writer`'s schema check):
  # the errors by field, and `Validation.check_findings/3`'s list of them. The
  # list holds only fields the caller may read; `errors` is what it always was.
  defp publish_verdict({errors, _publish_only}, _draft, _schema, _opts) when errors == %{},
    do: :ok

  defp publish_verdict({errors, publish_only}, draft, schema, opts) do
    %{errors: findings} = Validation.check_findings(draft.content, draft.title, schema)

    readable =
      ReadableFindings.filter(findings ++ publish_only, draft, schema, opts[:caller_context])

    {:error, {:schema_validation_failed, errors, readable}}
  end

  # THE GATE'S SCOPE DESCENDS FROM THE READER, NOT FROM THE WRITER'S KEY.
  #
  # This used to pattern-match ONLY `%Document{content: %{"blocks" => blocks}}`,
  # so a Paper whose block list lived under `content["body"]["blocks"]` or
  # `content["body"]` — the shape `Projection.project/3` writes and the shape a
  # `bp doc patch --set body:=` author produces — fell to the catch-all and
  # published UNGATED. Same server, same bytes, opposite verdict, decided by
  # which key the writer used. The readers do not care which key it is:
  # `Barkpark.PortableDoc.Projection.read_blocks/1` is the ONE locator the
  # Studio paper reader, the share-link renderer, the content envelope and the
  # body_html rehydrator all go through, and it accepts three STORED locations
  # in this precedence — top-level `"blocks"`, `"body"."blocks"`, `"body"`.
  # The gate now reads through that same locator and normalises back into the
  # location it read from, so the verdict is a property of the CONTENT.
  #
  # The fourth `read_blocks/1` clause — a markdown STRING body — is deliberately
  # out of scope: its block list is synthesised at read time by `FromMarkdown`
  # and never stored, so there is nothing to normalise back into `content` and
  # no authored shape to refuse.
  defp prepare_paper_render_shapes(%Document{content: content} = draft, "paper")
       when is_map(content) do
    cond do
      # A DECLARED but malformed top-level `"blocks"` keeps its pre-existing
      # refusal even when a readable body list sits beside it: the key is a
      # claim about the document, and this arm is strictly a superset of the
      # refusals the key-matched gate already issued. Written as an explicit
      # case because the old arm returned `validate_render_shapes/1`'s BARE
      # `:ok` straight into a `with` that binds `{:ok, draft}` — unreachable
      # today only because that function's catch-all always errors on a
      # non-list, and one edit away from silently returning `:ok` from
      # `publish_document/4` in place of the published document.
      is_map_key(content, "blocks") and not is_list(content["blocks"]) ->
        case BlockOps.validate_render_shapes(content["blocks"]) do
          :ok -> {:ok, draft}
          {:error, _reason} = error -> error
        end

      true ->
        case {Projection.read_blocks(content), paper_block_path(content)} do
          {blocks, path} when is_list(blocks) and is_list(path) ->
            normalized = BlockOps.normalize_render_shapes(blocks)

            case BlockOps.validate_render_shapes(normalized) do
              :ok -> {:ok, %{draft | content: put_in(content, path, normalized)}}
              {:error, _reason} = error -> error
            end

          _ ->
            {:ok, draft}
        end
    end
  end

  defp prepare_paper_render_shapes(draft, _type), do: {:ok, draft}

  # THE PUBLISH-DOOR TITLE-DIVERGENCE REFUSAL.
  #
  # `content["blocks"]` is the SOLE source of every projected `content[fieldName]`
  # on a write that carries a block list: `Writer.maybe_project_document_content/2`
  # re-derives them through `Projection.project/3`, and its own comment states
  # that "projection remains the SOLE writer of the projected keys". The row
  # `title` COLUMN is written OUTSIDE that projection — `Content.Mutations`
  # builds `attrs["title"]` from the patch's `set` map while DROPPING `"title"`
  # from the merged content — so `doc patch <type> <id> --set title=X` on a
  # blocks-bearing document USED TO land the column while the bound title block
  # overwrote `content["title"]` straight back to its create-time value. The
  # patch answered 200 with a freshly bumped `_rev`; only a read of the stored
  # row showed the value was discarded. `Content.BoundFieldSync` closed that
  # door (task-d8785cff163c8013) by writing the patched value THROUGH to the
  # bound block projection re-derives the key from.
  #
  # THE GATE KEEPS ITS TEETH. The patch door is one of several writers that can
  # move the column and the block list independently: `replace` /
  # `createOrReplace` take a caller-supplied `title` alongside a caller-supplied
  # `content["blocks"]` with nothing forcing them to agree, an import or a
  # migration can write either side, and every row that diverged BEFORE the
  # write-through is still on disk. This gate is what stops any of them being
  # COPIED ONTO THE PUBLISHED ROW, which is where it stops being recoverable:
  # `publish_after_gate/8` builds `pub_attrs` with `"title" => draft.title` (the
  # column) and `"content" => pub_content` (carrying the stale block/preview
  # title), the generated `search_vector` then indexes BOTH, `doc get` answers
  # one title, and the Studio editor and every preview card read the other. A
  # reader of the published row has no way to tell which of the two the author
  # meant.
  #
  # DELIBERATELY NARROW, so it can only fire on the measured shape:
  #
  #   * only when `content["blocks"]` is a LIST — the exact discriminator the
  #     projector itself keys on. A document the projector never touches cannot
  #     have had a projected key discarded.
  #   * only the block BOUND to `"title"` (`Projection.bound?/1` plus a
  #     `fieldName` of `"title"`), never a FREE `role: "title"` block. A paper's
  #     title block is free, so the paper path is untouched.
  #   * only when both sides are non-blank strings AND they differ. A nil or
  #     blank block value is a cleared index entry (`Projection.projected_value/1`
  #     documents `nil` as exactly that), not two competing titles.
  #
  # It never guesses which side wins. Choosing one would invent an authorial
  # intent the document does not record — the column and the block are equally
  # plausible, and picking silently is the same class of defect as the discard
  # that produced them. So it REFUSES and names both values plus the write that
  # reconciles them.
  #
  # It rides `{:halted, reason}` — the publish door's existing veto vocabulary
  # (`Content.Errors` renders it as a 409 `halted` carrying the reason verbatim:
  # deterministic, terminal, already in the CLI exit-code table and the served
  # OpenAPI `Error.code` enum). A new tag would render as a bare 500
  # `internal_error`, which is the opaque shape this gate exists to end.
  defp ensure_bound_title_agrees(%Document{title: column, content: content})
       when is_map(content) do
    with blocks when is_list(blocks) <- Map.get(content, "blocks"),
         %{} = block <- Enum.find(blocks, &bound_title_block?/1),
         block_title <- Projection.projected_value(block),
         true <- present?(column) and present?(block_title) and column != block_title do
      {:error,
       {:halted,
        "publish refused: this document carries two different titles. The row title column is " <>
          "#{inspect(column)} while the bound title block (and therefore the projected " <>
          "content[\"title\"] and content[\"preview\"]) is #{inspect(block_title)}. " <>
          "Publishing would put both on one row and index both for search, with nothing to say " <>
          "which was meant. `doc patch --set title=` now writes the bound title block through " <>
          "as well as the column (Content.BoundFieldSync), so re-patching this document's title " <>
          "reconciles both sides — then publish."}}
    else
      _ -> :ok
    end
  end

  defp ensure_bound_title_agrees(_draft), do: :ok

  defp bound_title_block?(block),
    do: is_map(block) and Projection.bound?(block) and Map.get(block, "fieldName") == "title"

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  # The STORED location `Projection.read_blocks/1` would read this content's
  # block list from, in that function's own clause order, or nil when the list
  # is synthesised (markdown body) or absent. Kept adjacent to the gate so the
  # normalised list is written back exactly where the readers look for it —
  # never promoted to a top-level `"blocks"` key the document did not have.
  defp paper_block_path(content) do
    body = Map.get(content, "body")

    cond do
      is_list(Map.get(content, "blocks")) -> ["blocks"]
      is_map(body) and is_list(Map.get(body, "blocks")) -> ["body", "blocks"]
      is_list(body) -> ["body"]
      true -> nil
    end
  end

  defp publish_after_gate(
         %Document{} = draft,
         pid,
         type,
         dataset,
         opts,
         published,
         fences,
         schema,
         original
       ) do
    ctx = WriteScope.build_ctx(opts)

    # A built draft (`publish_built_draft/4`) has no stored row of its own to
    # discard on a `duplicate_of` refusal; the refusal is returned as is.
    built_draft = Keyword.get(opts, :built_draft, false)

    # `published_doc` (task-c1f155da34d3338f): the row this publish REPLACES, or
    # `nil` on a first publish. `prev_doc` cannot answer that question — it is
    # the draft, the same value as `doc` — so a hook that needs to tell a birth
    # from a re-publish had nothing to read and no way to know it was missing.
    # Additive: a hook that does not name the key is unaffected.
    payload = %{
      event: :before_publish,
      doc: draft,
      dataset: dataset,
      prev_doc: draft,
      published_doc: published,
      ctx: ctx
    }

    # The publish wall (authoring-excellence D1): fail-closed enforcement
    # lives in CORE, immediately BEFORE the before_publish hook fire — the
    # hook chain is plugin-droppable and coerces raising hooks to :ok, so
    # it is the wrong home for a correctness gate (the hook stays for
    # optional tenant policies). The whole chain — exemption read ONCE →
    # label spine (E1/E2) → E3 tag registry → E4 dedup → clear-on-full-pass
    # → main_tag stamp — lives in `Barkpark.Content.AuthoringWall` (charter
    # D26: the ONE shared wall, also mounted by BlockOps.upsert_paper for
    # the direct paper-birth path). The delegation is behaviour-identical:
    # the three raw error tuples ({:label_spine, …} 422, {:unknown_tag, …}
    # 422, {:duplicate_of, …} 409) fall straight out of the `with` —
    # nothing below runs, each emitting its telemetry at AuthoringWall's own
    # else seam — and `pub_content` is the draft's content with the D7
    # main_tag stamp applied (put on derivation, DROPPED when stale).
    # ── SEAT CLASSIFICATION (task-d507d3d83476b57d, ruling clause (d)) ──────
    #
    # The publish write below is a RAW `Document.changeset |> Repo.insert/update`
    # that never passes `Content.Writer`, so it never reached
    # `WriteScope.put_scope_attrs/2`. It is a CLASS (a) seat: every reachable
    # caller (`POST /v1/data/mutate`, Studio LiveView, `bp doc publish`) carries
    # a principal and/or a route scope in `opts`, so when the DRAFT carries no
    # workspace the destination row is attributable and must not be left NULL.
    # Not class (b) — no anonymous route publishes; not class (c) — a publish is
    # never instance-wide. Resolved here, BEFORE the `:before_publish` hook and
    # the transaction, so a refusal is side-effect-free (the gate-position
    # precedent above). A draft that HAS a workspace still inherits it verbatim.
    with {:ok, pub_content} <-
           AuthoringWall.enforce(draft, type, pid, dataset, opts, fn ->
             validate_publish_schema(draft, schema, opts)
           end),
         {:ok, scope_attrs} <-
           WriteScope.inherit_or_resolve_scope_attrs(%{"dataset" => dataset}, draft, opts) do
      references =
        ReferenceIntegrity.publish_targets(
          original.content,
          pub_content,
          schema,
          dataset,
          scope_attrs
        )

      # Hook stays BEFORE the transaction. The rev-fenced delete below
      # closes the publish-during-edit TOCTOU: a concurrent write that
      # bumps the draft between the read above and the delete now surfaces
      # a {:error, {:rev_mismatch, …}} (412) instead of silently
      # destroying the newer edit while this stale snapshot publishes.
      case Barkpark.Plugins.Hooks.fire(:before_publish, payload) do
        {:halt, reason} ->
          {:error, {:halted, reason}}

        :ok ->
          # Upsert the published version with draft's content (main_tag
          # denormalized — see AuthoringWall.stamp_main_tag/2, applied to
          # `pub_content` above). Inherit the draft's tenancy scope so a
          # publish never drops workspace_id/project_id on the published row.
          pub_attrs =
            %{
              "doc_id" => pid,
              "type" => type,
              "dataset" => dataset,
              "title" => draft.title,
              "status" => "published",
              "content" => pub_content,
              "rev" => Writer.generate_rev()
            }
            |> Map.merge(scope_attrs)

          # [acrc-publish-atomicity-txn-boundary] The published upsert, the
          # fenced draft delete AND the `mutation_events` row now share ONE
          # boundary. Before this wrap the `Repo.transaction` below closed and
          # COMMITTED the publish, and only then did `tap_broadcast` insert the
          # event — so a fault there left a published document that no webhook,
          # SSE listener or cache-revalidation consumer ever learned about, with
          # nothing to retry and no error to see on the next request.
          #
          # `write_atomically/1` (not a bare wrap) because `maybe_broadcast/2`
          # DEFERS once a transaction is open: something has to flush the queue
          # on commit and drop it on rollback, or publishing would go silent.
          # The `Repo.transaction` below simply JOINS it; its `Repo.rollback/1`
          # arms (a changeset error, a `:rev_mismatch` from `fenced_delete`)
          # surface as the same `{:error, reason}` this code returned before.

          # A standalone publish takes the same destination lock as a clone
          # or create-if-absent batch before it moves the draft. A batch locks
          # its destinations up front, before touching any document rows.
          standalone? = not Repo.in_transaction?()

          result =
            Broadcast.write_atomically(fn ->
              txn =
                Repo.transaction(fn ->
                  :ok = SessionPublish.lock!(type, pid)

                  if standalone? do
                    InsertOnly.lock!(pid, dataset, pub_attrs["workspace_id"])
                  end

                  :ok = ReferenceIntegrity.lock_publish!(references, dataset, scope_attrs)

                  # ── THE CROSS-doc_id TOCTOU CLOSE (acrc-dedup-toctou-serialize) ──
                  #
                  # Take the scope lock before reading or writing any document rows here.
                  # `AuthoringWall.enforce/5` above ran E4 BEFORE this
                  # transaction existed, so its verdict describes a corpus that
                  # nothing holds still. Two publishes carrying DIFFERENT
                  # doc_ids and near-duplicate titles both pass it — each is
                  # excluded from its own candidate scan (`d.doc_id !=
                  # incumbent`), and neither is committed when the other looks —
                  # and both then commit the duplicate pair the wall exists to
                  # refuse. `lock_published_row/2` below cannot see it: that is
                  # a `FOR UPDATE` on the INCUMBENT row, and in this race
                  # neither publish has an incumbent at all.
                  #
                  # So the scope is locked and E4 is recomputed inside the lock,
                  # held to commit. The loser blocks on the lock, then scans a
                  # corpus that now contains the winner, and is refused with the
                  # same `{:duplicate_of, _}` shape as the pre-transaction check.
                  #
                  # The ref carries the DESTINATION workspace, not the draft's.
                  # The re-check pre-locks the audit chain of `ref.workspace_id`
                  # and `tap_broadcast` below emits on the PUBLISHED row's
                  # workspace. A nil-workspace draft publishes into the workspace
                  # `scope_attrs` resolved (usually Default), so keying on the
                  # draft took audit(global) here and audit(Default) at the emit:
                  # two chains in one transaction, and a writer taking them in
                  # the other order deadlocked it (40P01, task-962637a90e406961).
                  case AuthoringWall.recheck_dedup_under_scope_lock(
                         %{
                           draft
                           | content: pub_content,
                             workspace_id: scope_attrs["workspace_id"] || draft.workspace_id
                         },
                         type,
                         pid,
                         dataset,
                         opts
                       ) do
                    :ok ->
                      :ok

                    {:error, {:duplicate_of, dup_payload}}
                    when not standalone? and not built_draft ->
                      Repo.rollback(
                        {:duplicate_of, deferred_duplicate_payload(draft, dup_payload)}
                      )

                    {:error, reason} ->
                      Repo.rollback(reason)
                  end

                  # One project owns a public /papers/<slug> (task-cac83d1d04df31c4):
                  # a first publish of a slug another project publishes is refused
                  # here, under the publish-scope lock, before any row is written.
                  case SlugOwner.check(
                         type,
                         pid,
                         dataset,
                         scope_attrs["workspace_id"] || draft.workspace_id,
                         scope_attrs["project_id"] || draft.project_id
                       ) do
                    :ok -> :ok
                    {:error, reason} -> Repo.rollback(reason)
                  end

                  # Derived fields are the server's (gh-23013): computed here,
                  # under the publish locks, so a value the draft carries for
                  # one never lands on the published row or its event.
                  pub_attrs = Derived.stamp(pub_attrs)

                  {pub_result, prev_pub_rev} =
                    if InsertOnly.requested?(opts) do
                      {insert_published_if_missing(pid, type, dataset, pub_attrs, opts), nil}
                    else
                      # Keep the two-row lock order used by unpublish.
                      locked = lock_draft_row(draft, opts)

                      # Locked, so the text compared below is the text replaced.
                      case Content.get_document(pid, type, dataset, [for_update: true] ++ opts) do
                        {:ok, existing} ->
                          existing = lock_published_row(existing, type)
                          :ok = run_in_transaction_fences(fences, type, existing, pub_attrs, opts)

                          pub_attrs =
                            case merge_base(pub_attrs, draft, existing, opts) do
                              {:ok, merged} -> merged
                              {:error, reason} -> Repo.rollback(reason)
                            end

                          PublishApproval.verify_locked!(locked, existing, pub_attrs, opts)
                          if opts[:publish_over], do: :ok = StaleDraft.keep_text(existing)

                          {existing |> Document.changeset(pub_attrs) |> Repo.update(),
                           existing.rev}

                        _ ->
                          if type == "mediaCollection" and
                               Keyword.has_key?(opts, :share_link_update_rev),
                             do: Repo.rollback(:not_found)

                          PublishApproval.verify_locked!(locked, nil, pub_attrs, opts)
                          {%Document{} |> Document.changeset(pub_attrs) |> Repo.insert(), nil}
                      end
                    end

                  case pub_result do
                    {:noop, _} = noop ->
                      noop

                    {:error, reason} ->
                      Repo.rollback(reason)

                    {:ok, published} ->
                      PublishApproval.record!(draft, prev_pub_rev, published, opts)
                      # Rev-fenced: if a concurrent write bumped the draft since
                      # the read above, delete nothing and surface a rev_mismatch
                      # (412) instead of destroying the newer edit. A vanished
                      # draft resolves to {:error, :not_found} (prior semantics).
                      case remove_draft(draft, opts) do
                        :ok -> {published, prev_pub_rev}
                        {:error, reason} -> Repo.rollback(reason)
                      end
                  end
                end)

              case txn do
                {:ok, {:noop, _} = noop} ->
                  noop

                {:ok, {published, prev_pub_rev}} ->
                  Broadcast.tap_broadcast(
                    {:ok, published},
                    dataset,
                    type,
                    "publish",
                    prev_pub_rev,
                    Keyword.get(opts, :source, :api),
                    Keyword.get(opts, :user_id),
                    caller_context: Keyword.get(opts, :caller_context)
                  )

                {:error, reason} ->
                  {:error, reason}
              end
            end)

          # A joined transaction is still rolling back here. Return its refusal
          # so Mutations can discard the draft once the transaction unwinds.
          case result do
            {:noop, _} = noop ->
              noop

            {:error, {:duplicate_of, _}} = refused when built_draft or not standalone? ->
              refused

            {:error, {:duplicate_of, dup_payload}} ->
              discard_draft_refused_as_duplicate(draft, dup_payload, type, dataset, opts)

            _ ->
              publish_after_commit(result, payload, type, dataset, opts)
          end
      end
    else
      # ── THE REFUSAL MUST NOT MANUFACTURE A STRANDED DRAFT ──────────────────
      #
      # `duplicate_of` (E4) is the ONE wall code whose refusal is TERMINAL: it
      # says the content this draft carries is ALREADY PUBLISHED, and it names
      # the incumbent (`payload.duplicate_of`, rendered into the 409 body as
      # `details.duplicate_of` by `Content.Errors`). Leaving the draft behind
      # after that verdict manufactures a `drafts.<id>` row that every
      # canonical reader — `bp task ready`, the board, the epic roster, all
      # published-first — is blind to. 409 such rows had accumulated by the
      # 2026-09-04 census (31 of them carrying a published row's byte-identical
      # title). So the draft is discarded HERE, in the same operation that
      # refused it, and the caller is told where the surviving copy is.
      #
      # ONE EXCEPTION, on the discard itself: a draft carrying a LIVE
      # `content.claim` is KEPT — see `discard_draft_refused_as_duplicate/5`.
      #
      # THE OTHER FOUR REFUSALS DELIBERATELY KEEP THE DRAFT:
      #
      #   * `label_spine`, `unknown_tag`, `invalid_epic_paper_quality` are
      #     AUTHOR-FIXABLE — the remedy is to edit this draft's tags/content
      #     and republish it. Discarding it would delete the exact work the
      #     refusal is asking the author to correct.
      #   * `dedup_unavailable` is TRANSIENT by construction (`DedupWall`'s
      #     bounded scan could not RUN) — the remedy is to resend, which needs
      #     the draft to still be there.
      #
      # A batch publish defers the discard until its rollback has finished.
      # If the batch created the draft, the rollback already removed it.
      {:error, {:duplicate_of, _}} = refused when built_draft ->
        refused

      {:error, {:duplicate_of, payload}} ->
        if opts[:defer_duplicate_discard] do
          {:error, {:duplicate_of, deferred_duplicate_payload(draft, payload)}}
        else
          discard_draft_refused_as_duplicate(draft, payload, type, dataset, opts)
        end

      # Every other wall rejection ({:label_spine,…}/{:unknown_tag,…}/
      # {:invalid_epic_paper_quality,…}/{:dedup_unavailable,…}) falls straight
      # out of `AuthoringWall.enforce` UNCHANGED (each shape emitted its
      # telemetry at AuthoringWall's own else seam), and the controllers map it
      # to 422/422/422/503.
      {:error, _reason} = error ->
        error
    end
  end

  defp insert_published_if_missing(pid, type, dataset, attrs, opts, retry? \\ true) do
    scoped_opts = CreateDestination.destination_opts(attrs, opts)

    case read_incumbent(pid, type, dataset, scoped_opts) do
      %Document{} = existing ->
        {:noop, existing}

      nil ->
        with :ok <- CreateDestination.check_draft_twin(pid, type, dataset, attrs) do
          # The unique index can still find a writer that skipped the lock.
          # The savepoint keeps the batch usable so it can read the winner.
          %Document{}
          |> Document.changeset(attrs)
          |> Repo.insert(mode: :savepoint)
          |> InsertOnly.conflict_on_duplicate()
          |> case do
            {:error, :conflict} = conflict ->
              case read_incumbent(pid, type, dataset, scoped_opts) do
                nil when retry? ->
                  insert_published_if_missing(pid, type, dataset, attrs, opts, false)

                nil ->
                  conflict

                existing ->
                  {:noop, existing}
              end

            result ->
              result
          end
        end
    end
  end

  # The post-commit tail of a successful publish, unchanged except for being
  # named: it is now reached only when the transaction actually committed (a
  # `duplicate_of` refused by the in-transaction re-check routes elsewhere).
  defp publish_after_commit(result, payload, type, dataset, opts) do
    # Publishing a SHEET refreshes its PUBLISHED embedders with the
    # now-published content (the draft-save path deliberately skips
    # them — see Sheets.refresh_sheet_embeds). Publish writes the
    # published row directly (not through Writer's upsert tap), so
    # the write-through must be invoked here explicitly.
    Sheets.tap_sheet_writethrough(result)

    # Publishing a doc that declares `content.supersedes` stamps the
    # predecessor with `superseded_by` (the DedupWall exemption's other
    # half): a correction nobody can find from the row they are reading
    # is not a correction. Best-effort AFTER the publish committed — a
    # stamp failure must never fail the publish that carries the fix.
    tap_supersession_stamp(result, type, dataset, opts)

    WriteScope.fire_after(result, :after_publish, payload)
  end

  # Rev-fenced discard of the draft a `duplicate_of` refusal just rejected.
  # The payload records the draft id for compensation after a batch rollback.
  # `Content.Errors` exposes the message, which names what happened to the
  # draft alongside the incumbent that survived.
  #
  # A fenced-delete refusal (a concurrent write bumped the draft, or it already
  # vanished) does NOT become the caller's error: the publish was refused on its
  # merits and that is the answer the caller must see. The draft simply stays,
  # and the census's population is the place that shows it.
  # ── THE REFUSAL ARM OF THE SAME CONTRACT (task-8e9005bee4d20ed5) ──────────
  #
  # A `type:task` draft can carry `content.claim` — the map `Tasks.Claim`
  # writes and `Tasks.Close` CAS's on — and discarding THAT draft deletes a
  # LIVE lease: the worker holding it has no row left to pulse, to close, or
  # even to read, and no event anywhere says where its work went. Observed
  # 2026-09-06 (request_id GNK2icDy2EdMC2EAACHB): a draft-only task, claimed,
  # then published into a near-duplicate refusal; afterwards the bare id, the
  # `drafts.` id and `bp task ls` all answered 404/empty. A REFUSAL destroyed
  # a claimed row.
  #
  # Same ruling as the SUCCESS arm (the Tasks publish door's field fence in
  # `Barkpark.Tasks.PublishGuards`,
  # task-9b5e1a6a688d27fc): the DOCUMENT door is the one that must yield. A
  # publish that names no task-door field carries no authorial intent about
  # the claim, so it may neither silently rewrite it (success arm) nor destroy
  # it (here). The pair therefore holds ONE contract: a publish never destroys
  # or silently rewrites task-door state.
  #
  # REJECTED: keep the discard and RELEASE the claim ourselves, emitting a task
  # event that names the surviving copy. That makes the document door WRITE
  # task-door state on a path the author never asked for — the exact coupling
  # the success arm's ruling forbids — and it still destroys the draft's own
  # content (brief, criteria, description) that the claimed work was about.
  #
  # Not stamping `:refused_draft_id` is load-bearing:
  # `Mutations.compensating_discard/4` fires ONLY on that key, so the batch
  # door (`POST /v1/data/mutate`) leaves the claimed draft standing too — one
  # answer at both doors, exactly as the discard path itself is arranged.
  #
  # The stranded-draft census this discard bounds is unaffected in kind: a
  # CLAIMED draft is not an orphan — a named worker is holding it, and when the
  # lease lapses `Tasks.TtlSweeper` clears the claim, after which the very next
  # publish discards the draft normally.
  defp discard_draft_refused_as_duplicate(%Document{} = draft, payload, type, dataset, opts) do
    case claim_holder(draft) do
      nil ->
        discard_refused_duplicate_draft(draft, payload, type, dataset, opts)

      worker ->
        {:error, {:duplicate_of, annotate_claimed_survivor(payload, draft, worker)}}
    end
  end

  defp deferred_duplicate_payload(draft, payload) do
    case claim_holder(draft) do
      nil ->
        Map.merge(payload, %{
          refused_draft_id: draft.doc_id,
          refused_draft_rev: draft.rev,
          refused_draft_type: draft.type
        })

      worker ->
        annotate_claimed_survivor(payload, draft, worker)
    end
  end

  # A whole-document publish replaces the same content that native Paper ops
  # fence with content["rev"]. Never copy an old draft's counter onto that row.
  # Lock before reading the counter so a concurrent op cannot make us reuse its
  # revision between this read and the published update. Other types are unchanged.
  #
  # ── WHY "task" JOINED "paper" (pds-bl-stamp-writeback-reverts-a-stamped-criterion)
  #
  # The lock is not paper-specific machinery; it is what makes the in-transaction
  # re-read of the published row AUTHORITATIVE. Every type whose published row is
  # ALSO written by a second, non-publish door needs it, and "task" is exactly
  # that: `Barkpark.Tasks.{Claim,Pulse,Stamp,...}` write the published row in
  # place through `Internal.fenced_content_write/4` while `publish_after_gate/8`
  # copies the draft's content over it wholesale. The published-row read at the
  # top of `do_publish_document/4` — the one the `:door` pre-publish fences
  # (the Tasks criteria fence among them) are evaluated against — happens BEFORE the authoring wall, before the `:before_publish`
  # hook chain and outside any transaction, so a stamp that lands in that
  # window answers its caller with a success receipt and is then silently
  # overwritten by this update.
  # `FOR UPDATE` here plus the `:in_transaction` pre-publish fences run right
  # after it (`run_in_transaction_fences/5`; the Tasks criteria re-check,
  # `Barkpark.Tasks.PublishGuards.no_criteria_regression/4`) moves the verdict
  # onto a row nothing can move until this transaction ends. THIS LOCK STAYS IN
  # CORE: it is also the paper arm's revision fence, so it is not task-only.
  #
  # Media collection publishes also need the current share link and revision.
  # A session's log is merged from this row (`SessionPublish`).
  defp lock_published_row(%Document{id: id}, type)
       when type in ["paper", "task", "mediaCollection", "session"] do
    Repo.one(from(d in Document, where: d.id == ^id, lock: "FOR UPDATE")) ||
      Repo.rollback(:not_found)
  end

  defp lock_published_row(existing, _type), do: existing

  # The row as committed now, locked until this transaction ends; nil once it
  # is gone.
  defp lock_row(%Document{id: id}),
    do: Repo.one(from(d in Document, where: d.id == ^id, lock: "FOR UPDATE"))

  # Publish locks its draft before it touches the published row, the order
  # unpublish and a `[patch, publish]` batch take too (task-bb3d759d9354bae9).
  # A draft gone since it was read is the `:not_found` the fenced draft delete
  # answered before; a built draft (never stored, or removed unfenced) passes.
  defp lock_draft_row(%Document{id: nil}, _opts), do: :ok

  defp lock_draft_row(%Document{} = draft, opts) do
    expected = Keyword.get(opts, :expected_draft_rev)

    cond do
      locked = lock_row(draft) ->
        locked

      Keyword.get(opts, :built_draft, false) ->
        :ok

      is_binary(expected) and expected != "" ->
        Repo.rollback({:rev_mismatch, %{id: draft.doc_id, expected: expected, actual: nil}})

      true ->
        Repo.rollback(:not_found)
    end
  end

  # The `:in_transaction` pre-publish fences, run on the LOCKED incumbent. A
  # fence answers `:ok` or `{:error, reason}`; a refusal rolls the publish
  # transaction back with that same `reason`, so the caller receives the
  # `{:error, reason}` it received when the Tasks re-check called
  # `Repo.rollback/1` itself (task-8273f2f1b24a6de1). Any other answer is a
  # contract breach and raises inside the transaction (fail-closed).
  defp run_in_transaction_fences(fences, type, existing, pub_attrs, opts) do
    case PrePublishFences.run(fences, :in_transaction, [type, existing, pub_attrs, opts]) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  # The draft's content combined with what the published row holds. The review and
  # the write both ask here, so the reader approves what is stored.
  defp merge_base(attrs, _draft, nil, _opts), do: {:ok, attrs}

  defp merge_base(attrs, %Document{type: "session"} = draft, base, opts),
    do: SessionPublish.merge(attrs, draft, base, opts)

  # Published text newer than the draft stops here (`StaleDraft`).
  defp merge_base(attrs, draft, base, opts) do
    with :ok <- StaleDraft.check(draft, attrs["content"], base, opts),
         do: {:ok, merge_published_content(attrs, base, draft.type, opts)}
  end

  defp merge_published_content(attrs, %Document{content: current}, "paper", _opts) do
    Map.update!(attrs, "content", fn content ->
      rev = max(paper_stream_revision(content), paper_stream_revision(current)) + 1
      Map.put(content, "rev", rev)
    end)
  end

  defp merge_published_content(attrs, existing, "mediaCollection", opts) do
    case Keyword.fetch(opts, :share_link_update_rev) do
      {:ok, expected} when expected == existing.rev ->
        attrs

      {:ok, expected} ->
        Repo.rollback(
          {:rev_mismatch, %{id: existing.doc_id, expected: expected, actual: existing.rev}}
        )

      :error ->
        # Published share state takes precedence. Legacy links lived only on drafts.
        Map.update!(attrs, "content", fn content ->
          case Map.fetch(existing.content || %{}, "shareLink") do
            {:ok, link} -> Map.put(content || %{}, "shareLink", link)
            :error -> content
          end
        end)
    end
  end

  defp merge_published_content(attrs, _existing, _type, _opts), do: attrs

  defp paper_stream_revision(%{"rev" => rev}) when is_integer(rev) and rev >= 0, do: rev
  defp paper_stream_revision(_content), do: 0

  # The worker holding this draft's claim, or nil when the draft carries none.
  # Keyed on `claim.worker` (the field `Tasks.Close` CAS's against together with
  # the epoch) rather than on the claim map's mere presence: a swept or released
  # claim can leave an empty/worker-less map behind, and that is not a lease.
  defp claim_holder(%Document{content: content}) when is_map(content) do
    case Map.get(content, "claim") do
      %{"worker" => worker} when is_binary(worker) ->
        if String.trim(worker) == "", do: nil, else: worker

      _ ->
        nil
    end
  end

  defp claim_holder(_draft), do: nil

  defp annotate_claimed_survivor(%{message: message} = payload, %Document{} = draft, worker)
       when is_binary(message) do
    Map.put(
      payload,
      :message,
      message <>
        " The refused draft #{draft.doc_id} was KEPT, not discarded: it carries a live " <>
        "`content.claim` held by #{inspect(worker)}#{claim_epoch_phrase(draft)}. Discarding it " <>
        "would destroy that lease along with the work it names, leaving nothing to pulse, " <>
        "close or read. The TASK door owns the claim: release it with " <>
        "`bp task release <id> <worker> <epoch>` (or let the lease lapse), then publish again " <>
        "and the refused draft is discarded normally."
    )
  end

  defp annotate_claimed_survivor(payload, _draft, _worker), do: payload

  defp claim_epoch_phrase(%Document{content: %{"claim" => %{"epoch" => epoch}}})
       when is_integer(epoch),
       do: " at epoch #{epoch}"

  defp claim_epoch_phrase(_draft), do: ""

  defp discard_refused_duplicate_draft(%Document{} = draft, payload, type, dataset, opts) do
    payload = Map.put(payload, :refused_draft_id, draft.doc_id)

    # task-a89fda31b297077a: the delete and its mutation_events row are ONE
    # write. Bare, the delete auto-committed before `tap_broadcast`'s
    # save_event, so an event fault left the draft gone with no event and
    # turned the refusal into a raise. Now a fault keeps the draft and the
    # caller still gets its `duplicate_of` answer. The "was discarded"
    # sentence is added only once the discard really happened.
    discarded =
      best_effort_atomically(fn ->
        case fenced_delete(draft) do
          :ok ->
            Broadcast.tap_broadcast(
              {:ok, draft},
              dataset,
              type,
              "discardDraft",
              draft.rev,
              Keyword.get(opts, :source, :api),
              Keyword.get(opts, :user_id),
              caller_context: Keyword.get(opts, :caller_context)
            )

          {:error, _} = error ->
            error
        end
      end)

    case discarded do
      {:ok, _} ->
        {:error, {:duplicate_of, annotate_discard(payload, draft)}}

      {:error, reason} ->
        Logger.warning(
          "publish refused as duplicate_of but the draft #{draft.doc_id} could not be " <>
            "discarded (#{inspect(reason)}) — it survives the refusal"
        )

        {:error, {:duplicate_of, payload}}
    end
  end

  @doc false
  def annotate_discard(%{message: message} = payload, %Document{} = draft)
      when is_binary(message) do
    Map.put(
      payload,
      :message,
      message <>
        " The refused draft #{draft.doc_id} was discarded, so this publish left nothing behind; " <>
        "the published document named above is the surviving copy."
    )
  end

  def annotate_discard(payload, _draft), do: payload

  # ── Supersession stamp (the DedupWall pairwise exemption's other half) ─────
  #
  # A successor that published under `content.supersedes: <doc_id>` marks the
  # predecessor's PUBLISHED row with `superseded_by: <successor id>`, so the
  # pointer is visible from the row being replaced. Best-effort by design:
  # the successor's publish already committed, and refusing/raising here would
  # strand the correction behind bookkeeping — so every miss (no such
  # predecessor, unpublished predecessor, changeset error) logs a warning and
  # returns the publish result unchanged. Idempotent: an already-correct stamp
  # is left untouched (no rev churn on republish).
  defp tap_supersession_stamp({:ok, %Document{} = published} = result, type, dataset, opts) do
    content = if is_map(published.content), do: published.content, else: %{}

    case normalize_supersedes(Map.get(content, "supersedes")) do
      nil ->
        :ok

      target_pid when target_pid == published.doc_id ->
        # Self-supersession is meaningless; never stamp a row as replaced by itself.
        :ok

      target_pid ->
        stamp_superseded_by(target_pid, published.doc_id, type, dataset, opts)
    end

    result
  end

  defp tap_supersession_stamp(result, _type, _dataset, _opts), do: result

  defp normalize_supersedes(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      id -> DraftId.published_id(id)
    end
  end

  defp normalize_supersedes(_), do: nil

  defp stamp_superseded_by(target_pid, successor_pid, type, dataset, opts) do
    case Content.get_document(target_pid, type, dataset, opts) do
      {:ok, %Document{status: "published", content: content} = predecessor} ->
        current = if is_map(content), do: content, else: %{}

        if Map.get(current, "superseded_by") == successor_pid do
          :ok
        else
          prev_rev = predecessor.rev

          attrs = %{
            "content" => Map.put(current, "superseded_by", successor_pid),
            "rev" => Writer.generate_rev()
          }

          # task-a89fda31b297077a: the stamp and its mutation_events row are ONE
          # write. Bare, the update auto-committed before `tap_broadcast`'s
          # save_event, so an event fault left the stamp with no event AND
          # raised into a publish that had already committed. Best-effort means
          # both halves: the pair rolls back together and the publish stands.
          best_effort_atomically(fn ->
            predecessor
            |> Document.changeset(attrs)
            |> Repo.update()
            |> Broadcast.tap_broadcast(
              dataset,
              type,
              "update",
              prev_rev,
              Keyword.get(opts, :source, :api),
              Keyword.get(opts, :user_id),
              caller_context: Keyword.get(opts, :caller_context)
            )
          end)
          |> case do
            {:ok, _} ->
              :ok

            {:error, reason} ->
              Logger.warning(
                "supersession stamp failed: could not mark #{target_pid} " <>
                  "superseded_by #{successor_pid}: #{inspect(reason)}"
              )

              :ok
          end
        end

      _ ->
        Logger.warning(
          "supersession stamp skipped: #{successor_pid} declares supersedes " <>
            "#{target_pid}, but no published #{type} row with that id exists in #{dataset}"
        )

        :ok
    end
  end

  # `nil` when this doc_id has no published row yet. Deliberately total: every
  # non-`{:ok, %Document{}}` answer (including a scoping miss) is read as "no
  # incumbent", which is exactly how the clause it replaced behaved.
  defp read_incumbent(pid, type, dataset, opts) do
    case Content.get_document(pid, type, dataset, opts) do
      {:ok, %Document{} = published} -> published
      _ -> nil
    end
  end

  @doc """
  Unpublish: delete the published version and leave a draft behind.

  Draft wins, as in Sanity (orchestrator ruling, task-02e8a5799d4f35e8): an
  existing `drafts.<id>` is kept exactly as it is, so unpublished draft edits
  survive. Only when no draft exists is one created from the published content.
  A session's draft also takes in the published events and conversations, or the
  unpublish is refused (`SessionPublish.keep_log/2`).

  A live-edit type's documents are never unpublished: they have no draft to
  fall back to (`Content.LiveEdit`, 409 `halted`).

  Strong references block unpublish. Pass `force: true` to override the
  check and record an audit event.

  `opts` accepts `:source` and `:user_id`. Fires `:before_unpublish`
  (halt-capable) and `:after_unpublish` (async).
  """
  def unpublish_document(published_doc_id, type, dataset, opts \\ []) do
    with :ok <- Writer.refuse_repeated_draft_prefix(published_doc_id),
         :ok <- ensure_may_publish(opts),
         :ok <- Barkpark.Content.LiveEdit.check_unpublish(type, dataset, opts) do
      span_write(:unpublish, opts, fn ->
        do_unpublish_document(published_doc_id, type, dataset, opts)
      end)
    end
  end

  defp do_unpublish_document(published_doc_id, type, dataset, opts) do
    pid = DraftId.published_id(published_doc_id)
    did = DraftId.draft_id(published_doc_id)

    # ── SEAT CLASSIFICATION (task-d507d3d83476b57d, ruling clause (d)) ──────
    #
    # The draft upsert below is a raw `Document.changeset |> Repo.insert/update`
    # that never passes `Content.Writer`. CLASS (a), for the same reason as the
    # publish seat: an unpublish is only ever reached from an authenticated
    # mutate/Studio/CLI caller, so a published row carrying no workspace must
    # not mint a nil-workspace DRAFT — it must be attributed through the door,
    # or the caller refused. Resolved before the `:before_unpublish` hook so a
    # refusal is side-effect-free; a scoped row still inherits verbatim.
    with {:ok, pub} <- Content.get_document(pid, type, dataset, opts),
         {:ok, scope_attrs} <-
           WriteScope.inherit_or_resolve_scope_attrs(%{"dataset" => dataset}, pub, opts),
         {:ok, _} <- unpublish_referrers(pid, dataset, scope_attrs, opts) do
      ctx = WriteScope.build_ctx(opts)

      payload = %{
        event: :before_unpublish,
        doc: pub,
        dataset: dataset,
        prev_doc: pub,
        ctx: ctx
      }

      # Hook stays BEFORE the transaction (see publish_document's TOCTOU note).
      case Barkpark.Plugins.Hooks.fire(:before_unpublish, payload) do
        {:halt, reason} ->
          {:error, {:halted, reason}}

        :ok ->
          # A draft created from the published content when none exists.
          # Inherit the published row's tenancy scope so an unpublish keeps
          # workspace_id/project_id.
          draft_attrs =
            %{
              "doc_id" => did,
              "type" => type,
              "dataset" => dataset,
              "title" => pub.title,
              "status" => "draft",
              "content" => pub.content,
              "rev" => Writer.generate_rev()
            }
            |> Map.merge(scope_attrs)

          # [event-atomicity, unpublish/delete/discard] Same boundary as the
          # publish path (acrc-publish-atomicity-txn-boundary): the row change and
          # its `mutation_events` row land or fail TOGETHER. Before this wrap the
          # write COMMITTED and only then did `tap_broadcast` insert the event, so a
          # fault there left the change with no event — no webhook, no SSE frame,
          # no cache revalidation — and a 500 on a write that had happened.
          #
          # A standalone unpublish takes the document's identity lock before any
          # row, as publish, a share change and a media folder draft save do
          # (#36425). A batch locks its destinations up front.
          standalone? = not Repo.in_transaction?()

          result =
            Broadcast.write_atomically(fn ->
              txn =
                Repo.transaction(fn ->
                  :ok = SessionPublish.lock!(type, pid)

                  if standalone? do
                    InsertOnly.lock!(pid, dataset, scope_attrs["workspace_id"])
                  end

                  referrers =
                    case unpublish_referrers(pid, dataset, scope_attrs, opts, :locked) do
                      {:ok, refs} -> refs
                      {:error, reason} -> Repo.rollback(reason)
                    end

                  # Draft wins: an existing draft is the author's newer work and
                  # is kept byte-for-byte. Overwriting it with the published
                  # content silently destroyed unpublished edits.
                  #
                  # LOCK ORDER: DRAFT ROW, THEN PUBLISHED ROW (task-bb3d759d9354bae9).
                  # The existing draft is locked BEFORE the published row is
                  # deleted. Unpublish used to take the published row first (its
                  # delete) and the draft second (the revision trigger's pointer
                  # UPDATE), while a `[patch, publish]` batch takes the draft first
                  # (the patch) and the published row second: the two deadlocked,
                  # and Postgres broke the cycle after deadlock_timeout by failing
                  # the unpublish with 40P01 — a 500 "unknown error
                  # (Postgrex.Error)" about a second after the request (reproduced
                  # 5 in 10 on e2e-local by racing the two on one note). Publish
                  # takes the same order (`lock_draft_row/2`). The draft is read
                  # again once locked, so the revision snapshot is the committed one.
                  {draft_result, prev_draft_rev} =
                    with {:ok, existing} <- Content.get_document(did, type, dataset, opts),
                         %Document{} <- lock_row(existing),
                         {:ok, locked} <- Content.get_document(did, type, dataset, opts) do
                      {{:ok, locked}, locked.rev}
                    else
                      _ ->
                        {%Document{} |> Document.changeset(draft_attrs, pub) |> Repo.insert(),
                         nil}
                    end

                  InsertOnly.seam!(:unpublish_after_draft_lock)

                  case draft_result do
                    {:error, cs} ->
                      Repo.rollback(cs)

                    {:ok, draft} ->
                      # Rev-fenced: a concurrent write to the published row since
                      # the read above surfaces a rev_mismatch (412); a vanished
                      # row resolves to {:error, :not_found} (prior semantics).
                      # A media folder's share link goes off first (#36425), and a
                      # session's draft takes the published log along.
                      with {:ok, draft} <- CollectionShare.turn_off_at_unpublish(draft),
                           {:ok, draft} <- SessionPublish.keep_log(draft, pub),
                           :ok <- fenced_delete(pub),
                           :ok <-
                             ReferenceIntegrity.audit_override(
                               "unpublish",
                               pub,
                               dataset,
                               referrers,
                               opts
                             ) do
                        {draft, prev_draft_rev}
                      else
                        {:error, reason} -> Repo.rollback(reason)
                      end
                  end
                end)

              case txn do
                {:ok, {draft, prev_draft_rev}} ->
                  Broadcast.tap_broadcast(
                    {:ok, draft},
                    dataset,
                    type,
                    "unpublish",
                    prev_draft_rev,
                    Keyword.get(opts, :source, :api),
                    Keyword.get(opts, :user_id),
                    caller_context: Keyword.get(opts, :caller_context)
                  )

                {:error, reason} ->
                  {:error, reason}
              end
            end)

          WriteScope.fire_after(result, :after_unpublish, payload)
      end
    end
  end

  defp unpublish_referrers(id, dataset, scope, opts, phase \\ :door) do
    # Direct callers can omit the request scope. The published row's resolved
    # scope keeps that reference scan in the target's tenant.
    reference_opts =
      if Keyword.get(opts, :workspace_id) do
        opts
      else
        opts
        |> Keyword.delete(:precomputed_referrers)
        |> Keyword.put(:workspace_id, scope["workspace_id"])
        |> Keyword.put(:project_id, scope["project_id"])
      end

    case ReferenceIntegrity.check_removal(id, dataset, reference_opts, phase) do
      :ok ->
        {:ok, []}

      {:error, {:document_referenced, _id, referrers}} = error ->
        if Keyword.get(opts, :force) == true, do: {:ok, referrers}, else: error
    end
  end

  @doc """
  Discard a draft without publishing. Published version (if any) remains.

  When the discarded draft was the document's ONLY row (no published twin
  after the commit), the document is gone, so `:after_delete` fires post-commit
  exactly as `delete_document/4` fires it — that is how Indx and the edge
  projector hear about a draft-only document leaving (owner ruling #32, item 5).
  With a published twin remaining the document still exists: no `:after_delete`.

  `expected_rev:` (optional) is the draft rev the caller is looking at. When
  the store holds a newer draft, nothing is deleted and the result is
  `{:error, {:rev_mismatch, %{expected, actual, id}}}`. The Studio passes the
  rev its editor shows (task-1c2abacebe9e2402); `/v1` callers do not.
  """
  def discard_draft(published_doc_id, type, dataset, opts \\ []) do
    with :ok <- Writer.refuse_repeated_draft_prefix(published_doc_id) do
      span_write(:discard_draft, opts, fn ->
        do_discard_draft(published_doc_id, type, dataset, opts)
      end)
    end
  end

  defp do_discard_draft(published_doc_id, type, dataset, opts) do
    did = DraftId.draft_id(published_doc_id)
    expected = Keyword.get(opts, :expected_rev)

    case Content.get_document(did, type, dataset, opts) do
      {:ok, %Document{rev: rev} = draft} when is_binary(expected) and expected != rev ->
        {:error, {:rev_mismatch, %{expected: expected, actual: rev, id: draft.doc_id}}}

      {:ok, draft} ->
        prev_rev = draft.rev

        # Recheck the revision under the same lock as a late save.
        # The delete and its `mutation_events` row share one boundary (see the
        # unpublish note): a fault on the event insert no longer leaves a
        # discarded draft that no consumer ever hears about.
        result =
          Broadcast.write_atomically(fn ->
            DocumentOpsLock.lock!(did, type, dataset)

            case fenced_delete(draft) do
              {:error, reason} ->
                {:error, reason}

              :ok ->
                {:ok, _} = DocumentSaveRequest.block_unused!(draft)

                Broadcast.tap_broadcast(
                  {:ok, draft},
                  dataset,
                  type,
                  "discardDraft",
                  prev_rev,
                  Keyword.get(opts, :source, :api),
                  Keyword.get(opts, :user_id),
                  caller_context: Keyword.get(opts, :caller_context)
                )
            end
          end)

        fire_after_delete_if_gone(result, published_doc_id, type, dataset, opts)

      error ->
        error
    end
  end

  # Post-commit, like `delete_document/4`. Inside an outer transaction (a
  # `/mutate` batch) this runs before that batch commits — the same timing
  # every other `fire_after` in a batch already has.
  defp fire_after_delete_if_gone({:ok, draft} = result, published_doc_id, type, dataset, opts) do
    pid = DraftId.published_id(published_doc_id)

    case Content.get_document(pid, type, dataset, opts) do
      {:ok, _published_twin} ->
        result

      _gone ->
        payload = %{
          event: :after_delete,
          doc: draft,
          dataset: dataset,
          prev_doc: draft,
          ctx: WriteScope.build_ctx(opts)
        }

        WriteScope.fire_after(result, :after_delete, payload)
    end
  end

  defp fire_after_delete_if_gone(other, _published_doc_id, _type, _dataset, _opts), do: other

  @doc "Runs scope teardown hooks inside the caller's transaction, before the scope row is deleted."
  @spec before_delete_scope({:workspace | :dataset, String.t()}) ::
          :ok | {:error, {:halted, term()}}
  def before_delete_scope(scope) do
    case Barkpark.Plugins.Hooks.fire(:before_delete_scope, %{
           event: :before_delete_scope,
           scope: scope
         }) do
      :ok -> :ok
      {:halt, reason} -> {:error, {:halted, reason}}
    end
  end

  @doc """
  Delete both the published and draft variants of a document.

  Pass `:disconnect_references` with the reference writer's options to
  remove inbound references in the same transaction as the delete.
  Fires `:before_delete` (halt-capable) and `:after_delete` (async).
  The payload's `:doc` and `:prev_doc` carry the published row if one
  exists and the draft otherwise.
  """
  def delete_document(doc_id, type, dataset, opts \\ []) do
    # A listed fixed document is not deleted (Content.FixedDocuments); bulk
    # dataset/workspace removal and the sync mirror pass `fixed_documents: :skip`.
    with :ok <- Writer.refuse_repeated_draft_prefix(doc_id),
         :ok <- Barkpark.Content.FixedDocuments.check_delete(doc_id, type, dataset, opts),
         do: span_write(:delete, opts, fn -> do_delete_document(doc_id, type, dataset, opts) end)
  end

  defp do_delete_document(doc_id, type, dataset, opts) do
    pid = DraftId.published_id(doc_id)
    did = DraftId.draft_id(doc_id)

    delete_variants(doc_id, type, dataset, opts, fn ->
      # Recheck the live row after taking the same identity lock as publish.
      :ok = lock_delete_destination(pid, dataset, opts)
      lock_opts = Keyword.put(opts, :for_update, true)
      draft = Content.get_document(did, type, dataset, lock_opts)
      published = Content.get_document(pid, type, dataset, lock_opts)
      docs = for {:ok, doc} <- [published, draft], do: doc
      {docs, pid != did and match?({:ok, _}, published)}
    end)
  end

  @doc "Delete document variants resolved and scoped by dataset maintenance."
  def delete_resolved_document(variants, published_id, type, dataset, opts) do
    span_write(:delete, opts, fn ->
      delete_variants(published_id, type, dataset, opts, fn ->
        published? =
          published_id != DraftId.draft_id(published_id) and
            Enum.any?(variants, &(&1.doc_id == published_id))

        {variants, published?}
      end)
    end)
  end

  defp delete_variants(doc_id, type, dataset, opts, resolve) do
    result =
      Broadcast.with_deferred_queue(fn ->
        Repo.transaction(fn ->
          DocumentOpsLock.lock!(doc_id, type, dataset)
          {docs, published?} = resolve.()

          with [target | _] <- docs,
               :ok <- authorize_delete(published?, opts),
               {:ok, payload} <- before_delete(target, dataset, opts),
               :ok <- disconnect_for_delete(doc_id, docs, dataset, opts),
               {:ok, _} <- delete_existing(docs, type, dataset, opts) do
            {:ok, _} = DocumentSaveRequest.block_unused!(target)
            {:deleted, target, payload}
          else
            # A caller may already be in a transaction and accept this miss.
            [] -> {:error, :not_found}
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
      end)

    case result do
      {:ok, {:deleted, target, payload}} ->
        WriteScope.fire_after({:ok, target}, :after_delete, payload)

      {:ok, {:error, :not_found}} ->
        {:error, :not_found}

      {:error, _} = error ->
        error
    end
  end

  defp authorize_delete(true, opts), do: ensure_may_publish(opts)
  defp authorize_delete(false, _opts), do: :ok

  defp before_delete(target, dataset, opts) do
    payload = %{
      event: :before_delete,
      doc: target,
      dataset: dataset,
      prev_doc: target,
      ctx: WriteScope.build_ctx(opts)
    }

    case Barkpark.Plugins.Hooks.fire(:before_delete, payload) do
      {:halt, reason} -> {:error, {:halted, reason}}
      :ok -> {:ok, payload}
    end
  end

  defp lock_delete_destination(pid, dataset, opts) do
    case WriteScope.resolve_write_scope(opts) do
      {:ok, {workspace_id, _}} -> InsertOnly.lock!(pid, dataset, workspace_id)
      {:error, _} -> :ok
    end
  end

  defp disconnect_for_delete(doc_id, docs, dataset, opts) do
    case Keyword.fetch(opts, :disconnect_references) do
      {:ok, disconnect_opts} ->
        deleting = Enum.map(docs, &{&1.doc_id, &1.type})
        disconnect_opts = Keyword.put(disconnect_opts, :deleting, deleting)

        case Content.disconnect_references(doc_id, dataset, disconnect_opts) do
          :ok -> :ok
          {:error, reason} -> {:error, {:disconnect_failed, reason}}
        end

      :error ->
        :ok
    end
  end

  defp delete_existing([target | _] = docs, type, dataset, opts) do
    # Delete the draft first, as publish and unpublish do. The fence also catches
    # changes made by a before-delete hook or after maintenance resolved the rows.
    results =
      docs
      |> Enum.sort_by(&(not String.starts_with?(&1.doc_id, "drafts.")))
      |> Enum.map(&fenced_delete/1)

    case Enum.find(results, &match?({:error, {:rev_mismatch, _}}, &1)) do
      {:error, _} = error ->
        error

      nil ->
        if :ok in results do
          Broadcast.tap_broadcast(
            {:ok, target},
            dataset,
            type,
            "delete",
            target.rev,
            Keyword.get(opts, :source, :api),
            Keyword.get(opts, :user_id),
            caller_context: Keyword.get(opts, :caller_context)
          )
        else
          {:error, :not_found}
        end
    end
  end

  @doc """
  Remove only the explicitly named draft at the caller's revision. The published
  twin is never read or removed. Recovery history is required for this operation:
  deleting the row, its revision snapshot and its mutation event commit together.
  The revision fence also allows cleanup of legacy IDs with repeated draft prefixes.
  """
  def delete_exact_draft(doc_id, type, dataset, expected_rev, opts \\ [])

  def delete_exact_draft("drafts." <> suffix = doc_id, type, dataset, expected_rev, opts)
      when suffix != "" and is_binary(expected_rev) and byte_size(expected_rev) > 0 do
    span_write(:delete_exact_draft, opts, fn ->
      Broadcast.write_atomically(fn ->
        DocumentOpsLock.lock!(doc_id, type, dataset)

        with {:ok, doc} <- Content.get_document(doc_id, type, dataset, opts),
             :ok <- exact_delete_revision(doc, expected_rev) do
          payload = %{
            event: :before_delete,
            doc: doc,
            prev_doc: doc,
            dataset: dataset,
            ctx: WriteScope.build_ctx(opts)
          }

          case Barkpark.Plugins.Hooks.fire(:before_delete, payload) do
            {:halt, reason} ->
              {:error, {:halted, reason}}

            :ok ->
              # Keep the caller's checked snapshot all the way to the SQL fence.
              # Rereading here would authorize removal of a newer human edit.
              with :ok <- fenced_delete(doc) do
                {:ok, _} = DocumentSaveRequest.block_unused!(doc)

                result =
                  Broadcast.tap_broadcast(
                    {:ok, doc},
                    dataset,
                    type,
                    "delete",
                    doc.rev,
                    Keyword.get(opts, :source, :api),
                    Keyword.get(opts, :user_id),
                    require_revision: true,
                    caller_context: Keyword.get(opts, :caller_context)
                  )

                WriteScope.fire_after(result, :after_delete, payload)
              end
          end
        end
      end)
    end)
  end

  def delete_exact_draft(_, _, _, _, _), do: {:error, :malformed}

  defp exact_delete_revision(%Document{status: "draft", rev: rev}, rev), do: :ok

  defp exact_delete_revision(%Document{status: "draft", rev: actual, doc_id: id}, expected),
    do: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}

  defp exact_delete_revision(_, _), do: {:error, :not_found}

  # Rev-fenced delete. Removes the row ONLY if its `rev` still matches the one
  # carried on `doc` (READ at the top of the calling operation). A bare
  # `Repo.delete` with `stale_error_field` fires only when the row is GONE, so a
  # concurrent write that bumped the rev between the read and here would still
  # succeed — destroying the newer edit. The `WHERE id = _ AND rev = _` guard
  # closes that TOCTOU:
  #
  #   * `{1, _}` — the fence held, the row was ours → `:ok`.
  #   * `{0, _}` — the fence failed. Re-read to distinguish:
  #       - row gone      → `{:error, :not_found}` (a concurrent delete won).
  #       - row, new rev  → `{:error, {:rev_mismatch, %{expected, actual}}}`
  #                         (a concurrent write bumped it; errors.ex maps this
  #                         to a 412 precondition_failed).
  #
  # `id` is the physical PK (see `Content.Document`); fencing on it plus `rev`
  # is sufficient — the logical `(doc_id, type, dataset_id)` identity is already
  # pinned by the struct we read.
  # task-a89fda31b297077a: a post-commit derived write (the supersede stamp, the
  # refused-duplicate discard) and its event as ONE write, best-effort. At top
  # level `write_atomically/1` opens a transaction, so a fault rolls both back
  # and comes back as `{:error, _}` for the caller's log-and-continue arm.
  # INSIDE an enclosing transaction (a `Content.Mutations` batch) it is a
  # passthrough with no savepoint, so swallowing the raise there would keep
  # the row change and lose its event; it re-raises and the batch rolls back.
  defp best_effort_atomically(fun) do
    Broadcast.write_atomically(fun)
  rescue
    e ->
      if Repo.in_transaction?(),
        do: reraise(e, __STACKTRACE__),
        else: {:error, {:raised, Exception.message(e)}}
  end

  # A stored draft is deleted under its rev fence. A built draft was never
  # stored: when it stands in for an existing draft row (`id` set), that row is
  # deleted as the two-step publish would; with no row there is nothing to do.
  defp remove_draft(%Document{} = draft, opts) do
    cond do
      InsertOnly.requested?(opts) ->
        :ok

      not Keyword.get(opts, :built_draft, false) ->
        fenced_delete(draft)

      is_nil(draft.id) ->
        :ok

      true ->
        _ = Repo.delete_all(from(d in Document, where: d.id == ^draft.id))
        :ok
    end
  end

  defp fenced_delete(%Document{} = doc) do
    case Repo.delete_all(from(d in Document, where: d.id == ^doc.id and d.rev == ^doc.rev)) do
      {1, _} ->
        :ok

      {0, _} ->
        case Repo.get(Document, doc.id) do
          nil ->
            {:error, :not_found}

          %Document{rev: current} ->
            {:error, {:rev_mismatch, %{expected: doc.rev, actual: current, id: doc.doc_id}}}
        end
    end
  end
end
