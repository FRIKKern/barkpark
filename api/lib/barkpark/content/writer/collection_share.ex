defmodule Barkpark.Content.Writer.CollectionShare do
  @moduledoc false

  alias Barkpark.Content
  alias Barkpark.Content.{Broadcast, Document, DraftId, InsertOnly, WriteScope}

  @type_name "mediaCollection"

  def with_draft_save(%{"type" => @type_name, "doc_id" => id} = attrs, write)
      when is_binary(id) do
    with_draft_lock(id, attrs["dataset"], attrs["workspace_id"], write)
  end

  def with_draft_save(_attrs, write), do: write.()

  # The identity lock also covers a draft that does not exist yet. Share
  # changes, publishes and mutation batches take it before locking any rows.
  def with_draft_lock(id, dataset, workspace_id, write) do
    WriteScope.with_deferred_after_hooks(fn ->
      Broadcast.write_atomically(fn ->
        :ok = InsertOnly.lock!(DraftId.published_id(id), dataset, workspace_id)
        write.()
      end)
    end)
  end

  def draft_read_opts(@type_name, opts), do: Keyword.put(opts, :for_update, true)
  def draft_read_opts(_type, opts), do: opts

  def preserve(%{"type" => @type_name, "content" => content} = attrs, draft, opts)
      when is_map(content) or is_nil(content) do
    if opts[:share_link_write] do
      attrs
    else
      stored = stored_share_link(attrs, draft, opts)
      %{attrs | "content" => preserve_link(content, stored)}
    end
  end

  def preserve(attrs, _draft, _opts), do: attrs

  # The locked draft can carry a legacy share even when its published twin
  # has never been shared. A new draft inherits the published share state.
  defp stored_share_link(attrs, %Document{} = draft, opts) do
    case Map.fetch(draft.content || %{}, "shareLink") do
      {:ok, _} = link -> link
      :error -> published_share_link(attrs, draft.workspace_id, draft.project_id, opts)
    end
  end

  defp stored_share_link(attrs, nil, opts) do
    published_share_link(attrs, attrs["workspace_id"], attrs["project_id"], opts)
  end

  defp published_share_link(attrs, workspace_id, project_id, opts) do
    opts =
      Keyword.merge(opts,
        workspace_id: workspace_id || :shared_only,
        project_id: project_id,
        exact_project: true,
        for_update: false
      )

    id = DraftId.published_id(attrs["doc_id"])

    case Content.get_document(id, @type_name, attrs["dataset"], opts) do
      {:ok, published} -> Map.fetch(published.content || %{}, "shareLink")
      {:error, :not_found} -> :error
    end
  end

  defp preserve_link(content, {:ok, link}) do
    (content || %{})
    |> Map.delete(:shareLink)
    |> Map.put("shareLink", link)
  end

  defp preserve_link(nil, :error), do: nil
  defp preserve_link(content, :error), do: Map.drop(content, ["shareLink", :shareLink])
end
