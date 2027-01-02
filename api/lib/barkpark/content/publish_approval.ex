defmodule Barkpark.Content.PublishApproval do
  @moduledoc """
  A review is a signed snapshot, never a write. Only a separate confirmation
  may promote the stored draft. Lifecycle verifies the snapshot again under
  both row locks and records the decision in the publish transaction.
  """
  use Ecto.Schema

  alias Barkpark.{Content, Repo}

  alias Barkpark.Content.{
    CallerContext,
    DocumentAccess,
    DraftId,
    Envelope,
    Lifecycle,
    LiveWriteGate,
    Writer
  }

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "publish_approvals" do
    field :workspace_id, :binary_id
    field :project_id, :binary_id
    field :dataset, :string
    field :type, :string
    field :doc_id, :string
    field :draft_id, :binary_id
    field :draft_rev, :string
    field :base_rev, :string
    field :published_rev, :string
    field :diff_digest, :string
    field :result_hash, :string
    field :actor_kind, :string
    field :actor_id, :string
    field :proposal_id, :binary_id
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @salt "full publish review v1"
  @max_age 30 * 60

  # Bind consent to the authenticated principal, never an attribution label.
  defp publisher(opts) do
    case opts[:caller_context] do
      %CallerContext{principal_type: :user, user_id: id} ->
        %{actor_kind: "user", actor_id: id}

      %CallerContext{principal_type: :api_token, token_id: id} ->
        %{actor_kind: "api_token", actor_id: id}

      _ ->
        %{actor_id: nil}
    end
  end

  def review(id, type, dataset, opts) do
    pid = DraftId.published_id(id)

    with :ok <- DocumentAccess.check_generic_write(type),
         :ok <- LiveWriteGate.check_seat(opts),
         %{actor_id: actor} when is_binary(actor) and actor != "" <- publisher(opts),
         {:ok, draft, base} <- snapshots(pid, type, dataset, opts),
         true <- is_nil(opts[:review_create]) or is_nil(base),
         {:ok, result} <- draft |> Lifecycle.public_result(base, opts) |> shown(draft, base, opts),
         :ok <- visible([draft, base, result], opts) do
      claims = claims(draft, base, result, opts)

      {:ok,
       %{
         id: pid,
         publicId: claims.public_id,
         type: type,
         draftRevision: if(draft.id, do: draft.rev),
         draftHash: digest(values(draft)),
         publishedRevision: base && base.rev,
         diffDigest: claims.diff_digest,
         before: values(base),
         result: values(result),
         review: Phoenix.Token.sign(BarkparkWeb.Endpoint, @salt, claims)
       }}
    else
      false -> {:error, :conflict}
      %{actor_id: nil} -> {:error, :publish_not_permitted}
      error -> error
    end
  end

  # A stale draft's refusal names fields and a revision, so it is for a caller who
  # may read both versions.
  defp shown({:error, {:draft_behind_published, _}} = behind, draft, base, opts),
    do: with(:ok <- visible([draft, base], opts), do: behind)

  defp shown(result, _draft, _base, _opts), do: result

  # Load the draft and the published row ONCE. `:authorize_review` (a read
  # seat's gate) judges these exact rows before any diff is built or token
  # signed, so an edit landing after the judgment can never ride this review
  # (task-1226ac306d786211). It sees a missing draft as `nil` and refuses it
  # first, so a refusal never says whether the document exists.
  defp snapshots(pid, type, dataset, opts) do
    loaded = candidate(pid, type, dataset, opts)
    base = incumbent(pid, type, dataset, opts)

    with :ok <- authorize(opts[:authorize_review], loaded, base),
         {:ok, draft} <- loaded,
         do: {:ok, draft, base}
  end

  defp authorize(nil, _loaded, _base), do: :ok
  defp authorize(check, {:ok, draft}, base), do: check.(draft, base)
  defp authorize(check, _missing, base), do: check.(nil, base)

  # For an atomic create + publish there is no stored revision yet.
  # Build the proposed first version without saving it. Only a successful
  # exclusive insert in the publishing batch can match this kind of review.
  defp candidate(pid, type, dataset, opts) do
    case opts[:review_create] do
      nil ->
        Content.get_document(DraftId.draft_id(pid), type, dataset, opts)

      %{"_id" => id, "_type" => ^type} = attrs when is_binary(id) ->
        with true <- DraftId.published_id(id) == pid,
             {:ok, %{id: nil} = doc} <- Writer.build_document(type, attrs, dataset, opts) do
          {:ok, doc}
        else
          {:ok, _} -> {:error, :conflict}
          false -> {:error, :malformed}
          error -> error
        end

      _ ->
        {:error, :malformed}
    end
  end

  defp incumbent(id, type, dataset, opts) do
    case Content.get_document(id, type, dataset, opts) do
      {:ok, doc} -> doc
      {:error, :not_found} -> nil
    end
  end

  # A partial view cannot approve the whole document. Never expose hidden
  # values in the review, including the old value of a deleted field.
  defp visible([draft | _] = versions, opts) do
    schema =
      case Content.resolve_schema(draft.type, draft.dataset, opts) do
        {:ok, schema} -> schema
        :error -> nil
      end

    if Enum.all?(versions, fn doc ->
         is_nil(doc) or
           (DocumentAccess.generic?(doc) and
              Envelope.redact_content(doc, schema, opts[:caller_context]) === doc.content and
              Envelope.content_field_readable?(
                schema,
                "title",
                opts[:caller_context],
                doc.owner_id
              ) and visible_title?(doc, schema, opts[:caller_context]))
       end),
       do: :ok,
       else: {:error, :publish_not_permitted}
  end

  # The review prints each version's stored title. A Paper whose readers get
  # another title (a hidden heading or a stale column) is a partial view.
  defp visible_title?(%{type: "paper"} = doc, schema, caller) do
    Content.BoundBodyQuery.privileged?(caller) or is_nil(doc.title) or
      elem(Envelope.revision_fields(doc, schema, caller), 0) === doc.title
  end

  defp visible_title?(_doc, _schema, _caller), do: true

  defp values(nil), do: nil
  defp values(doc), do: Map.take(doc, [:title, :content])

  defp digest(value),
    do:
      value
      |> :erlang.term_to_binary([:deterministic])
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16()

  defp target(draft, base, opts) do
    id = DraftId.published_id(draft.doc_id)

    if opts[:name_tag] && draft.type == "tag" && is_nil(base) &&
         Regex.match?(~r/\Atag-[0-9a-f]{16}\z/, id),
       do: Barkpark.Tenancy.slugify(draft.title || ""),
       else: id
  end

  defp claims(draft, base, result, opts) do
    %{
      actor: publisher(opts),
      public_id: target(draft, base, opts),
      task_created_at: task_created_at(draft),
      scope: {draft.workspace_id, draft.project_id, draft.dataset, draft.type, draft.doc_id},
      draft:
        if(is_nil(draft.id) or (is_nil(base) and inline?(draft, base, opts)),
          do: {:create, digest(values(draft))},
          else: {draft.id, draft.rev, digest(values(draft))}
        ),
      base: base && {base.id, base.rev, digest(values(base))},
      diff_digest: digest({values(base), values(result)}),
      result_hash: digest(values(result))
    }
    |> over(opts[:publish_over])
  end

  # Set only when the publisher chose to publish over newer text, so every other
  # review and stored schedule keeps the claims it was signed with.
  defp over(claims, nil), do: claims
  defp over(claims, rev), do: Map.put(claims, :over, rev)

  defp with_over(opts, %{over: rev}), do: Keyword.put(opts, :publish_over, rev)
  defp with_over(opts, _signed), do: Keyword.delete(opts, :publish_over)

  defp task_created_at(%{type: "task", content: %{"created_by" => %{"at" => at}}}), do: at
  defp task_created_at(_), do: nil

  # A task's server-stamped creator time is part of the displayed content.
  # Carry it across the two presses for an atomic birth. The writer still
  # derives identity itself. Never read a timestamp from client attributes.
  def bind_births(mutations, dataset, opts) do
    case task_births(mutations, dataset, opts) do
      times when map_size(times) == 0 -> opts
      times -> Keyword.put(opts, :task_births, times)
    end
  end

  defp task_births(mutations, dataset, opts) do
    actor = publisher(opts)
    ws = opts[:workspace_id]
    project = opts[:project_id]

    for %{
          "publish" => %{
            "type" => "task",
            "id" => id,
            "publishApproval" => %{"confirm" => true, "review" => token}
          }
        } <- mutations,
        is_binary(id) and is_binary(token),
        did = DraftId.draft_id(id),
        {:ok,
         %{
           actor: ^actor,
           draft: {:create, _},
           task_created_at: at,
           scope: {^ws, ^project, ^dataset, "task", ^did}
         }} <-
          [Phoenix.Token.verify(BarkparkWeb.Endpoint, @salt, token, max_age: @max_age)],
        is_binary(at),
        into: %{},
        do: {did, at}
  end

  def error(:publish_approval_required),
    do: %{
      code: "publish_approval_required",
      status: 428,
      message: "Review the full document and confirm publication."
    }

  def error(:publish_review_stale),
    do: %{
      code: "publish_review_stale",
      status: 409,
      message: "Review the current draft and published version again."
    }

  # The caller confirms the ordinary, short-lived review now. Save only a
  # fingerprint of its verified claims. The worker cannot renew that consent.
  def schedule(draft, opts) do
    base = incumbent(DraftId.published_id(draft.doc_id), draft.type, draft.dataset, opts)

    with {:ok, checked} <- check(draft, base, opts) do
      {:ok, digest(Keyword.fetch!(checked, :reviewed))}
    end
  end

  def check(draft, base, opts) do
    case opts[:publish_approval] do
      {:scheduled, fingerprint} when is_binary(fingerprint) ->
        case scheduled(draft, base, fingerprint, Keyword.delete(opts, :publish_over)) do
          # The fingerprint does not say whether newer text was chosen away. It
          # matches only when this published version was.
          {:error, {:draft_behind_published, %{publishedRevision: rev}}} = behind
          when is_binary(rev) ->
            with {:error, _} <-
                   scheduled(draft, base, fingerprint, Keyword.put(opts, :publish_over, rev)),
                 do: shown(behind, draft, base, opts)

          answer ->
            answer
        end

      %{"confirm" => true, "review" => token} when is_binary(token) ->
        with {:ok, signed} <-
               Phoenix.Token.verify(BarkparkWeb.Endpoint, @salt, token, max_age: @max_age),
             opts = with_over(opts, signed),
             {:ok, result} <- Lifecycle.public_result(draft, base, opts),
             true <- signed == claims(draft, base, result, opts),
             :ok <- visible([draft, base, result], opts) do
          {:ok, Keyword.put(opts, :reviewed, signed)}
        else
          _ -> {:error, :publish_review_stale}
        end

      nil when is_nil(base) ->
        if opts[:atomic_create] && inline?(draft, base, opts),
          do: {:ok, Keyword.put(opts, :exclusive_birth, true)},
          else: require_review(draft, base, opts)

      _ ->
        require_review(draft, base, opts)
    end
  end

  defp scheduled(draft, base, fingerprint, opts) do
    with {:ok, result} <- Lifecycle.public_result(draft, base, opts),
         signed = claims(draft, base, result, opts),
         true <- digest(signed) == fingerprint,
         :ok <- visible([draft, base, result], opts) do
      {:ok, Keyword.put(opts, :reviewed, signed)}
    else
      {:error, {:draft_behind_published, _}} = behind -> behind
      _ -> {:error, :publish_review_stale}
    end
  end

  # Newer published text is said first: no review of this draft can be confirmed
  # before the publisher has chosen.
  defp require_review(draft, base, opts) do
    if required?(opts) do
      case draft |> Lifecycle.public_result(base, opts) |> shown(draft, base, opts) do
        {:error, {:draft_behind_published, _}} = behind -> behind
        _ -> {:error, :publish_approval_required}
      end
    else
      {:ok, opts}
    end
  end

  defp inline?(draft, nil, opts), do: opts[:batch_create] == {draft.id, draft.rev}
  defp inline?(_, _, _), do: false

  defp required?(opts) do
    !opts[:implicit_patch] and
      (opts[:api_shape_checks] == true or opts[:source] == :studio or
         match?(
           %CallerContext{principal_type: kind} when kind in [:user, :api_token],
           opts[:caller_context]
         ))
  end

  def verify_locked!(draft, base, attrs, opts) do
    if opts[:exclusive_birth] && !inline?(draft, base, opts),
      do: Repo.rollback(:publish_approval_required)

    if signed = opts[:reviewed] do
      attrs = Barkpark.Content.Envelope.drop_reserved_from_content(attrs)
      result = %{draft | title: attrs["title"], content: attrs["content"]}
      if signed != claims(draft, base, result, opts), do: Repo.rollback(:publish_review_stale)
    end

    :ok
  end

  def record!(draft, base_rev, published, opts) do
    if signed = opts[:reviewed] do
      if signed.public_id != published.doc_id or signed.result_hash != digest(values(published)),
        do: Repo.rollback(:publish_review_stale)

      Repo.insert!(%__MODULE__{
        workspace_id: published.workspace_id,
        project_id: published.project_id,
        dataset: published.dataset,
        type: published.type,
        doc_id: published.doc_id,
        draft_id: draft.id,
        draft_rev: draft.rev,
        base_rev: base_rev,
        published_rev: published.rev,
        diff_digest: signed.diff_digest,
        result_hash: signed.result_hash,
        actor_kind: signed.actor.actor_kind,
        actor_id: signed.actor.actor_id,
        proposal_id: opts[:proposal_id]
      })
    end
  end
end
