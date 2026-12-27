defmodule BarkparkWeb.BulldocsLive.Edit do
  @moduledoc """
  Edit mode for the paper reader (`BarkparkWeb.BulldocsLive`) — slice 2 of the
  "Edit on the link" epic (task-633d25cac4262afc, epic task-a19eeb215f653529).

  Slice 1 taught the reader WHO is viewing (`BarkparkWeb.PaperViewer` assigns
  `:viewer` and `:can_edit?`). This module is WHAT they may do: when
  `@can_edit?` is true the reader offers an Edit toggle that mounts the EXISTING
  Studio Beta block editor
  (`BarkparkWeb.Studio.StudioLive.Components.PaperEditor.paper_block_editor/1`)
  over the same paper surface, and every edit routes through the ONE op path
  (`Content.apply_paper_block_op/4` / `apply_paper_block_ops/4`). No second
  write path, no new storage.

  ## The gate

  `attach_gate/1` attaches a `:handle_event` lifecycle hook that HALTS every
  event in `@edit_events` unless `socket.assigns[:can_edit?] == true`, flashing
  the same refusal for all of them. `rail-select`, `open-diff` and `close-diff`
  are pure socket-local reads and pass through untouched.

  The SAME hook carries a second, weaker gate: `@reader_write_events` —
  `paper-action`, `simplify-request`, `simplify-accept`, `simplify-reject`.
  These are the reader's own controls; they do not edit the document, but each
  one PERSISTS a `paper_events` row (`Events.create_event/1`, stamped with the
  paper's own scope). On the flat public `/papers/:slug` surface there is no
  auth `on_mount`, so before this gate an anonymous visitor could push them and
  mutate the paper's event history. Ruling (task
  `arpss-bulldocs-anon-paper-event-write-ruling`, 2026-09-10): anonymous
  visitors are READ ONLY on the public reader. These four now REQUIRE a
  principal — `principal?/1` — and fail closed on an anonymous socket.

  The two gates are deliberately different strengths. `@edit_events` needs
  `:can_edit?` (write authority on the paper's OWN workspace); the reader
  controls need only that SOMEONE identifiable is behind the socket, because
  the row they write is an expression of reader intent, not a document write.
  A read-only api token may therefore request a Simplify and may not edit.

  The gate is keyed on `:can_edit?` and NOTHING ELSE. In particular it does not
  reuse `BarkparkWeb.Studio.Caps.write_capable?/2`: that predicate deliberately
  lets a principal-LESS socket through for Studio's public-demo posture, which
  on a public reader is precisely the anonymous visitor we must refuse.
  `:can_edit?` is `PaperViewer.can_edit?/2` — `Tenancy.Auth.authorize/3` with
  action `:write` on the paper's OWN workspace — and it is fail-closed.

  Because the hook halts BEFORE `handle_event/3`, no `paper-*` clause in
  `BulldocsLive` is reachable by a denied socket. The write functions here
  re-check `can_edit?` anyway (`writable?/1`), so a future caller that reaches
  them without the hook still cannot write.

  ## Canvas contract

  The reader carries the fetched paper as `:paper_doc`, allowing it to reuse
  Studio's continuous-canvas echo, task-preview, and server-rendered block paint
  helpers without a second protocol. It wires slash insertion, optional-slot
  materialization, callout folding, and scoped wikilink/tag autocomplete in
  addition to the core op events. Item-share editors receive empty autocomplete
  results because their grant binds one paper and does not grant dataset-wide
  discovery. Events that require Studio-only pane/schema state remain gated and
  fall through as calm no-ops for a permitted reader.

  ## State

  `:editing?`, `:edit_blocks` (the paper's TOP-LEVEL block list), `:paper_rev`,
  `:save_status`, `:paper_halt`, `:task_previews`. `sync/1` re-derives the
  blocks from storage after every accepted op; `BulldocsLive.refetch/1` calls
  `sync/2` so a broadcast-driven reload keeps the editor buffer honest.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, put_flash: 3, connected?: 1]

  alias Barkpark.{Auth, Content}
  alias Barkpark.Content.PaperAccess
  alias Barkpark.Content.Papers.BpmlView
  alias BarkparkWeb.PaperActor
  alias BarkparkWeb.PaperPresence
  alias BarkparkWeb.PaperViewer
  alias BarkparkWeb.Plugs.TasksScope
  alias BarkparkWeb.Presence
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.StudioLive.{Blocks, Shared}
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper, as: SharedPaper

  @server_minted_block :__server_minted_block__

  # The `action` string stamped on the revision every reader edit now writes.
  # Free-form by contract (`:revision_action` already carries
  # "valueref-accept-baseline" / "valueref-writeback"), and deliberately NOT
  # "update": history should be able to say that this change arrived through
  # the shared link rather than through Studio, because that is exactly the
  # distinction slice 4 exists to make visible.
  @revision_action "edit-on-link"

  # Every `paper-*` event Studio wires. Membership here means "an edit event":
  # refused for a socket without `:can_edit?`, whether or not the reader wires
  # a handler for it. Keep in sync with studio_live.ex's paper-* clauses.
  @edit_events ~w(
    paper-toggle-edit
    paper-op
    paper-ops
    paper-history-step
    paper-edit-block
    paper-block-autosave
    paper-add-block
    paper-delete-block
    paper-move-block
    paper-move-block-to
    task-preview-refresh
    paper-materialize-slot
    paper-slash-insert
    paper-wikilink-search
    paper-tag-search
    paper-add-property
    paper-unbind-property
    paper-callout-fold
    paper-valueref-inspect
    paper-publish
  )

  # The reader's OWN controls: they persist a `paper_events` row rather than
  # editing the document, so they need a principal but not write authority.
  # Derived from the code, not from a filing: `grep -n 'Events.create_event'
  # bulldocs_live.ex` has exactly three call sites, reachable from exactly
  # these four `handle_event/3` clauses (`simplify-accept` / `simplify-reject`
  # share one through `record_simplify_decision/3`). There is no fifth writer.
  @reader_write_events ~w(
    paper-action
    simplify-request
    simplify-accept
    simplify-reject
  )

  # One vocabulary for every refusal, whichever event asked.
  @denial "You don't have access to do that."

  # The anonymous refusal for the reader controls. Distinct copy: the visitor
  # is not denied on authority, she is simply not identified yet.
  @anon_denial "Sign in to act on this paper."

  @doc "The event names the gate refuses without `:can_edit?`."
  @spec edit_events() :: [String.t()]
  def edit_events, do: @edit_events

  @doc "The refusal copy every denied edit event gets."
  @spec denial() :: String.t()
  def denial, do: @denial

  @doc """
  The reader-control events that PERSIST a `paper_events` row and therefore
  require a principal.
  """
  @spec reader_write_events() :: [String.t()]
  def reader_write_events, do: @reader_write_events

  @doc "The refusal copy an anonymous socket gets for a reader-control event."
  @spec anon_denial() :: String.t()
  def anon_denial, do: @anon_denial

  @doc """
  Whether SOMEONE identifiable is behind this socket: a signed-in user or an
  API token. A share viewer (`%{kind: :share}`, section share or item link,
  read or edit) arrives with neither and is NOT a principal here — owner
  ruling #30 Q6 (2026-10-03): reader requests are a signed-in act, and the
  2026-09-10 ruling already makes anonymous read-only. An edit link still
  edits (that gate is `:can_edit?`, not this one).

  `BarkparkWeb.PaperViewer.on_mount(:viewer, …)` resolves every credential a
  browser can arrive with and summarises it as `:viewer`; `:anonymous` is what
  a mount with no credential at all gets, and it is also what
  `BulldocsLive.mount/3` falls back to when the hook never ran. Fail-closed on
  every other shape: a missing, nil, or unrecognised `:viewer` is NOT a
  principal.
  """
  @spec principal?(map()) :: boolean()
  def principal?(assigns) when is_map(assigns) do
    case Map.get(assigns, :viewer) do
      %{kind: kind} when kind in [:user, :token] -> true
      _ -> false
    end
  end

  def principal?(_assigns), do: false

  @doc """
  Seed the edit-mode assigns from the mounted paper. Always called, for every
  viewer: the anonymous render never reads them, but a nil assign would crash a
  later `@editing?` check.
  """
  def defaults(socket, paper) do
    socket
    |> assign(:editing?, false)
    |> assign(:paper_canvas_retained, nil)
    |> assign(:edit_blocks, blocks_of(paper))
    |> assign(:paper_doc, paper)
    |> assign(:paper_editor_view, editor_view(socket, paper))
    |> assign(:paper_rev, rev_of(paper))
    # Empty here on purpose: the SAME mount's `assign_block_mode/4` always
    # assigns this map (the resolved cards in block mode, `%{}` otherwise), so
    # resolving it here was a read whose result was always thrown away.
    |> assign(:paper_link_details, %{})
    |> assign(:save_status, "")
    |> assign(:last_save_ok?, true)
    |> assign(:paper_halt, nil)
    |> assign(:task_previews, %{})
  end

  @doc """
  Attach the reader event gate. Halts every `@edit_events` member for a socket
  whose `:can_edit?` is not exactly `true`, and every `@reader_write_events`
  member for a socket with no principal; passes everything else through.
  """
  def attach_gate(socket) do
    attach_hook(socket, :paper_edit_gate, :handle_event, &gate/3)
  end

  defp gate(event, _params, socket) when is_binary(event) do
    cond do
      event in @edit_events and socket.assigns[:can_edit?] != true ->
        {:halt, put_flash(socket, :error, @denial)}

      event in @reader_write_events and not principal?(socket.assigns) ->
        {:halt, put_flash(socket, :error, @anon_denial)}

      true ->
        {:cont, socket}
    end
  end

  defp gate(_event, _params, socket), do: {:cont, socket}

  # ── toggle ──────────────────────────────────────────────────────────────────

  @doc """
  Flip in/out of edit mode. Entering re-reads the paper so the editor opens on
  the stored blocks, not on a buffer that a broadcast may have left behind.
  """
  def toggle(socket, resume? \\ false) do
    cond do
      not writable?(socket) ->
        refuse(socket)

      not resume? and socket.assigns[:editing?] != true and
          SharedPaper.RefusedOps.missing?(socket.assigns[:paper_doc]) ->
        assign(socket, :paper_schema_missing, true)

      socket.assigns[:editing?] == true and
          (is_binary(socket.assigns[:paper_halt]) or socket.assigns[:last_save_ok?] == false) ->
        socket

      true ->
        editing? = socket.assigns[:editing?] != true

        socket =
          socket
          |> assign(:editing?, editing?)
          |> BarkparkWeb.PaperCanvasLease.reset_socket()
          # Slice 4: tell the room. The presence meta's `editing?` is what puts
          # the dot next to a name in `#paper-presence`, so it must flip on the
          # SAME event that flips the mode — not on the first op, which may never
          # come.
          |> update_presence_editing(editing?)

        if editing?, do: socket |> sync() |> refresh_canvas(), else: socket
    end
  end

  # ── the ONE op path ─────────────────────────────────────────────────────────

  @doc """
  Apply ONE `DocPatchOp` with the socket's tenant scope. Request-identified
  writes use the exact-once batch facade with one op; the unidentified legacy
  seam retains the single-op primitive. Result mapping matches the Studio pane
  (`Studio.StudioLive.Shared.Paper.paper_pane_op/2`).
  """
  def apply_op(socket, %{"op" => _} = op) do
    request_id = op["request_id"]
    socket = failed_save(socket, request_id)

    if is_binary(request_id) do
      apply_op_once(socket, op, request_id)
    else
      apply_unidentified_op(socket, op)
    end
  end

  def apply_op(socket, op), do: failed_save(socket, is_map(op) && op["request_id"])

  defp apply_op_once(socket, op, request_id) do
    form_source = Map.get(op, :__server_block_form_source__)
    op = stable_request_op(op, request_id)

    case apply_ops(
           socket,
           [Map.drop(op, ["if_rev", "request_id", :__server_block_form_source__])],
           request_id,
           op["if_rev"],
           {:ok, nil},
           form_source
         ) do
      {:ok, socket, receipt, outcome} ->
        result = receipt_result(receipt, request_id, outcome)

        assign(
          socket,
          :last_save_result,
          SharedPaper.table_confirmation(
            result,
            op,
            blocks_of(socket.assigns[:paper_doc]),
            socket.assigns[:paper_rev]
          )
        )

      {:error, socket} ->
        socket
    end
  end

  defp apply_unidentified_op(socket, op) do
    socket = refresh_authorization(socket)

    cond do
      not authorized_writer?(socket) ->
        refuse_save(socket, nil)

      not is_binary(socket.assigns[:slug]) ->
        socket

      revision(op["if_rev"]) == :error ->
        socket

      true ->
        {:ok, if_rev} = revision(op["if_rev"])

        socket.assigns.slug
        |> Content.apply_paper_block_op(
          Map.drop(op, ["if_rev", "request_id", @server_minted_block]),
          socket.assigns[:dataset],
          write_opts(socket) ++ [if_rev: if_rev]
        )
        |> handle_result(socket, nil)
    end
  end

  @doc """
  Apply an ORDERED batch of ops atomically through
  `Content.apply_paper_block_ops/4`. A non-list or empty batch is a quiet
  no-op, exactly as the Studio batch seam guards it.
  """
  def apply_ops(socket, ops) when is_list(ops) and ops != [] do
    socket = refresh_authorization(socket)

    cond do
      not authorized_writer?(socket) ->
        refuse_save(socket, nil)

      not is_binary(socket.assigns[:slug]) ->
        socket

      true ->
        socket.assigns.slug
        |> Content.apply_paper_block_ops(
          ops,
          socket.assigns[:dataset],
          write_opts(socket) ++ [if_rev: socket.assigns[:paper_rev]]
        )
        |> handle_result(socket)
    end
  end

  def apply_ops(socket, _ops) do
    socket
    |> assign(:save_status, "Save failed")
    |> assign(:last_save_ok?, false)
  end

  @doc "Apply one request-identified canvas batch exactly once."
  def apply_ops(socket, ops, request_id, supplied_rev) do
    apply_ops(socket, ops, request_id, supplied_rev, {:ok, nil})
  end

  def apply_ops(socket, ops, request_id, supplied_rev, context_result) do
    apply_ops(socket, ops, request_id, supplied_rev, context_result, nil)
  end

  defp apply_ops(socket, ops, request_id, supplied_rev, context_result, form_source) do
    socket = refresh_authorization(socket)
    paper = socket.assigns[:paper_doc]
    slug = socket.assigns[:slug]
    assigns = socket.assigns

    cond do
      not authorized_writer?(socket) ->
        {:error, refuse_save(socket, request_id)}

      not (is_binary(slug) and is_list(ops) and ops != []) ->
        {:error, failed_save(socket, request_id)}

      revision(supplied_rev) == :error ->
        {:error, failed_save(socket, request_id)}

      not match?({:ok, _context}, context_result) ->
        {:error, failed_save(socket, request_id)}

      true ->
        {:ok, if_rev} = revision(supplied_rev)
        {:ok, context} = context_result

        opts =
          write_opts(socket) ++
            [if_rev: if_rev, contextual_history: true] ++
            if(context, do: [canvas_run_context: context], else: [])

        # Slice 4: the exactly-once seam is the one the SHIPPED editor drives —
        # `bp-paper-editor-hooks.js` stamps a `request_id` on every mutation — so
        # the attribution opts belong here, not only on the unidentified legacy
        # seam below. `write_opts/1` is `ScopeHelpers.scope_opts/1` plus the
        # three things a reader edit owes history (`:caller_context`,
        # `:revision_action`, `:actor_user_id`); dropping to the bare scope here
        # would leave every real reader edit unattributed while the tests that
        # drive the legacy seam stayed green.
        result =
          if is_map(form_source) and BarkparkWeb.PaperCanvasLease.pending?(socket) do
            {:error, :idempotency_replay_required}
          else
            apply_paper_ops_once(
              assigns,
              slug,
              ops,
              form_source,
              socket.assigns[:dataset],
              request_id,
              opts
            )
          end

        case result do
          {:ok, receipt, outcome} ->
            # One access row per ACCEPTED op, exactly as the legacy seam records
            # it in `handle_result/3`. A REPLAY changed nothing about the paper —
            # it is an acknowledgement of a write that already happened and
            # already has its row — so it does not write a second one.
            if outcome != :replayed, do: record_edit(socket)

            socket =
              socket
              |> sync()
              |> SharedPaper.retain_canvas_insertions(
                slug,
                doc_field(paper, :content),
                context,
                ops,
                outcome
              )
              |> reconcile_canvas(request_id)
              |> assign(:save_status, "Auto-saved")
              |> assign(:last_save_ok?, true)
              |> assign(:paper_halt, nil)

            {:ok, socket, receipt, outcome}

          {:error, {:source_validation, _reason}} ->
            {:error, failed_save(socket, request_id, :validation)}

          {:error, reason} ->
            {:error, handle_result({:error, reason}, socket, request_id)}
        end
    end
  end

  defp apply_paper_ops_once(assigns, slug, ops, form_source, dataset, request_id, opts) do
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
        replay_principal_key(assigns),
        resolver,
        opts
      )
    else
      Content.apply_paper_block_ops_once(
        slug,
        ops,
        dataset,
        request_id,
        replay_principal_key(assigns),
        opts
      )
    end
  end

  # ContextualHistory checks the exact field against the saved receipt.
  # Other fields may have advanced, so check current visibility and if_rev.
  @doc "Apply one opaque, request-identified contextual history step."
  def apply_history_step(socket, params) do
    socket = refresh_authorization(socket)
    request_id = is_map(params) && Map.get(params, "request_id")

    with :ok <- validate_history_step_params(params),
         assigns <- socket.assigns,
         slug when is_binary(slug) <- socket.assigns[:slug],
         :ok <- authorize_history_step(socket),
         {:ok, if_rev} <- revision(params["if_rev"]),
         principal when is_binary(principal) <- replay_principal_key(assigns),
         {:ok, receipt, outcome} <-
           Content.apply_paper_contextual_history_once(
             slug,
             params["history_ref"],
             params["action"],
             socket.assigns[:dataset],
             request_id,
             principal,
             write_opts_from_assigns(assigns) ++ [if_rev: if_rev, bpml_view: :history]
           ) do
      if outcome != :replayed, do: record_edit(socket)

      socket =
        if outcome == :replayed do
          socket
        else
          socket
          |> sync()
          |> reconcile_canvas(request_id)
          |> assign(:paper_halt, nil)
        end

      socket
      |> assign(:save_status, "Auto-saved")
      |> assign(:last_save_ok?, true)
      |> assign(:last_save_result, history_receipt_result(receipt, request_id, outcome))
    else
      {:error, :denied} ->
        failed_history_step(socket, request_id, :history_unavailable, true)

      nil ->
        failed_history_step(socket, request_id, :invalid_history_request)

      :error ->
        failed_history_step(socket, request_id, :invalid_history_request)

      {:error, {:view_refused, _} = reason} ->
        if SharedPaper.RefusedOps.missing_view?(reason, socket.assigns[:paper_doc]),
          do: refuse_ops(socket, "Edit failed", request_id, reason),
          else: failed_history_step(socket, request_id, history_error_code(reason))

      {:error, reason} ->
        failed_history_step(socket, request_id, history_error_code(reason))

      _invalid ->
        failed_history_step(socket, request_id, :invalid_history_request)
    end
  end

  # ── the MVP editor events, each mapping to exactly ONE op ───────────────────

  @doc "Form submit / autosave on one block → a `patch-block` op."
  def edit_block(socket, %{"block_id" => id, "request_id" => request_id} = params)
      when is_binary(id) and is_binary(request_id) do
    source = Blocks.block_form_source(params)
    op = %{"op" => "patch-block", "id" => id, :__server_block_form_source__ => source}
    apply_op(socket, write_meta(op, params))
  end

  def edit_block(socket, %{"block_id" => id} = params) when is_binary(id) do
    case Blocks.validate_block_patch(block_by_id(socket, id), params) do
      {:ok, patch} ->
        apply_op(
          socket,
          write_meta(%{"op" => "patch-block", "id" => id, "patch" => patch}, params)
        )

      {:error, _reason} ->
        failed_save(socket, params["request_id"], :validation)
    end
  end

  def edit_block(socket, params), do: failed_save(socket, is_map(params) && params["request_id"])

  @doc "The `+ Add block` form → `insert-after` when anchored, else `append-block`."
  def add_block(socket, %{"block-type" => type} = params) when is_binary(type) do
    new = Blocks.default_block(type, Blocks.new_block_id(params["request_id"]))

    op =
      case params["after-id"] do
        after_id when is_binary(after_id) and after_id != "" ->
          %{"op" => "insert-after", "afterId" => after_id, "block" => new}

        _ ->
          %{"op" => "append-block", "block" => new}
      end

    apply_op(socket, write_meta(server_minted_block(op), params))
  end

  def add_block(socket, params), do: failed_save(socket, is_map(params) && params["request_id"])

  @doc """
  Delete one block → a `remove-block` op. A template-locked block is a calm
  no-op (its control is hidden; only a stale DOM or a crafted event gets here),
  mirroring the Studio handler rather than emitting a server-rejected op.
  """
  def delete_block(socket, %{"id" => id} = params) when is_binary(id) do
    if locked_block_id?(socket, id) do
      failed_save(socket, params["request_id"])
    else
      apply_op(socket, write_meta(%{"op" => "remove-block", "id" => id}, params))
    end
  end

  def delete_block(socket, params),
    do: failed_save(socket, is_map(params) && params["request_id"])

  @doc "The ▲/▼ controls → a top-level `move-block` op."
  def move_block(socket, %{"id" => id, "dir" => dir} = params) when is_binary(id) do
    blocks = socket.assigns[:edit_blocks] || []
    idx = Enum.find_index(blocks, fn b -> Map.get(b, "id") == id end)

    reorder(socket, blocks, idx, dir, params)
  end

  def move_block(socket, params), do: failed_save(socket, is_map(params) && params["request_id"])

  @doc """
  Drag-and-drop → the same `move-block` op the ▲/▼ buttons emit. A locked block
  never moves.
  """
  def move_block_to(socket, %{"id" => id} = params) when is_binary(id) do
    after_id =
      case params["after-id"] do
        a when is_binary(a) and a != "" -> a
        _ -> nil
      end

    if locked_block_id?(socket, id) do
      failed_save(socket, params["request_id"])
    else
      apply_op(
        socket,
        write_meta(%{"op" => "move-block", "id" => id, "after" => after_id}, params)
      )
    end
  end

  def move_block_to(socket, params),
    do: failed_save(socket, is_map(params) && params["request_id"])

  @doc "Refresh the canvas' display-only task previews and server-rendered block HTML."
  def refresh_canvas(socket) do
    if writable?(socket) do
      socket
      |> Shared.push_task_previews()
      |> Shared.push_block_renders()
      |> then(fn refreshed ->
        assign(refreshed, :task_previews, socket_task_previews(refreshed))
      end)
    else
      refuse(socket)
    end
  end

  @doc "Echo confirmed blocks and repaint display-only canvas content after a refetch."
  def reconcile_canvas(socket, request_id \\ nil) do
    if writable?(socket) and socket.assigns[:editing?] == true do
      socket
      |> SharedPaper.push_canvas_echo(request_id)
      |> refresh_canvas()
    else
      socket
    end
  end

  @doc "Materialize one supported optional template slot through the canonical op path."
  def materialize_slot(socket, %{"kind" => kind} = params) do
    case materialize_slot_block(kind, Blocks.new_block_id(params["request_id"])) do
      nil ->
        failed_save(socket, params["request_id"])

      block ->
        op =
          case params["after"] do
            after_id when is_binary(after_id) and after_id != "" ->
              %{"op" => "insert-after", "afterId" => after_id, "block" => block}

            _ ->
              %{"op" => "append-block", "block" => block}
          end

        apply_op(socket, write_meta(server_minted_block(op), params))
    end
  end

  def materialize_slot(socket, params),
    do: failed_save(socket, is_map(params) && params["request_id"])

  @doc "Insert a slash-menu block after its anchor, or append it for a blank anchor."
  def slash_insert(socket, %{"type" => type} = params) when is_binary(type) do
    id = Blocks.new_block_id(params["request_id"])

    block =
      type
      |> Blocks.default_block(id)
      |> maybe_put_field_name(params)
      |> maybe_merge_callout_shortcut(type, params)

    apply_op(
      socket,
      write_meta(server_minted_block(Shared.slash_insert_op(params["afterId"], block)), params)
    )
  end

  def slash_insert(socket, params),
    do: failed_save(socket, is_map(params) && params["request_id"])

  @doc "Persist a callout's native details fold state through one patch-block op."
  def callout_fold(socket, %{"block_id" => id} = params) when is_binary(id) do
    apply_op(
      socket,
      write_meta(
        %{
          "op" => "patch-block",
          "id" => id,
          "patch" => %{"collapsed" => Map.get(params, "collapsed") == true}
        },
        params
      )
    )
  end

  def callout_fold(socket, params),
    do: failed_save(socket, is_map(params) && params["request_id"])

  # ── buffer derivation ───────────────────────────────────────────────────────

  @doc """
  Re-read the paper through the reader's own scoped fetch and re-derive the
  editor buffer. Called after every accepted op.
  """
  def sync(socket) do
    paper =
      BarkparkWeb.BulldocsLive.fetch_paper(
        socket.assigns[:slug],
        socket.assigns[:reader_scope],
        socket.assigns[:dataset]
      )

    sync(socket, paper)
  end

  @doc "Re-derive the editor buffer from an already-loaded paper document."
  def sync(socket, paper) do
    socket
    |> assign(
      :paper_canvas_retained,
      BarkparkWeb.Studio.StudioLive.PaperCanvas.refresh_retained(
        socket.assigns[:paper_canvas_retained],
        doc_field(paper, :doc_id),
        blocks_of(paper)
      )
    )
    |> assign(:edit_blocks, blocks_of(paper))
    |> assign(:paper_doc, paper)
    |> assign(:paper_editor_view, editor_view(socket, paper))
    |> assign(:paper_rev, rev_of(paper))
    |> assign(:paper_link_details, paper_link_details(socket, paper))
  end

  @doc "Find a block by id anywhere in the editor buffer (recurses sections)."
  def block_by_id(socket, id) do
    socket.assigns[:edit_blocks]
    |> Kernel.||([])
    |> Content.ensure_block_ids()
    |> Blocks.find_paper_block(id)
  end

  defp paper_link_details(socket, paper) do
    reader_scope = socket.assigns[:reader_scope] || []

    # Flat /papers routes have no URL scope. Preserve the same tenant boundary
    # as the reader after a save, using the freshly fetched Paper as authority.
    workspace_id =
      (paper && paper.workspace_id) || Keyword.get(reader_scope, :workspace_id) ||
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: id} -> id
          _ -> nil
        end

    dataset = socket.assigns[:dataset] || Content.paper_default_dataset()
    blocks = blocks_of(paper)

    # The cards print the linked papers' description / event_type, so they
    # read them as the anonymous reader does: through `Envelope.render/3`
    # under the paper schema (task-e5c77251c2de9c81). Looked up only when the
    # buffer actually carries a paper-links ref.
    paper_schema =
      if Content.Papers.paper_link_refs(blocks) == [],
        do: nil,
        else: Content.Papers.reader_schema(paper, "paper", dataset, reader_scope)

    scope = [
      workspace_id: workspace_id,
      project_id: (paper && paper.project_id) || Keyword.get(reader_scope, :project_id),
      published_only: true,
      paper_schema: paper_schema
    ]

    Content.Papers.resolve_paper_link_details(blocks, dataset, scope)
  end

  # ── internals ───────────────────────────────────────────────────────────────

  @doc """
  The opts every reader write carries — edit-on-the-link slice 4
  (task-e99a8e946f80f52c).

  Three things on top of the tenant scope, and nothing else:

    * `:caller_context` — the one `ScopeHelpers.scope_opts/1` already produced,
      upgraded to the account principal when the socket has one, and stamped
      with the attribution actor. `PaperActor.caller_context/2` never
      downgrades and the actor never widens access; see its docs.
    * `:revision_action` — the OPT-IN that makes the op path write a version
      row at all. Block ops are keystroke-grade, so `Papers.BlockOps` writes
      history only for a caller that asks; the reader asks, because an edit
      arriving on a shared link is precisely the act that must be attributable.
    * `:actor_user_id` — the legacy single-column actor, kept in step with the
      new triple so `revisions.actor_user_id` does not go quiet for user edits.

  Public so a test can assert the shape without driving a whole LiveView.
  """
  def write_opts(socket) do
    socket.assigns
    |> write_opts_from_assigns()
    |> BpmlView.editor_opts(socket.assigns[:paper_editor_view])
  end

  defp editor_view(socket, paper) do
    if writable?(socket), do: BpmlView.editor_view(paper, Content.CallerContext.from_conn(socket))
  end

  defp write_opts_from_assigns(assigns) do
    scope = ScopeHelpers.scope_opts_from_assigns(assigns)
    ctx = PaperActor.caller_context(scope, assigns)

    scope
    |> Keyword.put(:caller_context, ctx)
    |> Keyword.put(:revision_action, @revision_action)
    |> Keyword.put(:actor_user_id, ctx.user_id)
  end

  # The ONLY write predicate. See the moduledoc: never Caps.write_capable?/2.
  defp writable?(socket), do: socket.assigns[:can_edit?] == true

  defp refuse(socket), do: put_flash(socket, :error, @denial)

  defp refuse_save(socket, request_id), do: socket |> refuse() |> failed_save(request_id)

  defp failed_save(socket, request_id, rejection \\ nil) do
    result = %{saved: false, request_id: request_id, changed: false, history_step: nil}

    result =
      if rejection == :validation,
        do: Map.merge(result, %{rejected: "validation", current_rev: socket.assigns[:paper_rev]}),
        else: result

    socket
    |> assign(:save_status, "Save failed")
    |> assign(:last_save_ok?, false)
    |> assign(:last_save_result, result)
  end

  defp validate_history_step_params(params) when is_map(params) do
    if Enum.sort(Map.keys(params)) == Enum.sort(~w(history_ref action request_id if_rev)),
      do: :ok,
      else: {:error, :invalid_history_step}
  end

  defp validate_history_step_params(_params), do: {:error, :invalid_history_step}

  defp authorize_history_step(socket) do
    if authorized_writer?(socket),
      do: :ok,
      else: {:error, :denied}
  end

  defp failed_history_step(socket, request_id, code, denied? \\ false) do
    socket = if denied?, do: put_flash(socket, :error, @denial), else: socket

    result = %{
      saved: false,
      request_id: request_id,
      changed: false,
      history_step: nil,
      rejected: Atom.to_string(code)
    }

    result =
      if code == :history_conflict do
        Map.merge(result, %{conflict: true, current_rev: current_history_rev(socket)})
      else
        result
      end

    socket
    |> assign(:save_status, "Save failed")
    |> assign(:last_save_ok?, false)
    |> assign(:last_save_result, result)
  end

  defp history_error_code(:history_ref_consumed), do: :history_ref_consumed

  defp history_error_code(reason)
       when reason in [:history_conflict, :precondition_failed, :block_not_found, :duplicate_id],
       do: :history_conflict

  defp history_error_code(:idempotency_receipt_expired), do: :history_expired

  defp history_error_code(reason)
       when reason in [
              :idempotency_receipt_missing,
              :idempotency_receipt_pending,
              :idempotency_receipt_wrong_scope,
              :idempotency_receipt_malformed,
              :idempotency_receipt_invalid,
              :invalid_history
            ],
       do: :history_unavailable

  defp history_error_code(reason)
       when reason in [
              :invalid_request_id,
              :invalid_history_step,
              :invalid_history_action,
              :history_action_mismatch,
              :invalid_paper_contextual_history_request,
              :invalid_canvas_run_context
            ],
       do: :invalid_history_request

  # Unknown authority/storage failures are deliberately not classified as a
  # terminal refusal. The coordinator may retry the same immutable request ID;
  # only the explicit cases above are safe to discard from its history queue.
  defp history_error_code(_reason), do: :history_step_failed

  defp current_history_rev(socket) do
    socket = refresh_authorization(socket)
    slug = socket.assigns[:slug]

    if is_binary(slug) and authorized_writer?(socket) do
      case Content.get_paper(
             slug,
             socket.assigns[:dataset],
             ScopeHelpers.scope_opts_from_assigns(socket.assigns)
           ) do
        %{content: content} when is_map(content) -> Map.get(content, "rev") || 0
        _missing -> socket.assigns[:paper_rev]
      end
    else
      socket.assigns[:paper_rev]
    end
  end

  @doc "Build a public exact-write receipt without exposing private history values."
  def receipt_result(receipt, request_id, outcome) do
    %{
      saved: true,
      request_id: request_id,
      replayed: outcome == :replayed,
      rev: receipt.rev,
      changed: receipt.op_count > 0,
      history_step: opaque_history_step(receipt, request_id)
    }
  end

  defp history_receipt_result(receipt, request_id, outcome) do
    %{
      saved: true,
      request_id: request_id,
      replayed: outcome == :replayed,
      rev: receipt.rev,
      history_step: opaque_history_step(receipt, request_id)
    }
  end

  defp opaque_history_step(%{contextual_history: %{"action" => action}}, request_id)
       when action in ["undo", "redo"] and is_binary(request_id) do
    %{version: 1, ref: request_id, action: action}
  end

  defp opaque_history_step(_receipt, _request_id), do: nil

  # Connected item-share readers retain the signed mount session in the
  # PluginScopeSession liveness assign. Resolve its raw link again for EVERY
  # write so revocation/expiry is checked before an idempotency receipt lookup.
  # The request-less write paths re-check the credential exactly as the
  # request-identified path does: the :can_edit? assign is set at mount, so an
  # open socket whose token was revoked (or whose share lapsed) must not keep
  # writing on the strength of it.
  defp authorized_writer?(socket) do
    # Repeat PaperViewer's mount refusal before a user or share can grant write.
    writable?(socket) and not TasksScope.scoped?(socket.assigns[:api_token]) and
      PaperViewer.can_edit?(
        socket.assigns,
        doc_field(socket.assigns[:paper_doc], :workspace_id),
        socket.assigns[:slug]
      )
  end

  # Keep one refreshed identity for authorization, the write wall, attribution
  # and the next editor snapshot. A member can outlive an admin token.
  defp refresh_authorization(socket) do
    socket
    |> refresh_api_token()
    |> refresh_item_share()
  end

  defp refresh_api_token(%{assigns: %{api_token: %{id: _}}} = socket) do
    case socket.assigns[:api_token_raw] do
      raw when is_binary(raw) and raw != "" ->
        case Auth.verify_token(raw) do
          {:ok, token} -> assign(socket, :api_token, token)
          _ -> assign(socket, :api_token, nil)
        end

      _ ->
        assign(socket, :api_token, nil)
    end
  end

  defp refresh_api_token(socket), do: socket

  defp refresh_item_share(socket) do
    case {socket.assigns[:paper_share_grant],
          get_in(socket.assigns, [:__plugin_scope_session_share_liveness__, :session])} do
      {%{grant: :item}, session} when is_map(session) ->
        assign(socket, :paper_share_grant, PaperViewer.resolve_share_grant(session))

      _ ->
        socket
    end
  end

  defp replay_principal_key(%{current_user: %{id: id}}) when is_binary(id), do: "user:" <> id
  defp replay_principal_key(%{api_token: %{id: id}}) when is_binary(id), do: "token:" <> id

  defp replay_principal_key(%{paper_share_grant: %{id: id}}) when is_binary(id),
    do: "share:" <> id

  defp replay_principal_key(_assigns), do: nil

  defp doc_field(doc, field) when is_map(doc), do: Map.get(doc, field)
  defp doc_field(_doc, _field), do: nil

  defp handle_result(result, socket), do: handle_result(result, socket, nil)

  defp handle_result({:ok, result}, socket, request_id) do
    # Slice 4: one access row per ACCEPTED op. Rejected ops (a constraint veto,
    # a lifecycle halt, a stale rev) write nothing — the trail records what
    # happened to the paper, not what was attempted against it. Best-effort by
    # construction: `PaperAccess.record/1` always returns `:ok`, so a log the
    # database cannot take never costs the author her edit.
    record_edit(socket)

    socket
    |> sync()
    |> reconcile_canvas(request_id)
    |> assign(:save_status, "Auto-saved")
    |> assign(:last_save_ok?, true)
    |> assign(:last_save_result, %{
      saved: true,
      request_id: request_id,
      replayed: false,
      rev: result.rev,
      changed: true,
      history_step: nil
    })
    # A prior halt cleared: the next accepted edit dismisses the banner.
    |> assign(:paper_halt, nil)
  end

  # A constraint veto (pdd-t20) carries a human-readable reason — surface it so
  # a calmly-rejected edit explains itself.
  defp handle_result({:error, :precondition_failed}, socket, request_id) do
    socket = socket |> sync() |> reconcile_canvas(request_id)

    socket
    |> assign(:save_status, "Save failed")
    |> assign(:last_save_ok?, false)
    |> assign(:last_save_result, %{
      saved: false,
      request_id: request_id,
      changed: false,
      history_step: nil,
      conflict: true,
      current_rev: socket.assigns[:paper_rev]
    })
  end

  defp handle_result({:error, {:constraint, message, _op} = reason}, socket, request_id),
    do: refuse_ops(socket, constraint_flash(message), request_id, reason)

  # Owner ruling #21: a private field bound into the body is refused with the
  # same banner as a lifecycle halt, carrying the guard's message.
  defp handle_result({:error, {:private_field_bound, names}}, socket, request_id),
    do:
      handle_result(
        {:error, {:halted, Barkpark.Content.BoundFieldGuard.message(names)}},
        socket,
        request_id
      )

  # A lifecycle-hook HALT. MIRROR the server truth verbatim; the reader authors
  # no copy of its own (the same D5/D6 stance the Studio editor holds).
  defp handle_result({:error, {:halted, reason}}, socket, request_id) do
    message = halt_reason(reason)
    socket = sync(socket)

    socket
    |> assign(:paper_halt, message)
    |> put_flash(:error, message)
    |> assign(:save_status, "Save failed")
    |> assign(:last_save_ok?, false)
    |> assign(
      :last_save_result,
      # The refusal is final: say so, with the server's reason and the STORED
      # runs, so the canvas host can put the author's view back on storage
      # (see `SharedPaper.halted_result/3`).
      socket
      |> SharedPaper.halted_result(request_id, reason)
      |> Map.merge(%{changed: false, history_step: nil})
    )
  end

  defp handle_result({:error, reason}, socket, request_id),
    do: refuse_ops(socket, "Edit failed", request_id, reason)

  # A refusal of the operations themselves names its rule, so the canvas host
  # drops the batch (see `SharedPaper.RefusedOps`).
  defp refuse_ops(socket, flash, request_id, reason) do
    rejection = SharedPaper.RefusedOps.rejection(reason, socket.assigns[:paper_doc])
    result = %{saved: false, request_id: request_id, changed: false, history_step: nil}

    socket
    |> put_flash(:error, SharedPaper.RefusedOps.message(rejection, flash))
    |> assign(:save_status, SharedPaper.RefusedOps.message(rejection, "Save failed"))
    |> assign(:last_save_ok?, false)
    |> assign(:last_save_result, Map.merge(result, rejection))
  end

  defp revision(n) when is_integer(n) and n >= 0, do: {:ok, n}

  defp revision(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp revision(_), do: :error

  defp write_meta(op, params) do
    op
    |> Map.put("if_rev", params["if_rev"])
    |> Map.put("request_id", params["request_id"])
  end

  # Constructors seed request-stable trees before overrides. Retain the parent
  # ID guard here for server-minted ops; never remap client-authored identities.
  defp stable_request_op(%{@server_minted_block => true, "block" => %{} = block} = op, request_id) do
    op
    |> Map.delete(@server_minted_block)
    |> Map.put("block", SharedPaper.request_stable_block(block, request_id))
  end

  defp stable_request_op(op, _request_id), do: Map.delete(op, @server_minted_block)

  defp server_minted_block(op), do: Map.put(op, @server_minted_block, true)

  # ── slice 4 internals ───────────────────────────────────────────────────────

  # Flip this viewer's presence meta and re-materialise our own strip.
  #
  # `Presence.update/4` broadcasts a diff to the room, which every OTHER viewer
  # picks up in `BulldocsLive`'s `presence_diff` clause. We refresh our own
  # assign directly rather than wait for that diff to come back around, so the
  # editor sees her own dot immediately.
  defp update_presence_editing(socket, editing?) do
    topic = socket.assigns[:presence_topic]
    actor = socket.assigns[:paper_actor]

    if connected?(socket) and is_binary(topic) and is_map(actor) do
      Presence.update(self(), topic, PaperPresence.key(actor), fn meta ->
        Map.put(meta, :editing?, editing?)
      end)

      BarkparkWeb.BulldocsLive.refresh_paper_presence(socket)
    else
      socket
    end
  end

  # One `paper_access_log` row for an accepted edit, carrying the SAME actor the
  # revision was stamped with — the two surfaces cannot disagree about who did
  # it, because both read `socket.assigns.paper_actor`.
  defp record_edit(socket) do
    PaperAccess.record(
      PaperAccess.entry(
        socket.assigns[:slug],
        socket.assigns[:dataset],
        socket.assigns[:paper_workspace_id],
        "edit",
        socket.assigns[:paper_actor] || PaperActor.anonymous()
      )
    )
  end

  defp constraint_flash(message) when is_binary(message),
    do: "Edit rejected — " <> String.replace_prefix(message, "constraint: ", "")

  defp constraint_flash(_), do: "Edit failed"

  defp halt_reason(reason) when is_binary(reason) and reason != "", do: reason

  defp halt_reason(reason),
    do: "mutation vetoed by a plugin lifecycle hook: #{inspect(reason)}"

  # Reorder by swap, expressed as ONE move-block op — the Studio
  # `paper_reorder/4` shape, minus the pane assigns it reads.
  defp reorder(socket, _blocks, nil, _dir, params), do: failed_save(socket, params["request_id"])

  defp reorder(socket, blocks, idx, "up", params) when idx > 0 do
    moved = Enum.at(blocks, idx)
    displaced = Enum.at(blocks, idx - 1)

    if locked_block?(moved) or locked_block?(displaced) do
      failed_save(socket, params["request_id"])
    else
      after_id = if idx >= 2, do: Map.get(Enum.at(blocks, idx - 2), "id"), else: nil

      apply_op(
        socket,
        write_meta(
          %{"op" => "move-block", "id" => Map.get(moved, "id"), "after" => after_id},
          params
        )
      )
    end
  end

  defp reorder(socket, blocks, idx, "down", params) when idx < length(blocks) - 1 do
    moved = Enum.at(blocks, idx)
    displaced = Enum.at(blocks, idx + 1)

    if locked_block?(moved) or locked_block?(displaced) do
      failed_save(socket, params["request_id"])
    else
      apply_op(
        socket,
        write_meta(
          %{
            "op" => "move-block",
            "id" => Map.get(moved, "id"),
            "after" => Map.get(displaced, "id")
          },
          params
        )
      )
    end
  end

  defp reorder(socket, _blocks, _idx, _dir, params),
    do: failed_save(socket, params["request_id"])

  defp locked_block?(block), do: is_map(block) and Map.get(block, "locked") == true

  defp locked_block_id?(socket, id), do: socket |> block_by_id(id) |> locked_block?()

  defp socket_task_previews(socket), do: socket.assigns[:paper_task_previews] || %{}

  defp materialize_slot_block("featured", id) do
    %{
      "id" => id,
      "type" => "image",
      "role" => "featured",
      "locked" => true
    }
  end

  defp materialize_slot_block("ingress", id) do
    %{
      "id" => id,
      "type" => "paragraph",
      "role" => "ingress",
      "content" => []
    }
  end

  defp materialize_slot_block(_kind, _id), do: nil

  defp maybe_put_field_name(block, %{"fieldName" => name})
       when is_binary(name) and name != "",
       do: Map.put(block, "fieldName", name)

  defp maybe_put_field_name(block, _params), do: block

  defp maybe_merge_callout_shortcut(block, "callout", params),
    do: Map.merge(block, Map.take(params, ["tone", "collapsible", "collapsed"]))

  defp maybe_merge_callout_shortcut(block, _type, _params), do: block

  defp blocks_of(%{content: %{"blocks" => blocks}}) when is_list(blocks), do: blocks
  defp blocks_of(_paper), do: []

  defp rev_of(%{content: content}) when is_map(content), do: Map.get(content, "rev") || 0
  defp rev_of(_paper), do: 0
end
