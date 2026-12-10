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

  @doc "Resolve a share token to a collection document."
  @spec resolve(String.t(), String.t()) :: {:ok, Document.t()} | {:error, term()}
  def resolve(token, dataset) when is_binary(token) and is_binary(dataset) do
    drafts = DraftId.draft_id("") <> "%"

    doc =
      Document
      |> where([d], d.type == ^@collection_type and d.dataset == ^dataset)
      |> where([d], fragment("?->'shareLink'->>'token' = ?", d.content, ^token))
      |> order_by([d], like(d.doc_id, ^drafts))
      |> limit(1)
      |> Repo.one()

    cond do
      is_nil(doc) ->
        {:error, :not_found}

      not share_active?(doc) ->
        {:error, :expired}

      true ->
        {:ok, doc}
    end
  end

  @doc "Public share URL path (relative)."
  @spec share_path(String.t(), String.t()) :: String.t()
  def share_path(dataset, token) do
    "/v1/media/#{dataset}/share/#{token}"
  end

  defp share_active?(%Document{content: content}) when is_map(content) do
    link = Map.get(content, "shareLink", %{})

    with true <- Map.get(link, "enabled") in [true, "true"],
         exp when is_binary(exp) <- Map.get(link, "expiresAt"),
         {:ok, expires_at, _} <- DateTime.from_iso8601(exp) do
      DateTime.compare(DateTime.utc_now(), expires_at) == :lt
    else
      _ -> false
    end
  end

  defp share_active?(_), do: false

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

  defp sync_draft_share_link(published, share_link, dataset, opts) do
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
