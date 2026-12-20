defmodule BarkparkWeb.DocumentOpsController do
  @moduledoc """
  `POST /v1/data/doc/:dataset/:type/:doc_id/ops` — apply PortableDoc block ops
  to any document type, over HTTP.

  The product-era core rule (docs/contracts/product-era.md): anything Studio can
  do, the API can do too. Studio's block editor writes a non-paper document by
  calling `Content.apply_document_block_op/5` in-process. Before this route no
  HTTP caller could, so an app outside the Phoenix process could not edit the
  blocks Studio edits. This controller is the same call behind the write tier.

  Body: `{"op": {...}, "ifRev": "<the document's current _rev>"}` for one op,
  or `{"ops": [...], "ifRev": ...}` for a batch. A batch folds in memory, each op
  over the result of the one before, and lands in one write
  (`Content.apply_document_block_ops/5`): one invalid op and nothing is written.
  It answers `{"result": {"results": [one receipt per op], "rev", ...}}`; a
  single op keeps its own receipt shape.

  - `ifRev` is required, as it is for Studio's editor: an op without a
    revision fence could overwrite a newer edit.
  - A stale `ifRev` answers 412 `precondition_failed` and writes nothing.
  - Papers and sessions are refused: they carry an integer `rev` and stream
    frames, and take ops at `/v1/plugins/bulldocs/{papers,sessions}/:slug/ops`.
  - A type with no schema in scope answers 404 `not_found`.
  - Draft first: when `drafts.<doc_id>` exists the op edits the draft, as
    Studio's editor does and as `?perspective=raw` reads it. Otherwise it edits
    the document itself.

  `POST /v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops` is the field
  twin: Studio's field canvas (`handlers/field_blocks.ex`) edits one
  block-editor `richText` field through `Content.apply_field_block_ops/6`, and
  this route makes the same call. Body: `{"ops": [...], "ifRev": "<_rev>"}`.
  The ops apply in order to `content[field]` and land in one write, so the
  batch applies whole or not at all. The same `ifRev`, draft-first and
  papers/sessions rules apply. A field that is missing or not a block-editor
  field answers 422 `invalid_op`, as does a block outside the field's
  vocabulary. Success: `{"result": {"field", "blocks", "written_doc_id", "rev"}}`.

  `"fence": true` on either batch route keeps the strict `ifRev` check. If
  the batch changes nothing, it still advances the draft revision and returns
  `fenced: true`. This lets an author cancel a pending write at the old rev.

  `"fence": "blocks"` on the field route narrows a stale `ifRev` to the blocks
  the batch names (targets and anchors): when each reads the same at `ifRev`
  (its revision snapshot) as now, the ops apply to the current field. Another
  writer's paragraph, or another field, no longer refuses the batch; a change
  to a block it names still answers 412. Without the key, any stale rev is 412.

  `"fence": "fields"` narrows a stale `ifRev` to the one field instead: unchanged
  since `ifRev`, the ops apply to the current field; changed, the batch is a 422
  `field_conflict` with `details.fields` naming it (decision record 0022). With no
  snapshot of `ifRev` left, the 412.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{Errors, Warnings}
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.Plugs.DocumentContract

  plug DocumentContract

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  def apply_op(conn, %{"dataset" => dataset, "type" => type, "doc_id" => doc_id} = params) do
    body = op_body(params)
    if_rev = params["ifRev"]
    opts = [source: :api] ++ scope_opts(conn)

    cond do
      body == :malformed ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "malformed_op",
          "body must carry an op object naming a DocPatchOp in its \"op\" key, " <>
            "or a non-empty \"ops\" list of them, not both"
        )

      not (is_binary(if_rev) and if_rev != "") ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "malformed_op",
          "ifRev is required: read the document and send its current _rev"
        )

      Content.blocks_type?(type) ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "invalid_op",
          "#{type} documents take ops at /v1/plugins/bulldocs/#{type}s/:slug/ops"
        )

      opts = document_opts(conn, type, dataset, opts) ->
        opts = opts ++ [if_rev: if_rev]
        opts = if params["fence"] == true, do: Keyword.put(opts, :fence, :revision), else: opts
        run_op(conn, doc_id, type, body, dataset, opts)

      true ->
        ErrorResponse.emit(conn, {:error, :not_found}, "no schema for type #{type}")
    end
  end

  defp op_body(%{"op" => op} = params) when not is_map_key(params, "ops"),
    do: if(valid_op?(op), do: {:single, op}, else: :malformed)

  defp op_body(%{"ops" => ops} = params) when not is_map_key(params, "op"),
    do: if(valid_ops?(ops), do: {:batch, ops}, else: :malformed)

  defp op_body(_params), do: :malformed

  defp valid_op?(op), do: is_map(op) and is_binary(op["op"])
  defp valid_ops?(ops), do: is_list(ops) and ops != [] and Enum.all?(ops, &valid_op?/1)

  def apply_field_ops(
        conn,
        %{"dataset" => dataset, "type" => type, "doc_id" => doc_id, "field" => field} = params
      ) do
    ops = params["ops"]
    if_rev = params["ifRev"]
    opts = [source: :api] ++ scope_opts(conn)

    cond do
      not valid_ops?(ops) ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "malformed_op",
          "body must carry a non-empty \"ops\" list, each entry naming a DocPatchOp in its \"op\" key"
        )

      not (is_binary(if_rev) and if_rev != "") ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "malformed_op",
          "ifRev is required: read the document and send its current _rev"
        )

      Content.blocks_type?(type) ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "invalid_op",
          "#{type} documents take ops at /v1/plugins/bulldocs/#{type}s/:slug/ops"
        )

      opts = document_opts(conn, type, dataset, opts) ->
        target = edit_target(doc_id, type, dataset, opts)
        opts = opts ++ [if_rev: if_rev]

        fence =
          case params["fence"] do
            true -> [fence: :revision]
            "blocks" -> [fence: :blocks]
            "fields" -> [fence: :fields]
            _ -> []
          end

        Warnings.reset()

        Content.apply_field_block_ops(target, type, field, ops, dataset, opts ++ fence)
        |> draft_gone_under(target, type, dataset, opts)
        |> field_ops_response(conn)

      true ->
        ErrorResponse.emit(conn, {:error, :not_found}, "no schema for type #{type}")
    end
  end

  # The raw lookup is only the presence check (a miss is a 404). The schema that
  # rides along as `:field_revs_schema` reaches Envelope field redaction, so it
  # comes from the redaction resolver instead.
  defp document_opts(conn, type, dataset, opts) do
    case Content.get_schema(type, dataset, opts) do
      {:ok, _schema} ->
        if DocumentContract.representation(conn) == :v0_2,
          do: field_revs_schema(type, dataset, opts),
          else: opts

      _ ->
        nil
    end
  end

  defp field_revs_schema(type, dataset, opts) do
    case Content.Schema.get_schema_for_redaction(type, dataset, opts) do
      {:ok, schema} -> Keyword.put(opts, :field_revs_schema, schema)
      :error -> nil
    end
  end

  defp field_ops_response({:ok, result}, conn), do: json(conn, with_warnings(%{result: result}))

  defp field_ops_response({:error, {:no_such_field, field}}, conn),
    do: invalid_op(conn, "#{inspect(field)} is not a field of this type")

  defp field_ops_response({:error, {:not_a_blocks_field, field}}, conn),
    do: invalid_op(conn, "#{inspect(field)} is not a block-editor field (editor: blocks)")

  defp field_ops_response({:error, {:out_of_vocabulary, why}}, conn),
    do: invalid_op(conn, "not allowed in this field: #{why}")

  defp field_ops_response(error, conn), do: op_error_response(error, conn)

  defp invalid_op(conn, message),
    do: ErrorResponse.emit_custom(conn, :unprocessable_entity, "invalid_op", message)

  defp run_op(conn, doc_id, type, body, dataset, opts) do
    target = edit_target(doc_id, type, dataset, opts)
    Warnings.reset()

    result =
      case body do
        {:single, op} -> Content.apply_document_block_op(target, type, op, dataset, opts)
        {:batch, ops} -> Content.apply_document_block_ops(target, type, ops, dataset, opts)
      end
      |> draft_gone_under(target, type, dataset, opts)

    case result do
      {:ok, result} -> json(conn, with_warnings(%{result: result}))
      error -> op_error_response(error, conn)
    end
  end

  # The PortableDoc ratchet's report-only warning (R4.5) rides the success body;
  # the key is omitted when nothing was queued.
  defp with_warnings(body) do
    case Warnings.drain() do
      [] -> body
      warnings -> Map.put(body, :warnings, warnings)
    end
  end

  @doc """
  task-61b7cf04d2662f85 — `edit_target/4` names the draft before the op runs; a publish in
  between removes it, and the op found nothing: a 404 where the document only moved under
  the fence (five editors on one post, one of them publishing every 30 s, studio
  task-86f75846c256e3b4). With the draft gone and the published row standing, the answer
  is the one any stale `ifRev` gets: `{:rev_mismatch, %{actual: <the published rev>}}`, a
  412 the caller resends on. Anything else passes through.
  """
  def draft_gone_under(
        {:error, :not_found} = result,
        "drafts." <> published_id,
        type,
        dataset,
        opts
      ) do
    case Content.get_document(published_id, type, dataset, opts) do
      {:ok, %{rev: actual}} when is_binary(actual) ->
        {:error, {:rev_mismatch, %{expected: Keyword.get(opts, :if_rev), actual: actual}}}

      _ ->
        result
    end
  end

  def draft_gone_under(result, _target, _type, _dataset, _opts), do: result

  # The refusals both doors share: one envelope per reason, whichever route ran.
  defp op_error_response(error, conn) do
    case error do
      {:error, :not_found} ->
        ErrorResponse.emit(conn, {:error, :not_found})

      {:error, {:rev_mismatch, %{}} = reason} ->
        ErrorResponse.emit(conn, {:error, reason})

      # `fence: "fields"` and another editor changed the field (decision record 0022).
      {:error, {:field_conflict, %{}} = reason} ->
        ErrorResponse.emit(conn, {:error, reason})

      {:error, :precondition_failed} ->
        ErrorResponse.emit_custom(
          conn,
          :precondition_failed,
          "precondition_failed",
          "this op needs a revision fence"
        )

      {:error, {:halted, _reason} = reason} ->
        ErrorResponse.emit(conn, {:error, reason})

      # The mutate door's task guards (claim, close, plugin fences) and the
      # writer's task validation: the same 422 `validation_failed` with
      # per-field details that /v1/data/mutate answers (owner ruling #35).
      {:error, {:invalid_task_content, %{}} = reason} ->
        ErrorResponse.emit(conn, {:error, reason})

      # A non-admin op changed a schema `readOnly` field (owner ruling #35).
      {:error, {:read_only_fields, _fields} = reason} ->
        ErrorResponse.emit(conn, {:error, reason})

      # A string set in a Portable Text field (`Content.PortableTextStrings`).
      {:error, {:validation_failed, _subject, %{}, _hint} = reason} ->
        ErrorResponse.emit(conn, {:error, reason})

      # C083: a held instance refuses the write at the door. 503 transient, never an op fault.
      {:error, {:write_admission, _}} = refused ->
        write_admission_refused(conn, refused)

      {:error, _other} ->
        ErrorResponse.emit_custom(
          conn,
          :unprocessable_entity,
          "invalid_op",
          "the op could not be applied"
        )
    end
  end

  defp edit_target("drafts." <> _ = doc_id, _type, _dataset, _opts), do: doc_id

  defp edit_target(doc_id, type, dataset, opts) do
    draft_id = "drafts." <> doc_id

    case Content.get_document(draft_id, type, dataset, opts) do
      {:ok, _draft} -> draft_id
      _ -> doc_id
    end
  end

  # C083: the door's refusal as the canonical transient envelope (503 `storage_unavailable`),
  # the same answer every other write door gives while the instance is held.
  defp write_admission_refused(conn, refused) do
    env = Errors.to_envelope(refused, conn)

    conn
    |> put_status(env.status)
    |> json(%{error: Map.delete(env, :status)})
  end
end
