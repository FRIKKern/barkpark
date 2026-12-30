defmodule Barkpark.Content.StaleDraft do
  @moduledoc """
  A draft whose published document was changed after the draft was made.

  Publishing it would write the older text over the newer one. `check/4` answers
  `{:error, {:draft_behind_published, _}}` (409) instead. Nothing is written, and
  both texts are kept. `Content.Lifecycle` asks here for the review and again for
  the write, under the row locks.

  ## What the draft was made from

  Saving a draft again does not make it newer: its `inserted_at` stands, and so
  does the event that made it. In this order:

    1. The published revision named by the draft's `create` event. The same
       revision is published now: nothing to compare.
    2. The published text in the history at the time the draft was made.
    3. Neither is known: a published row not written since the draft was made is
       the one the draft came from. A later one counts as changed.

  A field stops the publish when the published row has another value than the text
  the draft was made from, and the draft would write yet another. What the server
  writes in a published row by itself is left out (`authored/2`).

  A publisher who has seen the newer text can still publish the draft. The review
  names the published revision it was made for (`:publish_over`), and is good for
  that revision only.

  Not asked: a direct write to the published row (`:built_draft`,
  `:implicit_patch`), a synced publish, a session (`SessionPublish`) and a task
  (its own publish fences).
  """

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Broadcast, Document, DraftId, Envelope, MutationEvent, Revision, Scope}
  alias Barkpark.Content.Derived.Rules
  alias Barkpark.Content.Papers.PushRevision
  alias Barkpark.Repo

  # Written by the server in the published row, with no author behind it: the
  # render cache, the preview, the revision counter, the main tag, the stamps of
  # a replaced document and of an export, and a folder's share link, which a
  # publish takes from the published row.
  @server_keys ~w(rev body_html body_html_sv preview main_tag superseded_by
                  bp_export_status shareLink)

  @type behind :: %{
          id: String.t(),
          draft: String.t(),
          type: String.t(),
          fields: [String.t()],
          publishedRevision: String.t() | nil
        }

  @doc "`:ok`, or the refusal when `content` would replace newer published text."
  @spec check(Document.t(), map() | nil, Document.t() | nil, keyword()) ::
          :ok | {:error, {:draft_behind_published, behind()}}
  def check(_draft, _content, nil, _opts), do: :ok

  def check(%Document{} = draft, content, %Document{} = published, opts) do
    if exempt?(draft, opts) or confirmed?(published, opts) do
      :ok
    else
      case newer_fields(draft, content, published, opts) do
        [] -> :ok
        fields -> {:error, {:draft_behind_published, behind(draft, published, fields)}}
      end
    end
  end

  defp exempt?(draft, opts) do
    draft.type in ["session", "task"] or is_nil(draft.inserted_at) or
      opts[:source] == :sync or opts[:built_draft] == true or opts[:implicit_patch] == true
  end

  defp confirmed?(published, opts),
    do: is_binary(opts[:publish_over]) and opts[:publish_over] == published.rev

  defp behind(draft, published, fields) do
    id = DraftId.published_id(draft.doc_id)

    %{
      id: id,
      draft: DraftId.draft_id(id),
      type: draft.type,
      fields: fields,
      publishedRevision: published.rev
    }
  end

  defp newer_fields(draft, content, published, opts) do
    case made_from(draft, published) do
      :published ->
        []

      base ->
        skip = server_keys(draft, opts)
        now = authored(published, skip)
        base = authored(base, skip)
        next = authored(%{title: draft.title, content: content}, skip)

        for key <- now |> Map.merge(base) |> Map.keys() |> Enum.sort(),
            now[key] != base[key] and now[key] != next[key],
            do: key
    end
  end

  # `:published` when the draft came from the row as it stands, else the published
  # text it came from. nil: there was none, or it is not in the history.
  defp made_from(draft, %Document{rev: rev} = published) do
    case forked_rev(draft) do
      ^rev when is_binary(rev) ->
        :published

      forked ->
        if is_nil(forked) and not written_since?(published, draft),
          do: :published,
          else: published |> text_at(forked, draft) |> or_unknown(published, draft)
    end
  end

  defp or_unknown(%Revision{rev: rev}, %Document{rev: rev}, _draft) when is_binary(rev),
    do: :published

  defp or_unknown(%Revision{} = revision, _published, _draft), do: revision

  defp or_unknown(nil, published, draft),
    do: if(written_since?(published, draft), do: nil, else: :published)

  defp written_since?(published, draft),
    do: DateTime.compare(published.updated_at, draft.inserted_at) == :gt

  # The event that made this draft row names the published revision under it. An
  # earlier draft of the same id has older events.
  defp forked_rev(draft) do
    first =
      from(e in MutationEvent,
        where: e.dataset == ^draft.dataset and e.type == ^draft.type,
        where: e.doc_id == ^draft.doc_id and e.inserted_at >= ^draft.inserted_at,
        order_by: [asc: e.inserted_at, asc: e.id],
        limit: 1,
        select: {e.mutation, e.previous_rev}
      )
      |> Scope.scope_to_workspace(draft.workspace_id || :shared_only)
      |> Repo.one()

    with {"create", rev} <- first, do: rev, else: (_ -> nil)
  end

  defp text_at(published, forked, draft) do
    by_rev(published, forked) ||
      published
      |> history()
      |> where([r], r.inserted_at <= ^draft.inserted_at)
      |> newest()
  end

  defp by_rev(_published, nil), do: nil
  defp by_rev(published, rev), do: published |> history() |> where([r], r.rev == ^rev) |> newest()

  defp newest(query) do
    query
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
    |> case do
      %Revision{action: action} when action in ["delete", "unpublish"] -> nil
      revision -> revision
    end
  end

  # The published row's own history, as `Content.Revisions.document_at_time/4`
  # tells it from the draft's. In the row's scope: the answer is the server's.
  defp history(%Document{} = published) do
    Revision
    |> where([r], r.doc_id == ^published.doc_id and r.type == ^published.type)
    |> where([r], r.dataset == ^published.dataset)
    |> where([r], is_nil(r.status) or r.status != "draft" or r.action == "unpublish")
    |> where([r], is_nil(r.action) or r.action not in ^PushRevision.actions())
    |> Scope.scope_to_workspace(published.workspace_id || :shared_only, published.project_id)
  end

  defp server_keys(draft, opts) do
    derived =
      case Content.resolve_schema(draft.type, draft.dataset, scope(draft, opts)) do
        {:ok, schema} -> Rules.derived_fields(schema)
        :error -> []
      end

    @server_keys ++ Envelope.reserved_keys() ++ derived
  end

  defp scope(%Document{workspace_id: nil}, opts),
    do: Keyword.take(opts, [:workspace_id, :project_id])

  defp scope(draft, _opts), do: [workspace_id: draft.workspace_id, project_id: draft.project_id]

  # The title and the fields an author writes. A body is a copy of the free
  # blocks, and an embedded sheet's grid is a copy of the sheet.
  defp authored(nil, _skip), do: %{}

  defp authored(%{title: title, content: content}, skip) do
    content = content || %{}

    content
    |> Map.drop(skip)
    |> drop_body_copy()
    |> Map.new(fn {key, value} -> {key, drop_grid(value)} end)
    |> Map.put("title", title)
  end

  defp drop_body_copy(%{"blocks" => blocks, "body" => %{} = body} = content)
       when is_list(blocks) do
    case Map.drop(body, ["blocks", "html"]) do
      rest when rest == %{} -> Map.delete(content, "body")
      rest -> %{content | "body" => rest}
    end
  end

  defp drop_body_copy(content), do: content

  defp drop_grid(%{"type" => "sheet"} = block),
    do: block |> Map.delete("snapshot") |> Map.new(fn {k, v} -> {k, drop_grid(v)} end)

  defp drop_grid(%{} = map), do: Map.new(map, fn {k, v} -> {k, drop_grid(v)} end)
  defp drop_grid(list) when is_list(list), do: Enum.map(list, &drop_grid/1)
  defp drop_grid(value), do: value

  @doc """
  Keep the published text of `row` in the history, unless its revision is there.

  Typing in a published Paper leaves no revision (`Papers.Writers`). Its text is
  saved before a draft is made from it, so a later publish has something to compare
  with, and before a draft is published over it, so it can be restored. Call it in
  the transaction that does so. Another published text than `row`'s is left alone.
  """
  @spec keep_text(Document.t() | nil) :: :ok
  def keep_text(%Document{id: id, rev: rev, doc_id: doc_id} = row)
      when is_binary(id) and is_binary(rev) do
    with false <- DraftId.draft?(doc_id),
         %Document{} = stored <-
           Repo.one(from(d in Document, where: d.id == ^id and d.rev == ^rev, lock: "FOR UPDATE")),
         false <- row |> history() |> where([r], r.rev == ^rev) |> Repo.exists?() do
      {:ok, _} = Broadcast.save_revision(stored, stored.type, stored.dataset, "update")
    end

    :ok
  end

  def keep_text(_row), do: :ok

  @doc "The API error for a `:draft_behind_published` (`Content.Errors`)."
  @spec error(behind()) :: map()
  def error(behind) do
    %{
      code: "draft_behind_published",
      status: 409,
      message: message(behind),
      hint: hint(behind),
      details: behind
    }
  end

  defp message(%{id: id, draft: draft, fields: fields}) do
    "nothing was published: #{id} was changed after #{draft} was made, and the draft does " <>
      "not have that change (#{Enum.join(fields, ", ")}). Both texts are kept."
  end

  defp hint(%{id: id, type: type, publishedRevision: rev}) do
    "Compare the published document with the draft, then choose. " <>
      "To keep the published text, discard the draft: `bp doc discard-draft #{type} #{id}`. " <>
      "The draft stays in the history. " <>
      "To publish the draft over it, ask for a review of exactly this published version: " <>
      "`bp doc publish #{type} #{id} --over-published #{rev}`, or \"overPublished\": \"#{rev}\" " <>
      "in the publish-review request. Read it, and confirm it. " <>
      "Saving or restoring into the same draft does not change this answer."
  end
end
