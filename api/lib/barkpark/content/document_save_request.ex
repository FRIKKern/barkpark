defmodule Barkpark.Content.DocumentSaveRequest do
  @moduledoc """
  One open canvas and its last receipt (0026). All operations below run
  with the document ops lock held. Neither a retry nor a discard renews it.
  """

  use Ecto.Schema
  import Ecto.Query

  alias Barkpark.Content.{DocumentOpsLock, DraftId, RequestDigest}
  alias Barkpark.Repo

  @lifetime 86_400
  @document_limit 1024
  @member_limit 64
  @token_limit 512
  @all_tokens 768

  schema "document_save_requests" do
    field :document, :string
    field :lock_key, :integer
    field :destination, :string
    field :member, :boolean
    field :caller_id, Ecto.UUID
    field :next_id, Ecto.UUID
    field :blocked, :boolean, default: false
    field :decided_id, Ecto.UUID
    field :digest, :string
    field :rev, :string
    field :no_op, :boolean
    field :opened_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
  end

  # Fixed-size keys keep even long Unicode document and field names out of
  # the receipt. The field route and the document route have distinct keys.
  def document(ws, project, dataset, type, id) do
    RequestDigest.bound_scope("doc", [ws, project, dataset, type, DraftId.published_id(id)])
  end

  def scope(ws, project, dataset, type, id, field, {kind, caller}) do
    %{
      document: document(ws, project, dataset, type, id),
      lock_key: DocumentOpsLock.key(id, type, dataset),
      destination: RequestDigest.bound_scope("destination", field),
      member: kind == :member,
      caller_id: caller
    }
  end

  def now do
    %{rows: [[time]]} = Repo.query!("SELECT clock_timestamp()")
    time
  end

  def open(scope) do
    time = now()
    rows = where(__MODULE__, [r], r.document == ^scope.document)
    Repo.delete_all(where(rows, [r], r.expires_at <= ^time))

    with :ok <- make_room(rows, scope, time) do
      row =
        struct!(__MODULE__, scope)
        |> Ecto.Changeset.change(
          next_id: Ecto.UUID.generate(),
          opened_at: time,
          expires_at: DateTime.add(time, @lifetime)
        )
        |> Repo.insert!()

      {:ok, %{next: row.next_id}}
    end
  end

  defp make_room(rows, %{member: member, caller_id: caller}, time) do
    mine = where(rows, [r], r.member == ^member and r.caller_id == ^caller)
    tokens = where(rows, [r], not r.member)
    limit = if member, do: @member_limit, else: @token_limit

    # Expiry in the tightest bucket frees a slot in every enclosing bucket.
    cond do
      Repo.aggregate(mine, :count) >= limit ->
        replace_or_wait(mine, mine, time)

      not member and Repo.aggregate(tokens, :count) >= @all_tokens ->
        replace_or_wait(mine, tokens, time)

      Repo.aggregate(rows, :count) >= @document_limit ->
        replace_or_wait(mine, rows, time)

      true ->
        :ok
    end
  end

  defp replace_or_wait(mine, full, time) do
    oldest =
      Repo.one(
        from r in mine,
          where: is_nil(r.decided_id),
          order_by: [r.opened_at, r.id],
          limit: 1
      )

    if oldest do
      Repo.delete!(oldest)
      :ok
    else
      expiry = Repo.aggregate(full, :min, :expires_at)
      {:error, {:capacity, max(1, ceil(DateTime.diff(expiry, time, :microsecond) / 1_000_000))}}
    end
  end

  def lookup(scope, id) do
    case Repo.one(from r in __MODULE__, where: r.next_id == ^id or r.decided_id == ^id) do
      nil ->
        {:error, :request_gone}

      row ->
        cond do
          Map.take(row, Map.keys(scope)) != scope -> {:error, :not_found}
          DateTime.compare(row.expires_at, now()) != :gt -> {:error, :request_gone}
          true -> {:ok, row}
        end
    end
  end

  def close(%{next_id: id} = row, id) do
    Repo.delete!(row)
    {:ok, :closed}
  end

  def close(_, _), do: {:ok, :closed}

  @doc "Block the document's next IDs and report the number of matched slots, including zero."
  def block_unused!(doc) do
    key = document(doc.workspace_id, doc.project_id, doc.dataset, doc.type, doc.doc_id)
    rows = where(__MODULE__, [r], r.document == ^key)
    {count, _} = Repo.update_all(rows, set: [blocked: true])
    {:ok, count}
  end

  def decide(row, digest, result) do
    Barkpark.Content.InsertOnly.seam!(:before_save_receipt)

    row
    |> Ecto.Changeset.change(
      decided_id: row.next_id,
      next_id: Ecto.UUID.generate(),
      blocked: false,
      digest: digest,
      rev: result && result.rev,
      no_op: result && Map.get(result, :no_op, false),
      expires_at: DateTime.add(now(), @lifetime)
    )
    |> Repo.update!()
    |> receipt()
  end

  def receipt(row) do
    ids = %{requestId: row.decided_id, next: row.next_id}

    if row.rev do
      Map.merge(ids, %{outcome: "committed", rev: row.rev, no_op: row.no_op})
    else
      Map.put(ids, :outcome, "retired")
    end
  end
end
