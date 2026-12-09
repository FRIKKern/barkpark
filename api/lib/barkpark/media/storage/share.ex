defmodule Barkpark.Media.Storage.Share do
  @moduledoc """
  Public share links for media collections (WoodWing-style gallery URLs).
  """

  import Ecto.Query
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Content.DraftId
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

    with {:ok, doc} <- Collections.get(collection_id, dataset, opts) do
      content = doc.content || %{}

      share_link = %{
        "enabled" => true,
        "token" => token,
        "expiresAt" => expires_at
      }

      attrs = %{
        "doc_id" => doc.doc_id,
        "title" => doc.title,
        "status" => doc.status,
        "content" => Map.put(content, "shareLink", share_link)
      }

      case write_share_link(doc, attrs, dataset, opts) do
        {:ok, _updated} ->
          {:ok,
           %{
             token: token,
             shareUrl: share_path(dataset, token),
             expiresAt: expires_at
           }}

        error ->
          error
      end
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
    with {:ok, doc} <- Collections.get(collection_id, dataset, opts) do
      content = doc.content || %{}
      share_link = Map.get(content, "shareLink", %{})

      attrs = %{
        "doc_id" => doc.doc_id,
        "title" => doc.title,
        "status" => doc.status,
        "content" => Map.put(content, "shareLink", Map.merge(share_link, %{"enabled" => false}))
      }

      write_share_link(doc, attrs, dataset, opts)
    end
  end

  @doc "Resolve a share token to a collection document."
  @spec resolve(String.t(), String.t()) :: {:ok, Document.t()} | {:error, term()}
  def resolve(token, dataset) when is_binary(token) and is_binary(dataset) do
    doc =
      Document
      |> where([d], d.type == ^@collection_type and d.dataset == ^dataset)
      |> where([d], fragment("?->'shareLink'->>'token' = ?", d.content, ^token))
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

  # Carry the caller's tenancy scope into the follow-on `upsert_document` write
  # so the share-link mutation lands on the SAME row the scoped
  # `Collections.get/3` read resolved — never a Default-scoped duplicate
  # (barkpark-ukzs). Without the scope keys the write would resolve to the
  # seeded Default workspace and either overwrite the wrong tenant's row or
  # insert a fresh one, leaving the resolved collection's shareLink untouched.
  # `:ttl` (create's own opt) is dropped — only the tenancy keys + `source`
  # belong on the write.
  # The share link is folder metadata, not an edit awaiting review.
  # `upsert_document/4` always writes `drafts.<id>`, so on a PUBLISHED folder
  # (the Studio explorer creates and publishes every folder) it forked the
  # folder: the listing showed it twice, the share token lived on the draft
  # fork, and the share link served that fork, whose id no asset's membership
  # names — an EMPTY gallery for a folder holding assets (r4-lane-c dogfood).
  # A published folder gets the link written through and published back in
  # place; a draft-only folder keeps its draft row, as before.
  #
  # A published folder's share link is what anonymous visitors see, so a
  # draft-only (`contributor`) seat may not turn it on or off
  # (task-e867294fdbcf6f55). The seat is asked BEFORE the draft write, so a
  # refused share leaves no draft fork carrying a live token behind.
  defp write_share_link(%Document{doc_id: doc_id}, attrs, dataset, opts) do
    with :ok <- published_seat_ok(doc_id, opts),
         {:ok, updated} <-
           Content.upsert_document(@collection_type, attrs, dataset, write_opts(opts)) do
      if DraftId.draft?(doc_id) do
        {:ok, updated}
      else
        Content.publish_document(
          doc_id,
          @collection_type,
          dataset,
          write_opts(opts, implicit_patch: true)
        )
      end
    end
  end

  defp published_seat_ok(doc_id, opts) do
    if DraftId.draft?(doc_id),
      do: :ok,
      else: Barkpark.Content.LiveWriteGate.check_seat(opts)
  end

  # `:caller_context` rides along so the follow-on publish's own seat gate
  # sees the caller too (it passed a context-less write before).
  defp write_opts(opts, extra \\ []) do
    opts
    |> Keyword.take([:workspace_id, :project_id, :caller_context])
    |> Keyword.put(:source, :api)
    |> Keyword.merge(extra)
  end

  defp generate_token do
    :crypto.strong_rand_bytes(18) |> Base.url_encode64(padding: false)
  end
end
