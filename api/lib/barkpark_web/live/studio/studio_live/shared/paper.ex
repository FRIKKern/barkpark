defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper do
  @moduledoc """
  Paper-editing helpers extracted from `StudioLive.Shared` (Modularity gate).

  These are the cohesive `paper_*` block-op / stream / view-setup helpers that
  drive the paper editor surface: applying block ops, reordering, descriptor
  expectations, backlink loading, the `:paper_blocks` stream, and live-delta
  application. They thread `socket` explicitly and are behaviour-preserving —
  moved verbatim from `Shared`. All are `@doc false`: an internal seam, not a
  public API. `Shared` re-exports each via `defdelegate` so existing
  `Shared.<fn>(...)` call sites keep working unchanged.

  The one call back into the staying module is `Shared.hook_opts/1` (used by
  `document_op/2`); `Shared` in turn calls `Paper.setup_paper_view/2` and
  `Paper.clear_paper_view/1` from `rebuild_panes/1`.
  """

  use Gettext, backend: BarkparkWeb.Gettext
  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView

  alias Barkpark.Access
  alias Barkpark.Content
  alias Barkpark.Content.BoundFieldGuard
  alias Barkpark.Content.Papers.BpmlView
  alias Barkpark.Content.Papers.CanvasRunContext
  alias Barkpark.Content.Papers.PreGateRegister
  alias Barkpark.PortableDoc.Render.SectionLayout
  alias Barkpark.PortableDoc.{HtmlSanitizer, Projection, Render, TaskResolver}
  alias BarkparkWeb.Plugs.TasksScope
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.StudioLive.{Blocks, LeaveScope, PaperCanvas, ViewerClamp}
  alias BarkparkWeb.Studio.StudioLive.PaperMastersSeam
  alias BarkparkWeb.Studio.StudioLive.PaperTaskSeam
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias __MODULE__.{LabelRegistration, LockedFields, RefusedOps, StoredRow}
  alias BarkparkWeb.PaperCanvasLease

  @server_minted_block :__server_minted_block__
  @server_form_source :__server_block_form_source__

  @doc false
  def paper_form_op(socket, %{"block_id" => id} = params) do
    op = %{
      "op" => "patch-block",
      "id" => id,
      "if_rev" => params["if_rev"],
      "request_id" => params["request_id"],
      @server_form_source => Blocks.block_form_source(params)
    }

    paper_op(socket, op)
  end

  @doc false
  def paper_op(socket, op) do
    socket = failed_result(socket, op)

    cond do
      socket.assigns[:editor_view] == :form and socket.assigns[:editor_mode] == :beta and
          socket.assigns[:editor_doc] != nil ->
        document_op(socket, op)

      true ->
        paper_pane_op(socket, op)
    end
  end

  # Session-handoff (final review, F4): the paper PANE is now opened by every
  # blocks-doc type, not just "paper" (`PaneBuilder` keys on
  # `Content.blocks_type?/1`), but every write below is hardcoded to the
  # PAPER-only op path (`Content.apply_paper_block_op/4` /
  # `apply_paper_block_ops/4`, and `sync_paper_edit_doc/1`'s
  # `Content.get_paper/2`). Pointing those at a session either fails opaquely
  # ("Edit failed") or — worse — resolves a SAME-SLUG paper and edits the wrong
  # document.
  #
  # v1 ruling: a session pane is READ-ONLY in Studio. Guard at the two pane op
  # entry points (the only writers), refuse with an honest notice, and leave
  # the paper path byte-identical below. Sessions are edited through
  # `bp session publish` (the ingest API), which is the only writer that
  # understands a session's events trail + metadata contract.
  @read_only_pane_notice "Sessions are read-only in Studio (v1) — edit via bp session publish"

  # True when the open pane is a blocks-doc that is NOT a paper (today: a
  # session). `editor_type` is assigned by `Shared.rebuild_panes/1` from the
  # PaneBuilder editor map's `:type`, so it is the pane's real doc type.
  defp read_only_pane?(socket) do
    type = socket.assigns[:editor_type]
    Content.blocks_type?(type) and type != Content.paper_type()
  end

  defp refuse_read_only_pane(socket) do
    socket
    |> put_flash(:error, @read_only_pane_notice)
    |> assign(save_status: "Read-only")
    |> assign(last_paper_save_ok?: false)
  end

  # pds-w42 — THE PRINCIPAL GATE, AT THE CHOKEPOINT.
  #
  # The paper editor's composite field blocks (`composite` / `arrayOf` /
  # `codelist` / `localizedText`) render as a nested `PaperFieldBlock`
  # LiveComponent, and that component does NOT write: it does
  # `send(self(), {:paper_op, op})`, which lands in `StudioLive`'s
  # `handle_info({:paper_op, …})` and arrives HERE. `Caps.attach/1`'s
  # `:studio_caps_gate` is an `attach_hook(_, :handle_event, _)`, and no
  # `handle_event` hook — parent socket or component socket — can see a
  # `handle_info`. So a write-denied principal reached persisted state through
  # this door while the SAME intent sent as the `paper-op` EVENT was halted by
  # the socket gate. A capability PROP on the component (the wave-41 SheetGrid
  # remedy) would be inert here for the same reason: the component is not the
  # writer.
  #
  # ONE RULE, NOT A FORK: the predicate is `Caps.write_capable?/2` — the same
  # single copy the socket-level gate uses — fed FRESH caps (`Caps.derive/1`
  # reloads grants, so mid-session expiry denies immediately). The flash is the
  # gate's own wording so both seams speak one vocabulary.
  #
  # SCOPE, HONESTLY: this denies any principal `Caps` denies write — a
  # read-only api_token or read-only member. It is silent on a principal-LESS
  # socket, because `write_capable?/2` returns TRUE there BY DESIGN (the
  # intentionally-open public-demo posture). Nobody may read this as
  # "anonymous is now denied".
  # pds-w42-bl-handle-info-write-seam-audit — PUBLIC, because the paper ops are
  # not the only hook-invisible write door. The `handle_info` sweep found a
  # second one: `{:autosave_form, form}` (removed since) → `Shared.do_autosave/2` →
  # `Content.upsert_draft`, reaching persisted state with no principal
  # check of its own. That seam calls THESE two functions rather than
  # re-deriving the rule, so the two doors cannot drift into two answers to
  # "may this principal write" — the acceptance criterion is explicitly "no
  # forked predicate".
  @write_denied_notice "You don't have access to do that."

  @doc """
  Is this socket's principal denied `:write`? The negation of
  `Caps.write_capable?/2` — THE single copy of the `:write` tier — fed FRESH
  caps, also enforcing scope changes and LiveAuth's tasks-token refusal.

  Shared by every hook-invisible write seam (`paper_pane_op/2`, `paper_ops/2`,
  the block-op branch, and `Shared.do_autosave/2`). Do not re-derive it.
  """
  def write_denied?(socket) do
    TasksScope.scoped?(socket.assigns[:api_token]) or LeaveScope.moved?(socket.assigns) or
      not Caps.write_capable?(socket.assigns, Caps.derive(socket))
  end

  @doc """
  The refusal a write-denied seam returns: the deny-gate's own flash wording,
  plus a `save_status` that says "Read-only" instead of lying about a save.
  """
  def refuse_write_denied(socket) do
    socket
    |> put_flash(:error, @write_denied_notice)
    |> assign(save_status: "Read-only")
    |> assign(last_paper_save_ok?: false)
  end

  # pds-w44 (PDS-D644) — THE GRANT'S OWN NARROWING, TRAVELLED INTO THE DOOR.
  #
  # `write_denied?/1` above answers "may this PRINCIPAL write at all". It has no
  # TARGET, and it cannot get one: `Caps.write_capable?/2` takes an assigns map
  # plus a caps map, and it is the SheetGrid component prop's predicate too
  # (components.ex `read_only=`) — widening it would move a second surface and
  # still have no doc to reason about.
  #
  # But a GRANT is scoped down to a single `type`/`doc_id`, and for a
  # grant-graded socket that per-TARGET containment is the whole authorization.
  # `LiveScope.attach_write_gate/2` arms it as `attach_hook(_, :handle_event, _)`
  # (live_scope.ex) — and this door is a `handle_INFO`: `PaperFieldBlock.persist/2`
  # does `send(self(), {:paper_op, op})`, so no `handle_event` hook, parent or
  # component, ever observes it. Reproduced by run on origin/main: a signed-in
  # non-member holding a write grant naming ONE doc, mounting a DIFFERENT doc on
  # the same desk (read reach from a second, read-only grant), wrote it —
  # `%{"amount" => "ESCALATED"}` landed in the store. `Caps.derive/1` reports
  # `write: true` there quite correctly, because `Access.admits_desk?/3`
  # auto-satisfies the grant's OWN type/doc_id at desk granularity.
  #
  # So the door asks the SECOND question the socket gate would have asked: does
  # some ACTIVE grant admit `:write` at the scope of the doc ACTUALLY BEING
  # WRITTEN? The predicate is `Access.validate/3` — the same containment ladder
  # `attach_write_gate/2`'s `write_target_permitted?/4` uses, no parallel copy.
  #
  # NOT `Access.admits_desk?/3`: that helper OVERWRITES the requested scope's
  # `:type`/`:doc_id` with the grant's own before validating (its documented job
  # — a desk cannot name a type or a doc), which is exactly the mechanism that
  # lets a doc-scoped grant self-satisfy against any desk. Here the target's
  # real type + doc_id must survive into the check.
  #
  # ARMED ONLY FOR GRANT-DERIVED WRITE. A membership-derived socket carries no
  # `caller_context` and no `write_gate?`, so `grant_graded?/1` is false and this
  # arm returns `false` without loading anything — the member path is
  # byte-identical (no extra query, no new denial). Grants are loaded FRESH per
  # op, mirroring `Caps.derive/1`'s own unconditional reload, so a grant that
  # expired mid-session stops admitting immediately.
  #
  # FAIL-CLOSED on an unresolvable target (no workspace / project / dataset / no
  # loaded doc), matching `LiveScope.write_target/3`'s `:error -> halt`.
  @outside_grant_notice "That action is outside your access grant's scope"

  @doc """
  Is this socket's write of `type`/`doc_id` outside every ACTIVE grant it holds?

  The TARGET-aware companion to `write_denied?/1`, and the second question every
  hook-invisible write seam must ask. PUBLIC for the same reason `write_denied?/1`
  is: `Shared.do_autosave/2` — reached from a `handle_info` (a tree codelist
  pick), a third hook-invisible door — must ask it too, and must ask THIS copy. Do not
  re-derive it; a fork here is a fork in the authorization answer.

  Inert (`false`, no query) unless the socket is grant-graded; fail-closed on an
  unresolvable target for a socket that IS grant-graded.

  THE LADDER ITSELF LIVES IN `Caps.grant_target_denied?/4` — one owner, shared
  with the SheetGrid route (`Shared.sheet_grant_target_denied?/1`), which used
  to restate it. What stays HERE is the PAPER surface's one deliberate
  difference: the grant list is RELOADED FRESH per op, because this runs in
  `handle_info` where a revocation must stop admitting immediately. The owner
  takes that list as an argument and never chooses a load strategy.
  """
  def grant_target_denied?(socket, type, doc_id) do
    Caps.grant_target_denied?(socket.assigns, active_grants(socket), type, doc_id)
  end

  # The doc's `type` / `doc_id`, read TOTALLY: a pane doc is a `%Content.Document{}`
  # in the live path but a bare map in the unit fixtures, so `doc.type` would
  # raise a KeyError on a shape that has always been legal here. A missing key
  # yields nil, which `Caps.grant_target_denied?/4` treats as an unresolvable
  # target (fail-closed for a grant-graded socket, inert for every other one).
  defp doc_field(doc, key) when is_map(doc), do: Map.get(doc, key)
  defp doc_field(_doc, _key), do: nil

  # Grants bind to a grantee USER; only a `current_user` can hold any. Fresh,
  # active-filtered load — the same call `Caps.derive/1` makes for expiry truth.
  defp active_grants(socket) do
    case socket.assigns[:current_user] do
      %{id: uid} when is_binary(uid) -> Access.list_active_grants_for_grantee(uid)
      _ -> []
    end
  end

  @doc """
  The refusal a grant-graded seam returns when the TARGET is outside its grant:
  the containment flash plus the same honest `save_status` the write-denied
  refusal uses. Shared, so every door speaks one vocabulary.
  """
  def refuse_outside_grant(socket) do
    socket
    |> put_flash(:error, @outside_grant_notice)
    |> assign(save_status: "Read-only")
    |> assign(last_paper_save_ok?: false)
  end

  @doc false
  def paper_pane_op(socket, op) do
    if is_binary(op["request_id"]) do
      paper_pane_op_once(socket, op)
    else
      paper_pane_unidentified_op(socket, op)
    end
  end

  defp paper_pane_op_once(socket, op) do
    request_id = op["request_id"]
    form_source = Map.get(op, @server_form_source)
    op = stable_request_op(op, request_id)

    case paper_ops(
           socket,
           [Map.drop(op, ["if_rev", "request_id", @server_form_source])],
           request_id,
           op["if_rev"],
           {:ok, nil},
           form_source
         ) do
      {:ok, socket, receipt, outcome} ->
        result = %{
          saved: true,
          changed: receipt_changed?(receipt),
          request_id: request_id,
          replayed: outcome == :replayed,
          rev: receipt.rev,
          history_step: receipt_history_step(receipt, request_id)
        }

        assign(socket,
          last_paper_save_result:
            table_confirmation(
              result,
              op,
              (doc_field(socket.assigns[:paper_doc], :content) || %{})["blocks"],
              socket.assigns[:paper_rev]
            )
        )

      {:error, socket} ->
        socket
    end
  end

  defp paper_write_opts(socket) do
    BpmlView.editor_opts(Shared.hook_opts(socket), socket.assigns[:paper_editor_view])
  end

  # All paper operations must build their visibility proof from the same
  # refreshed socket that passed the write gate, even without a request id.
  defp refresh_paper_writer(socket) do
    {socket, revoked?} = refresh_replay_token(socket)

    missing? =
      socket.assigns[:api_token_credential_present?] == true and
        is_nil(socket.assigns[:api_token]) and is_nil(socket.assigns[:current_user])

    {socket, missing? or revoked? or write_denied?(socket)}
  end

  defp paper_pane_unidentified_op(socket, op) do
    {socket, denied?} = refresh_paper_writer(socket)
    paper = socket.assigns[:paper_doc]
    slug = paper && paper.doc_id
    dataset = socket.assigns.dataset

    cond do
      # pds-w42 — FIRST, because a denied principal must not learn anything
      # from the pane's own vetoes. See write_denied?/1.
      denied? ->
        refuse_write_denied(socket)

      # pds-w44 — SECOND: capable, but is THIS doc inside the grant? See
      # grant_target_denied?/3. Silent for membership-derived write.
      grant_target_denied?(socket, doc_field(paper, :type), slug) ->
        refuse_outside_grant(socket)

      read_only_pane?(socket) ->
        refuse_read_only_pane(socket)

      is_nil(slug) ->
        failed_result(socket, op)

      paper_revision(op["if_rev"]) == :error ->
        failed_result(socket, op)

      true ->
        {:ok, if_rev} = paper_revision(op["if_rev"])

        slug
        |> Content.apply_paper_block_op(
          Map.drop(op, ["if_rev", "request_id", @server_minted_block]),
          dataset,
          paper_write_opts(socket) ++ [if_rev: if_rev]
        )
        # Owner ruling #21: a private field bound into the body is refused with
        # the same banner as a lifecycle halt.
        |> BoundFieldGuard.as_halt()
        |> case do
          {:ok, result} ->
            socket
            |> resync_pane_after_op()
            |> assign(save_status: "Auto-saved")
            |> assign(last_paper_save_ok?: true)
            |> assign(
              last_paper_save_result: %{
                saved: true,
                request_id: op["request_id"],
                rev: result.rev
              }
            )
            # A prior halt cleared: the next accepted edit dismisses the banner.
            |> assign(paper_halt: nil)

          # A constraint veto (pdd-t20) carries a human-readable reason —
          # surface it so a calmly-rejected edit explains itself.
          {:error, {:constraint, message, _op}} ->
            socket
            |> put_flash(:error, constraint_flash(message))
            |> assign(save_status: "Save failed")
            |> assign(last_paper_save_ok?: false)

          # A lifecycle-hook HALT (server-owned quality gate — the hollow-doc
          # gate from sibling p-hollow-gate-server lands here) carries a
          # human-readable reason. MIRROR the server truth: raise the banner
          # with the reason verbatim, never invent copy here (D5/D6).
          {:error, {:halted, reason}} ->
            put_paper_halt(socket, reason)

          {:error, :precondition_failed} ->
            socket = socket |> sync_paper_edit_doc() |> push_canvas_echo(op["request_id"])

            socket
            |> assign(save_status: "Save failed")
            |> assign(last_paper_save_ok?: false)
            |> assign(
              last_paper_save_result: %{
                saved: false,
                request_id: op["request_id"],
                conflict: true,
                current_rev: socket.assigns[:paper_rev]
              }
            )

          {:error, {:read_only_fields, [_ | _] = fields}} ->
            socket
            |> LockedFields.refuse(fields)
            |> assign(last_paper_save_result: %{saved: false, request_id: op["request_id"]})

          {:error, reason} ->
            socket
            |> failed_result(op)
            |> RefusedOps.refuse(gettext("Edit failed"), reason)
        end
    end
  end

  @doc false
  # Phase-4 S2: fold an ORDERED ARRAY of ops (one bp-canvas-ops batch from a
  # <bp-paper-canvas> run) through the PAPER-PANE persist + sync path —
  # specifically paper_pane_op/2's (NOT the full paper_op/2, which also has a
  # document_op branch for the Beta per-document editor). That is safe because
  # the canvas is gated to the paper pane only (paper_block_editor canvas_eligible
  # — see components/paper_editor.ex), so a batch never originates in the
  # document editor. Only the batch primitive differs from the per-block path:
  # apply_paper_block_ops/4 vs apply_paper_block_op/3 (both atomic, both folding
  # via Patch.apply_patch). No new model / schema / storage. Guards a non-list or
  # empty batch — and a nil paper_doc — as a no-op so a stray event never writes.
  # Mirrors paper_pane_op/2's load (current paper_doc slug), apply (atomic fold),
  # persist (one Repo.update), and re-sync (sync_paper_edit_doc → View re-streams).
  def paper_ops(socket, ops) do
    case paper_ops(socket, ops, nil, nil) do
      {:ok, socket, _receipt, _outcome} -> socket
      {:error, socket} -> socket
    end
  end

  @doc false
  def paper_ops(socket, ops, request_id), do: paper_ops(socket, ops, request_id, nil)

  def paper_ops(socket, ops, request_id, supplied_rev),
    do: paper_ops(socket, ops, request_id, supplied_rev, {:ok, nil})

  def paper_ops(socket, ops, request_id, supplied_rev, context_result) do
    paper_ops(socket, ops, request_id, supplied_rev, context_result, nil)
  end

  defp paper_ops(socket, ops, request_id, supplied_rev, context_result, form_source) do
    socket = failed_result(socket, %{"request_id" => request_id})
    {socket, denied?} = refresh_paper_writer(socket)
    paper = socket.assigns[:paper_doc]
    slug = paper && paper.doc_id
    dataset = socket.assigns.dataset

    cond do
      denied? ->
        {:error, refuse_write_denied(socket)}

      grant_target_denied?(socket, doc_field(paper, :type), slug) ->
        {:error, refuse_outside_grant(socket)}

      read_only_pane?(socket) ->
        {:error, refuse_read_only_pane(socket)}

      not (is_binary(slug) and is_list(ops) and ops != []) ->
        {:error, assign(socket, save_status: "Save failed", last_paper_save_ok?: false)}

      paper_revision(supplied_rev) == :error ->
        {:error, failed_result(socket, %{"request_id" => request_id})}

      not match?({:ok, _context}, context_result) ->
        {:error, failed_result(socket, %{"request_id" => request_id})}

      true ->
        {:ok, if_rev} = paper_revision(supplied_rev)
        {:ok, context} = context_result

        opts =
          paper_write_opts(socket) ++
            [if_rev: if_rev] ++
            if(context, do: [canvas_run_context: context], else: []) ++
            if(is_binary(request_id), do: [contextual_history: true], else: [])

        result =
          if is_map(form_source) and PaperCanvasLease.pending?(socket) do
            {:error, :idempotency_replay_required}
          else
            apply_paper_ops_once(
              socket,
              slug,
              ops,
              form_source,
              dataset,
              request_id,
              opts
            )
          end

        case BoundFieldGuard.as_halt(result) do
          {:ok, receipt, outcome} ->
            socket =
              socket
              |> sync_paper_edit_doc()
              |> retain_canvas_insertions(
                slug,
                doc_field(paper, :content),
                context,
                ops,
                outcome
              )
              |> push_canvas_echo(request_id)
              |> push_task_previews()
              |> push_block_renders()
              |> assign(save_status: "Auto-saved")
              |> assign(last_paper_save_ok?: true)
              |> assign(paper_halt: nil)

            {:ok, socket, receipt, outcome}

          {:error, {:source_validation, _reason}} ->
            {:error, form_validation_failed(socket, request_id)}

          {:error, :precondition_failed} ->
            socket =
              socket
              |> sync_paper_edit_doc()
              |> push_canvas_echo(request_id)
              |> push_task_previews()
              |> push_block_renders()

            {:error,
             socket
             |> assign(save_status: "Save failed", last_paper_save_ok?: false)
             |> assign(
               last_paper_save_result: %{
                 saved: false,
                 request_id: request_id,
                 conflict: true,
                 current_rev: socket.assigns[:paper_rev]
               }
             )}

          {:error, {:constraint, message, _op} = reason} ->
            {:error, RefusedOps.refuse(socket, constraint_flash(message), reason)}

          {:error, {:halted, reason}} ->
            socket = socket |> sync_paper_edit_doc() |> put_paper_halt(reason)

            {:error,
             assign(socket, last_paper_save_result: halted_result(socket, request_id, reason))}

          {:error, {:read_only_fields, [_ | _] = fields}} ->
            {:error, LockedFields.refuse(socket, fields)}

          {:error, reason} ->
            {:error, RefusedOps.refuse(socket, gettext("Edit failed"), reason)}
        end
    end
  end

  defp apply_paper_ops_once(socket, slug, ops, form_source, dataset, request_id, opts) do
    if is_map(form_source) do
      resolver = fn blocks ->
        with {:ok, op} <- Blocks.resolve_block_form(blocks, form_source), do: {:ok, [op]}
      end

      Content.apply_paper_block_form_once(
        slug,
        "block_form:v1",
        form_source,
        dataset,
        request_id,
        replay_principal_key(socket),
        resolver,
        opts
      )
    else
      Content.apply_paper_block_ops_once(
        slug,
        ops,
        dataset,
        request_id,
        replay_principal_key(socket),
        opts
      )
    end
  end

  # ── Paper masters, editor half (task-3b6e562e916c8ce4) ─────────────────────
  #
  # Save-as-master and insert-master ride the paper socket, not an HTTP route.
  # Both answer the SAME principal ladder `paper_ops/6` walks before it writes
  # (`master_write_refusal/1`); the insert then goes THROUGH `paper_ops/5`
  # itself, so the op meets every guard, the request-identified replay store,
  # the echo and the canvas lease exactly like a canvas batch. The master is
  # resolved inside the open paper's own workspace, project and dataset —
  # never wider.
  #
  # Masters are a Bulldocs capability, reached ONLY through
  # `PaperMastersSeam.impl/1` (plugin registry + enablement). With the plugin
  # off, `impl` is nil: no picker, no Save action, and both events answer
  # `rejected: "masters_unavailable"`.

  @doc """
  The implementation module for the open paper, or nil when masters are
  unavailable (plugin off / disabled for the workspace).
  """
  def paper_masters_impl(paper) do
    if match?(%Content.Document{}, paper), do: PaperMastersSeam.impl(paper.workspace_id)
  end

  @doc """
  The masters the open paper's picker lists, or `nil` when this socket may not
  write the paper or masters are unavailable (no Save action, no picker).
  Masters in the paper's own scope only (`list_for_paper/1`).
  """
  def paper_masters(socket, paper) do
    with true <- match?(%Content.Document{}, paper) and canvas_resume_authorized?(socket, paper),
         impl when not is_nil(impl) <- paper_masters_impl(paper) do
      paper
      |> impl.list_for_paper()
      |> Enum.map(fn master ->
        %{
          "id" => impl.master_id(master),
          "title" => master.title || get_in(master.content || %{}, ["block_type"]),
          "tier" => get_in(master.content || %{}, ["tier"]),
          "block_type" => get_in(master.content || %{}, ["block_type"])
        }
      end)
    else
      _ -> nil
    end
  end

  @doc """
  Save block `block_id` of the open paper as a master. Returns
  `{:ok, socket, %{id: id, title: title}}` or `{:error, socket, reason}`.
  """
  def paper_save_master(socket, block_id, title) when is_binary(block_id) do
    paper = socket.assigns[:paper_doc]

    with :ok <- master_write_refusal(socket),
         impl when not is_nil(impl) <- paper_masters_impl(paper) do
      opts =
        ScopeHelpers.scope_opts(socket) ++
          [authorize: &(not grant_target_denied?(socket, &1, &2))] ++
          if(is_binary(title) and String.trim(title) != "", do: [title: title], else: [])

      case impl.save_master(paper.doc_id, block_id, socket.assigns.dataset, opts) do
        {:ok, master} ->
          socket =
            socket
            |> assign(paper_masters: paper_masters(socket, paper))
            |> put_flash(:info, gettext("Saved as master: %{title}", title: master.title))

          {:ok, socket, %{id: impl.master_id(master), title: master.title}}

        {:error, reason} ->
          {:error, put_flash(socket, :error, master_refusal_flash(reason)), reason}
      end
    else
      {:refused, socket} -> {:error, socket, :write_denied}
      nil -> {:error, socket, :masters_unavailable}
    end
  end

  @doc """
  Insert a DETACHED copy of master `master_id` after `after_id` (or at the end) via `paper_ops/5`;
  a refusal is `{:error, socket}`, `last_paper_save_result.rejected` naming the reason.
  """
  def paper_insert_master(
        socket,
        master_id,
        after_id,
        request_id,
        supplied_rev,
        mode \\ :detached
      )
      when is_binary(master_id) do
    paper = socket.assigns[:paper_doc]

    with :ok <- master_write_refusal(socket),
         impl when not is_nil(impl) <- paper_masters_impl(paper),
         {:ok, op} <- master_insert_op(impl, mode, paper, master_id, after_id, request_id) do
      paper_ops(socket, [op], request_id, supplied_rev)
    else
      {:refused, socket} ->
        {:error, socket}

      nil ->
        {:error, master_insert_refused(socket, request_id, :masters_unavailable)}

      {:error, reason} when reason in [:master_not_found, :master_unpublished] ->
        {:error, master_insert_refused(socket, request_id, reason, linked_flash(:insert, reason))}
    end
  end

  # Detached (a copy of the PUBLISHED master, 0010 §5b) or LINKED (a `master-ref`).
  defp master_insert_op(impl, :linked, paper, master_id, after_id, request_id),
    do: impl.linked_insert_op(paper, master_id, after_id, request_id)

  defp master_insert_op(impl, _detached, paper, master_id, after_id, request_id),
    do: impl.insert_op(paper, master_id, after_id, request_id)

  @doc """
  DETACH linked instance `block_id` (task-59f078a2fd248698): replace the
  `master-ref` block with a detached copy of the PUBLISHED content the public
  reader shows for it (0010 §5b, task-01c812041613a8d3), through
  `paper_ops/5` — the same guard ladder, request-identified replay and echo as
  every paper op. Same return shape as `paper_insert_master/6`; a block that is
  not a linked instance, or whose master is unavailable or has nothing
  published to copy, is refused with `last_paper_save_result.rejected` set to
  the reason.
  """
  def paper_detach_master(socket, block_id, request_id, supplied_rev)
      when is_binary(block_id) do
    linked_op(socket, :detach, request_id, supplied_rev, fn impl, paper ->
      impl.detach_op(paper, block_id, request_id)
    end)
  end

  @doc """
  PIN (`pin? = true`) linked instance `block_id` to the master's latest
  PUBLISHED revision (a master with none is refused, `master_unpublished`),
  or UNPIN it back to following latest — one `patch-block` op
  through `paper_ops/5`. Same return shape as `paper_detach_master/4`.
  """
  def paper_pin_master(socket, block_id, pin?, request_id, supplied_rev)
      when is_binary(block_id) and is_boolean(pin?) do
    linked_op(socket, :pin, request_id, supplied_rev, fn impl, paper ->
      impl.pin_op(paper, block_id, pin?)
    end)
  end

  defp linked_op(socket, action, request_id, supplied_rev, build) do
    paper = socket.assigns[:paper_doc]

    with :ok <- master_write_refusal(socket),
         impl when not is_nil(impl) <- paper_masters_impl(paper),
         {:ok, op} <- build.(impl, paper) do
      paper_ops(socket, [op], request_id, supplied_rev)
    else
      {:refused, socket} ->
        {:error, socket}

      nil ->
        {:error, master_insert_refused(socket, request_id, :masters_unavailable)}

      {:error, reason}
      when reason in [:master_not_found, :master_unpublished, :not_linked, :block_not_found] ->
        {:error, master_insert_refused(socket, request_id, reason, linked_flash(action, reason))}
    end
  end

  defp linked_flash(:detach, :master_unpublished),
    do:
      "Publish the master before detaching: a detached copy takes the published version readers see, and there is none."

  defp linked_flash(:insert, :master_unpublished),
    do: "Publish the master before inserting a copy: a copy takes its published version."

  defp linked_flash(_action, _reason), do: nil

  defp master_insert_refused(socket, request_id, reason, flash \\ nil) do
    socket
    |> put_flash(:error, flash || master_refusal_flash(reason))
    |> assign(save_status: "Save failed", last_paper_save_ok?: false)
    |> assign(
      last_paper_save_result: %{
        saved: false,
        request_id: request_id,
        rejected: Atom.to_string(reason)
      }
    )
  end

  # The principal ladder `paper_ops/6` applies before any write, for the two
  # master seams (a save writes a new document, not a paper op, so it cannot
  # borrow `paper_ops/6` itself). Same predicates, same refusals.
  defp master_write_refusal(socket) do
    {socket, revoked_token?} = refresh_replay_token(socket)
    paper = socket.assigns[:paper_doc]

    invalid_credential? =
      socket.assigns[:api_token_credential_present?] == true and
        is_nil(socket.assigns[:api_token]) and is_nil(socket.assigns[:current_user])

    cond do
      invalid_credential? ->
        {:refused, refuse_write_denied(socket)}

      revoked_token? and is_nil(socket.assigns[:current_user]) ->
        {:refused, refuse_write_denied(socket)}

      write_denied?(socket) ->
        {:refused, refuse_write_denied(socket)}

      doc_field(paper, :type) != Content.paper_type() ->
        {:refused, refuse_read_only_pane(socket)}

      grant_target_denied?(socket, doc_field(paper, :type), doc_field(paper, :doc_id)) ->
        {:refused, refuse_outside_grant(socket)}

      read_only_pane?(socket) ->
        {:refused, refuse_read_only_pane(socket)}

      true ->
        :ok
    end
  end

  defp master_refusal_flash(:master_not_found), do: "That master is not available in this paper."
  defp master_refusal_flash(:masters_unavailable), do: "Masters are not available here."
  defp master_refusal_flash(:outside_grant), do: "Your grant does not cover a new master here."

  defp master_refusal_flash(:master_unpublished),
    do:
      "Publish the master before pinning: a pin freezes the master's published version, and this master has none."

  defp master_refusal_flash(:block_not_found), do: "That block no longer exists."
  defp master_refusal_flash(:not_linked), do: "That block is not a linked master instance."
  defp master_refusal_flash(:not_masterable), do: "This block can't be saved as a master."
  defp master_refusal_flash(:locked_block), do: "Template blocks can't be saved as a master."

  defp master_refusal_flash(:bound_field),
    do: "A block bound to a field can't be saved as a master."

  defp master_refusal_flash(_), do: "Saving the master failed."

  @doc false
  def paper_history_step(socket, params) do
    request_id = params["request_id"]
    socket = failed_result(socket, %{"request_id" => request_id})
    {socket, denied?} = refresh_paper_writer(socket)
    paper = socket.assigns[:paper_doc]
    slug = paper && doc_field(paper, :doc_id)
    dataset = socket.assigns.dataset

    cond do
      denied? ->
        {:error,
         socket
         |> refuse_write_denied()
         |> history_step_refused(request_id, "history_unavailable")}

      grant_target_denied?(socket, doc_field(paper, :type), slug) ->
        {:error,
         socket
         |> refuse_outside_grant()
         |> history_step_refused(request_id, "history_unavailable")}

      read_only_pane?(socket) ->
        {:error,
         socket
         |> refuse_read_only_pane()
         |> history_step_refused(request_id, "history_unavailable")}

      socket.assigns[:editor_view] != :paper ->
        {:error, history_step_refused(socket, request_id, "invalid_history_request")}

      not is_binary(slug) or paper_revision(params["if_rev"]) == :error ->
        {:error, history_step_refused(socket, request_id, "invalid_history_request")}

      true ->
        {:ok, if_rev} = paper_revision(params["if_rev"])

        case Content.apply_paper_contextual_history_once(
               slug,
               params["history_ref"],
               params["action"],
               dataset,
               request_id,
               replay_principal_key(socket),
               # The receipt guards the restored field across unrelated edits.
               Shared.hook_opts(socket) ++ [if_rev: if_rev, bpml_view: :history]
             ) do
          {:ok, receipt, outcome} ->
            socket =
              socket
              |> reconcile_history_step(request_id, outcome)
              |> assign(save_status: "Auto-saved")
              |> assign(last_paper_save_ok?: true)
              |> clear_history_halt(outcome)

            {:ok, socket, receipt, outcome}

          {:error, reason}
          when reason in [
                 :precondition_failed,
                 :history_conflict,
                 :block_not_found,
                 :duplicate_id
               ] ->
            current_rev = current_history_rev(socket, slug, dataset)

            {:error,
             socket
             |> assign(save_status: "Save failed", last_paper_save_ok?: false)
             |> assign(
               last_paper_save_result: %{
                 saved: false,
                 request_id: request_id,
                 rejected: "history_conflict",
                 conflict: true,
                 current_rev: current_rev
               }
             )}

          {:error, {:read_only_fields, [_ | _] = fields}} ->
            socket = history_step_failed(socket, request_id, :read_only_fields)
            {:error, put_flash(socket, :error, LockedFields.message(socket, fields))}

          {:error, reason} ->
            {:error, history_step_failed(socket, request_id, reason)}
        end
    end
  end

  defp reconcile_history_step(socket, request_id, :applied) do
    socket
    |> sync_paper_edit_doc()
    |> push_canvas_echo(request_id)
    |> push_task_previews()
    |> push_block_renders()
  end

  # The original applied request already performed every source and host
  # effect. An exact replay returns only its stored acknowledgement.
  defp reconcile_history_step(socket, _request_id, :replayed), do: socket

  defp clear_history_halt(socket, :applied), do: assign(socket, paper_halt: nil)
  defp clear_history_halt(socket, :replayed), do: socket

  defp history_step_failed(socket, request_id, reason) do
    result = %{saved: false, request_id: request_id, rejected: history_step_rejection(reason)}
    reason = if RefusedOps.missing_view?(reason, socket.assigns[:paper_doc]), do: reason

    socket
    |> assign(last_paper_save_result: result)
    |> RefusedOps.refuse(gettext("History step failed"), reason)
  end

  defp history_step_refused(socket, request_id, rejected) do
    assign(socket,
      last_paper_save_result: %{
        saved: false,
        request_id: request_id,
        rejected: rejected
      }
    )
  end

  defp history_step_rejection(:history_ref_consumed), do: "history_ref_consumed"
  defp history_step_rejection(:idempotency_receipt_expired), do: "history_expired"

  defp history_step_rejection(reason)
       when reason in [
              :idempotency_receipt_missing,
              :idempotency_receipt_pending,
              :idempotency_receipt_wrong_scope,
              :idempotency_receipt_malformed,
              :idempotency_receipt_invalid,
              :invalid_history
            ],
       do: "history_unavailable"

  defp history_step_rejection(reason)
       when reason in [:block_not_found, :duplicate_id],
       do: "history_conflict"

  defp history_step_rejection(reason)
       when reason in [
              :invalid_history_action,
              :history_action_mismatch,
              :invalid_paper_contextual_history_request,
              :invalid_request_id,
              :invalid_canvas_run_context,
              :idempotency_payload_mismatch
            ],
       do: "invalid_history_request"

  defp history_step_rejection(_reason), do: "history_step_failed"

  defp current_history_rev(socket, slug, dataset) do
    case Content.get_paper(slug, dataset, ScopeHelpers.scope_opts(socket)) do
      %{content: content} when is_map(content) -> Map.get(content, "rev") || 0
      _missing -> socket.assigns[:paper_rev]
    end
  end

  @doc false
  def receipt_changed?(receipt), do: Map.get(receipt, :op_count, 0) > 0

  @doc false
  def receipt_history_step(receipt, request_id) when is_binary(request_id) do
    case Map.get(receipt, :contextual_history) do
      %{"action" => action} when action in ["undo", "redo"] ->
        %{version: 1, ref: request_id, action: action}

      _unsupported ->
        nil
    end
  end

  def receipt_history_step(_receipt, _request_id), do: nil

  defp refresh_replay_token(socket) do
    current_user = socket.assigns[:current_user]

    case socket.assigns[:api_token] do
      %{id: _} ->
        case socket.assigns[:api_token_raw] do
          raw when is_binary(raw) and raw != "" ->
            case Barkpark.Auth.verify_token(raw) do
              {:ok, token} ->
                {assign(socket, api_token: token), false}

              _ when is_nil(current_user) ->
                # Preserve the stale struct as identity-only evidence that this
                # was an authenticated token socket. The revoked flag prevents
                # Caps from treating it as public-demo, including on every
                # subsequent retry returned from this handler.
                {socket, true}

              _ ->
                {assign(socket, api_token: nil), false}
            end

          _ when is_nil(current_user) ->
            {socket, true}

          _ ->
            {assign(socket, api_token: nil), false}
        end

      nil ->
        {socket, false}

      _ when is_nil(current_user) ->
        {socket, true}

      _ ->
        {assign(socket, api_token: nil), false}
    end
  end

  defp replay_principal_key(%{assigns: %{current_user: %{id: id}}}) when is_binary(id),
    do: "user:" <> id

  defp replay_principal_key(%{assigns: %{api_token: %{id: id}}}) when is_binary(id),
    do: "token:" <> id

  defp replay_principal_key(%{assigns: %{api_token_credential_present?: true}}), do: nil
  defp replay_principal_key(_socket), do: "public-demo"

  # ── spd-bl-publish-affordance-triple — the hand path's missing affordances ──
  #
  # Three writers, one guard ladder. The sidebar's description input, its
  # label-add form and the pane header's Publish control all funnel through
  # `paper_meta_write/2` below, which mounts the SAME three refusals — in the
  # SAME order — as `paper_pane_op/2` and `paper_ops/2`: principal first
  # (write_denied?), then grant containment, then the read-only pane. A sidebar
  # affordance must never write where a canvas op could not.
  #
  # DRAFT-ONLY BY CONSTRUCTION. Every one of these affordances exists to move a
  # hand-created draft toward (and through) the publish wall, and only a
  # genuine `drafts.<slug>` row can take these writes: `Writer.upsert_document`
  # forces `doc_id = DraftId.draft_id(raw_id)`, so pointing it at an in-place-
  # published paper would silently mint a drafts twin beside the published row
  # instead of editing it. The components render the controls only for
  # `status == "draft"`; the guard here is the server-side floor for a forged
  # event.

  @doc false
  def paper_meta_write(socket, fun) do
    {socket, denied?} = refresh_paper_writer(socket)
    paper = socket.assigns[:paper_doc]
    slug = paper && paper.doc_id

    cond do
      denied? ->
        refuse_write_denied(socket)

      grant_target_denied?(socket, doc_field(paper, :type), slug) ->
        refuse_outside_grant(socket)

      read_only_pane?(socket) ->
        refuse_read_only_pane(socket)

      is_nil(slug) ->
        socket

      doc_field(paper, :status) != "draft" ->
        socket

      true ->
        fun.(socket, StoredRow.of(socket, paper))
    end
  end

  @doc false
  # Persist the sidebar's description field into `content["description"]` — the
  # first metadata the publish wall demands (LabelSpine fires on it before
  # anything else, and NO amount of body authoring moves it). Rev-fenced so a
  # concurrent canvas save is surfaced, never silently clobbered.
  def sidebar_description_change(socket, value) when is_binary(value) do
    paper_meta_write(socket, fn socket, paper ->
      persist_paper_meta(socket, paper, %{"description" => value})
    end)
  end

  @doc false
  # Append ONE complete weighted-tag entry — tag, strength 1..100, rationale —
  # to `content["tags"]`. The three field floors mirror the publish wall's own
  # entry rules (LabelSpine.check_entry) so a refused add says NOW, in the same
  # plain words, what publish would have said later; the wall itself stays the
  # sole authority (count, distinct strengths, duplicates, registry) and is
  # untouched per charter D229/D230.
  def sidebar_label_add(socket, params) when is_map(params) do
    paper_meta_write(socket, fn socket, paper ->
      tag = String.trim(to_string(params["tag"] || ""))
      rationale = String.trim(to_string(params["rationale"] || ""))

      strength =
        case Integer.parse(to_string(params["strength"] || "")) do
          {n, ""} -> n
          _ -> nil
        end

      cond do
        tag == "" ->
          put_flash(socket, :error, gettext("A label needs a tag name."))

        not (is_integer(strength) and strength in 1..100) ->
          put_flash(
            socket,
            :error,
            gettext("A label's strength must be a whole number from 1 to 100.")
          )

        String.length(rationale) < 20 ->
          put_flash(
            socket,
            :error,
            gettext(
              "A label needs a rationale of at least 20 characters — say why this tag fits."
            )
          )

        true ->
          content = doc_field(paper, :content) || %{}
          existing = if is_list(content["tags"]), do: content["tags"], else: []
          entry = %{"tag" => tag, "strength" => strength, "rationale" => rationale}
          persist_paper_meta(socket, paper, %{"tags" => existing ++ [entry]}, tag)
      end
    end)
  end

  # task-3a5b9cda74564d1c (ruling: option b). A label must be a registered tag
  # or the publish wall refuses it later. A registered one is added as it is; a
  # workspace admin registers a new one inline (publishes a `type:tag` document
  # named by it, the registry's own write); a member is told to pick from the
  # suggestions or ask an admin, and nothing is added.
  @label_name ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/
  defp ensure_label_registered(socket, nil), do: {:ok, socket}

  defp ensure_label_registered(socket, tag) do
    dataset = socket.assigns.dataset
    opts = Shared.hook_opts(socket)

    cond do
      Barkpark.Content.TagRegistry.registered?(tag, dataset, opts) ->
        {:ok, socket}

      not Caps.admin_affordance?(Caps.derive(socket)) ->
        {:error,
         gettext(
           "“%{tag}” is not a label in this workspace yet. Pick one from the suggestions, or ask an admin to add it.",
           tag: tag
         )}

      not Regex.match?(@label_name, tag) ->
        {:error,
         gettext(
           "A new label name uses lowercase letters, numbers and hyphens, like “product-news”."
         )}

      true ->
        register_label(socket, tag, dataset, opts)
    end
  end

  defp register_label(socket, tag, dataset, opts) do
    with {:ok, _published} <- LabelRegistration.register(tag, dataset, opts) do
      message = gettext("Registered “%{tag}” as a label in this workspace.", tag: tag)
      {:ok, socket |> assign_label_suggestions() |> put_flash(:info, message)}
    else
      _ ->
        {:error,
         gettext("Could not register “%{tag}” as a label. Try again, or ask another admin.",
           tag: tag
         )}
    end
  end

  @doc false
  # The paper pane's Publish action renders lifecycle refusals in the flash.
  def paper_publish(%{assigns: %{confirming_publish: approvals}} = socket)
      when is_map(approvals) do
    paper_meta_write(socket, fn socket, paper ->
      type = doc_field(paper, :type) || Content.paper_type()
      pid = Content.published_id(paper.doc_id)

      Barkpark.Content.Warnings.reset()

      opts = BarkparkWeb.Studio.PublishReview.opts(socket, pid, Shared.hook_opts(socket))

      case Shared.told(Content.publish_document(pid, type, socket.assigns.dataset, opts)) do
        {:ok, _published} ->
          # The draft row is gone; re-open the pane on the PUBLISHED identity
          # via the reserved ["open", type, id] path (the open_backlink route —
          # no structure lookup, no remount).
          socket
          |> put_flash(
            :info,
            Shared.with_advisories(gettext("Published"), Barkpark.Content.Warnings.drain())
          )
          |> push_patch(
            to: Shared.studio_path(socket, ["open", type, pid], socket.assigns.dataset)
          )

        {:error, {:halted, reason}} ->
          put_flash(socket, :error, gettext("Publish blocked: %{reason}", reason: reason))

        {:error, {:label_spine, details}} ->
          put_flash(
            socket,
            :error,
            gettext("Publish blocked: %{detail}", detail: paper_wall_copy(details))
          )

        {:error, {:unknown_tag, payload}} ->
          put_flash(
            socket,
            :error,
            gettext("Publish blocked: %{detail}", detail: unknown_label_copy(payload, socket))
          )

        {:error, {:duplicate_of, payload}} ->
          put_flash(
            socket,
            :error,
            gettext("Publish blocked: %{detail}", detail: Shared.format_wall_details(payload))
          )

        {:error, {:dedup_unavailable, _}} ->
          put_flash(
            socket,
            :error,
            gettext(
              "Publish blocked: the duplicate check is unavailable right now — try again in a moment."
            )
          )

        {:error, {:invalid_epic_paper_quality, payload}} ->
          put_flash(
            socket,
            :error,
            gettext("Publish blocked: %{detail}", detail: Shared.format_wall_details(payload))
          )

        {:error, {:slug_taken, %{slug: slug}}} ->
          put_flash(socket, :error, Shared.BulkTally.publish_blocked(slug))

        {:error, {:schema_validation_failed, errors, _findings}} ->
          put_flash(socket, :error, Shared.format_field_errors(errors))

        {:error, :publish_review_stale} ->
          socket
          |> put_flash(
            :error,
            gettext(
              "The draft or published version changed. Review changes again before publishing."
            )
          )
          |> paper_review(paper)

        {:error, _} ->
          put_flash(socket, :error, gettext("Publish failed"))
      end
    end)
  end

  def paper_publish(socket), do: paper_meta_write(socket, &paper_review/2)

  defp paper_review(socket, paper) do
    type = doc_field(paper, :type) || Content.paper_type()

    {:noreply, socket} =
      BarkparkWeb.Studio.PublishReview.ask(socket, "paper-publish", type, [paper.doc_id])

    socket
  end

  alias BarkparkWeb.Studio.StudioLive.Shared.Paper.LabelErrors
  defdelegate paper_wall_copy(details), to: LabelErrors
  defdelegate unknown_label_copy(payload, socket), to: LabelErrors

  # Check only the authored field, before even registering a new tag. The
  # editor's integer revision and the draft row's opaque revision both matter.
  defp persist_paper_meta(socket, paper, changes, tag \\ nil) do
    opts = paper_write_opts(socket)
    blocks = Projection.read_blocks(paper.content || %{}) || []
    edit = Map.put(changes, "ifRev", socket.assigns[:paper_rev])

    with :ok <-
           BpmlView.check_target(paper, blocks, opts[:bpml_view], edit, opts[:caller_context]),
         {:ok, socket} <- ensure_label_registered(socket, tag) do
      save_paper_meta(socket, paper, changes, opts)
    else
      {:refused, body} ->
        if RefusedOps.missing_view?({:view_refused, body}, paper) do
          socket
          |> assign(save_status: RefusedOps.warning())
          |> put_flash(:error, RefusedOps.warning())
        else
          put_flash(
            socket,
            :error,
            gettext("The paper changed. Reload it before editing this field.")
          )
        end

      {:error, message} ->
        put_flash(socket, :error, message)
    end
  end

  defp save_paper_meta(socket, paper, changes, opts) do
    attrs = %{
      "doc_id" => paper.doc_id,
      "title" => paper.title,
      "content" => Map.merge(paper.content || %{}, changes)
    }

    # A draft published or discarded after mount must not be recreated.
    opts = [if_rev: paper.rev, admit_new_row: fn -> {:error, {:rev_mismatch, nil}} end] ++ opts

    case Content.upsert_document(paper.type, attrs, socket.assigns.dataset, opts) do
      {:ok, _doc} ->
        sync_paper_edit_doc(socket)

      {:error, {:rev_mismatch, _}} ->
        socket
        |> sync_paper_edit_doc()
        |> put_flash(
          :error,
          gettext(
            "The paper changed while you were editing — that metadata change was not saved; try again."
          )
        )

      {:error, {:halted, reason}} ->
        put_flash(socket, :error, gettext("Save cancelled: %{reason}", reason: reason))

      {:error, {:read_only_fields, [_ | _] = fields}} ->
        put_flash(socket, :error, LockedFields.message(socket, fields))

      {:error, _} ->
        put_flash(socket, :error, gettext("Save failed"))
    end
  end

  # spd-w19 / D258 — THE WAY OUT HAS TO GET YOU OUT.
  #
  # After an accepted single op the pane used to re-assign `paper_doc` and
  # NOTHING else (`sync_paper_edit_doc/1`). That is correct while the pane is
  # ALREADY in block mode — the canvas re-renders off `paper_doc.content`, and
  # the read-only stream is kept live by the per-block delta path — but it is
  # exactly wrong on the ONE transition the never-blank notice exists to serve:
  # a resolved-but-unrenderable document whose repair button (`paper-add-block`)
  # MINTS the missing block list. The write landed, `paper_block_mode` stayed
  # false, and the notice re-rendered over a document that now had a real body.
  # The writer's own broadcast cannot rescue it either —
  # `Handlers.Lifecycle.paper_block/2` is a deliberate no-op for `sender ==
  # self()`.
  #
  # `refetch_paper/1` is the whole repair, and BOTH halves of it are load-bearing:
  # it re-derives `paper_block_mode` / `paper_rev` from the fresh document AND
  # fills the `:paper_blocks` stream. The assign half alone would flip
  # `paper_block_mode` true while the stream is still `setup_paper_view/2`'s
  # empty reset — under `BARKPARK_PAPER_CANVAS=0` (`show_editor` false) that
  # renders an `<article phx-update="stream">` with ZERO children: a NEW blank
  # of precisely the class this wave outlaws.
  #
  # It runs ONLY on the mode transition, keyed on the assign the render actually
  # branches on. In block mode the cheap path stays cheap — `refetch_paper/1`
  # re-renders every top-level block server-side, and paying that on every
  # keystroke-sized op would be a perf regression for zero rendered difference.
  defp resync_pane_after_op(socket) do
    if socket.assigns[:paper_block_mode] do
      sync_paper_edit_doc(socket)
    else
      refetch_paper(socket)
    end
  end

  # "constraint: at most 1 block of \"featured\" allowed, found 2" →
  # "Edit rejected — at most 1 block of \"featured\" allowed, found 2".
  defp constraint_flash(message) when is_binary(message),
    do: "Edit rejected — " <> String.replace_prefix(message, "constraint: ", "")

  defp constraint_flash(_), do: "Edit failed"

  @doc false
  # MIRROR a server-owned write halt in the paper canvas. Shared by
  # paper_pane_op/2 (single op) and paper_ops/2 (batch) so BOTH write seams
  # surface an identical halt: stash the verbatim server reason for the mirror
  # banner (editor.ex `paper_halt_banner`), flash the same copy, and mark the
  # save failed (the batch path never set save_status on error before). The
  # editor authors NO copy of its own (charter D5/D6) — the message is always
  # the server's reason string.
  def put_paper_halt(socket, reason) do
    message = halt_reason(reason)

    socket
    |> assign(paper_halt: message)
    |> put_flash(:error, message)
    |> assign(save_status: "Save failed")
    |> assign(last_paper_save_ok?: false)
  end

  @doc """
  The reply for a canvas batch the server REFUSED with a lifecycle halt (the
  hollow ratchet: "a paper cannot be emptied back to a title alone").

  A bare `%{saved: false}` left the canvas showing the refused state — an
  author who undid all their prose saw an empty paper while storage kept the
  text, and a reload "brought it back". The refusal is final (retrying the
  same batch is refused again), so the reply says so and carries what the
  author needs to put view and storage back in step: the reason (`rejected:
  "halted"` + the server's copy, never editor-authored) and the STORED canvas
  runs, which the host applies to the run that sent the batch. What the server
  accepts is unchanged.
  """
  @spec halted_result(Phoenix.LiveView.Socket.t(), String.t() | nil, term()) :: map()
  def halted_result(socket, request_id, reason) do
    %{
      saved: false,
      request_id: request_id,
      rejected: "halted",
      reason: halt_reason(reason),
      current_rev: socket.assigns[:paper_rev],
      runs: canvas_resync_runs(socket)
    }
  end

  @doc """
  Publish moves a non-paper document to a new revision without an editor save
  reply (task-904659f0c8145633). Announce the revision under the editor's
  document key so a clean editor can adopt it and a dirty draft can go to
  review. A paper keeps its streaming revision across Publish.
  """
  @spec push_document_revision(Phoenix.LiveView.Socket.t(), String.t() | nil) ::
          Phoenix.LiveView.Socket.t()
  def push_document_revision(socket, previous_rev) do
    doc = socket.assigns[:editor_doc]
    rev = doc_field(doc, :rev)
    type = doc_field(doc, :type)

    if is_binary(rev) and rev != previous_rev and is_binary(type) and type != "paper" do
      key = "#{socket.assigns.dataset}:#{type}:#{Content.published_id(doc.doc_id)}"

      push_event(socket, "bp:document-revision", %{
        rev: rev,
        document_key: key,
        snapshot_order: document_snapshot_order(socket)
      })
    else
      socket
    end
  end

  @doc """
  The paper's STORED canvas runs as `%{run_id, blocks}` — the same partition
  `push_canvas_echo/2` sends — for a host that must resync a run to storage.
  """
  @spec canvas_resync_runs(Phoenix.LiveView.Socket.t()) :: [map()]
  def canvas_resync_runs(socket) do
    case socket.assigns[:paper_doc] do
      %{doc_id: slug, content: %{"blocks" => blocks}} when is_list(blocks) ->
        slug
        |> canvas_echo_runs(blocks, socket.assigns[:paper_canvas_retained])
        |> Enum.map(&Map.take(&1, [:run_id, :blocks]))

      _ ->
        []
    end
  end

  # Normalise a lifecycle-hook halt reason into a display string. The paper
  # gate emits a binary (content/papers/block_ops.ex), which passes through
  # verbatim — the editor NEVER authors its own copy (D5/D6). A non-binary
  # reason falls back to the same inspect form the API envelope uses
  # (content/errors.ex halt_message/1) so the mirror can't diverge from the
  # server's own message.
  defp halt_reason(reason) when is_binary(reason) and reason != "", do: reason

  defp halt_reason(reason),
    do: "mutation vetoed by a plugin lifecycle hook: #{inspect(reason)}"

  @doc false
  # t9 — LIVE TASK-BLOCK PREVIEW push. Resolve every query-carrying task block in
  # the CURRENT editor blocks into id-keyed rows and push them to the task-block
  # node views on the `bp:task-preview` channel — SEPARATE from the :paper_blocks
  # stream and the canvas `data-canvas-blocks` seed. D5: DISPLAY ONLY. The blocks
  # the canvas saves against (paper_top_level_blocks) are NEVER touched, so a save
  # right after a preview emits ZERO ops (byte-stability, D3). No-op when the
  # canvas flag is OFF — nothing is mounted to receive it, so the OFF path pushes
  # nothing and stays byte-identical.
  def push_task_previews(socket) do
    if PaperCanvas.paper_canvas_enabled?() do
      previews = task_previews(paper_top_level_blocks(socket), socket)

      socket
      # The SERVER-RENDERED consumer: the id-keyed assign `task_block_preview/1`
      # (paper_editor.ex) paints live rows from, via the reader's own Render
      # producer (rule 3). t12a: after the partition flip a top-level fleet block
      # rides a canvas RUN (its display paint arrives via push_block_renders'
      # bp:block-html), so this boundary-widget path is DORMANT in the flag-ON
      # paper pane — retained infra, retirement is wave-4/human. Phoenix skips the
      # assign when the map is unchanged, so a no-op refresh re-renders nothing.
      |> assign(:paper_task_previews, Map.new(previews, &{&1["block_id"], &1}))
      # The CLIENT channel twin: the same rows for the canvas hook → the WC's
      # applyTaskPreviews (still a progressive no-op — the WC paints fleet HTML
      # from bp:block-html instead). Both carriers are display-only (D5).
      |> push_event("bp:task-preview", %{previews: previews})
    else
      socket
    end
  end

  # pdd-t8 (fleet-in-canvas) — the reader's non-prose COMPONENT emitters, the
  # canonical enumeration of blocks that render through `Render.render_block/2`'s
  # component fleet (render/components.ex + render/figures.ex asciicast +
  # render/forms.ex form). `diagram` is DELIBERATELY absent: it rides its own
  # editable `bpDiagram` attr-atom in the canvas, not the read-only server paint.
  # Keep aligned with run-convert.js:CANVAS_FLEET_TYPES.
  #
  # live-data task-list (bpTaskList) REUSES THIS CHANNEL unchanged: a query-carrying
  # `task-list` is already resolved here (fleet_block_html → task_previews →
  # apply_preview → render_block) and pushed on `bp:block-html` keyed by the block id.
  # The bpTaskList node-view paints the SAME id-keyed HTML into its `[data-bp-fleet-body]`
  # hole (identical selector to bpFleet) — so editing the query → patch-block{query} →
  # save → this push re-resolves the NEW query → repaints the rows. ZERO change needed
  # here: the widget only ADDS an editable query surface on top of the existing paint.
  @fleet_render_types ~w(tasks task-list task-detail task-board roadmap notes cards pipeline status-legend asciicast form questionnaire)

  # R6 static reader compatibility: bounded reader-render receivers that paint through
  # bpFleet but are not component-fleet members. Structured fields and paper-links remain contextual
  # boundaries on new Studio mounts; this paint path serves compatibility/nested mounted
  # canvases. pre-gate-badge is canvas-eligible and uses this same producer. Keep aligned
  # with run-convert.js CANVAS_STATIC_RENDER_TYPES.
  @canvas_static_render_types ~w(arrayOf codelist composite localizedText paper-links pre-gate-badge)

  # Read-only reference atoms retain their visible summary chip and retarget
  # control, but expose a hidden parity surface painted by this same canonical
  # reader channel. This avoids a client-side sheet/embed HTML producer while
  # allowing the mounted canvas to prove the server bytes it would read.
  @readonly_atom_render_types ~w(sheet embed)

  # editable-figure — the CHILD-paint channel. A `figure` is NOT a component-fleet
  # block (keep it OUT of @fleet_render_types so it never drags through
  # task_previews/apply_preview OR renders the WHOLE figure). Instead the canvas
  # bpFigure atom paints ONLY the figure's CHILD, via the SAME `bp:block-html` hook,
  # keyed by the FIGURE id — so `push_block_renders` emits a child-only render for
  # every top-level figure.
  #
  # Keep aligned with run-convert.js:CANVAS_FIGURE_TYPES and
  # paper_canvas.ex:@canvas_figure_types.
  @figure_render_types ~w(figure)

  # scaffy-backlog-blocks-editable-studio — the TECHNICAL pair (`diff`, `filetree`).
  # Both are EDITABLE canvas attr-atoms (paper_canvas.ex @canvas_attr_atom_types →
  # bpDiff / bpFiletree, technical-node.js), NOT read-only fleet mirrors, so they are
  # deliberately kept OUT of @fleet_render_types (which rides the 4-way lockstep with
  # paper_editor.ex's classic boundary widget). But their PREVIEW still needs the ONE
  # reader producer: unlike `diagram` (client-side Mermaid) there is no client runtime
  # for a diff/filetree render, and D8 / canvas_reader_parity_gate_test.exs §3 forbid a
  # hand-written JS producer. So they paint through the SAME `bp:block-html` channel,
  # keyed by the block id, into the node-view's `[data-bp-fleet-body]` hole — the
  # figure/task-list precedent (an editable island + a server-painted child).
  #
  # Keep aligned with paper_canvas.ex @canvas_attr_atom_types and
  # run-convert.js TECHNICAL_ATOM_SHAPES.
  @technical_render_types ~w(diff filetree)

  # pd-ee-dataviz-editors (charter D3) — the 5 DATA-VIZ kinds (Render.DataViz:
  # stat / stats / stat-grid / heatmap / chart; `stat-grid` is the accepted alias
  # of `stats`). They paint through the SAME `bp:block-html` channel + bpFleet atom
  # the component fleet uses — `Render.render_block(block, %{style: :article})`
  # routes them to the ONE DataViz emitter (compose.ex), byte-parity by
  # construction. A PARALLEL set, deliberately NOT folded into @fleet_render_types:
  # that set rides the 4-way lockstep with paper_editor.ex @fleet_preview_types
  # (the classic-mode boundary widget), and DataViz stays OUT of the classic paint
  # (charter D2 — classic keeps the read-only catch-all for these kinds). Literal
  # blocks render their carried data directly; query-bearing chart/heatmap/stat
  # blocks receive display-only aggregate attrs through task_previews.
  #
  # Keep aligned with run-convert.js CANVAS_DATAVIZ_TYPES and
  # paper_canvas.ex @canvas_dataviz_types.
  @dataviz_render_types ~w(stat stats stat-grid heatmap chart duel lineage)
  @chat_render_types ~w(chat-approval chat-plan chat-question chat-thinking chat-todo chat-tool-diff)

  # Canvas specialty renderers. These blocks share bpFleet's mounted host-paint
  # contract, but stay outside the classic fleet enumeration because they do not
  # inherit its contextual preview/editor behavior. The block rides verbatim and
  # fleet_render/2 supplies the reader's own Render.render_block(:article) bytes.
  # Keep aligned with run-convert.js CANVAS_SPECIALTY_TYPES and
  # paper_canvas.ex @canvas_specialty_types.
  @specialty_render_types ~w(api-endpoint bar-chart code-tabs criteria-progress gauge-list route)

  @doc false
  # pdd-t8 — FLEET-IN-CANVAS server paint. For EVERY top-level non-prose fleet
  # block, render the reader's OWN HTML (`Render.render_block(block, %{style:
  # :article})` — the SAME producer /papers and the t9 boundary widget use, rule 3
  # / D8) and push it id-keyed on `bp:block-html`. The canvas `bpFleet` node-view
  # paints it into its hole; until it arrives the node shows a loading chip.
  #
  # D5 (display only): task/query blocks are resolved through TaskResolver.preview
  # onto a COPY (apply_preview) — the source `blocks` (the save baseline the canvas
  # diffs / the ops the buttons emit) are NEVER touched, so a save right after a
  # paint emits ZERO ops (D3). Session-tenant-scoped + fail-closed via task_previews.
  # No-op when the canvas flag is OFF (nothing is mounted to receive it).
  def push_block_renders(socket) do
    if PaperCanvas.paper_canvas_enabled?() do
      blocks = paper_top_level_blocks(socket)
      render_blocks = expandable_render_blocks(blocks)
      previews = Map.new(task_previews(render_blocks, socket), &{&1["block_id"], &1})

      fleet_renders =
        render_blocks
        |> Enum.filter(&fleet_block?/1)
        |> Enum.map(&fleet_render(&1, previews))

      # The TECHNICAL pair's preview: the reader's OWN render_block(:article) — the
      # same producer /papers uses — keyed by the block id, so the bpDiff / bpFiletree
      # node-view's paint hole shows byte-identical reader HTML while its textarea
      # island edits the verbatim source. No TaskResolver preview: neither type
      # carries a query.
      technical_renders =
        render_blocks
        |> Enum.filter(&technical_block?/1)
        |> Enum.map(&fleet_render(&1, previews))

      # editable-figure: the CHILD-only render for every top-level figure, on the SAME
      # bp:block-html channel, keyed by the FIGURE id (so the bpFigure atom's paint
      # hole finds it with ZERO hook change). Concatenated with the fleet renders.
      figure_renders =
        render_blocks
        |> Enum.filter(&figure_block?/1)
        |> Enum.map(&figure_render/1)

      # Singular notes may remain opaque when their rich carrier is not safely
      # editable. Paint the canonical reader row without changing that admission.
      note_renders =
        render_blocks
        |> Enum.filter(&(is_map(&1) and &1["type"] == "note"))
        |> Enum.map(&note_render/1)

      renders =
        (fleet_renders ++ technical_renders ++ figure_renders ++ note_renders)
        |> Enum.reject(&(&1["block_id"] in [nil, ""]))

      push_event(socket, "bp:block-html", %{renders: renders})
    else
      socket
    end
  end

  @doc """
  A block that paints through the fleet channel: a component-fleet kind, a
  data-viz kind, or a bounded static-render compatibility kind (same bpFleet
  atom, same bp:block-html push, same render_block(:article) producer).

  Made public for `BarkparkWeb.PaperFleetBlocksController`
  (task-4feb8efa46a0ed33), which filters a paper's top-level blocks to this
  set before calling `fleet_render/2` over HTTP — the same filter
  `push_block_renders/1` applies for the connected Studio canvas. Behaviour
  unchanged.
  """
  def fleet_block?(block) when is_map(block),
    do:
      Map.get(block, "type") in @fleet_render_types or
        Map.get(block, "type") in @dataviz_render_types or
        Map.get(block, "type") in @chat_render_types or
        Map.get(block, "type") in @canvas_static_render_types or
        Map.get(block, "type") in @readonly_atom_render_types or
        Map.get(block, "type") in @specialty_render_types

  def fleet_block?(_), do: false

  defp figure_block?(block) when is_map(block),
    do: Map.get(block, "type") in @figure_render_types

  defp figure_block?(_), do: false

  # A block that paints its reader HTML through the fleet channel WITHOUT being a
  # read-only fleet atom: the editable technical pair (diff / filetree).
  defp technical_block?(block) when is_map(block),
    do: Map.get(block, "type") in @technical_render_types

  defp technical_block?(_), do: false

  @doc false
  # editable-figure — the CHILD-only reader render for one figure block, keyed by the
  # FIGURE id. `Render.render_block(child, %{style: :article})` is BYTE-IDENTICAL to
  # figure_html's `child_html` (both compose_block(child,:article) |> Walk.render_body
  # at the article palette width; render_block additionally resolves
  # ref-title/code-label/redacts — no-ops on the common image/code children). A
  # non-map child (or a figure carrying no child) paints "" (an honest chip), matching
  # figure_html's `_ -> ""` branch — never the WHOLE figure (no <figcaption> leaks in,
  # which would double the editable caption).
  def figure_render(block) do
    html =
      case Map.get(block, "child") do
        child when is_map(child) ->
          case Render.render_block(child, BarkparkWeb.StudioLocale.pd_opts(%{style: :article})) do
            html when is_binary(html) -> html
            _ -> ""
          end

        _ ->
          ""
      end

    %{"block_id" => Map.get(block, "id"), "html" => html}
  end

  @doc false
  def note_render(block) do
    %{
      "block_id" => Map.get(block, "id"),
      "source_block" => block,
      "html" => Render.Components.note_item_html(block)
    }
  end

  # Render one fleet block's reader HTML. A query-carrying task or data-viz block
  # is resolved against its session-scoped preview (attrs merged onto a COPY);
  # every other fleet block renders directly from its carried snapshot/data. An
  # error preview falls back to the unresolved block so the emitter degrades
  # gracefully rather than crashing the push.
  @doc false
  def fleet_render(block, previews) do
    render = %{"block_id" => Map.get(block, "id"), "html" => fleet_block_html(block, previews)}

    # Bind native Stats/Cards fields and inert sheet/embed receipts to the authored
    # source of this exact paint, not a later local value or display-only result.
    if block["type"] in ~w(stat stats stat-grid cards sheet embed),
      do: Map.put(render, "source_block", block),
      else: render
  end

  defp fleet_block_html(block, previews) do
    resolved =
      case Map.get(previews, Map.get(block, "id")) do
        %{"error" => true} -> block
        %{} = preview -> TaskResolver.apply_preview(block, preview)
        _ -> block
      end

    case Render.render_block(resolved, BarkparkWeb.StudioLocale.pd_opts(%{style: :article})) do
      html when is_binary(html) -> html
      _ -> ""
    end
  end

  @doc false
  # Build the id-keyed live-task previews for `blocks` under the SESSION's tenant
  # scope. Task rows and aggregates are read ONLY through the paper task resolver
  # seam (`PaperTaskSeam.resolver/1` → `Barkpark.Content.PaperTaskResolver`,
  # task-f4d19b64198780b6) — Studio never names the Tasks plugin's substrate.
  # With no resolver (plugin out of the load order, or disabled for the
  # workspace) every query-carrying task block gets an `unavailable` entry, and
  # `TaskResolver.apply_preview/2` turns it into the reader's placeholder.
  # Fail-closed: `scope_opts` carries the session's workspace/project — a nil
  # workspace resolves to ZERO rows/aggregate values in the resolver, never a
  # cross-tenant leak. A raising row fetch is rescued by `TaskResolver.preview/3`
  # into an `{ error: true }` stub. Aggregate failure produces no preview entry,
  # leaving the query block's dim placeholder unchanged. Returns ONLY previews —
  # `blocks` stays unresolved.
  def task_previews(blocks, socket) do
    scope = ScopeHelpers.scope_opts(socket)
    dataset = socket.assigns.dataset

    case PaperTaskSeam.resolver(Keyword.get(scope, :workspace_id)) do
      nil ->
        TaskResolver.unavailable_previews(blocks)

      resolver ->
        # One RenderCache per preview, as in Papers.resolve_tasks_in_blocks/3.
        Barkpark.Content.RenderCache.with_cache(fn cache ->
          TaskResolver.preview(
            blocks,
            # The preview path NEVER stamps `dataset` into the block query, so the
            # visibility gate MUST be threaded the session dataset explicitly (the
            # same `socket.assigns.dataset` the agg fetcher below already carries) —
            # deriving it from the raw query map would seal against the wrong
            # (production default) schema on a cross-dataset preview. Charter W-one
            # decision 10.
            fn query ->
              resolver.rows_for_query(query, scope, dataset: dataset, render_cache: cache)
            end,
            fn query ->
              resolver.agg_for_query(query, scope, dataset: dataset, render_cache: cache)
            end
          )
        end)
    end
  end

  @doc false
  # Phase-4 S4a: ECHO the server-CONFIRMED blocks back to the <bp-paper-canvas>.
  #
  # Reads the post-apply blocks off the FRESH paper_doc (sync_paper_edit_doc just
  # assigned it), partitions them into the SAME maximal prose runs the editor
  # mounts (PaperCanvas.partition_runs — the identical keying components.ex uses),
  # and pushes `bp:canvas-update` carrying ONE entry per prose RUN: %{run_id:
  # <slug<>"-run-"<>ordinal>, blocks: <run blocks>}.
  #
  # Bug #1a: each run is keyed by the paper's SLUG + its ORDINAL in the partition
  # (via the SAME PaperCanvas.run_id/2 + with_run_ordinals/1 helpers components.ex
  # uses for the wrapper id), NOT its mutable first-block id. So the echo for run
  # `i` always matches the wrapper "paper-canvas-<slug>-run-<i>" that components.ex
  # rendered for run `i` — even when the run's LEADING block was just deleted/merged
  # (the run stays at the same ordinal). The slug half is Bug #1c: it keeps the id
  # unique ACROSS papers so a patch-navigation can never transplant a stale canvas
  # (see PaperCanvas.run_id/2). The inbound hook routes each run to its element by
  # that id.
  # Only `{:run, _}` segments are echoed — the non-prose `{:block, _}` boundaries
  # have no canvas to update. The canvas treats its OWN echo as a pure baseline
  # reset (no caret move); an external edit lands as a confirmed re-render. This
  # advances the canvas diff baseline so the NEXT batch is INCREMENTAL, not
  # cumulative-from-mount. No-op when the canvas flag is OFF (no canvas is mounted
  # to receive the event, but we also gate so the OFF path pushes nothing).
  def push_canvas_echo(socket, request_id \\ nil) do
    paper = socket.assigns[:paper_doc]
    content = doc_field(paper, :content) || %{}
    socket = push_table_echo(socket, content["blocks"] || [], content["rev"], request_id)

    if PaperCanvas.paper_canvas_enabled?() do
      {slug, blocks} =
        case socket.assigns[:paper_doc] do
          %{doc_id: doc_id, content: %{"blocks" => blocks}} when is_list(blocks) ->
            {doc_id, blocks}

          _ ->
            {nil, []}
        end

      rev = doc_field(socket.assigns[:paper_doc], :content) |> then(&get_in(&1 || %{}, ["rev"]))

      lease_tokens = socket.assigns[:paper_canvas_lease_tokens] || %{}

      runs =
        slug
        |> canvas_echo_runs(blocks, socket.assigns[:paper_canvas_retained])
        |> Enum.map(fn run ->
          run
          |> Map.put(:retained_leases, PaperCanvasLease.for_run(lease_tokens, run.blocks))
          |> Map.put(:retained_lease_overflow, PaperCanvasLease.blocked?(socket))
        end)

      push_event(
        socket,
        "bp:canvas-update",
        %{runs: runs, rev: rev, request_id: request_id}
      )
    else
      socket
    end
  end

  @doc false
  # Retention belongs to this mounted editor, never the stored document.
  def retain_canvas_insertions(socket, slug, before_content, context, ops, outcome \\ :applied) do
    after_content = doc_field(socket.assigns[:paper_doc], :content) || %{}
    prior = PaperCanvas.retained_owners(socket.assigns[:paper_canvas_retained], slug)

    owners =
      PaperCanvas.retain_insertions(prior, before_content, after_content, context, ops, outcome)

    socket
    |> assign(:paper_canvas_retained, %{slug: slug, owners: owners})
    |> PaperCanvasLease.issue_socket(
      socket.assigns[:paper_doc],
      owners,
      after_content["blocks"] || [],
      after_content["rev"]
    )
  end

  @doc false
  def canvas_reply_leases(socket, {:ok, %{} = context}, ops) when is_list(ops) do
    blocks = paper_top_level_blocks(socket)

    with {:ok, normalized} <- CanvasRunContext.normalize(context),
         post_ids <- postwrite_context_ids(normalized.container_run_ids, ops),
         post_context <- Map.put(normalized, :container_run_ids, post_ids),
         {:ok, _blocks, leases} <-
           CanvasRunContext.map_run(blocks, post_context, fn run ->
             {:ok, run,
              PaperCanvasLease.for_run(socket.assigns[:paper_canvas_lease_tokens] || %{}, run)}
           end) do
      leases
    else
      _ -> []
    end
  end

  def canvas_reply_leases(_socket, _context, _ops), do: []

  defp postwrite_context_ids(ids, ops) do
    Enum.reduce(ops, ids, fn
      %{"op" => "append-block", "block" => %{"id" => id}}, current when is_binary(id) ->
        current ++ [id]

      %{"op" => "insert-after", "afterId" => after_id, "block" => %{"id" => id}}, current
      when is_binary(id) ->
        insert_context_id(current, after_id, id, :after)

      %{"op" => "insert-before", "beforeId" => before_id, "block" => %{"id" => id}}, current
      when is_binary(id) ->
        insert_context_id(current, before_id, id, :before)

      %{"op" => "replace-block", "id" => old_id, "block" => %{"id" => id}}, current
      when is_binary(id) ->
        Enum.map(current, &if(&1 == old_id, do: id, else: &1))

      _op, current ->
        current
    end)
  end

  defp insert_context_id(ids, anchor, id, side) do
    case Enum.find_index(ids, &(&1 == anchor)) do
      nil -> ids
      index -> List.insert_at(ids, index + if(side == :after, do: 1, else: 0), id)
    end
  end

  @doc """
  After Discard draft in Beta, put the published version back into the open
  block editors (task-a7a40aa124dd3c36). See `push_stored_doc/3`.
  """
  def push_published_blocks(socket, published_id, type) do
    with :beta <- socket.assigns[:editor_mode],
         true <- is_binary(type) and type != "paper",
         {:ok, published} <-
           Content.get_document(
             published_id,
             type,
             socket.assigns.dataset,
             ScopeHelpers.scope_opts(socket)
           ) do
      push_stored_doc(socket, published, type)
    else
      _ -> socket
    end
  end

  @doc """
  Beta block editors use `phx-update="ignore"`, so a re-render after Discard
  draft or Restore left them on old text and an old save base
  (task-a7a40aa124dd3c36, task-494fc7f91abd01bd). The next save could pause
  for review and "Keep mine" could bring the old text back. Send the stored
  blocks and revision after these actions, peer saves, and stale writes.
  Field-only editors get the revision announcement. Papers use their canvas counter.
  """
  def push_stored_doc(socket, %{doc_id: doc_id, rev: rev} = doc, type) do
    dataset = socket.assigns.dataset

    with :beta <- socket.assigns[:editor_mode],
         true <- is_binary(type) and type != "paper",
         {raw, _synth?} when is_list(raw) <- Content.resolve_blocks_for_edit(doc, type, dataset),
         {blocks, _synth?, nil, _table_ids} <- resolve_editor_blocks(doc, type, dataset) do
      order = document_snapshot_order(socket)

      blocks
      |> Enum.reject(&(&1["type"] == "table"))
      |> Enum.reduce(push_table_echo(socket, raw, rev, nil, order), fn block, acc ->
        push_event(acc, "bp:block-update", %{
          block_id: block["id"],
          block: block,
          rev: rev,
          snapshot_order: order,
          request_id: nil
        })
      end)
      |> push_event("bp:document-revision", %{
        rev: rev,
        snapshot_order: order,
        block_snapshot: true,
        document_key: "#{dataset}:#{type}:#{Content.published_id(doc_id)}"
      })
    else
      _ -> socket
    end
  end

  def push_stored_doc(socket, _doc, _type), do: socket

  @doc false
  def push_table_echo(socket, raw_blocks, rev, request_id \\ nil) do
    push_table_echo(socket, raw_blocks, rev, request_id, nil)
  end

  defp push_table_echo(socket, raw_blocks, rev, request_id, order) do
    raw_blocks
    |> Barkpark.Content.Papers.BlockOps.table_editor_projections()
    |> Enum.reduce(socket, fn {id, projection}, current ->
      payload = %{
        block_id: id,
        table_projection: projection,
        rev: rev,
        request_id: request_id
      }

      payload = if order, do: Map.put(payload, :snapshot_order, order), else: payload
      push_event(current, "bp:block-update", payload)
    end)
  end

  @doc false
  # A successful mutation reply confirms its current Table projection too.
  # Push notifications remain useful for other editors, but losing one must
  # not strand the initiating editor waiting for its structural coordinates.
  # On ledger replay, receipt.rev can be older than this fresh projection.
  def table_confirmation(result, %{"op" => kind, "id" => id}, blocks, rev)
      when kind in ["patch-table-cells", "patch-table-structure"] do
    projection = Barkpark.Content.Papers.BlockOps.table_editor_projections(blocks)[id]
    Map.merge(result, %{table_projection: projection, table_projection_rev: rev})
  end

  def table_confirmation(result, _op, _blocks, _rev), do: result

  @doc false
  def canvas_echo_runs(slug, blocks, retained \\ nil)

  def canvas_echo_runs(slug, blocks, retained) when is_binary(slug) and is_list(blocks) do
    blocks = Content.ensure_block_ids(blocks)
    retained = normalize_echo_retained(retained, slug)
    owner_run_entries(slug, slug, blocks, retained, :document)
  end

  def canvas_echo_runs(_slug, _blocks, _retained), do: []

  defp normalize_echo_retained(%MapSet{} = ids, slug),
    do: %{slug: slug, owners: %{document: ids}}

  defp normalize_echo_retained(retained, _slug), do: retained

  defp owner_run_entries(root_slug, run_slug, blocks, retained, owner) do
    retained_ids = PaperCanvas.retained_ids(retained, root_slug, owner)

    blocks
    |> PaperCanvas.partition_runs(retained_ids)
    |> PaperCanvas.with_run_ordinals()
    |> Enum.flat_map(fn
      {:run, run_blocks, ordinal} ->
        [%{run_id: PaperCanvas.run_id(run_slug, ordinal), blocks: run_blocks}]

      {:block, block} ->
        boundary_echo_runs(root_slug, block, retained)
    end)
  end

  defp boundary_echo_runs(root_slug, block, retained) do
    case block do
      %{"type" => "tabs", "id" => id, "tabs" => rows}
      when is_binary(id) and is_list(rows) ->
        Enum.flat_map(rows, fn
          %{"id" => row_id} = row when is_binary(row_id) and row_id != "" ->
            children = tab_children(row)

            owner_run_entries(
              root_slug,
              PaperCanvas.tabs_run_slug(root_slug, id, row_id),
              children,
              retained,
              nil
            )

          _ ->
            []
        end)

      %{"type" => "expandable", "id" => id} = block when is_binary(id) ->
        children = expandable_children(block)

        owner_run_entries(
          root_slug,
          PaperCanvas.expandable_run_slug(root_slug, id),
          children,
          retained,
          nil
        )

      %{"type" => "steps", "id" => id, "steps" => rows}
      when is_binary(id) and is_list(rows) ->
        Enum.flat_map(rows, fn
          %{"id" => row_id} = row when is_binary(row_id) and row_id != "" ->
            children = expandable_children(row)

            owner_run_entries(
              root_slug,
              PaperCanvas.steps_run_slug(root_slug, id, row_id),
              children,
              retained,
              nil
            )

          _ ->
            []
        end)

      %{"type" => "figure", "id" => id, "child" => child}
      when is_binary(id) and id != "" and is_map(child) ->
        children = [child]

        owner_run_entries(
          root_slug,
          PaperCanvas.figure_run_slug(root_slug, id),
          children,
          retained,
          nil
        )

      %{"type" => "terminal", "id" => id} = block when is_binary(id) and id != "" ->
        case terminal_children(block) do
          {:ok, children} ->
            owner_run_entries(
              root_slug,
              PaperCanvas.terminal_run_slug(root_slug, id),
              children,
              retained,
              nil
            )

          :error ->
            []
        end

      %{"type" => "section", "id" => id, "blocks" => children} = block
      when is_binary(id) and id != "" and is_list(children) ->
        own_runs =
          if SectionLayout.grid(block) do
            Enum.flat_map(children, &boundary_echo_runs(root_slug, &1, retained))
          else
            owner_run_entries(
              root_slug,
              PaperCanvas.section_run_slug(root_slug, id),
              children,
              retained,
              {:section, id}
            )
          end

        own_runs

      %{"type" => "columns", "id" => id, "columns" => columns}
      when is_binary(id) and id != "" and is_list(columns) ->
        columns
        |> Enum.with_index()
        |> Enum.flat_map(fn
          {children, index} when is_list(children) ->
            owner_run_entries(
              root_slug,
              PaperCanvas.columns_run_slug(root_slug, id, index),
              children,
              retained,
              {:columns, id, index}
            )

          {_opaque, _index} ->
            []
        end)

      _ ->
        []
    end
  end

  @doc false
  def expandable_render_blocks(blocks) when is_list(blocks) do
    Enum.flat_map(blocks, fn
      %{"type" => "tabs", "tabs" => rows} = block when is_list(rows) ->
        children = Enum.flat_map(rows, &tab_children/1)
        [block | expandable_render_blocks(children)]

      %{"type" => "expandable"} = block ->
        children = expandable_children(block)
        [block | expandable_render_blocks(children)]

      %{"type" => "steps", "steps" => rows} = block when is_list(rows) ->
        children = Enum.flat_map(rows, &expandable_children/1)
        [block | expandable_render_blocks(children)]

      %{"type" => "figure", "child" => child} = block when is_map(child) ->
        [block | expandable_render_blocks([child])]

      %{"type" => "terminal"} = block ->
        case terminal_children(block) do
          {:ok, children} -> [block | expandable_render_blocks(children)]
          :error -> [block]
        end

      %{"type" => "section", "blocks" => children} = block when is_list(children) ->
        [block | expandable_render_blocks(children)]

      %{"type" => "columns", "columns" => columns} = block when is_list(columns) ->
        children =
          Enum.flat_map(columns, fn column -> if is_list(column), do: column, else: [] end)

        [block | expandable_render_blocks(children)]

      block ->
        [block]
    end)
  end

  def expandable_render_blocks(_blocks), do: []

  defp tab_children(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp tab_children(_row), do: []

  defp terminal_children(%{"children" => children} = block) when is_list(children) do
    if Map.has_key?(block, "blocks"), do: :error, else: {:ok, children}
  end

  defp terminal_children(_block), do: :error

  defp expandable_children(%{"children" => children}) when is_list(children), do: children
  defp expandable_children(%{"children" => children}) when children not in [nil, false], do: []
  defp expandable_children(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp expandable_children(_block), do: []

  @doc false
  def document_op(socket, op) do
    socket = failed_result(socket, op)
    {socket, revoked_token?} = refresh_replay_token(socket)
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]
    dataset = socket.assigns.dataset

    invalid_credential? =
      socket.assigns[:api_token_credential_present?] == true and
        is_nil(socket.assigns[:api_token]) and is_nil(socket.assigns[:current_user])

    cond do
      invalid_credential? ->
        refuse_write_denied(socket)

      revoked_token? and is_nil(socket.assigns[:current_user]) ->
        refuse_write_denied(socket)

      # pds-w42 — paper_op/2's OTHER branch. The `{:paper_op, …}` message is
      # routed by the same handle_info regardless of which branch it lands in,
      # so the Beta document block editor is reachable from the same
      # hook-invisible hop. Gate it with the one predicate. See write_denied?/1.
      write_denied?(socket) ->
        refuse_write_denied(socket)

      # pds-w44 — the BETA per-document editor writes `editor_doc`, not
      # `paper_doc`, so the target the grant must admit is THAT doc. Same arm,
      # fed the seam's own doc. See grant_target_denied?/3.
      grant_target_denied?(socket, type, doc_field(doc, :doc_id)) ->
        refuse_outside_grant(socket)

      not (is_binary(op["if_rev"]) and op["if_rev"] != "") ->
        failed_result(socket, op)

      is_binary(op["request_id"]) ->
        document_op_once(socket, doc, type, dataset, op)

      true ->
        case Content.apply_document_block_op(
               doc.doc_id,
               type,
               Map.drop(op, ["if_rev", "request_id"]),
               dataset,
               Shared.hook_opts(socket) ++ [if_rev: op["if_rev"]]
             ) do
          {:ok, _result} ->
            socket
            |> sync_editor_blocks(op["request_id"])
            # No reply tells the page of this save, so it would write on from an old version.
            |> then(&push_stored_doc(&1, &1.assigns[:editor_doc], type))
            |> assign(save_status: "Auto-saved")
            |> assign(last_paper_save_ok?: true)
            |> then(fn saved ->
              assign(saved,
                last_paper_save_result: %{
                  saved: true,
                  request_id: op["request_id"],
                  rev: doc_field(saved.assigns[:editor_doc], :rev),
                  snapshot_order: document_snapshot_order(saved)
                }
              )
            end)

          {:error, {:rev_mismatch, current_rev}} ->
            document_conflict(socket, op["request_id"], current_rev)

          {:error, {:private_field_bound, names}} ->
            document_bound_field_refused(socket, op, names)

          {:error, _reason} ->
            socket
            |> put_flash(:error, gettext("Edit failed"))
            |> assign(last_paper_save_ok?: false)
            |> assign(last_paper_save_result: %{saved: false, request_id: op["request_id"]})
        end
    end
  end

  defp document_op_once(socket, doc, type, dataset, op) do
    op = stable_request_op(op, op["request_id"])
    source = Map.get(op, @server_form_source)
    opts = [if_rev: op["if_rev"], snapshot_order: document_snapshot_order(socket)]
    opts = Shared.hook_opts(socket) ++ opts

    result =
      if is_map(source) do
        Content.apply_document_block_form_once(
          doc.doc_id,
          type,
          "block_form:v1",
          source,
          dataset,
          op["request_id"],
          replay_principal_key(socket),
          fn blocks -> Blocks.resolve_block_form(blocks, source) end,
          opts
        )
      else
        Content.apply_document_block_op_once(
          doc.doc_id,
          type,
          Map.drop(op, ["if_rev", "request_id"]),
          dataset,
          op["request_id"],
          replay_principal_key(socket),
          opts
        )
      end

    case result do
      {:ok, receipt, outcome} ->
        epoch = socket.assigns.paper_snapshot_epoch
        order = Map.get(receipt, :snapshot_order)
        socket = sync_editor_blocks(socket, op["request_id"])
        socket = assign(socket, save_status: "Auto-saved", last_paper_save_ok?: true)

        result = %{
          saved: true,
          request_id: op["request_id"],
          replayed: outcome == :replayed,
          rev: receipt.rev,
          snapshot_order: if(outcome != :replayed or match?([^epoch, _], order), do: order)
        }

        assign(socket,
          last_paper_save_result: document_table_confirmation(socket, result, op)
        )

      {:error, {:source_validation, _reason}} ->
        form_validation_failed(socket, op["request_id"])

      {:error, {:rev_mismatch, current_rev}} ->
        document_conflict(socket, op["request_id"], current_rev)

      {:error, {:private_field_bound, names}} ->
        document_bound_field_refused(socket, op, names)

      {:error, _reason} ->
        socket
        |> put_flash(:error, gettext("Edit failed"))
        |> assign(last_paper_save_ok?: false)
        |> assign(last_paper_save_result: %{saved: false, request_id: op["request_id"]})
    end
  end

  # Owner ruling #21: the document editor names the refused binding instead of
  # a bare "Edit failed".
  defp document_bound_field_refused(socket, op, names) do
    socket
    |> put_flash(:error, BoundFieldGuard.message(names))
    |> assign(save_status: "Save failed")
    |> assign(last_paper_save_ok?: false)
    |> assign(last_paper_save_result: %{saved: false, request_id: op["request_id"]})
  end

  defp document_table_confirmation(socket, result, %{"op" => kind} = op)
       when kind in ["patch-table-cells", "patch-table-structure"] do
    doc = socket.assigns[:editor_doc]

    case Content.resolve_blocks_for_edit(
           doc,
           socket.assigns[:editor_type],
           socket.assigns.dataset
         ) do
      {blocks, _synth?} when is_list(blocks) ->
        table_confirmation(result, op, blocks, doc_field(doc, :rev))

      _ ->
        table_confirmation(result, op, [], doc_field(doc, :rev))
    end
  end

  defp document_table_confirmation(_socket, result, _op), do: result

  defp document_conflict(socket, request_id, current_rev) do
    previous_rev = doc_field(socket.assigns[:editor_doc], :rev)
    socket = sync_editor_blocks(socket)
    doc = socket.assigns[:editor_doc]
    rev = doc_field(doc, :rev)
    latest_rev = if rev && rev != previous_rev, do: rev, else: current_revision(current_rev)

    socket
    |> push_stored_doc(doc, socket.assigns[:editor_type])
    |> assign(last_paper_save_ok?: false)
    |> assign(
      last_paper_save_result: %{
        saved: false,
        request_id: request_id,
        conflict: true,
        current_rev: latest_rev
      }
    )
  end

  defp form_validation_failed(socket, request_id) do
    beta? = socket.assigns[:editor_view] == :form and socket.assigns[:editor_mode] == :beta
    socket = if beta?, do: sync_editor_blocks(socket), else: sync_paper_edit_doc(socket)

    rev =
      if beta?, do: doc_field(socket.assigns[:editor_doc], :rev), else: socket.assigns[:paper_rev]

    socket
    |> assign(save_status: "Save failed", last_paper_save_ok?: false)
    |> assign(
      last_paper_save_result: %{
        saved: false,
        request_id: request_id,
        rejected: "validation",
        current_rev: rev
      }
    )
  end

  defp paper_revision(n) when is_integer(n) and n >= 0, do: {:ok, n}

  defp paper_revision(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp paper_revision(_), do: :error

  # Beta revisions are opaque. Snapshot counters are scoped to this LiveView.
  defp document_snapshot_order(socket),
    do: [socket.assigns[:paper_snapshot_epoch], System.unique_integer([:monotonic, :positive])]

  defp current_revision(%{actual: actual}), do: actual
  defp current_revision(current), do: current

  defp failed_result(socket, op) do
    socket
    |> assign(save_status: "Save failed", last_paper_save_ok?: false)
    |> assign(last_paper_save_result: %{saved: false, request_id: op["request_id"]})
  end

  @doc false
  def project_editor_blocks(blocks) do
    case Content.project_block_ids_safely(blocks) do
      {:ok, projected} -> {projected, nil}
      {:error, reason} -> {[], reason}
    end
  end

  @doc false
  def resolve_editor_blocks(doc, type, dataset) do
    case Content.resolve_blocks_for_edit(doc, type, dataset) do
      {:error, reason} ->
        {[], false, reason, MapSet.new()}

      {blocks, synth?} when is_list(blocks) and is_boolean(synth?) ->
        table_ids =
          case Barkpark.Content.Papers.BlockOps.table_editor_target_ids(blocks) do
            {:ok, ids} -> ids
            {:error, _} -> MapSet.new()
          end

        {blocks, identity_error} = project_editor_blocks(blocks)
        {blocks, synth?, identity_error, table_ids}
    end
  end

  @doc false
  def sync_editor_blocks(socket, request_id \\ nil) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]
    dataset = socket.assigns.dataset

    with %{doc_id: doc_id} <- doc,
         target_doc_id = Content.draft_id(Content.published_id(doc_id)),
         {:ok, fresh} <- get_fresh_editor_doc(target_doc_id, doc_id, type, dataset, socket),
         fresh = ViewerClamp.doc(fresh, socket.assigns[:editor_schema], socket) do
      {blocks, synth?, identity_error, table_ids} = resolve_editor_blocks(fresh, type, dataset)

      assign(socket,
        editor_doc: fresh,
        editor_blocks: blocks,
        editor_table_target_ids: table_ids,
        editor_blocks_identity_error: identity_error,
        editor_mode:
          if(is_nil(identity_error), do: socket.assigns[:editor_mode] || :classic, else: :classic),
        editor_blocks_synth?: synth?,
        editor_form: Content.doc_to_form(fresh, socket.assigns[:editor_schema]),
        editor_remote_history: nil,
        editor_is_draft: Content.draft?(fresh.doc_id)
      )
      |> assign_published_twin(doc, fresh)
      |> Shared.assign_page_title()
      |> push_document_table_echo(request_id)
    else
      _ -> socket
    end
  end

  # The first edit of a published document writes its draft. The header picks
  # Publish and Discard draft from `editor_is_draft` and the published twin, as
  # it does after a Classic save; without them a Beta author saw "draft" in the
  # status and only Unpublish in the actions until a reload (task-904659f0c8145633).
  defp assign_published_twin(socket, previous, fresh) do
    if Content.draft?(fresh.doc_id) and not Content.draft?(previous.doc_id) do
      assign(socket, editor_has_published: true, published_doc: previous)
    else
      socket
    end
  end

  @doc false
  def push_document_table_echo(socket, request_id \\ nil) do
    if socket.assigns[:editor_mode] == :beta do
      doc = socket.assigns[:editor_doc]

      case Content.resolve_blocks_for_edit(
             doc,
             socket.assigns[:editor_type],
             socket.assigns.dataset
           ) do
        {raw_blocks, synth?} when is_list(raw_blocks) and is_boolean(synth?) ->
          push_table_echo(socket, raw_blocks, doc_field(doc, :rev), request_id)

        _ ->
          socket
      end
    else
      socket
    end
  end

  defp get_fresh_editor_doc(target_doc_id, original_doc_id, type, dataset, socket) do
    opts = ScopeHelpers.scope_opts(socket)

    case Content.get_document(target_doc_id, type, dataset, opts) do
      {:error, :not_found} -> Content.get_document(original_doc_id, type, dataset, opts)
      found_or_error -> found_or_error
    end
  end

  @doc false
  def paper_reorder(socket, blocks, idx, dir), do: paper_reorder(socket, blocks, idx, dir, %{})

  def paper_reorder(socket, _blocks, nil, _dir, meta), do: failed_result(socket, meta)

  def paper_reorder(socket, blocks, idx, "up", meta) when idx > 0 do
    moved = Enum.at(blocks, idx)
    displaced = Enum.at(blocks, idx - 1)

    # pdd-t2: a template-locked block holds its position — both when it is the
    # MOVED block and when it is the block the swap would DISPLACE. The UI
    # already hides/disables these controls; this guard keeps a stale click (or
    # a context-menu race) a calm no-op instead of a rejected op + error flash.
    if locked_block?(moved) or locked_block?(displaced) do
      failed_result(socket, meta)
    else
      after_id = if idx >= 2, do: Map.get(Enum.at(blocks, idx - 2), "id"), else: nil

      paper_op(
        socket,
        write_meta(
          %{"op" => "move-block", "id" => Map.get(moved, "id"), "after" => after_id},
          meta
        )
      )
    end
  end

  def paper_reorder(socket, blocks, idx, "down", meta) when idx < length(blocks) - 1 do
    moved = Enum.at(blocks, idx)
    displaced = Enum.at(blocks, idx + 1)

    if locked_block?(moved) or locked_block?(displaced) do
      failed_result(socket, meta)
    else
      anchor_id = Map.get(displaced, "id")

      paper_op(
        socket,
        write_meta(
          %{
            "op" => "move-block",
            "id" => Map.get(moved, "id"),
            "after" => anchor_id
          },
          meta
        )
      )
    end
  end

  def paper_reorder(socket, _blocks, _idx, _dir, meta), do: failed_result(socket, meta)

  defp write_meta(op, meta) do
    op
    |> Map.put("if_rev", meta["if_rev"])
    |> Map.put("request_id", meta["request_id"])
  end

  # Constructors seed request-stable trees before overrides. Retain the parent
  # ID guard here for server-minted ops; never remap client-authored identities.
  defp stable_request_op(%{@server_minted_block => true, "block" => %{} = block} = op, request_id) do
    op
    |> Map.delete(@server_minted_block)
    |> Map.put("block", request_stable_block(block, request_id))
  end

  defp stable_request_op(op, _request_id), do: Map.delete(op, @server_minted_block)

  @doc false
  def request_stable_block(block, request_id),
    do: Map.put(block, "id", Blocks.new_block_id(request_id))

  # pdd-t2: whether a block is template-locked (nil-safe for Enum.at misses).
  defp locked_block?(block), do: is_map(block) and Map.get(block, "locked") == true

  @doc false
  def sync_paper_edit_doc(socket) do
    paper = socket.assigns[:paper_doc]
    slug = paper && paper.doc_id

    case slug &&
           Content.get_paper(slug, socket.assigns.dataset, ScopeHelpers.scope_opts(socket)) do
      %{content: content} = fresh when is_map(content) ->
        blocks = Projection.read_blocks(content) || []

        socket
        |> refresh_pane_title(paper, fresh)
        |> assign(
          paper_doc: fresh,
          paper_editor_view: BpmlView.editor_view(fresh, Content.CallerContext.from_conn(socket)),
          paper_canvas_retained:
            PaperCanvas.refresh_retained(socket.assigns[:paper_canvas_retained], slug, blocks),
          paper_rev: Map.get(content, "rev") || 0,
          paper_link_details: paper_link_details(socket, fresh, blocks),
          paper_master_render: PaperMastersSeam.render_map(fresh, blocks)
        )

      _ ->
        socket
    end
  end

  # A canvas op can change the paper's title (the title block). The desk row
  # was built by `rebuild_panes/1`, which an op does not run (it would reset
  # the paper view), so the row kept the old title until a reload. Patch the
  # one row in place (task-23bff317e617928e).
  defp refresh_pane_title(socket, %{title: same}, %{title: same}), do: socket

  defp refresh_pane_title(socket, _previous, %{doc_id: doc_id} = fresh) do
    id = Content.published_id(doc_id)
    title = BarkparkWeb.Studio.PaneBuilder.display_title(fresh)

    panes =
      Enum.map(socket.assigns[:panes] || [], fn
        %{items: items} = pane when is_list(items) ->
          %{pane | items: Enum.map(items, &retitle_row(&1, id, title))}

        pane ->
          pane
      end)

    assign(socket, panes: panes)
  end

  defp retitle_row(%{type: :doc, id: id} = row, id, title), do: %{row | title: title}
  defp retitle_row(row, _id, _title), do: row

  @doc false
  def paper_top_level_blocks(socket) do
    cond do
      socket.assigns[:editor_view] == :form and socket.assigns[:editor_mode] == :beta and
          is_list(socket.assigns[:editor_blocks]) ->
        socket.assigns[:editor_blocks]

      true ->
        case socket.assigns[:paper_doc] do
          %{content: %{"blocks" => blocks}} when is_list(blocks) ->
            Content.ensure_block_ids(blocks)

          _ ->
            []
        end
    end
  end

  defp paper_link_details(socket, paper, blocks) do
    socket_scope = ScopeHelpers.scope_opts(socket)

    scope = [
      workspace_id: Map.get(paper, :workspace_id) || Keyword.get(socket_scope, :workspace_id),
      project_id: Map.get(paper, :project_id) || Keyword.get(socket_scope, :project_id),
      published_only: true
    ]

    Content.Papers.resolve_paper_link_details(blocks, socket.assigns.dataset, scope)
  end

  @doc false
  def paper_top_level_free(socket) do
    socket |> paper_top_level_blocks() |> Projection.partition() |> elem(1)
  end

  @doc false
  # Every expected `field` descriptor for the live editor block list (incl.
  # bound-and-at-cap). [] when there is no schema/Expectation.
  def paper_all_descriptors(socket) do
    case slash_expectation(socket) do
      %{layout: _} = expectation ->
        Content.all_expected_fields(
          paper_top_level_blocks(socket),
          expectation,
          socket.assigns[:editor_schema]
        )

      _ ->
        []
    end
  end

  @doc false
  def slash_insert_op(after_id, block) when is_binary(after_id) and after_id != "",
    do: %{"op" => "insert-after", "afterId" => after_id, "block" => block}

  def slash_insert_op(_after_id, block),
    do: %{"op" => "append-block", "block" => block}

  @doc false
  def expected_field_blocked?(socket, field_name) do
    case slash_expectation(socket) do
      %{layout: _} = expectation ->
        Content.expected_field_blocked?(
          paper_top_level_blocks(socket),
          expectation,
          field_name
        )

      _ ->
        false
    end
  end

  @doc false
  def slash_expectation(socket) do
    case socket.assigns[:editor_schema] do
      %Barkpark.Content.SchemaDefinition{} = schema -> Content.resolve_expectation(schema)
      _ -> nil
    end
  end

  @doc false
  def paper_block_by_id(socket, id) do
    Blocks.find_paper_block(paper_top_level_blocks(socket), id)
  end

  # ── THE READER CLAMP (task-fa27740cb3162dbd) ────────────────────────────────
  #
  # `:paper_html` is rendered by an explicit READ-ONLY arm in `components.ex`
  # (`raw(@paper_html)` inside an `<article>`, taken when `@show_editor` and
  # `@paper_block_mode` are both false — an HTML-only legacy paper, whose
  # editing lives on the paper-ingest ops endpoint). So it is a VIEW, not an
  # editor buffer, and "the editor sees the raw doc" does not cover it:
  # `LiveScope.authorize_read/4` grades an ANONYMOUS mount of a `:docs`-shared
  # desk `:share_read` — the full Studio UI, no flag — and that viewer was
  # served `content["body_html"]` byte for byte: no `Envelope.render`, no
  # visibility redaction, no `HtmlSanitizer`. The share-link static fallback
  # closed exactly this class in #14596 by routing through
  # `Content.Papers.reader_source/3`; this is the same reader, same verdicts.
  #
  # THE PREDICATE IS `write_denied?/1`, NOT A NEW ONE. A socket the write tier
  # denies is a non-editing viewer, and that is already THE single copy of the
  # rule (`Caps.write_capable?/2`, where a `share_access: :read` posture loses
  # before `caps.write` gets a vote). A write-capable socket keeps the raw read
  # — an authenticated author looking at their own document, the same stance
  # `share_link_controller.ex` writes down where it refuses to copy it. Note
  # what that leaves ALONE, honestly: a principal-LESS socket on the open
  # public-demo desk is write-capable BY DESIGN, so nothing here narrows it.
  #
  # THE CACHE IS NOT READ FOR A BLOCKS PAPER (pt-backlog-kill-the-body-html-cache).
  # On a write-capable socket, a paper whose content carries a block list opens
  # in `paper_block_mode` (`reader_paper_blocks/2` returns that same
  # `Projection.read_blocks/1` list), and the block arm renders from the blocks.
  # The `raw(@paper_html)` arm is never reached for it, so the stored
  # `body_html` cache is not read at all: `:paper_html` is `""`. Only a legacy
  # paper with no block list reads `body_html`, because there it is the source.
  @doc """
  The `body_html` this SOCKET may be shown for `paper`.

  A write-denied (non-editing) viewer gets `Content.Papers.reader_html/3`'s
  verdict — blocks rendered on this read, redacted-safe, sanitized, and `""`
  where the reader refuses to name a source at all (the never-blank arm then
  renders the honest notice). A write-capable socket reads the sanitized
  `body_html` only for a legacy paper with no block list; a blocks paper gets
  `""` because its body renders from blocks. Do not re-derive this: the three
  `:paper_html` feeds must not drift.
  """
  def reader_paper_html(socket, %{content: content} = paper) do
    cond do
      write_denied?(socket) -> reader_source_html(socket, paper)
      is_list(Projection.read_blocks(content || %{})) -> ""
      true -> editor_body_html(Map.get(content || %{}, "body_html"))
    end
  end

  def reader_paper_html(_socket, _paper), do: ""

  # ── THE WRITE-CAPABLE ARM IS STILL A VIEW (arpss-studio-legacy-body-html) ───
  #
  # The clamp above answers "what may a NON-EDITING viewer see"; it does NOT
  # answer "are these bytes safe to `raw/1` at all". Those are different
  # questions, and the write-capable arm only ever had an answer to the first.
  # `Content.Papers.reader_source/3` runs `HtmlSanitizer.sanitize/1` on EVERY
  # `body_html` it serves — no principal test — so one stored field had two
  # readers and only one of them scrubbed. That ASYMMETRY, not either path
  # alone, is the defect: whichever reader a poisoned row reaches first decides
  # whether script executes.
  #
  # SANITIZING HERE COSTS THE AUTHOR NOTHING, because `:paper_html` is never an
  # editor buffer. It feeds exactly one READ-ONLY `raw(@paper_html)` arm in
  # `components.ex` (taken when `@show_editor` and `@paper_block_mode` are both
  # false); editing a legacy HTML-only paper lives on the paper-ingest ops
  # endpoint, which re-scrubs on store. No round-trip can be truncated by this
  # — there is no round-trip.
  #
  # WHY THE STORE-TIME CHOKEPOINT IS NOT ALREADY ENOUGH. `Content.Writer`
  # scrubs `content["body_html"]` on create AND upsert, so writes made TODAY
  # are clean — but that chokepoint landed in #2340 (2026-07-10) and does not
  # reach backwards. `Plugs.PaperReaderCsp` exists precisely to catch "a
  # pre-sanitizer poisoned row" (its words) and is path-gated to the
  # `…/papers/:slug` readers — Studio is not one of them. So on THIS arm the
  # store-time pass was the only layer: no read-time scrub, no CSP. This
  # restores layer 1 on the read side and makes one field's two readers agree.
  #
  # The SAME function as the reader, deliberately — not a second sanitizer and
  # not a hand-rolled escape. The two paths differ on REDACTION (an author sees
  # their own unredacted document; a non-editing viewer gets the Envelope's
  # verdict), which is a separate axis and stays exactly as it was.
  @doc """
  Scrub a legacy `body_html` bound for the read-only `raw(@paper_html)` arm.

  `HtmlSanitizer.sanitize/1` — the same scrubber `Content.Papers.reader_source/3`
  runs — so the Studio reader and the bulldocs reader cannot drift on which
  markup is executable. Non-binary input (an absent cache) becomes `""`.
  """
  def editor_body_html(html) when is_binary(html), do: HtmlSanitizer.sanitize(html)
  def editor_body_html(_), do: ""

  @doc """
  The BLOCK body this socket may be shown for `paper` (task-e175d91d93291b10).

  The twin of `reader_paper_html/2`, same predicate and same reader. A
  write-denied (non-editing) viewer gets the `{:blocks, …}` verdict —
  Envelope-rendered and visibility-redacted — and `nil` for every other verdict,
  which drops `paper_block_mode` so the refusal is answered by the never-blank
  notice instead of the stored blocks. A write-capable socket keeps the raw
  editor source.

  `nil` and not `[]` on purpose: `is_list/1` is what `paper_block_mode` keys on,
  and `[]` would claim "a block paper with no blocks" — a blank canvas, not a
  refusal.
  """
  def reader_paper_blocks(socket, %{content: content} = paper) do
    if write_denied?(socket) do
      case Content.Papers.reader_source(
             paper,
             socket.assigns.dataset,
             ScopeHelpers.scope_opts(socket)
           ) do
        {:blocks, blocks} -> blocks
        _ -> nil
      end
    else
      Projection.read_blocks(content || %{})
    end
  end

  def reader_paper_blocks(_socket, _paper), do: nil

  # A `{:blocks, …}` verdict here means Envelope promoted a structured source
  # this pane's `Projection.read_blocks/1` did not see; `reader_html/3` renders
  # THOSE blocks (the reader's own canonical source, already visibility-redacted)
  # rather than blanking a readable paper. `:redacted_source`, `:semantic_empty`,
  # `:ambiguous_source`, … — the reader refuses to name a source, so there is
  # nothing this viewer may be shown. Falling back to the cache is precisely the
  # disclosure.
  defp reader_source_html(socket, paper) do
    case Content.Papers.reader_html(
           paper,
           socket.assigns.dataset,
           ScopeHelpers.scope_opts(socket)
         ) do
      {:ok, html} -> html
      {:error, _reason} -> ""
    end
  end

  @doc false
  def setup_paper_view(socket, %{content: content} = paper) when is_map(content) do
    retained =
      PaperCanvas.refresh_retained(
        socket.assigns[:paper_canvas_retained],
        paper.doc_id,
        content["blocks"] || []
      )

    blocks = reader_paper_blocks(socket, paper)
    rev = Map.get(content, "rev") || 0
    html = reader_paper_html(socket, paper)
    {used_by, linked, unlinked} = load_backlinks(socket, paper)
    editor_view = BpmlView.editor_view(paper, Content.CallerContext.from_conn(socket))
    missing = RefusedOps.missing?(paper) and not keeps_open_editor?(socket, paper)
    socket = assign(socket, paper_schema_missing: missing, paper_refused_key: nil)

    if is_list(blocks) do
      socket
      |> assign(
        editor_view: :paper,
        paper_doc: paper,
        paper_editor_view: editor_view,
        paper_rev: rev,
        paper_html: html,
        paper_block_mode: true,
        paper_edit_mode: false,
        paper_canvas_retained: retained,
        paper_link_details: paper_link_details(socket, paper, blocks),
        paper_masters: paper_masters(socket, paper),
        paper_masters_impl: paper_masters_impl(paper),
        paper_master_render: PaperMastersSeam.render_map(paper, blocks),
        backlinks_used_by: used_by,
        backlinks_linked: linked,
        backlinks_unlinked: unlinked
      )
      |> PaperCanvasLease.resume_socket(
        paper,
        content["blocks"] || [],
        canvas_resume_authorized?(socket, paper)
      )
      |> assign_sidebar(paper)
      # pdd-t12b: with the canvas ON (the mainline default) a block paper opens
      # straight into the always-editable editor — the read-only streamed View
      # branch is unreachable, so resolving + rendering every block into the
      # stream here is pure wasted work (paper_stream_items task-resolves under
      # the session scope since pdd-t11). Keep the stream initialized (reset to
      # empty) so the assign shape is identical; the OFF opt-out path fills it
      # exactly as before, and refetch_paper/paper-toggle-edit still refill it
      # on the paths that render it.
      |> stream(
        :paper_blocks,
        if(PaperCanvas.paper_canvas_enabled?() and not missing,
          do: [],
          else:
            paper_stream_items(
              blocks,
              socket.assigns.dataset,
              ScopeHelpers.scope_opts(socket),
              paper
            )
        ),
        reset: true
      )
      # t9: seed the LIVE task-block preview the moment the editor opens, on the
      # parallel `bp:task-preview` channel — the source `blocks` above stay
      # unresolved (D5). No-op when the canvas flag is OFF.
      |> push_task_previews()
      # pdd-t8: seed the fleet-in-canvas server paint (bp:block-html) too, so every
      # non-prose fleet block's reader HTML lands the moment the editor opens.
      |> push_block_renders()
    else
      socket
      |> assign(
        editor_view: :paper,
        paper_doc: paper,
        paper_editor_view: editor_view,
        paper_rev: rev,
        paper_html: html,
        paper_block_mode: false,
        paper_edit_mode: false,
        paper_canvas_retained: nil,
        paper_link_details: %{},
        paper_masters: nil,
        paper_masters_impl: nil,
        paper_master_render: nil,
        backlinks_used_by: used_by,
        backlinks_linked: linked,
        backlinks_unlinked: unlinked
      )
      |> assign_sidebar(paper)
      |> stream(:paper_blocks, [], reset: true)
    end
  end

  def setup_paper_view(socket, _paper), do: clear_paper_view(socket)

  # The settings can go while someone writes. Their words may exist only in the
  # open editor, so it stays: when the same paper is set up again on this page, and
  # when a page connects again with unsent words or a refusal already shown. The
  # client's hint grants no write authority and supplies no text or revision; the
  # next save is refused as before.
  defp keeps_open_editor?(socket, paper) do
    assigns = socket.assigns
    key = "#{assigns.dataset}:paper:#{paper.doc_id}"
    attempt = assigns[:paper_canvas_resume_attempt] || %{}
    open = assigns[:paper_doc]

    open? =
      assigns[:paper_schema_missing] == false and assigns[:paper_block_mode] == true and
        doc_field(open, :doc_id) == paper.doc_id and
        doc_field(open, :workspace_id) == paper.workspace_id

    unsent? = attempt[:attempted?] == true and attempt[:key] == key

    (open? or unsent? or assigns[:paper_refused_key] == key) and
      canvas_resume_authorized?(socket, paper)
  end

  @doc false
  def canvas_resume_authorized?(socket, paper) do
    doc_field(paper, :type) == Content.paper_type() and
      not write_denied?(socket) and
      not grant_target_denied?(socket, doc_field(paper, :type), doc_field(paper, :doc_id)) and
      not read_only_pane?(socket)
  end

  # Default t6 sidebar assigns when a paper opens: panel + every section open,
  # slug draft seeded from the paper's own id with its live format verdict.
  #
  # `sidebar_user_opened` is the server half of the bucket-aware inspector
  # default (charter D91). It answers ONE question the server can answer without
  # ever knowing the viewport: "has the user, on THIS paper, explicitly asked
  # for the inspector?" It seeds false on every paper open, and
  # `Handlers.Paper.sidebar_toggle_panel/1` is the only thing that raises it.
  # Components renders it as `data-user-opened` on the <aside>, and the
  # first-paint rule in root.html.heex paints the inspector closed below the
  # `wide` bucket exactly while that marker is absent. `sidebar_open` stays
  # unconditionally true and is NOT bucket-seeded on purpose: the true bucket
  # only reaches the server ~400ms after first paint, so a server-seeded close
  # would BE the flash D12 refused (measured: first paint t=20.1ms,
  # phx-connected t=419.5ms). The cascade closes it at first paint instead.
  #
  # `sidebar_open` has exactly one exception (spd-b1-pane-state-persistence):
  # a user who collapsed the inspector at `wide` gets it seeded collapsed. That
  # is NOT a server-seeded close in D12's sense — the pre-paint head script
  # stamps `data-inspector-pref="closed"` from the same localStorage key before
  # first paint, and the painted-closed rule already paints the strip, so the
  # connected render only swaps `.is-open`-painted-as-strip for `.is-collapsed`,
  # which is the same geometry. The pref reaches the socket only via
  # connect_params (Mount.init), so on the static render it is always false.
  defp assign_sidebar(socket, paper) do
    socket
    |> assign(sidebar_assigns(paper, socket.assigns[:inspector_pref_closed] == true))
    |> assign_label_suggestions()
  end

  # The registered labels the Labels editor offers (task-3a5b9cda74564d1c).
  # Fail-open to no suggestions: a registry read error must not break the pane.
  defp assign_label_suggestions(socket) do
    names =
      try do
        Barkpark.Content.TagRegistry.registered_names(
          socket.assigns.dataset,
          Shared.hook_opts(socket)
        )
      rescue
        _ -> []
      end

    assign(socket, sidebar_label_suggestions: names)
  end

  defp sidebar_assigns(paper, pref_closed?) do
    # NORMALISED through `published_id/1`, and that is not cosmetic. Since the
    # blocks branch resolves draft-first (spd-w17), a never-published paper
    # arrives here as `drafts.paper-…` — and `drafts.` is a STORAGE prefix, not
    # part of any slug. Unnormalised, the very first thing a human sees after
    # creating a document is its own Slug field painted red with "Only
    # lowercase letters, numbers, and hyphens": the product accusing the user
    # of a value the product itself wrote. The slug of a document is its
    # published id in both states.
    slug =
      case paper && Map.get(paper, :doc_id) do
        id when is_binary(id) -> Content.published_id(id)
        _ -> ""
      end

    [
      sidebar_open: not pref_closed?,
      sidebar_user_opened: false,
      sidebar_collapsed: MapSet.new(),
      sidebar_slug_draft: slug,
      sidebar_slug_feedback: PaperCanvas.slug_feedback(slug)
    ]
  end

  @doc """
  Read-only inbound-reference load for the backlinks panel. Resolves the paper's
  published id and runs the arrayOf-aware `Content.Graph.reverse_referencers/2`
  ONCE (scope + dataset bound), then partitions the single result into three
  mutually-exclusive lists via `partition_backlinks/1` (see its doc for the
  buckets).

  Returns `{[], [], []}` for a draft / unresolvable / never-referenced paper —
  the panel renders an empty state, never crashes.
  """
  def load_backlinks(socket, %{doc_id: doc_id}) when is_binary(doc_id) do
    published_id = Content.published_id(doc_id)
    opts = [dataset: socket.assigns.dataset] ++ ScopeHelpers.scope_opts(socket)

    published_id
    |> Content.Graph.reverse_referencers(opts)
    |> partition_backlinks()
  end

  def load_backlinks(_socket, _paper), do: {[], [], []}

  @doc """
  Partition one `Content.Graph.reverse_referencers/2` result into the three
  backlinks-panel sections (mutually exclusive, order-preserving):

    * `used_by` — `valueref`-kind edges (lvw-t3): the docs whose BODY
                  inline-references this doc as a canonical value — the
                  used-by / impact list. Kind wins over origin: a valueref
                  edge always carries `plugin_source: "bulldocs"` (the
                  body-walk extractor, #714) but is NOT a generic derived
                  mention.
    * `linked`  — direct schema-field reference edges (`plugin_source == nil`),
                  i.e. real "Linked mentions".
    * `derived` — the remaining plugin/derived inbound edges
                  (`plugin_source` set).

  Scoping/publish posture is inherited wholesale from `reverse_referencers/2`:
  out-of-scope referencers were already dropped fail-closed upstream (MEDIUM-5
  — no stub, no aggregate count), and the materialised edge corpus is
  published-perspective only (D1) — a draft-only referencing paper is absent
  by design, not by bug (the drafts fold is lvw-t12).
  """
  def partition_backlinks(referencers) when is_list(referencers) do
    {used_by, rest} = Enum.split_with(referencers, fn ref -> ref[:kind] == "valueref" end)
    {linked, derived} = Enum.split_with(rest, fn ref -> is_nil(ref[:plugin_source]) end)
    {used_by, linked, derived}
  end

  @doc false
  def clear_paper_view(socket) do
    if socket.assigns[:editor_view] == :paper do
      socket
      |> assign(
        editor_view: :form,
        paper_canvas_retained: nil,
        paper_doc: nil,
        paper_editor_view: nil,
        paper_rev: 0,
        paper_html: "",
        paper_block_mode: false,
        paper_edit_mode: false,
        paper_task_previews: %{},
        paper_link_details: %{},
        paper_masters: nil,
        paper_masters_impl: nil,
        paper_master_render: nil,
        backlinks_used_by: [],
        backlinks_linked: [],
        backlinks_unlinked: []
      )
      |> PaperCanvasLease.reset_socket()
      |> assign_sidebar(nil)
    else
      socket
      |> assign(
        editor_view: :form,
        paper_canvas_retained: nil,
        paper_link_details: %{},
        backlinks_used_by: [],
        backlinks_linked: [],
        backlinks_unlinked: []
      )
      |> PaperCanvasLease.reset_socket()
    end
  end

  @doc false
  def paper_stream_items(blocks, dataset, scope, paper_or_id \\ nil) do
    # The 4th argument is the open paper's document (or, for legacy callers,
    # just its id). With the document, linked master instances resolve inside
    # the paper's own tenant (task-59f078a2fd248698); with a bare id they render
    # as unavailable.
    {paper, paper_id} =
      case paper_or_id do
        %{} = paper -> {paper, paper_doc_id(paper)}
        id -> {nil, id}
      end

    # Grandfather badge (task-597ea451072da061): the SAME seam the /papers
    # reader uses — `PreGateRegister.annotate/3` on the stored (unresolved)
    # blocks, before any resolution. Register membership AND a still-refused
    # gate recheck insert ONE synthesised badge block under the byline; the
    # stored `blocks` (the save baseline) are never touched, so the badge can
    # not be saved back into the Paper.
    stored = blocks
    blocks = PreGateRegister.annotate(blocks, paper_id, stored)

    # pdd-t11 debt fix (2): resolve LIVE task/query blocks the SAME way the
    # /papers reader does — `Content.Papers.resolve_tasks_in_blocks/2`, the ONE
    # producer (doctrine rule 3). Without this, the Studio read-only VIEW render
    # left a paper's embedded board/list/roadmap as an empty query block while
    # the public reader showed real `bp` rows. Session-tenant scoped + fail-closed
    # (a nil workspace resolves ZERO rows in the task resolver's scoped read,
    # never a cross-tenant leak). DISPLAY-ONLY (D5): this feeds the render stream
    # only — the paper_doc's stored `blocks` (the save baseline the canvas diffs
    # against) stay UNresolved, so a save right after a view never freezes a stale
    # snapshot into the doc (D3 byte-stability). An author-pinned literal snapshot
    # (no `query`) is left untouched, so plugin-off papers still render. The
    # reader's seam answers from the boot load order only; Studio also honours
    # the workspace's plugin enablement (`PaperTaskSeam`, task-f4d19b64198780b6),
    # so a workspace with Tasks disabled gets the same explicit placeholder here
    # as in the editor preview.
    blocks =
      if PaperTaskSeam.resolver(Keyword.get(scope, :workspace_id)),
        do: Content.Papers.resolve_tasks_in_blocks(blocks, scope, dataset),
        else: TaskResolver.mark_unavailable(blocks)

    resolver = fn value, ref_type -> Content.reference_title(value, ref_type, dataset, scope) end

    codelist_resolver = fn plugin, codelist_id, code ->
      Content.codelist_label(plugin, codelist_id, code)
    end

    # Pre-resolve every wikilink target ONCE so the view-mode render emits
    # navigable <a> links for resolved targets (unresolved → the dotted span).
    wikilinks = Content.resolve_wikilinks_in_blocks(blocks, dataset, scope)

    # Pre-resolve every note-embed (`![[note]]`) target ONCE so the view-mode
    # render transcludes the target paper's HTML (unresolved → broken-embed
    # fallback). Mirrors the wikilinks wiring; one-level + cycle-safe (each
    # target renders with an empty embed map — see resolve_embeds_in_blocks/3).
    embeds = Content.resolve_embeds_in_blocks(blocks, dataset, scope)

    # Pre-resolve every inline valueref (target, field) pair ONCE so the
    # view-mode render shows the CURRENT canonical value (unresolved → the
    # node's pinned fallback literal). Studio's own per-request live view;
    # this palette never feeds a shared cache (wire §5). With no
    # `:caller_context` in `scope` the resolution runs as the anonymous
    # principal — fail closed.
    values = Content.resolve_values_in_blocks(blocks, dataset, scope)

    opts = %{
      ref_resolver: resolver,
      codelist_resolver: codelist_resolver,
      style: :article,
      wikilinks: wikilinks,
      embeds: embeds,
      values: values,
      # Linked master instances (task-59f078a2fd248698): resolved per read in
      # the paper's tenant, batched; `%{}` without masters or without the plugin.
      masters: PaperMastersSeam.render_map(paper, blocks),
      # lvw-t2 (D4): Studio's OWN per-request view is the one surface carrying
      # the accept-baseline control on DRIFTED valuerefs (the walker gates the
      # button on this flag AND state == "drift"). The body_html cache, delta
      # frames, and the public reader never set it, so the control cannot
      # leak into shared caches or anonymous HTML.
      valueref_accept: true
    }

    # The renderer's own words in the workspace locale (task-8e96278fc4ee7097).
    opts = BarkparkWeb.StudioLocale.pd_opts(opts)

    blocks
    |> Enum.with_index()
    |> Enum.map(fn {block, index} ->
      %{id: paper_stream_block_id(block, index), html: Render.render_block(block, opts)}
    end)
  end

  # The pane doc's id for the pre-gate register lookup (a `%Content.Document{}`
  # or a plain map); nil when there is no paper — the register answers nil too.
  @doc false
  def paper_doc_id(%{doc_id: doc_id}) when is_binary(doc_id), do: doc_id
  def paper_doc_id(%{"doc_id" => doc_id}) when is_binary(doc_id), do: doc_id
  def paper_doc_id(_), do: nil

  @doc false
  def paper_stream_block_id(block, index) do
    case Map.get(block, "id") do
      id when is_binary(id) and id != "" -> id
      _ -> "block-#{index}"
    end
  end

  @doc false
  def paper_block_dom_id(id), do: "paper_blocks-#{id}"

  @doc false
  def paper_gap?(last_rev, incoming_rev)
      when is_integer(last_rev) and is_integer(incoming_rev) do
    incoming_rev != last_rev + 1
  end

  def paper_gap?(_last, _incoming), do: true

  @doc false
  def apply_paper_delta(socket, %{op_kind: "remove-block", block_id: id} = frame) do
    socket
    |> stream_delete_by_dom_id(:paper_blocks, paper_block_dom_id(id))
    |> assign(:paper_rev, frame.rev)
    |> assign(:paper_block_mode, true)
  end

  def apply_paper_delta(
        socket,
        %{op_kind: kind, block_id: id, fragment_html: html, position: pos} = frame
      )
      when kind in ["append-block", "insert-after"] and is_integer(pos) do
    socket
    |> stream_insert(:paper_blocks, %{id: id, html: html}, at: pos)
    |> assign(:paper_rev, frame.rev)
    |> assign(:paper_block_mode, true)
  end

  def apply_paper_delta(
        socket,
        %{op_kind: "move-block", block_id: id, fragment_html: html, position: pos} = frame
      )
      when is_integer(pos) do
    socket
    |> stream_delete_by_dom_id(:paper_blocks, paper_block_dom_id(id))
    |> stream_insert(:paper_blocks, %{id: id, html: html}, at: pos)
    |> assign(:paper_rev, frame.rev)
    |> assign(:paper_block_mode, true)
  end

  # A canvas batch (apply_paper_block_ops) broadcasts ONE frame with op_kind: :batch
  # and fragment_html: nil — it carries NO per-block fragment (the batch re-syncs the
  # whole paper_doc via sync_paper_edit_doc, and the editing LV is itself subscribed to
  # the doc topic so it receives its own batch frame). The catch-all below would treat
  # it as a per-block delta and stream_insert a {id, html: nil} :paper_blocks row — a
  # null-html item + a redundant re-render, latent corruption if that stream is ever
  # rendered (mode toggle / refetch). It is a NO-OP for the per-block stream; only track
  # the rev so paper_gap?/2 stays accurate. (op_kind: :batch is an ATOM; the per-block
  # kinds matched above are strings, so this clause never shadows them.)
  def apply_paper_delta(socket, %{op_kind: :batch} = frame) do
    assign(socket, :paper_rev, frame.rev)
  end

  def apply_paper_delta(socket, %{block_id: id, fragment_html: html} = frame) do
    socket
    |> stream_insert(:paper_blocks, %{id: id, html: html})
    |> assign(:paper_rev, frame.rev)
    |> assign(:paper_block_mode, true)
  end

  @doc false
  def refetch_paper(socket) do
    paper = socket.assigns[:paper_doc]
    slug = paper && paper.doc_id
    dataset = socket.assigns.dataset

    # SCOPED, not global. `Content.get_paper/2` with no opts is an EXPLICIT
    # GLOBAL read (see its @doc) — on a tenant desk it answers `nil` for the
    # very paper the pane is showing, so this refetch was a silent no-op there
    # (measured: the read-only re-feed below kept a stale body). Threading the
    # socket's own scope is both the fix for that and the tenancy boundary this
    # read should always have had.
    case slug && Content.get_paper(slug, dataset, ScopeHelpers.scope_opts(socket)) do
      nil ->
        socket

      paper ->
        content = paper.content || %{}

        socket =
          assign(socket,
            paper_doc: paper,
            paper_editor_view:
              BpmlView.editor_view(paper, Content.CallerContext.from_conn(socket)),
            paper_rev: Map.get(content, "rev") || 0
          )

        case reader_paper_blocks(socket, paper) do
          blocks when is_list(blocks) ->
            socket
            |> stream(
              :paper_blocks,
              paper_stream_items(
                blocks,
                dataset,
                ScopeHelpers.scope_opts(socket),
                paper
              ),
              reset: true
            )
            |> assign(:paper_link_details, paper_link_details(socket, paper, blocks))
            |> assign(:paper_master_render, PaperMastersSeam.render_map(paper, blocks))
            |> assign(:paper_block_mode, true)

          _ ->
            socket
            |> assign(:paper_html, reader_paper_html(socket, paper))
            |> assign(:paper_link_details, %{})
            |> assign(:paper_block_mode, false)
        end
    end
  end
end
