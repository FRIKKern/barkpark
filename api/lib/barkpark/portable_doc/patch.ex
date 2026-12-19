defmodule Barkpark.PortableDoc.Patch do
  @moduledoc """
  Pure, immutable patch operations over a PortableDoc block tree. A STANDALONE
  Elixir patch engine — the single owner of the block-tree op semantics. Its
  behaviour is pinned by the golden fixtures in
  `api/priv/portable_doc/goldens/ops/`, which double as the cross-surface
  op contract every producer (CLI/SDK/Studio) writes against.

  `apply_patch/2` is **pure**: it never mutates its input, performs no Repo
  access, no GenServer, no I/O. It returns either a new document/block list or
  a [structured error](#module-errors) — never a silent no-op, never a
  partially-applied result.

  ## Wire shape

  Documents and ops cross process boundaries as JSON, so this module operates
  on plain maps keyed by **string keys** — the same convention as the sibling
  `Barkpark.PortableDoc.Render`. A document is

      %{"version" => 1, "title" => "…", "blocks" => [block, …]}

  and a block is `%{"id" => "…", "type" => "…", …}`. A `section` block nests
  the tree under its own `"blocks"` key; an `expandable` uses `"children"`
  (with `"blocks"` retained as a compatibility alias); each `steps` row uses
  the same visible-body aliases. A `figure` has exactly one canonical child
  block under its singular map-valued `"child"` key; its other keys are not
  treated as child collections. A `columns` block stores `"columns"` as a list
  of column block-lists; scalar rows and scalar elements are retained opaquely.

  ## The eleven ops

  Each op is a map whose `"op"` key is the discriminator. The six block-list ops:

  | `"op"`          | Required keys        | Effect                                              |
  | --------------- | -------------------- | --------------------------------------------------- |
  | `append-block`  | `"block"`            | Append to the document's **top-level** `blocks`.    |
  | `insert-after`  | `"afterId"`, `"block"` | Insert directly after the block `afterId`.        |
  | `patch-block`   | `"id"`, `"patch"`    | Shallow-merge `patch`; `id` + `type` are immutable. |
  | `replace-block` | `"id"`, `"block"`    | Replace the block `id` wholesale.                   |
  | `remove-block`  | `"id"`               | Remove the block `id` from its parent's `blocks`.   |
  | `move-block`    | `"id"`, `"after"`    | Move the block `id` to just after `after` (or to the front when `after` is `null`). |

  Ids are resolved against the **entire** tree: `insert-after`, `patch-block`,
  `replace-block`, and `remove-block` recurse into `section` and `expandable`
  children, each visible `steps` row body, each plain `tabs` row's canonical
  `blocks` list, and a `terminal`'s canonical `children` list, plus a `figure`'s
  canonical child and that child's visible descendants, and map children within
  each valid `columns` list, at any depth.
  `patch-block` and a map-valued `replace-block` may target the figure child.
  `append-block` is top-level only. When `remove-block` removes a direct
  child of a place section, it also drops that child's entry from each frame's
  `places`.

  Canvas may spell `patch` as `set` when the merge and its inverse preserve
  every value exactly. A new key cannot be undone by a shallow patch. Null
  is a value and cannot delete a key. Sending both spellings is invalid.

  `move-block` reorders top-level blocks by default. A direct child of a
  section requires `section_id` naming that section. The anchor must be a
  sibling. A null or absent `after` moves to the head, and moving a block
  after itself is an idempotent no-op.

  The five verbs of Agility's seam 2 port its JS reference, so both engines
  write the same result and refuse the same ops:

  | `"op"`      | Required keys                     | Effect                                    |
  | ----------- | --------------------------------- | ----------------------------------------- |
  | `place`     | `"section"`, `"frame"`, `"id"`, `"area"` | Write (or, with `area: null`, take out) one place in one frame of the section's place layout. |
  | `relate`    | `"section"`, `"relation"`         | Insert a relation into the layout's list (at `"at"`, default the end). |
  | `unrelate`  | `"section"`, `"index"`            | Take the relation at `index` out.         |
  | `pin-frame` | `"section"`, `"frame"`, `"pin"`   | Pin a frame (`{by, reason}`) or, with `null`, unpin it and drop its places. |
  | `turn-into` | `"id"`, `"type"`, `"drops"`       | Convert the block to `type`, copying `"map"`'s paths; `drops` must be the exact loss ledger. |

  The first four live in `Barkpark.PortableDoc.Patch.Arrange` (they refuse an
  op that adds a seam 1 finding, `Barkpark.PortableDoc.Patch.Seam1`);
  `turn-into` lives in `Barkpark.PortableDoc.Patch.TurnInto`. Their moduledocs
  hold the keys and refusals.

  An op MAY also carry an optional `"ifRev"` / `"expectedVersion"` concurrency
  guard. The single-op core does not evaluate these (rev comparison is a
  batch/runtime concern that builds on top), so this module ignores them — they
  pass through harmlessly.

  ## Errors

  Mutating ops validate before they mutate and surface failures as tagged
  tuples, consistent with the error-return style elsewhere in this namespace:

      {:error, {:block_not_found, target, op}}
      {:error, {:type_mismatch, target, op}}
      {:error, {:duplicate_id, target, op}}
      {:error, {:locked_block, target, op}}
      {:error, {:constraint, message, op}}
      {:error, {:invalid_op, op_value}}

  where `target` is the offending id (or `afterId`), and `op` is the failing
  op's discriminator string. `:invalid_op` is raised for an unknown or
  malformed op map. Editor-only binding and restore ops return
  `{:invalid_op, {:local_only, name}}`. `:locked_block` is the doctrine backstop (pdd-t2/t3): an op
  that would remove, move, displace, or unmake a template-locked block is
  rejected — both when the op TARGETS the locked block and when its side
  effect would shift a locked block's top-level position (e.g. an insert-after
  landing inside the locked prefix). A `replace-block`, `turn-into`,
  `remove-block` or `patch-block` of a block that HOLDS a locked block is
  refused too, naming the locked block, unless the result keeps it unchanged in
  the same child list (its index there may shift, as an insert or remove of a
  sibling allows).

  `:constraint` covers intrinsic container shape as well as the optional
  CONSTRAINT-VOCABULARY backstop (pdd-t20). A figure must retain exactly one
  map-valued child, so direct `insert-after`, direct `remove-block`, and a
  non-map direct `replace-block` are refused even without opts. For declared
  constraints, when the caller threads a doc type's DECLARATIONS via
  `apply_patch/3`'s `opts[:constraints]`
  (`Barkpark.PortableDoc.Constraints` shape), an op whose result would break a
  CARDINALITY (min/max/exactly) or RELATIVE-order (after/before/index) rule is
  rejected — a `remove-block` dropping below a min-N, an `insert-after` adding
  a second max-1 block, or a `move-block` misplacing an optional-but-positioned
  block. `message` is the first human-readable violation string. The veto fires
  ONLY when the doc was VALID before the op (D12): a legacy / already-invalid
  doc plus an unrelated op is NOT rejected, so no edit is punished for a
  pre-existing violation. With no declarations passed, non-figure behavior is
  byte-identical to the pre-vocabulary behavior (D3 additive).
  """

  alias Barkpark.PortableDoc.Constraints
  alias Barkpark.PortableDoc.FieldNumber
  alias Barkpark.PortableDoc.Patch.Arrange
  alias Barkpark.PortableDoc.Patch.TurnInto

  @figure_child_constraint "figure must contain exactly one child"

  @type block :: %{required(String.t()) => term()}
  @type blocks :: [block()]
  @type doc :: %{required(String.t()) => term()}
  @type op :: %{required(String.t()) => term()}

  @type error_code ::
          :block_not_found | :type_mismatch | :duplicate_id | :locked_block | :constraint
  @type error ::
          {:error, {error_code(), String.t(), String.t()}}
          | {:error, {:invalid_op, term()}}

  @doc """
  Apply a single `op` to a PortableDoc or a bare block list.

  Accepts either a full document map (`%{"blocks" => […]}`) or a plain list of
  blocks. Returns the same shape it was given on success — `{:ok, new_doc}` for
  a document, `{:ok, new_blocks}` for a bare list — or `{:error, reason}`.

  `opts` (optional) may carry `:constraints` — a
  `Barkpark.PortableDoc.Constraints` declaration list. When present, an op whose
  result breaks a cardinality / relative-order rule is rejected `{:constraint,
  message, op}` (see the [errors](#module-errors)). Omitting it (the default)
  leaves the engine byte-identical to the pre-vocabulary behaviour.

  Pure and immutable: the input is never mutated; only the path from the root
  down to the target block is rebuilt (structural sharing), every untouched
  subtree keeps its identity.
  """
  @spec apply_patch(doc(), op()) :: {:ok, doc()} | error()
  @spec apply_patch(blocks(), op()) :: {:ok, blocks()} | error()
  @spec apply_patch(doc(), op(), keyword()) :: {:ok, doc()} | error()
  @spec apply_patch(blocks(), op(), keyword()) :: {:ok, blocks()} | error()
  def apply_patch(doc_or_blocks, op), do: apply_patch(doc_or_blocks, op, [])

  # A section passed directly still owns its children. Unwrapping it as a
  # document would allow an unscoped move to bypass the section check.
  def apply_patch(%{"type" => "section"} = section, %{"op" => "move-block"} = op, opts) do
    with {:ok, [updated]} <- apply_patch([section], op, opts), do: {:ok, updated}
  end

  def apply_patch(%{"blocks" => blocks} = doc, op, opts) when is_list(blocks) do
    case apply_patch(blocks, op, opts) do
      {:ok, new_blocks} -> {:ok, Map.put(doc, "blocks", new_blocks)}
      {:error, _} = err -> err
    end
  end

  def apply_patch(blocks, op, opts) when is_list(blocks) do
    # Enforcement order: apply → locked-placement check (op-specific, more
    # precise) → constraint-vocabulary check (cardinality + relative order).
    # Locks are checked FIRST so a displaced locked block keeps its
    # `{:locked_block, …}` error; constraints only ever ADD a rejection class,
    # never mask one.
    with :ok <- check_named_repeat(blocks, op, Keyword.get(opts, :duplicates)),
         {:ok, new_blocks} <- apply_to_blocks(blocks, op) do
      validate_result(blocks, new_blocks, op, opts)
    end
  end

  @doc false
  def validate_result(blocks, new_blocks, op, opts) do
    with {:ok, new_blocks} <- check_locked_placement(blocks, new_blocks, op),
         {:ok, new_blocks} <-
           check_op_duplicates(blocks, new_blocks, op, Keyword.get(opts, :duplicates)) do
      check_constraints(blocks, new_blocks, op, opts)
    end
  end

  @doc """
  Apply a LIST of ops to a PortableDoc (or bare block list) **atomically** —
  all-or-nothing.

  Each op is applied in order via `apply_patch/2`, threading the result of
  one op into the next. The fold halts on the FIRST op that errors and
  returns `{:error, reason}` with the ORIGINAL input unchanged — a partially
  applied batch is never returned. `{:ok, doc}` is returned only when every
  op applied cleanly.

  Pure and immutable, like `apply_patch/2`: no Repo access, no I/O. An empty
  list is a no-op that returns `{:ok, input}`.

  `opts` (optional) is threaded verbatim into each `apply_patch/3` — so a
  `:constraints` declaration list is evaluated per op, halting the batch on the
  first op that breaks a rule (the paper op-fold in `Content.Papers.BlockOps`
  passes the paper declarations here).
  """
  @spec apply_patches(doc(), [op()]) :: {:ok, doc()} | error()
  @spec apply_patches(blocks(), [op()]) :: {:ok, blocks()} | error()
  @spec apply_patches(doc(), [op()], keyword()) :: {:ok, doc()} | error()
  @spec apply_patches(blocks(), [op()], keyword()) :: {:ok, blocks()} | error()
  def apply_patches(doc_or_blocks, ops), do: apply_patches(doc_or_blocks, ops, [])

  def apply_patches(doc_or_blocks, ops, opts) when is_list(ops) do
    start = blocks_of(doc_or_blocks)
    batch_opts = Keyword.put(opts, :duplicates, {:batch, start})

    with {:ok, result} <-
           Enum.reduce_while(ops, {:ok, doc_or_blocks}, fn op, {:ok, acc} ->
             case apply_patch(acc, op, batch_opts) do
               {:ok, next} -> {:cont, {:ok, next}}
               {:error, _} = err -> {:halt, err}
             end
           end),
         :ok <- refuse_new_duplicates(start, blocks_of(result), ops) do
      {:ok, result}
    end
  end

  @doc """
  The end-of-batch duplicate judgment behind `apply_patches/3`, for a fold that
  applies each op with `duplicates: {:batch, start_blocks}`. An id may sit twice
  while the batch runs (a move lands in its new section before it leaves the
  old one); only an id the whole batch leaves repeated, more often than before
  it, is refused, naming the last op that added a copy.
  """
  @spec refuse_new_duplicates(blocks(), blocks(), [op()]) ::
          :ok | {:error, {:duplicate_id, String.t(), String.t()}}
  def refuse_new_duplicates(before_blocks, after_blocks, ops) do
    case new_duplicate(before_blocks, after_blocks) do
      nil -> :ok
      id -> {:error, {:duplicate_id, id, op_adding_copy(before_blocks, ops, id)}}
    end
  end

  defp new_duplicate(before_blocks, after_blocks) do
    before_counts = id_counts(before_blocks)
    after_ids = authored_ids(after_blocks)
    after_counts = Enum.frequencies(after_ids)
    Enum.find(after_ids, &added_repeat?(after_counts, before_counts, &1))
  end

  defp added_repeat?(counts, before_counts, id),
    do: Map.get(counts, id, 0) > 1 and counts[id] > Map.get(before_counts, id, 0)

  defp op_adding_copy(blocks, ops, id) do
    {_blocks, kind} =
      Enum.reduce_while(ops, {blocks, op_kind(List.last(ops))}, fn op, {acc, kind} ->
        case apply_patch(acc, op, duplicates: {:batch, blocks}) do
          {:ok, next} ->
            if id_count(next, id) > id_count(acc, id),
              do: {:cont, {next, op_kind(op)}},
              else: {:cont, {next, kind}}

          {:error, _} ->
            {:halt, {acc, kind}}
        end
      end)

    kind
  end

  defp id_counts(blocks), do: blocks |> authored_ids() |> Enum.frequencies()

  defp op_kind(%{"op" => kind}) when is_binary(kind), do: kind
  defp op_kind(_op), do: "batch"

  defp blocks_of(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp blocks_of(blocks) when is_list(blocks), do: blocks

  @doc """
  The set of block ids a batch of `ops` WRITES — inserts a new block under,
  or overwrites the content of. For a caller that only needs to re-check the
  blocks a batch actually changed (task-bbd13e5a46240cc1 — a field's
  declared vocabulary check, which must not refuse a batch over an untouched
  block it never read or wrote), this is the set to check against, in place
  of the whole result.

  `"append-block"` / `"insert-after"` contribute the NEW block's own id.
  `"patch-block"` / `"replace-block"` / `"turn-into"` contribute the id they
  target — their block's CONTENT changes, so it is re-checked exactly like a
  fresh insert. `"place"` / `"relate"` / `"unrelate"` / `"pin-frame"`
  contribute the `"section"` whose layout they rewrite.

  `"remove-block"` and `"move-block"` contribute NOTHING: a removed block is
  gone from the result (nothing left to check), and a moved block's content
  is byte-identical to before — only its position shifted (see this module's
  op-dispatch clauses) — so a block already sitting in the tree stays
  "untouched" by this definition even when a batch moves it.

  Pure, like every other function here: reads the ops, performs no lookup
  against any particular block list. A malformed/unrecognised op (no
  `"op"` key, or one outside the eleven `apply_to_blocks/2` knows) contributes
  nothing — `apply_patches/3` already halts the whole batch on one before a
  caller would ever reach this with the failing op's result.
  """
  @spec touched_block_ids([op()]) :: MapSet.t()
  def touched_block_ids(ops) when is_list(ops) do
    Enum.reduce(ops, MapSet.new(), &add_touched_ids/2)
  end

  defp add_touched_ids(%{"op" => op, "block" => block}, acc)
       when op in ["append-block", "insert-after"],
       do: put_touched_id(acc, block)

  defp add_touched_ids(%{"op" => op, "id" => id}, acc)
       when op in ["patch-block", "replace-block", "turn-into"] and is_binary(id),
       do: MapSet.put(acc, id)

  defp add_touched_ids(%{"op" => op, "section" => id}, acc)
       when op in ["place", "relate", "unrelate", "pin-frame"] and is_binary(id),
       do: MapSet.put(acc, id)

  defp add_touched_ids(_op, acc), do: acc

  defp put_touched_id(acc, block) do
    case block_id(block) do
      id when is_binary(id) -> MapSet.put(acc, id)
      _ -> acc
    end
  end

  # ── op dispatch — one clause per discriminator ─────────────────────────────

  defp apply_to_blocks(blocks, %{"op" => "append-block", "block" => block}) do
    if id_exists?(blocks, block_id(block)) do
      {:error, {:duplicate_id, block_id(block), "append-block"}}
    else
      {:ok, blocks ++ [block]}
    end
  end

  defp apply_to_blocks(blocks, %{"op" => "insert-after", "afterId" => after_id, "block" => block}) do
    cond do
      id_exists?(blocks, block_id(block)) ->
        {:error, {:duplicate_id, block_id(block), "insert-after"}}

      direct_figure_child_id?(blocks, after_id) ->
        {:error, {:constraint, @figure_child_constraint, "insert-after"}}

      true ->
        case transform_at_id(blocks, after_id, fn target -> [target, block] end) do
          nil -> {:error, {:block_not_found, after_id, "insert-after"}}
          new_blocks -> {:ok, new_blocks}
        end
    end
  end

  defp apply_to_blocks(_blocks, %{"op" => name})
       when name in ~w(set-block-binding clear-block-binding restore-removed-block),
       do: {:error, {:invalid_op, {:local_only, name}}}

  defp apply_to_blocks(_blocks, %{"op" => "patch-block", "set" => _, "patch" => _} = op),
    do: {:error, {:invalid_op, op}}

  defp apply_to_blocks(blocks, %{"op" => "patch-block", "id" => id, "set" => set} = op)
       when is_binary(id) and id != "" and is_map(set),
       do: apply_set(blocks, id, set, op)

  defp apply_to_blocks(blocks, %{"op" => "patch-block", "id" => id, "patch" => patch})
       when is_map(patch) do
    # Track a refusal out-of-band: transform_at_id can only signal found /
    # not-found, so the merge fn records the conflict (`:type_mismatch` or
    # `:invalid_value`) and leaves the target untouched, and we inspect the flag
    # after the walk.
    {result, refusal} =
      transform_with_flag(blocks, id, fn target ->
        # `patch.type` present and differing from the target's type is a
        # mismatch (contract §5); omitting `type` is the common case. A literal
        # `null` is treated as "absent" — it can never re-key the type.
        patch_type = Map.get(patch, "type")

        if patch_type != nil and patch_type != Map.get(target, "type") do
          {[target], :type_mismatch}
        else
          case coerce_field_patch(target, strip_template_keys(patch)) do
            {:ok, coerced} -> keeping_locks(target, [merge_block(target, coerced)])
            :error -> {[target], :invalid_value}
          end
        end
      end)

    cond do
      result == nil -> {:error, {:block_not_found, id, "patch-block"}}
      refusal == :type_mismatch -> {:error, {:type_mismatch, id, "patch-block"}}
      refusal == :invalid_value -> {:error, {:invalid_op, op_for_error(id, patch)}}
      match?({:locked, _}, refusal) -> {:error, {:locked_block, elem(refusal, 1), "patch-block"}}
      true -> {:ok, result}
    end
  end

  defp apply_to_blocks(blocks, %{"op" => "replace-block", "id" => id, "block" => block}) do
    cond do
      locked_at_id?(blocks, id) ->
        {:error, {:locked_block, id, "replace-block"}}

      direct_figure_child_id?(blocks, id) and not is_map(block) ->
        {:error, {:constraint, @figure_child_constraint, "replace-block"}}

      true ->
        # A locked block nested inside the target is kept too: a replacement
        # that drops, changes or moves it is refused like a direct replace of
        # that block.
        case transform_with_flag(blocks, id, &keeping_locks(&1, [block])) do
          {nil, _flag} -> {:error, {:block_not_found, id, "replace-block"}}
          {_blocks, {:locked, locked_id}} -> {:error, {:locked_block, locked_id, "replace-block"}}
          {new_blocks, _flag} -> {:ok, new_blocks}
        end
    end
  end

  defp apply_to_blocks(blocks, %{"op" => "remove-block", "id" => id}) do
    # Doctrine backstop (pdd-t3): a template-locked block cannot be removed —
    # by ANY client, canvas diff or raw API. Checked before the transform so
    # the atomic batch halts with a clear error instead of silently unmaking
    # the guarantee. Op-of-absent stays a no-op below.
    cond do
      locked_at_id?(blocks, id) ->
        {:error, {:locked_block, id, "remove-block"}}

      direct_figure_child_id?(blocks, id) ->
        {:error, {:constraint, @figure_child_constraint, "remove-block"}}

      true ->
        # Removing a block also removes every block it holds: one that holds
        # a locked block is refused, naming the locked block.
        case transform_with_flag(blocks, id, &keeping_locks(&1, [], :removed)) do
          # Idempotent re-send safety for the canvas incremental-diff model: removing a
          # block that is ALREADY absent is a NO-OP, not an error. The desired end-state
          # (id gone) is already true, so we return the block list unchanged and let the
          # atomic batch continue. Without this, a stale remove-block (the canvas can
          # re-send a batch that crosses an echo in flight, or a leading-block delete can
          # arrive twice) would HALT the whole batch via apply_patches/2 / block_ops.ex's
          # fold and discard the user's real edits riding the same batch. Other not-found
          # cases (patch-block / insert-after / replace-block of a missing anchor) keep
          # their hard {:block_not_found} error — only remove/move-of-absent is a no-op.
          {nil, _flag} -> {:ok, blocks}
          {_blocks, {:locked, locked_id}} -> {:error, {:locked_block, locked_id, "remove-block"}}
          {new_blocks, _flag} -> {:ok, new_blocks}
        end
    end
  end

  defp apply_to_blocks(_blocks, %{"op" => "move-block", "to" => _} = op),
    do: {:error, {:invalid_op, op}}

  defp apply_to_blocks(blocks, %{"op" => "move-block", "id" => id, "section_id" => sid} = op) do
    cond do
      not is_binary(sid) or String.trim(sid) == "" or not is_binary(id) or id == "" ->
        {:error, {:invalid_op, op}}

      id_count(blocks, sid) > 1 ->
        {:error, {:duplicate_id, sid, "move-block"}}

      true ->
        case update_block(blocks, sid, &move_child(&1, op)) do
          :not_found -> {:error, {:block_not_found, sid, "move-block"}}
          result -> result
        end
    end
  end

  defp apply_to_blocks(blocks, %{"op" => "move-block", "id" => id} = op) do
    after_id = Map.get(op, "after")
    top_level? = Enum.any?(blocks, &(block_id(&1) == id))

    cond do
      not top_level? and section_child?(blocks, id) ->
        {:error, {:invalid_op, op}}

      # Doctrine backstop (pdd-t3): a template-locked block holds its position.
      locked_at_id?(blocks, id) ->
        {:error, {:locked_block, id, "move-block"}}

      not top_level? ->
        # Idempotent re-send safety for the canvas incremental-diff model (same
        # rationale as remove-block above): moving a block that is ALREADY absent at
        # top level is a NO-OP, not an error — there is nothing to move and the
        # desired end-state can't be expressed, so we leave the list unchanged and let
        # the atomic batch continue rather than HALT it and lose co-batched edits.
        # NOTE: a PRESENT moved id with an ABSENT `after` anchor still errors below —
        # that is a real "where do I put it?" failure, NOT a move-of-absent.
        {:ok, blocks}

      after_id == id ->
        # Moving a block after itself is meaningless but harmless.
        {:ok, blocks}

      not is_nil(after_id) and not Enum.any?(blocks, &(block_id(&1) == after_id)) ->
        {:error, {:block_not_found, after_id, "move-block"}}

      true ->
        moved = Enum.find(blocks, &(block_id(&1) == id))
        without = Enum.reject(blocks, &(block_id(&1) == id))

        new_blocks =
          case after_id do
            nil ->
              [moved | without]

            anchor ->
              idx = Enum.find_index(without, &(block_id(&1) == anchor))
              {head, tail} = Enum.split(without, idx + 1)
              head ++ [moved] ++ tail
          end

        {:ok, new_blocks}
    end
  end

  defp apply_to_blocks(blocks, %{"op" => op_kind} = op)
       when op_kind in ["place", "relate", "unrelate", "pin-frame"],
       do: Arrange.apply(blocks, op)

  defp apply_to_blocks(blocks, %{"op" => "turn-into"} = op), do: TurnInto.apply(blocks, op)

  defp apply_to_blocks(_blocks, op) do
    {:error, {:invalid_op, op}}
  end

  # Compare the canonical patch with the requested shallow merge. Replay undo
  # on the whole result so restoring a child also checks ids outside its section.
  defp apply_set(blocks, id, set, op) do
    canonical = op |> Map.delete("set") |> Map.put("patch", set)

    {expected, inverse} =
      transform_with_flag(blocks, id, fn target ->
        inverse = %{canonical | "patch" => Map.take(target, Map.keys(set))}
        {[Map.merge(target, set)], inverse}
      end)

    with {:ok, next} <- apply_to_blocks(blocks, canonical) do
      if next === expected and apply_patch(next, inverse) === {:ok, blocks},
        do: {:ok, next},
        else: {:error, {:invalid_op, op}}
    else
      {:error, {:invalid_op, _}} -> {:error, {:invalid_op, op}}
      other -> other
    end
  end

  defp section_child?(blocks, id) do
    Enum.any?(blocks, fn
      %{"type" => "section", "blocks" => children} when is_list(children) ->
        Enum.any?(children, &(block_id(&1) == id)) or section_child?(children, id)

      block ->
        Enum.any?(visible_child_lists(block), &section_child?(&1, id))
    end)
  end

  defp move_child(%{"type" => "section", "blocks" => children} = section, op)
       when is_list(children) do
    id = op["id"]
    anchor = op["after"]
    counts = Enum.frequencies_by(children, &block_id/1)

    cond do
      not Map.has_key?(counts, id) ->
        {:error, {:block_not_found, id, "move-block"}}

      counts[id] > 1 ->
        {:error, {:duplicate_id, id, "move-block"}}

      not is_nil(anchor) and Map.get(counts, anchor, 0) > 1 ->
        {:error, {:duplicate_id, anchor, "move-block"}}

      true ->
        with {:ok, moved} <- apply_patch(children, Map.delete(op, "section_id")),
             do: {:ok, %{section | "blocks" => moved}}
    end
  end

  defp move_child(_block, op), do: {:error, {:invalid_op, op}}

  @doc false
  # For the seam 2 verbs: rebuild the first block `id` names, at any depth, with
  # `fun` (`{:ok, block}` or `{:error, reason}`). `:not_found` when no block has it.
  def update_block(blocks, id, fun) do
    {result, flag} =
      transform_with_flag(blocks, id, fn target ->
        case fun.(target) do
          {:ok, next} -> {[next], false}
          {:error, reason} -> {[target], {:refused, reason}}
        end
      end)

    case {result, flag} do
      {nil, _flag} -> :not_found
      {_result, {:refused, reason}} -> {:error, reason}
      {new_blocks, _flag} -> {:ok, new_blocks}
    end
  end

  @doc false
  def id_count(blocks, id), do: Enum.count(authored_ids(blocks), &(&1 == id))

  @doc false
  def locked_at_id?(blocks, id), do: locked_at?(blocks, id)

  @doc false
  # `{:lost, id}` for the first template-locked block nested in `old` that `new`
  # does not keep, or `nil` when every one is kept. Kept means what the ops allow
  # a nested locked block today (pdd-t3): it still exists, unchanged, in the same
  # child list of the same parent, in the same order as the other locked blocks
  # there. Its index may shift: an insert or remove of an unlocked sibling in
  # front of it is allowed. `old` itself is checked by `locked_at_id?/2`; pass
  # `new = nil` for a removal.
  def lost_locked_descendant(old, new) do
    before = locked_descendants(old, [])
    kept = locked_descendants(new, [])
    kept_at = Map.new(Enum.reverse(kept), &{block_id(elem(&1, 1)), &1})
    ids = MapSet.new(before, &block_id(elem(&1, 1)))
    order_before = locked_order(before, ids)
    order_after = locked_order(kept, ids)

    Enum.find_value(before, fn {place, locked} = entry ->
      id = block_id(locked)

      if not is_binary(id) or Map.get(kept_at, id) != entry or
           Map.get(order_before, place) != Map.get(order_after, place),
         do: {:lost, id}
    end)
  end

  # The ids of the locked blocks in `ids`, grouped by place, in document order.
  defp locked_order(entries, ids) do
    entries
    |> Enum.filter(&MapSet.member?(ids, block_id(elem(&1, 1))))
    |> Enum.group_by(&elem(&1, 0), &block_id(elem(&1, 1)))
  end

  # A `transform_with_flag/3` step: `replacement` with `flag`, or the target
  # kept and `{:locked, id}` when that would lose a locked descendant.
  defp keeping_locks(target, replacement, flag \\ false) do
    case lost_locked_descendant(target, List.first(replacement)) do
      nil -> {replacement, flag}
      {:lost, locked_id} -> {[target], {:locked, locked_id}}
    end
  end

  # `{place, locked_block}` for every locked block nested in `block`, in order.
  # A place names the child list a block sits in: the ids of the blocks above
  # it (an id-less one by its index) and the key of each list on the way down.
  defp locked_descendants(block, place) do
    for {slot, children} <- child_slots(block),
        {child, index} <- Enum.with_index(children),
        entry <- locked_subtree(child, index, place ++ [slot]),
        do: entry
  end

  defp locked_subtree(child, index, at) do
    own = if block_locked?(child), do: [{at, child}], else: []
    own ++ locked_descendants(child, at ++ [step_name(child, index)])
  end

  defp step_name(child, index) do
    case block_id(child) do
      id when is_binary(id) and id != "" -> id
      _none -> {:index, index}
    end
  end

  # Every child list of `block`: the visible ones the ops walk, and a widget's
  # slots (a callout body, a card's slots), which hold element blocks.
  defp child_slots(block) when is_map(block), do: visible_slots(block) ++ widget_slots(block)
  defp child_slots(_block), do: []

  defp widget_slots(%{"slots" => slots}) when is_map(slots) do
    for {name, children} <- Enum.sort(slots), is_list(children), do: {{"slots", name}, children}
  end

  defp widget_slots(_block), do: []

  defp indexed_slots(key, rows, children_of) do
    for {row, index} <- Enum.with_index(rows),
        {sub, children} <- List.wrap(children_of.(row)),
        do: {{key, index, sub}, children}
  end

  defp step_row_children(row) when is_map(row), do: visible_row_container(row)
  defp step_row_children(_row), do: nil

  defp tab_row_children(%{"blocks" => children}) when is_list(children), do: {"blocks", children}
  defp tab_row_children(_row), do: nil

  defp column_children(children) when is_list(children), do: {"column", children}
  defp column_children(_opaque), do: nil

  # Doctrine (pdd-t3): template keys are immutable through patch-block — like
  # `id` and `type`, `locked` and `role` cannot be set, changed, or stripped by
  # a content patch. Seeding happens at create (Papers.Template), never via ops.
  defp strip_template_keys(patch) when is_map(patch), do: Map.drop(patch, ["locked", "role"])

  # Doctrine invariant (pdd-t2): locked placement means a template-locked block
  # HOLDS ITS TOP-LEVEL POSITION under every op — not just the ops that TARGET
  # it (remove/move, rejected in their own clauses above with op-specific
  # errors) but any op whose SIDE EFFECT displaces or unmakes it:
  #
  #   * insert-after / append into the locked prefix (e.g. inserting after the
  #     locked title pushes the locked featured from index 1 to 2 — the exact
  #     op a canvas Enter at the end of the title run would emit);
  #   * move-block of an UNLOCKED block to the head or in between locked blocks;
  #   * replace-block swapping a locked block for an unlocked one (or re-keying
  #     its id) — wholesale replace would otherwise be a delete in disguise.
  #
  # Checked once per op against the top-level index map (locks are a top-level
  # template concept). Additive / D3: a doc with no locked blocks passes in one
  # scan, so the pre-doctrine corpus is byte-untouched.
  defp check_locked_placement(before_blocks, after_blocks, op) do
    before_map = locked_index_map(before_blocks)

    if map_size(before_map) == 0 do
      {:ok, after_blocks}
    else
      after_map = locked_index_map(after_blocks)

      case Enum.find(before_map, fn {id, idx} -> Map.get(after_map, id) != idx end) do
        nil -> {:ok, after_blocks}
        {id, _idx} -> {:error, {:locked_block, id, Map.get(op, "op")}}
      end
    end
  end

  # Doctrine backstop (pdd-t20): the CONSTRAINT-VOCABULARY op-layer veto — the
  # calm sibling of check_locked_placement. When the caller threads a doc type's
  # constraint DECLARATIONS via `opts[:constraints]`, an op whose result would
  # break a cardinality (min/max/exactly) or relative-order (after/before/index)
  # rule is rejected `{:constraint, first_error, op}`.
  #
  # The ONLY-WHEN-BEFORE-VALID guard is LOAD-BEARING (D12): the veto fires only
  # when the doc satisfied every declaration BEFORE the op. A legacy /
  # already-invalid doc (e.g. a pre-doctrine paper with no title block) plus an
  # unrelated op is NOT rejected — an edit is never punished for a pre-existing
  # violation, and the op engine stays additive over the untouched corpus (D3).
  #
  # With no declarations passed (the common case, incl. every non-paper op), the
  # scan short-circuits and the result is byte-identical to the pre-vocabulary
  # engine.
  defp check_constraints(before_blocks, after_blocks, op, opts) do
    case Keyword.get(opts, :constraints, []) do
      [] ->
        {:ok, after_blocks}

      decls ->
        # Validate the RESULT first: the common op keeps the doc valid, so the
        # before-scan (only needed to decide whether a violation is NEW) is
        # skipped entirely on the happy path. Truth table is unchanged: a valid
        # result always passes; an invalid result is vetoed only when the doc
        # was valid before the op (D12).
        case Constraints.validate(after_blocks, decls) do
          [] ->
            {:ok, after_blocks}

          [first | _] ->
            if Constraints.validate(before_blocks, decls) == [] do
              {:error, {:constraint, first, Map.get(op, "op")}}
            else
              {:ok, after_blocks}
            end
        end
    end
  end

  # Guard every op against introducing a duplicate authored identity anywhere
  # in the document, including non-targetable container-row ids. Existing
  # legacy duplicates remain editable: only an occurrence count that grows
  # beyond both one and its pre-op count is rejected.
  defp check_duplicate_ratchet(before_blocks, after_blocks, %{"op" => op_kind}) do
    case new_duplicate(before_blocks, after_blocks) do
      nil -> {:ok, after_blocks}
      id -> {:error, {:duplicate_id, id, op_kind}}
    end
  end

  defp check_duplicate_ratchet(_before_blocks, after_blocks, _op),
    do: {:ok, after_blocks}

  defp check_op_duplicates(_before_blocks, after_blocks, _op, {:batch, _start}),
    do: {:ok, after_blocks}

  defp check_op_duplicates(before_blocks, after_blocks, op, _duplicates),
    do: check_duplicate_ratchet(before_blocks, after_blocks, op)

  defp check_named_repeat(blocks, op, {:batch, start}) when is_map(op) do
    counts = id_counts(blocks)
    start_counts = id_counts(start)

    case op
         |> Map.take(["id", "afterId", "after"])
         |> Map.values()
         |> Enum.find(&added_repeat?(counts, start_counts, &1)) do
      nil -> :ok
      id -> {:error, {:duplicate_id, id, op_kind(op)}}
    end
  end

  defp check_named_repeat(_blocks, _op, _duplicates), do: :ok

  defp authored_ids(blocks) when is_list(blocks),
    do: Enum.flat_map(blocks, &authored_block_ids/1)

  defp authored_block_ids(block) when is_map(block) do
    own = authored_id(block)

    nested =
      case block do
        %{"type" => "section", "blocks" => children} when is_list(children) ->
          authored_ids(children)

        %{"type" => "expandable"} ->
          authored_alias_ids(block)

        %{"type" => "columns", "columns" => columns} when is_list(columns) ->
          Enum.flat_map(columns, fn
            children when is_list(children) -> authored_ids(children)
            _opaque -> []
          end)

        %{"type" => "figure", "child" => child} when is_map(child) ->
          authored_block_ids(child)

        %{"type" => "terminal"} ->
          authored_alias_ids(block)

        %{"type" => "steps", "steps" => rows} when is_list(rows) ->
          Enum.flat_map(rows, &authored_step_row_ids/1)

        %{"type" => "tabs", "tabs" => rows} when is_list(rows) ->
          Enum.flat_map(rows, &authored_tab_row_ids/1)

        _ ->
          []
      end

    own ++ nested
  end

  defp authored_block_ids(_block), do: []

  defp authored_step_row_ids(row) when is_map(row),
    do: authored_id(row) ++ authored_alias_ids(row)

  defp authored_step_row_ids(_row), do: []

  defp authored_tab_row_ids(row) when is_map(row) do
    nested =
      case Map.get(row, "blocks") do
        children when is_list(children) -> authored_ids(children)
        _opaque -> []
      end

    authored_id(row) ++ nested
  end

  defp authored_tab_row_ids(_row), do: []

  # Both renderer body aliases are authored block lists when present. Count the
  # shadow too: replacing a parent must not smuggle an identity collision into
  # metadata merely because the other alias currently wins renderer precedence.
  defp authored_alias_ids(container) do
    Enum.flat_map(["children", "blocks"], fn key ->
      case Map.get(container, key) do
        children when is_list(children) -> authored_ids(children)
        _other -> []
      end
    end)
  end

  defp authored_id(%{"id" => id}) when is_binary(id) and id != "", do: [id]
  defp authored_id(_value), do: []

  # Top-level id → index for every template-locked block.
  defp locked_index_map(blocks) do
    blocks
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {block, idx}, acc ->
      if is_map(block) and Map.get(block, "locked") == true do
        Map.put(acc, block_id(block), idx)
      else
        acc
      end
    end)
  end

  # True when the block with `id` is template-locked. Templates seed locks at
  # the top level, but raw/legacy documents can carry locked nested children;
  # once those children are addressable they must retain the same remove /
  # replace protection.
  defp locked_at?(blocks, id) do
    Enum.any?(blocks, fn block ->
      (block_id(block) == id and block_locked?(block)) or
        Enum.any?(visible_child_lists(block), &locked_at?(&1, id))
    end)
  end

  # ── id resolution & structural transform (recurses containers) ─────────────

  # True when `id` names any block anywhere in `blocks` (recurses containers).
  defp id_exists?(blocks, id) do
    Enum.any?(blocks, fn block ->
      block_id(block) == id or Enum.any?(visible_child_lists(block), &id_exists?(&1, id))
    end)
  end

  defp direct_figure_child_id?(blocks, id) do
    Enum.any?(blocks, fn
      %{"type" => "figure", "child" => child} = block when is_map(child) ->
        block_id(child) == id or
          Enum.any?(visible_child_lists(block), &direct_figure_child_id?(&1, id))

      block when is_map(block) ->
        Enum.any?(visible_child_lists(block), &direct_figure_child_id?(&1, id))

      _block ->
        false
    end)
  end

  # Transform a block list, applying `fn` to the matching block at any depth.
  #
  # `fn` returns the replacement list for the array slot it was handed (one
  # block in → zero or more out), so a single helper drives patch (1→1),
  # replace (1→1), insert-after (1→2) and remove (1→0).
  #
  # Returns `nil` (distinct from `[]`) when `id` was not found at this level or
  # below, so callers can tell "not found" from "found and removed". Untouched
  # subtrees keep their identity; only the branch containing the target is
  # rebuilt.
  defp transform_at_id(blocks, id, fun) do
    case transform_with_flag(blocks, id, fn block -> {fun.(block), false} end) do
      {nil, _flag} -> nil
      {transformed, _flag} -> transformed
    end
  end

  # Variant of `transform_at_id` whose `fun` returns `{replacement_list, flag}`.
  # Returns `{transformed_blocks_or_nil, flag}` — the flag carries out-of-band
  # state past the walk. The :removed flag reaches only the immediate container.
  # The flag defaults to false when the target is never reached.
  defp transform_with_flag(blocks, id, fun) do
    transform_with_flag(blocks, id, fun, [])
  end

  defp transform_with_flag([], _id, _fun, _acc), do: {nil, false}

  defp transform_with_flag([block | rest], id, fun, acc) do
    cond do
      block_id(block) == id ->
        {replacement, flag} = fun.(block)
        {Enum.reverse(acc) ++ replacement ++ rest, flag}

      true ->
        case transform_block_children(block, id, fun) do
          {nil, _} ->
            transform_with_flag(rest, id, fun, [block | acc])

          {next_block, flag} ->
            {Enum.reverse([next_block | acc]) ++ rest,
             if(flag == :removed, do: false, else: flag)}
        end
    end
  end

  # ── small helpers ──────────────────────────────────────────────────────────

  defp transform_block_children(block, id, fun) do
    case visible_child_container(block) do
      {:blocks, key, children} ->
        case transform_with_flag(children, id, fun) do
          {nil, _flag} ->
            {nil, false}

          {next_children, :removed} ->
            {block |> Map.put(key, next_children) |> drop_section_place(id), false}

          {next_children, flag} ->
            {Map.put(block, key, next_children), flag}
        end

      {:steps, rows} ->
        case transform_steps_rows(rows, id, fun, []) do
          {nil, _flag} -> {nil, false}
          {next_rows, flag} -> {Map.put(block, "steps", next_rows), flag}
        end

      {:tabs, rows} ->
        case transform_tabs_rows(rows, id, fun, []) do
          {nil, _flag} -> {nil, false}
          {next_rows, flag} -> {Map.put(block, "tabs", next_rows), flag}
        end

      {:columns, columns} ->
        case transform_columns(columns, id, fun, []) do
          {nil, _flag} -> {nil, false}
          {next_columns, flag} -> {Map.put(block, "columns", next_columns), flag}
        end

      {:figure, child} ->
        case transform_with_flag([child], id, fun) do
          {nil, _flag} ->
            {nil, false}

          {[next_child], flag} when is_map(next_child) ->
            {Map.put(block, "child", next_child), flag}

          {_invalid_shape, _flag} ->
            {nil, false}
        end

      nil ->
        {nil, false}
    end
  end

  defp drop_section_place(
         %{"type" => "section", "layout" => %{"mode" => "place", "frames" => frames}} = section,
         id
       )
       when is_map(frames) do
    if Enum.any?(section["blocks"], &(block_id(&1) == id)) do
      section
    else
      update_in(section, ["layout", "frames"], fn frames ->
        Map.new(frames, fn
          {name, %{"places" => places} = frame} when is_map(places) ->
            {name, %{frame | "places" => Map.delete(places, id)}}

          other ->
            other
        end)
      end)
    end
  end

  defp drop_section_place(block, _id), do: block

  defp transform_steps_rows([], _id, _fun, _acc), do: {nil, false}

  defp transform_steps_rows([row | rest], id, fun, acc) when is_map(row) do
    case visible_row_container(row) do
      {key, children} ->
        case transform_with_flag(children, id, fun) do
          {nil, _flag} ->
            transform_steps_rows(rest, id, fun, [row | acc])

          {next_children, flag} ->
            {Enum.reverse([Map.put(row, key, next_children) | acc]) ++ rest, flag}
        end

      nil ->
        transform_steps_rows(rest, id, fun, [row | acc])
    end
  end

  defp transform_steps_rows([row | rest], id, fun, acc),
    do: transform_steps_rows(rest, id, fun, [row | acc])

  defp transform_tabs_rows([], _id, _fun, _acc), do: {nil, false}

  defp transform_tabs_rows([%{"blocks" => children} = row | rest], id, fun, acc)
       when is_list(children) do
    case transform_with_flag(children, id, fun) do
      {nil, _flag} ->
        transform_tabs_rows(rest, id, fun, [row | acc])

      {next_children, flag} ->
        {Enum.reverse([Map.put(row, "blocks", next_children) | acc]) ++ rest, flag}
    end
  end

  defp transform_tabs_rows([row | rest], id, fun, acc),
    do: transform_tabs_rows(rest, id, fun, [row | acc])

  defp transform_columns([], _id, _fun, _acc), do: {nil, false}

  defp transform_columns([children | rest], id, fun, acc) when is_list(children) do
    case transform_with_flag(children, id, fun) do
      {nil, _flag} ->
        transform_columns(rest, id, fun, [children | acc])

      {next_children, flag} ->
        {Enum.reverse([next_children | acc]) ++ rest, flag}
    end
  end

  defp transform_columns([opaque | rest], id, fun, acc),
    do: transform_columns(rest, id, fun, [opaque | acc])

  @doc false
  # The block lists `block` holds that an op can address, as `Patch` walks them, each
  # under the slot it sits in (`"blocks"`, `{"columns", 1, "column"}`, `"child"`): a
  # section's or expandable's blocks, `columns` cells, a `figure` child, `steps` and
  # `tabs` rows and a terminal's children. `BlockOps.BlockFence` reads blocks through it.
  def visible_slots(block) when is_map(block) do
    case visible_child_container(block) do
      {:blocks, key, children} -> [{key, children}]
      {:figure, child} -> [{"child", [child]}]
      {:steps, rows} -> indexed_slots("steps", rows, &step_row_children/1)
      {:tabs, rows} -> indexed_slots("tabs", rows, &tab_row_children/1)
      {:columns, columns} -> indexed_slots("columns", columns, &column_children/1)
      nil -> []
    end
  end

  def visible_slots(_block), do: []

  defp visible_child_lists(block) do
    case visible_child_container(block) do
      {:blocks, _key, children} ->
        [children]

      {:steps, rows} ->
        Enum.flat_map(rows, fn
          row when is_map(row) ->
            case visible_row_container(row) do
              {_key, children} -> [children]
              nil -> []
            end

          _row ->
            []
        end)

      {:tabs, rows} ->
        Enum.flat_map(rows, fn
          %{"blocks" => children} when is_list(children) -> [children]
          _row -> []
        end)

      {:columns, columns} ->
        Enum.filter(columns, &is_list/1)

      {:figure, child} ->
        [[child]]

      nil ->
        []
    end
  end

  defp visible_child_container(%{"type" => "section", "blocks" => blocks})
       when is_list(blocks),
       do: {:blocks, "blocks", blocks}

  defp visible_child_container(%{"type" => "expandable"} = block) do
    case visible_alias(block) do
      {key, children} -> {:blocks, key, children}
      nil -> nil
    end
  end

  defp visible_child_container(%{"type" => "steps", "steps" => rows}) when is_list(rows),
    do: {:steps, rows}

  defp visible_child_container(%{"type" => "tabs", "tabs" => rows}) when is_list(rows),
    do: {:tabs, rows}

  defp visible_child_container(%{"type" => "columns", "columns" => columns})
       when is_list(columns),
       do: {:columns, columns}

  defp visible_child_container(%{"type" => "figure", "child" => child}) when is_map(child),
    do: {:figure, child}

  defp visible_child_container(%{"type" => "terminal", "children" => children} = block)
       when is_list(children) do
    if Map.has_key?(block, "blocks"), do: nil, else: {:blocks, "children", children}
  end

  defp visible_child_container(%{"type" => "terminal"}), do: nil

  defp visible_child_container(_block), do: nil

  defp visible_row_container(row), do: visible_alias(row)

  # Renderer precedence is truthy `children` before `blocks`. A malformed
  # truthy value therefore hides the shadow alias instead of exposing content
  # the reader does not render; nil/false retain the legacy fallback.
  defp visible_alias(container) do
    case Map.get(container, "children") do
      children when children not in [nil, false] ->
        if is_list(children), do: {"children", children}, else: nil

      _absent ->
        case Map.get(container, "blocks") do
          blocks when is_list(blocks) -> {"blocks", blocks}
          _other -> nil
        end
    end
  end

  # Shallow / replace-by-key merge of `patch` over `target`, then re-pin `id`
  # and `type` so a patch can never mutate the block's identity or kind.
  # Map.merge replaces wholesale per key (arrays/objects are not deep-merged),
  # matching the op contract's shallow-merge rule.
  defp merge_block(target, patch) do
    target
    |> Map.merge(patch)
    |> Map.put("id", Map.get(target, "id"))
    |> Map.put("type", Map.get(target, "type"))
  end

  defp block_id(block) when is_map(block), do: Map.get(block, "id")
  defp block_id(_block), do: nil

  defp block_locked?(block) when is_map(block), do: Map.get(block, "locked") == true
  defp block_locked?(_block), do: false

  # Minimal per-type coercion for field-* LEAF blocks (P2.1). For field-boolean
  # only the `"value"` key is touched (string "true"/"false" → real bool) so a
  # stringy checkbox value can never land in the store as a binary. A
  # field-number patch that touches value/min/max/step goes through
  # `FieldNumber.validate/2`: numeric text becomes a number, "" becomes nil, and
  # a value the Paper editor's number form would refuse (not a number, outside
  # min..max) is refused here too (`:error`). All other field types
  # (string/slug/text/select/datetime/color) keep their value as-is. Non-field
  # blocks (rich text, callout, …) are returned untouched, so the P1 path is
  # byte-identical.
  defp coerce_field_patch(%{"type" => "field-boolean"}, patch) do
    case Map.fetch(patch, "value") do
      {:ok, "true"} -> {:ok, Map.put(patch, "value", true)}
      {:ok, "false"} -> {:ok, Map.put(patch, "value", false)}
      _ -> {:ok, patch}
    end
  end

  defp coerce_field_patch(%{"type" => "field-number"} = target, patch) do
    numbers = Map.take(patch, FieldNumber.number_keys())

    if numbers == %{} do
      {:ok, patch}
    else
      case FieldNumber.validate(target, numbers) do
        {:ok, parsed} -> {:ok, Map.merge(patch, parsed)}
        {:error, _reason} -> :error
      end
    end
  end

  # A field-select patch that carries `options` (the canvas settings disclosure
  # edits the list) must send a list of `%{"value" => text}` with an optional text
  # `"label"` and no repeated value: the reader looks each option up by value.
  defp coerce_field_patch(%{"type" => "field-select"}, %{"options" => options} = patch) do
    if select_options?(options), do: {:ok, patch}, else: :error
  end

  defp coerce_field_patch(_target, patch), do: {:ok, patch}

  defp select_options?(options) when is_list(options) do
    Enum.all?(options, fn
      %{"value" => value} = option when is_binary(value) and value != "" ->
        Map.keys(option) -- ["value", "label"] == [] and
          is_binary(Map.get(option, "label", ""))

      _ ->
        false
    end) and
      length(Enum.uniq_by(options, & &1["value"])) == length(options)
  end

  defp select_options?(_options), do: false

  defp op_for_error(id, patch), do: %{"op" => "patch-block", "id" => id, "patch" => patch}
end
