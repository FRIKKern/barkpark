defmodule Barkpark.Media.Storage.Share do
  @moduledoc """
  Public share links for media collections (WoodWing-style gallery URLs).
  """

  import Ecto.Query
  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId, LiveWriteGate, Writer, WriteScope}
  alias Barkpark.Content.Writer.CollectionShare
  alias Barkpark.Media.Storage.Collections
  alias Barkpark.Repo

  @collection_type "mediaCollection"
  @default_ttl 60 * 60 * 24 * 7

  @doc """
  Enable or rotate a collection share link.

  `opts` carries the caller's tenancy scope (`[workspace_id: ..., project_id:
  ...]`) plus `:ttl`. The scope is threaded into `Collections.get/3` so the
  collection is resolved within the caller's workspace — without it a
  workspace-B writer could mint/rotate the share token on workspace-A's
  collection sharing the same dataset string + collection id (barkpark-ukzs).
  """
  @spec create(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def create(collection_id, dataset, opts \\ []) do
    ttl = Keyword.get(opts, :ttl, @default_ttl)
    expires_at = DateTime.utc_now() |> DateTime.add(ttl, :second) |> DateTime.to_iso8601()
    token = generate_token()

    share_link = %{
      "enabled" => true,
      "token" => token,
      "expiresAt" => expires_at
    }

    with {:ok, _updated} <- write_share_link(collection_id, dataset, opts, fn _ -> share_link end) do
      {:ok, %{token: token, shareUrl: share_path(dataset, token), expiresAt: expires_at}}
    end
  end

  @doc """
  Disable a collection share link.

  `opts` carries the caller's tenancy scope (`[workspace_id: ..., project_id:
  ...]`), threaded into `Collections.get/3` so the collection is resolved
  within the caller's workspace (barkpark-ukzs).
  """
  @spec revoke(String.t(), String.t(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def revoke(collection_id, dataset, opts \\ []) do
    write_share_link(collection_id, dataset, opts, fn link ->
      Map.put(link, "enabled", false)
    end)
  end

  @doc """
  Resolve a share token to a collection document.

  The token is the principal, and it must name exactly one folder: one
  `{workspace, project, published id}`. A published row and its draft twin
  carry the same link and count as one folder; the published row wins.

  A token found on two folders is refused. Tokens are random, but a dataset
  copied into another workspace carries its folders' links verbatim, and
  resolving either copy would serve one tenant's folder under the other's
  link (#36425).

  `opts[:workspace_id]` is the workspace a request URL names. The folder must
  belong to it (or be a legacy row with no workspace).

  Every refusal answers `{:error, :not_found}`, the same as an unknown token,
  so a token from another workspace, or a copied one, reveals nothing.
  """
  @spec resolve(String.t(), String.t(), keyword()) :: {:ok, Document.t()} | {:error, term()}
  def resolve(token, dataset, opts \\ []) when is_binary(token) and is_binary(dataset) do
    drafts = DraftId.draft_id("") <> "%"

    rows =
      Document
      |> where([d], d.type == ^@collection_type and d.dataset == ^dataset)
      |> where([d], fragment("?->'shareLink'->>'token' = ?", d.content, ^token))
      |> order_by([d], like(d.doc_id, ^drafts))
      # A folder has at most two rows, so a third row means a second folder.
      |> limit(3)
      |> Repo.all()

    with [doc | _] <- rows,
         [_one_folder] <- Enum.uniq_by(rows, &folder_identity/1),
         true <- in_workspace?(doc, opts[:workspace_id]) do
      if share_active?(doc), do: {:ok, doc}, else: {:error, :expired}
    else
      _ -> {:error, :not_found}
    end
  end

  defp folder_identity(%Document{} = doc),
    do: {doc.workspace_id, doc.project_id, DraftId.published_id(doc.doc_id)}

  defp in_workspace?(_doc, nil), do: true
  defp in_workspace?(%Document{workspace_id: nil}, _workspace_id), do: true
  defp in_workspace?(%Document{workspace_id: id}, workspace_id), do: id == workspace_id

  @doc "Public share URL path (relative)."
  @spec share_path(String.t(), String.t()) :: String.t()
  def share_path(dataset, token) do
    "/v1/media/#{dataset}/share/#{token}"
  end

  defp share_active?(%Document{content: content}) when is_map(content),
    do: link_active?(Map.get(content, "shareLink"))

  defp share_active?(_), do: false

  @doc false
  # Enabled and not yet expired. Also used by `ShareSweep`.
  @spec link_active?(term()) :: boolean()
  def link_active?(link) when is_map(link) do
    with true <- Map.get(link, "enabled") in [true, "true"],
         exp when is_binary(exp) <- Map.get(link, "expiresAt"),
         {:ok, expires_at, _} <- DateTime.from_iso8601(exp) do
      DateTime.compare(DateTime.utc_now(), expires_at) == :lt
    else
      _ -> false
    end
  end

  def link_active?(_), do: false

  defp write_share_link(collection_id, dataset, opts, update_link) do
    write_opts =
      opts
      |> Keyword.take([:workspace_id, :project_id, :caller_context])
      |> Keyword.merge(source: :api, share_link_write: true)

    if DraftId.draft?(collection_id) do
      with {:ok, {workspace_id, _}} <- WriteScope.resolve_write_scope(write_opts) do
        CollectionShare.with_draft_lock(collection_id, dataset, workspace_id, fn ->
          with {:ok, doc} <- Collections.get(collection_id, dataset, [for_update: true] ++ opts) do
            Content.upsert_document(
              @collection_type,
              share_attrs(doc, update_link),
              dataset,
              write_opts
            )
          end
        end)
      end
    else
      publish = fn ->
        with {:ok, doc} <- Collections.get(collection_id, dataset, opts),
             :ok <- LiveWriteGate.check_seat(opts) do
          attrs = share_attrs(doc, update_link)

          sync_draft = fn published ->
            sync_draft_share_link(published, published.content["shareLink"], dataset, write_opts)
          end

          # The publish transaction checks this snapshot against the locked published row.
          Content.write_and_publish(
            doc.doc_id,
            @collection_type,
            dataset,
            [share_link_update_rev: doc.rev, in_txn_after_publish: sync_draft] ++ write_opts,
            fn -> Writer.build_document(@collection_type, attrs, dataset, write_opts) end
          )
        end
      end

      case publish.() do
        {:error, {:rev_mismatch, _}} -> publish.()
        result -> result
      end
    end
  end

  defp share_attrs(doc, update_link) do
    content = doc.content || %{}
    share_link = update_link.(content["shareLink"] || %{})

    %{
      "doc_id" => doc.doc_id,
      "title" => doc.title,
      "status" => doc.status,
      "content" => Map.put(content, "shareLink", share_link)
    }
  end

  @doc false
  # Copies `share_link` onto the published folder's draft, if it has one.
  # The caller holds the folder's identity lock. Also used by `ShareSweep`.
  def sync_draft_share_link(published, share_link, dataset, opts) do
    draft_id = DraftId.draft_id(published.doc_id)

    opts =
      Keyword.merge(opts,
        workspace_id: published.workspace_id || :shared_only,
        project_id: published.project_id
      )

    case Content.get_document(draft_id, @collection_type, dataset, [for_update: true] ++ opts) do
      {:ok, draft} ->
        attrs = %{
          "doc_id" => draft_id,
          "title" => draft.title,
          "content" => Map.put(draft.content || %{}, "shareLink", share_link)
        }

        Content.upsert_document(@collection_type, attrs, dataset, opts)

      {:error, :not_found} ->
        :ok
    end
  end

  defp generate_token do
    :crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false)
  end
end
