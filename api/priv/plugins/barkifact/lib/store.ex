defmodule Barkpark.Plugins.Barkifact.Store do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Repo
  alias Barkpark.Content.{Broadcast, Document, Revision, Writer}
  alias Barkpark.ManagedRuntime.WriteAdmission.Door
  alias Barkpark.Plugins.Barkifact.{Files, Input}
  alias Barkpark.Tenancy.ScopeTeardownLock

  @type_name "barkifact"
  @cursor_salt "barkifact list"

  def list(scope, params) do
    with {:ok, limit} <- limit(params["limit"]),
         {:ok, cursor} <- decode_cursor(params["cursor"], scope) do
      rows =
        scope
        |> readable()
        |> after_cursor(cursor)
        |> order_by([d], desc: d.updated_at, desc: d.doc_id)
        |> limit(^(limit + 1))
        |> select_receipt_fields()
        |> Repo.all()

      {docs, rest} = Enum.split(rows, limit)
      next = if rest != [], do: encode_cursor(List.last(docs), scope)
      {:ok, docs, next}
    end
  end

  def fetch(scope, id), do: scoped_id(scope, id) |> find()

  def publish(scope, params) do
    with {:ok, title, content} <- Input.document(params, %Document{}),
         {:ok, content, refs} <- Files.store(content, scope) do
      id = :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

      attrs = %{
        doc_id: id,
        type: @type_name,
        dataset: scope.dataset.slug,
        dataset_id: scope.dataset.id,
        workspace_id: scope.workspace_id,
        project_id: scope.dataset.project_id,
        scope_source: "explicit",
        owner_id: owner_id(scope.caller),
        status: "published",
        title: title,
        content: content,
        rev: Writer.generate_rev()
      }

      write(scope, fn ->
        %Document{}
        |> Document.changeset(attrs)
        |> Ecto.Changeset.put_change(:plugin_managed, true)
        |> Repo.insert()
        |> record(scope, "publish", nil)
      end)
      |> Files.keep_or_discard(refs, scope)
    end
  end

  def update(scope, id, params) do
    # Blobs are written before the transaction, from a read at the same
    # revision; the locked read below must still hold that revision.
    with {:ok, doc} <- fetch(scope, id),
         :ok <- check_revision(doc, params["ifRev"]),
         {:ok, title, content} <- Input.document(params, doc),
         {:ok, content, refs} <- Files.store(content, scope) do
      write(scope, fn ->
        with {:ok, doc} <- lock_document(scope, id),
             :ok <- check_revision(doc, params["ifRev"]) do
          save_version(doc, title, content, scope)
        end
      end)
      |> Files.keep_or_discard(refs, scope)
    end
  end

  def rollback(scope, id, params) do
    with {:ok, doc} <- fetch(scope, id),
         :ok <- check_revision(doc, params["ifRev"]),
         {:ok, snapshot} <- published_snapshot(doc, params["toRev"]),
         {:ok, title, content} <- Input.restore(snapshot, doc),
         {:ok, content, refs} <- Files.store(content, scope) do
      write(scope, fn ->
        with {:ok, doc} <- lock_document(scope, id),
             :ok <- check_revision(doc, params["ifRev"]) do
          save_version(doc, title, content, scope)
        end
      end)
      |> Files.keep_or_discard(refs, scope)
    end
  end

  def deletion_candidate(scope, id) do
    with {:ok, doc} <- fetch(scope, id),
         :ok <- may_delete(scope, doc),
         do: {:ok, doc}
  end

  def confirm_delete(scope, id, if_rev, confirmation) do
    write(scope, fn ->
      with {:ok, doc} <- lock_document(scope, id),
           :ok <- may_delete(scope, doc),
           :ok <- check_revision(doc, if_rev),
           :ok <- check_confirmation(doc, confirmation) do
        %{doc | plugin_managed: true}
        |> Repo.delete()
        |> record(scope, "delete", doc.rev, :studio)
      end
    end)
    |> case do
      # A confirmed delete is an erase: the blobs of every revision go too,
      # not only at workspace or dataset teardown.
      {:ok, deleted} = ok ->
        Files.delete_document(deleted, scope)
        ok

      error ->
        error
    end
  end

  def versions(scope, id) do
    # The document visibility and its history are read in one database snapshot.
    rows =
      from(d in scoped_id(scope, id),
        left_join: r in Revision,
        on:
          r.document_id == d.id and r.action == "publish" and r.type == d.type and
            r.workspace_id == d.workspace_id and r.project_id == d.project_id and
            r.dataset_id == d.dataset_id,
        order_by: [desc: r.inserted_at, desc: r.id],
        select:
          {r.id,
           %{
             rev: r.rev,
             inserted_at: r.inserted_at,
             actor: %{kind: r.actor_kind, id: r.actor_id, label: r.actor_label},
             action: r.action,
             title: r.title
           }}
      )
      |> Repo.all()

    case rows do
      [] -> {:error, :not_found}
      [{nil, _}] -> {:ok, []}
      rows -> {:ok, Enum.map(rows, &elem(&1, 1))}
    end
  end

  @doc "The content of a published revision of a readable Barkifact."
  def revision_content(scope, id, rev) do
    with {:ok, doc} <- fetch(scope, id),
         {:ok, %Revision{content: content}} <- published_snapshot(doc, rev),
         do: {:ok, content}
  end

  defp save_version(doc, title, content, scope) do
    doc
    |> Document.changeset(%{title: title, content: content, rev: Writer.generate_rev()})
    |> Ecto.Changeset.put_change(:plugin_managed, true)
    |> Repo.update()
    |> record(scope, "publish", doc.rev)
  end

  defp published_snapshot(_doc, rev) when not is_binary(rev) or rev == "",
    do: {:error, {:invalid, "toRev is required"}}

  defp published_snapshot(doc, rev) do
    if not String.valid?(rev) or String.contains?(rev, <<0>>) do
      {:error, :not_found}
    else
      snapshot =
        Repo.one(
          from r in Revision,
            where:
              r.document_id == ^doc.id and r.type == ^@type_name and
                r.workspace_id == ^doc.workspace_id and r.project_id == ^doc.project_id and
                r.dataset_id == ^doc.dataset_id and r.action == "publish" and r.rev == ^rev,
            order_by: [desc: r.inserted_at, desc: r.id],
            limit: 1
        )

      case snapshot do
        %Revision{content: content} when is_map(content) -> {:ok, snapshot}
        _ -> {:error, :not_found}
      end
    end
  end

  defp select_receipt_fields(query) do
    select(query, [d], %{
      doc_id: d.doc_id,
      rev: d.rev,
      title: d.title,
      inserted_at: d.inserted_at,
      updated_at: d.updated_at,
      entry_size:
        fragment(
          """
          COALESCE(
            (SELECT (file->>'size')::bigint
             FROM jsonb_array_elements(COALESCE(NULLIF(?->'files', 'null'::jsonb), '[]'::jsonb)) AS file
             WHERE file->>'path' = 'index.html'
             LIMIT 1),
            octet_length(?->>'entry'),
            0
          )
          """,
          d.content,
          d.content
        ),
      content: %{
        "description" => fragment("?->>'description'", d.content),
        "icon" => fragment("?->>'icon'", d.content),
        "visibility" => fragment("?->>'visibility'", d.content),
        "files" =>
          fragment(
            """
            ARRAY(
              SELECT file - 'text' - 'assetRef'
              FROM jsonb_array_elements(COALESCE(NULLIF(?->'files', 'null'::jsonb), '[]'::jsonb))
                WITH ORDINALITY AS files(file, position)
              WHERE file->>'path' IS DISTINCT FROM 'index.html'
              ORDER BY position
            )
            """,
            d.content
          )
      }
    })
  end

  defp readable(scope) do
    query =
      from d in Document,
        where:
          d.type == ^@type_name and d.status == "published" and
            d.workspace_id == ^scope.workspace_id and d.project_id == ^scope.dataset.project_id and
            d.dataset_id == ^scope.dataset.id

    if scope.admin do
      query
    else
      owner = owner_id(scope.caller)
      where(query, [d], d.content["visibility"] == "workspace" or d.owner_id == ^owner)
    end
  end

  defp owner_id(caller), do: caller.user_id || caller.token_id

  defp find(query) do
    case Repo.one(query) do
      %Document{} = doc -> {:ok, doc}
      nil -> {:error, :not_found}
    end
  end

  defp scoped_id(scope, id) do
    if String.contains?(id, <<0>>) do
      where(readable(scope), false)
    else
      where(readable(scope), [d], d.doc_id == ^id)
    end
  end

  defp lock_document(scope, id) do
    scope |> scoped_id(id) |> lock("FOR UPDATE") |> find()
  end

  defp check_revision(_doc, value) when not is_binary(value) or value == "",
    do: {:error, {:invalid, "ifRev is required"}}

  defp check_revision(%{rev: rev}, rev), do: :ok
  defp check_revision(doc, _value), do: {:error, {:conflict, doc}}

  defp check_confirmation(%{title: title}, confirmation)
       when is_binary(title) and is_binary(confirmation) do
    # The browser displays internal whitespace collapsed and the input is single-line.
    expected = String.split(title)

    if expected != [] and String.split(confirmation) == expected,
      do: :ok,
      else: {:error, :confirmation_required}
  end

  defp check_confirmation(_doc, _confirmation), do: {:error, :confirmation_required}

  defp may_delete(%{admin: true}, _doc), do: :ok

  defp may_delete(%{caller: caller}, doc) do
    if doc.owner_id == owner_id(caller), do: :ok, else: {:error, :forbidden}
  end

  defp record(result, scope, action, previous_rev, source \\ :api) do
    Broadcast.tap_broadcast(
      result,
      scope.dataset.slug,
      @type_name,
      action,
      previous_rev,
      source,
      scope.caller.user_id,
      caller_context: scope.caller,
      require_revision: true
    )
  end

  # The scope lock comes first, before the write inserts anything: it keeps
  # this write out of a running workspace or dataset teardown, whose purge
  # hooks would otherwise miss its blobs (#36389 item 3).
  defp write(scope, fun) do
    Door.admit(fn ->
      Broadcast.write_atomically(fn ->
        ScopeTeardownLock.shared!(scope.workspace_id, scope.dataset.id)
        fun.()
      end)
    end)
  end

  defp limit(nil), do: {:ok, 50}

  defp limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {limit, ""} when limit in 1..100 -> {:ok, limit}
      _ -> limit(:invalid)
    end
  end

  defp limit(_value), do: {:error, {:invalid, "limit must be between 1 and 100"}}

  defp encode_cursor(doc, scope) do
    Phoenix.Token.sign(
      BarkparkWeb.Endpoint,
      @cursor_salt,
      {scope.dataset.id, doc.updated_at, doc.doc_id}
    )
  end

  defp decode_cursor(nil, _scope), do: {:ok, nil}

  defp decode_cursor(cursor, scope) when is_binary(cursor) do
    dataset_id = scope.dataset.id

    case Phoenix.Token.verify(BarkparkWeb.Endpoint, @cursor_salt, cursor, max_age: 86_400) do
      {:ok, {^dataset_id, %DateTime{} = at, id}} -> {:ok, {at, id}}
      _ -> decode_cursor(:invalid, scope)
    end
  end

  defp decode_cursor(_cursor, _scope), do: {:error, {:invalid, "cursor is invalid or expired"}}

  defp after_cursor(query, nil), do: query

  defp after_cursor(query, {at, id}) do
    where(query, [d], d.updated_at < ^at or (d.updated_at == ^at and d.doc_id < ^id))
  end
end
