defmodule Barkpark.Content.ProposalService do
  @moduledoc """
  Review local text edits and commit a single conditional draft patch.

  The caller supplies an authorized server scope with workspace_id, project_id,
  dataset, type, actor_class and CallerContext in caller_context. Only a human
  user may approve, reject, undo or publish. Keys are scoped to the operation, record and user.

  Select existing field names or %{"block_id" => id} for a plain paragraph.
  The instruction is one replacement string, %{"replacements" => strings} in
  selection order, or %{"question" => text}. No client patch is accepted.
  """

  import Ecto.Query
  alias Barkpark.{Content, Repo}

  alias Barkpark.Content.{
    CallerContext,
    Document,
    DraftId,
    Envelope,
    InsertOnly,
    MutationEvent,
    ProposalRows,
    Schema,
    Scope,
    SessionPublish
  }

  defmodule Proposal do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: true}
    schema "document_proposals" do
      field :workspace_id, :binary_id
      field :project_id, :binary_id
      field :dataset, :string
      field :type, :string
      field :doc_id, :string
      field :document_id, :binary_id
      field :actor, :map
      field :base_rev, :string
      field :rows, {:array, :map}
      field :expires, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  defmodule Receipt do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: true}
    schema "proposal_changesets" do
      field :workspace_id, :binary_id
      field :proposal_id, :binary_id
      field :document_id, :binary_id
      field :doc_id, :string
      field :rev_after, :string
      field :rows, {:array, :map}
      field :approved_by, :string
      field :apply_key, :binary
      field :undo_key, :binary
      field :undone_by, :string
      field :undo_rev, :string
      field :published_rev, :string
      field :published_by, :string
      field :published_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  defmodule Rejection do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:proposal_id, :binary_id, autogenerate: false}
    schema "proposal_rejections" do
      field :workspace_id, :binary_id
      field :rejected_by, :string
      field :rejected_at, :utc_datetime_usec
      field :reason, :string
    end
  end

  def propose(scope, id, rev, selection, instruction) do
    with :ok <- authorize(scope, :propose),
         :ok <- precondition(rev),
         {:ok, doc} <- base(scope, id),
         true <- doc.rev == rev,
         {:ok, view} <- view(scope, doc) do
      propose_text(scope, doc, view, selection, instruction)
    else
      false -> error(409, :proposal_stale)
      failure -> failure
    end
  end

  defp propose_text(_, _, _, _, %{"question" => text} = m)
       when map_size(m) == 1 and is_binary(text) do
    {:question, text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()}
  end

  defp propose_text(scope, doc, view, selection, instruction) do
    with {:ok, rows} <- ProposalRows.build(view, doc, selection, instruction) do
      caller = scope.caller_context

      proposal =
        %Proposal{
          workspace_id: scope.workspace_id,
          project_id: doc.project_id,
          dataset: doc.dataset,
          type: doc.type,
          doc_id: doc.doc_id,
          document_id: doc.id,
          actor: %{
            "class" => to_string(scope.actor_class),
            "id" => caller.token_id || caller.user_id
          },
          base_rev: doc.rev,
          expires: DateTime.add(DateTime.utc_now(), 15, :minute),
          rows: rows
        }
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.foreign_key_constraint(:document_id)
        |> Ecto.Changeset.foreign_key_constraint(:workspace_id)

      case Repo.insert(proposal) do
        {:ok, saved} -> {:ok, Map.take(saved, [:id, :actor, :expires, :rows])}
        {:error, _} -> error(409, :proposal_stale)
      end
    end
  end

  def index(scope) do
    with :ok <- authorize(scope, :propose) do
      query =
        from p in states(scope), order_by: [desc: p.inserted_at, desc: p.id], limit: 100

      {:ok, Enum.map(Repo.all(query), &state/1)}
    end
  end

  def show(scope, id) do
    with :ok <- authorize(scope, :propose),
         {:ok, uuid} <- uuid(id) do
      query =
        from p in states(scope),
          where: p.id == ^uuid,
          select_merge: %{rows: p.rows, document_id: p.document_id}

      case Repo.one(query) do
        nil ->
          error(404, :not_found)

        p ->
          rows = visible_rows(scope, p)
          {:ok, p |> state() |> Map.delete(:document_id) |> Map.put(:rows, rows)}
      end
    end
  end

  # Queue metadata and rejection reasons follow the same owner policy as the document.
  # After detachment there is no longer a row to prove ownership.
  defp reviewable(scope) do
    proposals = scoped_records(scope, Proposal)
    caller = scope.caller_context

    if not Scope.owner_visible?(caller, nil, false) and
         Content.owner_scoped?(scope.type, scope.dataset, opts(scope)) do
      docs = select(Scope.scope_to_owner(Document, caller), [d], d.id)
      where(proposals, [p], p.document_id in subquery(docs))
    else
      proposals
    end
  end

  defp decisions(scope) do
    from p in reviewable(scope),
      left_join: r in Receipt,
      on: r.proposal_id == p.id and r.workspace_id == p.workspace_id,
      left_join: d in Rejection,
      on: d.proposal_id == p.id
  end

  # A token can follow its own proposals. Reviewers see the scoped queue.
  # Select receipt metadata explicitly so neither idempotency keys nor old text leak.
  defp states(scope) do
    query =
      from [p, r, d] in decisions(scope),
        select: %{
          id: p.id,
          doc_id: p.doc_id,
          base_rev: p.base_rev,
          actor: p.actor,
          expires: p.expires,
          receipt:
            map(r, [
              :id,
              :doc_id,
              :rev_after,
              :approved_by,
              :inserted_at,
              :undo_rev,
              :undone_by,
              :published_rev,
              :published_by,
              :published_at
            ]),
          rejection: map(d, [:rejected_by, :rejected_at, :reason])
        }

    case scope.caller_context.token_id do
      nil -> query
      id -> where(query, [p], p.actor["id"] == ^id)
    end
  end

  # Ecto can materialize a projected LEFT JOIN as a map of nil values.
  defp state(p) do
    receipt = if p.receipt && p.receipt.id, do: p.receipt
    rejection = if p.rejection && p.rejection.rejected_at, do: p.rejection

    status =
      cond do
        rejection -> :rejected
        receipt && receipt.published_rev -> :published
        receipt && receipt.undo_rev -> :undone
        receipt -> :applied
        DateTime.compare(p.expires, DateTime.utc_now()) != :gt -> :expired
        true -> :pending
      end

    Map.merge(p, %{status: status, receipt: receipt, rejection: rejection})
  end

  # Recheck field visibility for this reviewer, even if the author saw more.
  defp visible_rows(scope, proposal) do
    with {:ok, doc} <- get(scope, proposal.doc_id, false),
         true <- doc.id == proposal.document_id,
         {:ok, view} <- view(scope, doc) do
      Enum.filter(proposal.rows, fn row ->
        match?({_, value} when is_binary(value), ProposalRows.resolve(view, row))
      end)
    else
      _ -> []
    end
  end

  def reject(scope, id, reason \\ nil) do
    with :ok <- authorize(scope, :write),
         {:ok, uuid} <- uuid(id),
         :ok <- check_reason(reason) do
      Repo.transaction(fn ->
        # Serialize the decision with approve/5 on the same immutable proposal.
        query =
          from p in reviewable(scope), where: p.id == ^uuid, lock: "FOR UPDATE"

        proposal = Repo.one(query) || abort(404, :not_found)

        if Repo.get_by(Receipt, proposal_id: proposal.id),
          do: abort(409, :proposal_already_applied)

        ensure_not_rejected!(proposal.id)

        Repo.insert!(%Rejection{
          proposal_id: proposal.id,
          workspace_id: proposal.workspace_id,
          rejected_by: scope.caller_context.user_id,
          rejected_at: DateTime.utc_now(),
          reason: reason
        })
        |> Map.take([:proposal_id, :rejected_by, :rejected_at, :reason])
      end)
    end
  end

  defp check_reason(nil), do: :ok

  defp check_reason(reason) when is_binary(reason) and byte_size(reason) <= 4096 do
    if String.contains?(reason, <<0>>), do: error(400, :invalid_reason), else: :ok
  end

  defp check_reason(_), do: error(400, :invalid_reason)

  defp ensure_not_rejected!(id) do
    if Repo.get(Rejection, id), do: abort(409, :proposal_rejected)
  end

  def apply(scope, id, key), do: write(scope, Proposal, id, key, &approve/5)
  def undo(scope, id, key), do: write(scope, Receipt, id, key, &invert/5)

  def undo_proposal(scope, id, key) do
    with {:ok, receipt_id} <- approval_id(scope, id), do: undo(scope, receipt_id, key)
  end

  def publish(scope, id, approval \\ nil) do
    with {:ok, receipt_id} <- approval_id(scope, id) do
      locked(scope, Receipt, receipt_id, fn receipt, doc, _view ->
        cond do
          receipt.published_rev ->
            if receipt.published_by == scope.caller_context.user_id,
              do: %{_rev: receipt.published_rev},
              else: abort(409, :proposal_stale)

          receipt.undo_rev ->
            abort(409, :proposal_undone)

          is_nil(doc) ->
            abort(409, :proposal_stale)

          true ->
            publish_approved(scope, receipt, approval)
        end
      end)
    end
  end

  defp approval_id(scope, id) do
    with :ok <- authorize(scope, :write),
         {:ok, uuid} <- uuid(id) do
      query =
        from [p, r, d] in decisions(scope),
          where: p.id == ^uuid,
          select: {r.id, d.proposal_id}

      case Repo.one(query) do
        nil -> error(404, :not_found)
        {_, rejected} when not is_nil(rejected) -> error(409, :proposal_rejected)
        {nil, _} -> error(409, :proposal_not_applied)
        {receipt_id, _} -> {:ok, receipt_id}
      end
    end
  end

  defp publish_approved(scope, receipt, approval) do
    publish = %{
      "id" => DraftId.published_id(receipt.doc_id),
      "type" => scope.type,
      "publishApproval" => approval
    }

    case Content.apply_mutations(
           [%{"publish" => publish}],
           scope.dataset,
           opts(scope, source: :api, proposal_id: receipt.proposal_id)
         ) do
      {:ok, {_, [%{document: %{"_rev" => rev}}]}} ->
        receipt
        |> Ecto.Changeset.change(
          published_rev: rev,
          published_by: scope.caller_context.user_id,
          published_at: DateTime.utc_now()
        )
        |> Repo.update!()

        %{_rev: rev}

      {:error, :publish_review_stale} ->
        abort(409, :proposal_stale)

      {:error, {:rev_mismatch, _}} ->
        abort(409, :proposal_stale)

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp uuid(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> error(404, :not_found)
    end
  end

  defp write(scope, table, id, key, action) do
    with :ok <- authorize(scope, :write),
         :ok <- check_key(key),
         {:ok, uuid} <- uuid(id) do
      locked(scope, table, uuid, fn record, doc, view ->
        action.(scope, record, doc, view, :crypto.hash(:sha256, key))
      end)
    end
  end

  defp locked(scope, table, uuid, action) do
    Repo.transaction(fn ->
      query = from r in scoped_records(scope, table), where: r.id == ^uuid

      # Follow the mutation door's destination-before-document lock order.
      doc_id = Repo.one(select(query, [r], r.doc_id)) || abort(404, :not_found)
      :ok = SessionPublish.lock!(scope.type, doc_id)
      InsertOnly.lock!(DraftId.published_id(doc_id), scope.dataset, scope.workspace_id)
      # Deletion locks the document before clearing its foreign keys.
      current = get(scope, doc_id, true)
      locked = from r in query, where: r.doc_id == ^doc_id, lock: "FOR UPDATE"
      record = Repo.one(locked) || abort(404, :not_found)
      if table == Proposal, do: ensure_not_rejected!(record.id)
      {doc, view} = target(scope, record, current)
      action.(record, doc, view)
    end)
  end

  defp scoped_records(scope, Proposal) do
    from p in Proposal,
      where: p.workspace_id == ^scope.workspace_id and p.project_id == ^scope.project_id,
      where: p.dataset == ^scope.dataset and p.type == ^scope.type
  end

  defp scoped_records(scope, Receipt) do
    proposals = select(scoped_records(scope, Proposal), [p], p.id)

    from r in Receipt,
      where: r.workspace_id == ^scope.workspace_id and r.proposal_id in subquery(proposals)
  end

  # A detached record can only replay. Never bind it to a new draft with the same name.
  defp target(_, %{document_id: nil}, _), do: {nil, nil}

  defp target(scope, %{document_id: pk}, {:ok, %{id: pk} = doc}) do
    case view(scope, doc) do
      {:ok, view} -> {doc, view}
      _ -> abort(404, :not_found)
    end
  end

  defp target(_, _, _), do: abort(404, :not_found)

  defp approve(scope, proposal, doc, view, key) do
    user = scope.caller_context.user_id
    rows = proposal.rows
    previous = Repo.get_by(Receipt, workspace_id: scope.workspace_id, proposal_id: proposal.id)

    cond do
      match?(%Receipt{apply_key: ^key, approved_by: ^user}, previous) ->
        result(previous)

      previous != nil ->
        abort(409, :proposal_already_applied)

      is_nil(doc) ->
        abort(404, :not_found)

      DateTime.compare(proposal.expires, DateTime.utc_now()) != :gt ->
        abort(409, :proposal_expired)

      rows == [] or Enum.any?(rows, &ProposalRows.missing?/1) ->
        abort(400, :missing_precondition)

      proposal.base_rev != doc.rev or not ProposalRows.valid?(rows, view, doc) ->
        abort(409, :proposal_stale)

      true ->
        patch(scope, doc, view, rows, "after", fn updated ->
          Repo.insert!(%Receipt{
            workspace_id: scope.workspace_id,
            proposal_id: proposal.id,
            document_id: updated.id,
            doc_id: updated.doc_id,
            rev_after: updated.rev,
            rows: ProposalRows.stamped(rows, updated),
            approved_by: user,
            apply_key: key
          })
        end)

        Repo.get_by!(Receipt, workspace_id: scope.workspace_id, proposal_id: proposal.id)
        |> result()
    end
  end

  defp result(receipt), do: Map.take(receipt, [:id, :doc_id, :rev_after, :rows, :approved_by])

  defp invert(scope, receipt, doc, view, key) do
    user = scope.caller_context.user_id

    cond do
      receipt.undo_key == key and receipt.undone_by == user ->
        receipt.undo_rev

      receipt.undo_rev != nil ->
        conflict(receipt.rows)

      is_nil(doc) ->
        abort(404, :not_found)

      true ->
        case conflicts(receipt, doc, view) do
          [] ->
            patch(scope, doc, view, receipt.rows, "before", fn updated ->
              receipt
              |> Ecto.Changeset.change(undo_key: key, undone_by: user, undo_rev: updated.rev)
              |> Repo.update!()
            end)

          changed ->
            conflict(changed)
        end
    end
  end

  defp conflict(rows) do
    Repo.rollback(%{status: 409, code: :undo_conflict, paths: Enum.map(rows, & &1["path"])})
  end

  # Replay the contiguous revision chain backwards under the document lock.
  # Even an edit that restored the same bytes invalidates that path. If events
  # were pruned before we reach the approval, no path can be proved intact.
  defp conflicts(receipt, doc, view) do
    rows = receipt.rows
    anchor = receipt.rev_after
    intact = Enum.filter(rows, &ProposalRows.intact?(&1, view, doc, anchor))

    if doc.rev == anchor or intact == [] do
      rows -- intact
    else
      rows -- unchanged_since(doc, anchor, intact)
    end
  end

  defp unchanged_since(doc, anchor, intact) do
    events =
      from e in MutationEvent,
        where: e.workspace_id == ^doc.workspace_id and e.project_id == ^doc.project_id,
        where: e.dataset == ^doc.dataset and e.type == ^doc.type and e.doc_id == ^doc.doc_id,
        order_by: [desc: e.id],
        select: {e.rev, e.previous_rev, e.document}

    {rev, intact} =
      events
      |> Repo.stream(max_rows: 20)
      |> Enum.reduce_while({doc.rev, intact}, fn
        _, {^anchor, _} = acc ->
          {:halt, acc}

        {rev, prev, snapshot}, {rev, unchanged} when is_binary(prev) ->
          {:cont, {prev, Enum.filter(unchanged, &match_value?(&1, snapshot, "after"))}}

        _, _ ->
          {:halt, {nil, []}}
      end)

    if rev == anchor, do: intact, else: []
  end

  defp patch(scope, doc, view, rows, side, save) do
    fields =
      Map.new(rows, fn row ->
        {path, _} = ProposalRows.resolve(view, row)
        {path, row[side]}
      end)

    patch = %{"id" => doc.doc_id, "type" => doc.type, "ifRevisionID" => doc.rev, "set" => fields}

    # Check what the writer actually stored before it flushes audit and events.
    hook = fn [%{id: id}] ->
      with true <- id == DraftId.draft_id(doc.doc_id),
           {:ok, updated} <- get(scope, id, true),
           {:ok, written} <- view(scope, updated),
           true <- Enum.all?(rows, &match_value?(&1, written, side)) do
        save.(updated)
      else
        _ -> abort(409, :proposal_stale)
      end
    end

    case Content.apply_mutations(
           [%{"patch" => patch}],
           scope.dataset,
           opts(scope, after_mutations: hook)
         ) do
      {:ok, {_, [%{document: %{"_rev" => rev}}]}} -> rev
      {:error, {:rev_mismatch, _}} -> abort(409, :proposal_stale)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp match_value?(row, view, side) do
    case ProposalRows.resolve(view, row) do
      {_, value} -> value == row[side]
      _ -> false
    end
  end

  defp base(scope, id) when is_binary(id) and id != "" do
    case get(scope, DraftId.draft_id(id), false) do
      {:error, :not_found} -> get(scope, id, false)
      result -> result
    end
  end

  defp base(_, _), do: error(400, :invalid_selection)

  defp get(scope, id, lock) do
    Content.get_document(id, scope.type, scope.dataset, opts(scope, for_update: lock))
  end

  defp view(scope, doc) do
    case Schema.get_schema_for_redaction(doc.type, doc.dataset, opts(scope)) do
      {:ok, schema} ->
        fields =
          for %{"name" => name, "type" => type} <- schema.fields,
              type in ~w(string text),
              do: name

        visible = Envelope.render(doc, schema, scope.caller_context)
        {:ok, Map.take(visible, ["blocks" | fields])}

      :error ->
        error(404, :not_found)
    end
  end

  defp opts(scope, extra \\ []) do
    [
      workspace_id: scope.workspace_id,
      project_id: scope.project_id,
      caller_context: scope.caller_context,
      user_id: scope.caller_context.user_id
    ] ++ extra
  end

  defp authorize(
         %{
           workspace_id: ws,
           project_id: project,
           dataset: dataset,
           type: type,
           actor_class: class,
           caller_context: %CallerContext{} = caller
         } = scope,
         operation
       )
       when is_binary(ws) and is_binary(project) and is_binary(dataset) and is_binary(type) do
    cond do
      Ecto.UUID.cast(ws) == :error or Ecto.UUID.cast(project) == :error or
        dataset == "" or type == "" ->
        error(403, :forbidden)

      operation == :propose and class in [:b3_propose, :agent] and
        caller.principal_type == :api_token and is_binary(caller.token_id) and
          caller.token_id != "" ->
        :ok

      class == :human and caller.principal_type == :user and caller.token_id == nil and
        is_binary(caller.user_id) and String.trim(caller.user_id) != "" and
        caller.actor == nil and Map.get(scope, :token_class) == nil and
          not Enum.any?(caller.roles, &(&1 in ["agent", "b3_propose", :agent, :b3_propose])) ->
        :ok

      true ->
        error(403, :forbidden)
    end
  end

  defp authorize(_, _), do: error(403, :forbidden)

  defp precondition(rev) when is_binary(rev) do
    if String.trim(rev) == "", do: error(400, :missing_precondition), else: :ok
  end

  defp precondition(_), do: error(400, :missing_precondition)

  defp check_key(key) when is_binary(key) and byte_size(key) in 1..255 do
    if String.trim(key) == "", do: error(400, :missing_idempotency_key), else: :ok
  end

  defp check_key(_), do: error(400, :missing_idempotency_key)
  defp error(status, code), do: {:error, %{status: status, code: code}}
  defp abort(status, code), do: Repo.rollback(%{status: status, code: code})
end
