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
       the one the draft came from, unless the event names another revision. A
       later one counts as changed.

  A field stops the publish when the published row has another value than the text
  the draft was made from, and the draft would write yet another. What the server
  writes in a published row by itself is left out (`authored/2`), and only where the
  server is the one that writes it: the HTML of a Paper is a copy when the Paper has
  blocks, and its text when it has none.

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
  alias Barkpark.Content.{Sheets, Writer}
  alias Barkpark.Content.Derived.Rules
  alias Barkpark.Content.Papers.PushRevision
  alias Barkpark.PortableDoc.Projection
  alias Barkpark.Repo

  # Written by the server in the published row, with no author behind it. In any
  # document: the stamps of a replaced document and of an export. In a Paper: the
  # revision counter, the main tag, the preview and the stamp of its last render. In a media folder: the share
  # link, which a publish takes from the published row. A field of the same name in
  # another type is its author's. `copies/2` has the keys that depend on the row.
  @server_keys ~w(superseded_by bp_export_status)
  @type_keys %{
    "paper" => ~w(rev main_tag preview body_html_sv),
    "mediaCollection" => ~w(shareLink)
  }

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
        next = %{title: draft.title, content: content}
        server = server_fields(draft, published, [published, base, next], opts)
        [now, base, next] = Enum.map([published, base, next], &authored(&1, server))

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

      nil ->
        if written_since?(published, draft),
          do: published |> text_at(draft) |> unless_now(published, :published),
          else: :published

      # Another revision than this one. When only this one is in the history, the text
      # the draft was made from is not known.
      forked ->
        by_rev(published, forked) ||
          published |> text_at(draft) |> unless_now(published, nil)
    end
  end

  defp unless_now(%Revision{rev: rev}, %Document{rev: rev}, answer) when is_binary(rev),
    do: answer

  defp unless_now(revision, _published, _answer), do: revision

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

  defp text_at(published, draft) do
    published |> history() |> where([r], r.inserted_at <= ^draft.inserted_at) |> newest()
  end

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

  # What the server writes in a document of this type: the keys, whether a block list
  # is projected into the body and the preview, and the sheets that fill a grid.
  defp server_fields(draft, published, texts, opts) do
    scope = scope(draft, opts)

    {derived, projects?} =
      case Content.resolve_schema(draft.type, draft.dataset, scope) do
        {:ok, schema} ->
          {Rules.derived_fields(schema), not Writer.declares_ordinary_blocks_array?(schema)}

        :error ->
          {[], true}
      end

    %{
      type: draft.type,
      keys:
        @server_keys ++
          Map.get(@type_keys, draft.type, []) ++ Envelope.reserved_keys() ++ derived,
      projects?: projects?,
      sheets: stored_sheets(published, texts)
    }
  end

  # The sheets the blocks point at that exist, by published id. The server fills the
  # grid of these; any other grid is the only copy of what its author sent.
  defp stored_sheets(published, texts) do
    own = DraftId.published_id(published.doc_id)

    refs =
      for %{content: %{"blocks" => blocks}} when is_list(blocks) <- texts,
          %{"type" => "sheet", "ref" => ref} when is_binary(ref) and ref != "" <- blocks,
          id = DraftId.published_id(ref),
          id != own,
          uniq: true,
          do: id

    scope = %{
      "dataset" => published.dataset,
      "dataset_id" => published.dataset_id,
      "workspace_id" => published.workspace_id
    }

    if refs == [], do: %{}, else: Sheets.fetch_embedded_sheets(refs, scope)
  end

  defp scope(%Document{workspace_id: nil}, opts),
    do: Keyword.take(opts, [:workspace_id, :project_id])

  defp scope(draft, _opts), do: [workspace_id: draft.workspace_id, project_id: draft.project_id]

  # The title and the fields an author writes. A body and a preview are copies of the
  # blocks, and the grid of an embedded sheet is a copy of the sheet.
  defp authored(nil, _server), do: %{}

  defp authored(%{title: title, content: content}, server) do
    content = content || %{}

    content
    |> Map.drop(server.keys ++ copies(content, server))
    |> drop_block_copies(server)
    |> Map.put("title", title)
  end

  # A Paper with no blocks has its text in `body_html`, and no other type has it
  # rendered. A preview is made from a block list the server projects.
  defp copies(content, %{type: "paper"}),
    do: if(Projection.read_blocks(content) in [nil, []], do: [], else: ["body_html"])

  defp copies(%{"blocks" => blocks}, %{projects?: true}) when is_list(blocks), do: ["preview"]
  defp copies(_content, _server), do: []

  defp drop_block_copies(%{"blocks" => blocks} = content, %{projects?: true} = server)
       when is_list(blocks) do
    content
    |> Map.put("blocks", Enum.map(blocks, &drop_grid(&1, server.sheets)))
    |> drop_body_copy()
  end

  defp drop_block_copies(content, _server), do: content

  defp drop_body_copy(%{"body" => %{} = body} = content) do
    case Map.drop(body, ["blocks", "html"]) do
      rest when rest == %{} -> Map.delete(content, "body")
      rest -> %{content | "body" => rest}
    end
  end

  defp drop_body_copy(content), do: content

  defp drop_grid(%{"type" => "sheet", "ref" => ref} = block, sheets) when is_binary(ref) do
    if is_map_key(sheets, DraftId.published_id(ref)),
      do: Map.delete(block, "snapshot"),
      else: block
  end

  defp drop_grid(block, _sheets), do: block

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
