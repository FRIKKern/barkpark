defmodule BarkparkWeb.Studio.Desk.FieldComments do
  @moduledoc """
  A field's comments in the desk's form, as the TanStack Studio's
  (`Comments.tsx` `FieldComments`, Sanity's CommentsField): a button named
  "Add comment" right after the field's "Field actions", and a composer
  under it. Once the field has open threads the button is their count,
  named "Open comments", and it opens the Comments inspector.

  A comment is a `studioComment` document in the open document's dataset,
  the shape TanStack writes (`lib/comments.ts` `postComment`), so both
  studios read the same threads: created and published in one batch, with
  `threadId` its own id and `state` "open". The control is drawn only when
  the dataset has that schema; TanStack draws it always and its send fails.

  ONE COMPOSER FOR THE FORM. Each field draws its button only; the composer
  is drawn once (`composer/1`), after `#editor-form` and outside it, so its
  text never rides the form's autosave. `bp-desk-comments.js` writes the
  opening button's field and title on it and places it under that button.
  The server trusts none of it: `desk-comment-post` names a field, checked
  against the open document's schema, and the document, type and dataset
  are the pane's (`PostIdentity`), never the page's.

  Caps authorizes the post and its publication, including a schema's
  `readerWrites` permission to create comments.

  Threads are read when the document or inspector opens and when comments
  change.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  require Logger

  import Phoenix.LiveView, only: [push_event: 3]

  alias Barkpark.Content
  alias Barkpark.Content.DraftId
  alias Barkpark.Content.FieldVisibility
  alias Barkpark.Content.Schema
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.CommentActions
  alias BarkparkWeb.Studio.Desk.CommentsPanel
  alias BarkparkWeb.Studio.Desk.FieldComments.OpenCounts
  alias BarkparkWeb.Studio.Desk.HistoryPanel
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp
  alias BarkparkWeb.StudioComponents.Editor
  alias Phoenix.LiveView.JS

  @type_name "studioComment"
  @composer_id "field-comment-composer"
  @posted "desk:comment-posted"
  @limit 1000
  @max_pages 5
  @max_posted_ids 50
  @thread_defaults %{"parentCommentId" => nil, "state" => nil}
  # TanStack's mention: an @ before an email address (`comment-threads.ts`).
  @mention ~r/@([^\s@]+@[^\s@]+\.[^\s@.,;:!?)]+)/u

  @doc "The comment type's name."
  def type_name, do: @type_name

  # ── Drawing ────────────────────────────────────────────────────────────────

  attr :name, :string, required: true, doc: "the field's name in the schema"
  attr :title, :string, required: true, doc: "the field's title, for the composer's label"
  attr :count, :integer, default: 0, doc: "the field's open threads"
  attr :href, :string, default: nil, doc: "where the count leads: the Comments inspector"
  attr :post?, :boolean, default: true

  @doc """
  A field's Add comment button and, when the inspector is available, its
  open thread count. The count takes the original button's id after the
  first post so focus can return to it.
  """
  def control(assigns) do
    assigns = assign(assigns, composer: @composer_id, keep: JS.ignore_attributes(["style"]))

    ~H"""
    <div class="field-comments" data-has={@count > 0}>
      <button
        :if={@count > 0 and is_binary(@href)}
        type="button"
        id={"field-comments-#{@name}-button"}
        class="comment-count"
        aria-label={gettext("Open comments")}
        title={ngettext("View comment", "View comments", @count)}
        phx-click={"desk-comments-focus" |> JS.push(value: %{field: @name}) |> JS.patch(@href)}
        data-desk-comment-field={@name}
      ><svg width="21" height="21" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M7.5 16.5H9.5V20.5L13.5 16.5H17.5C18.6046 16.5 19.5 15.6046 19.5 14.5V8.5C19.5 7.39543 18.6046 6.5 17.5 6.5H7.5C6.39543 6.5 5.5 7.39543 5.5 8.5V14.5C5.5 15.6046 6.39543 16.5 7.5 16.5Z" /></svg>{@count}</button>
      <button
        :if={@post? and @count > 0 and is_nil(@href)}
        type="button"
        id={"field-comments-#{@name}-button"}
        class="comment-count"
        popovertarget={@composer}
        aria-label={gettext("Add comment")}
        title={gettext("Add comment")}
        phx-mounted={@keep}
        data-desk-comment-field={@name}
        data-desk-comment-title={@title}
      ><svg width="21" height="21" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M7.5 16.5H9.5V20.5L13.5 16.5H17.5C18.6046 16.5 19.5 15.6046 19.5 14.5V8.5C19.5 7.39543 18.6046 6.5 17.5 6.5H7.5C6.39543 6.5 5.5 7.39543 5.5 8.5V14.5C5.5 15.6046 6.39543 16.5 7.5 16.5Z" /></svg>{@count}</button>
      <button
        :if={@post? and (@count == 0 or is_binary(@href))}
        type="button"
        id={if @count > 0, do: "field-comment-add-#{@name}", else: "field-comments-#{@name}-button"}
        class="icon-btn comment-add"
        popovertarget={@composer}
        aria-label={gettext("Add comment")}
        data-tip={gettext("Add comment")}
        phx-mounted={@keep}
        data-desk-comment-field={@name}
        data-desk-comment-title={@title}
      ><svg width="25" height="25" viewBox="0 0 25 25" fill="none" aria-hidden="true"><path d="M13 6.5H7.5C6.39543 6.5 5.5 7.39543 5.5 8.5V14.5C5.5 15.6046 6.39543 16.5 7.5 16.5H9.5V20.5L13.5 16.5H16.5C17.6046 16.5 18.5 15.6046 18.5 14.5V12M15 6.5H22M18.5 10V3" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" /></svg></button>
    </div>
    """
  end

  attr :identity, :string,
    required: true,
    doc: "the open document's post identity (`PostIdentity`)"

  @doc """
  The form's one composer, opened by every field's Add comment. The field
  it is for and its label are the browser's to write (`bp-desk-comments.js`);
  a patch leaves them alone.
  """
  def composer(assigns) do
    assigns =
      assign(assigns,
        id: @composer_id,
        key: PostIdentity.key(),
        label: gettext("Add comment to %{field}", field: "%{field}")
      )

    ~H"""
    <div id={@id} popover class="dk-comment-popover" data-desk-comment-composer>
      <form phx-submit="desk-comment-post" class="dk-composer" data-desk-label={@label}>
        <input type="hidden" name={@key} value={@identity} data-desk-comment-identity />
        <input type="hidden" name="field" value="" phx-mounted={JS.ignore_attributes(["value"])} data-desk-comment-for />
        <textarea
          id={"#{@id}-message"}
          name="message"
          rows="1"
          autofocus
          readonly
          aria-label={gettext("Add comment")}
          phx-update="ignore"
        ></textarea>
        <button type="submit" class="icon-btn" aria-label={gettext("Send comment")} title={gettext("Send comment")}>
          <svg width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M6.5 6.5l13 6-13 6 2-6zM8.5 12.5h11" /></svg>
        </button>
      </form>
    </div>
    """
  end

  @doc """
  What `FieldSlots` hands a field's control: its open thread count and
  where the count leads. nil when the dataset has no comment schema, or for
  a field with no name.
  """
  @spec of(map(), String.t() | nil) :: map() | nil
  def of(assigns, name) when is_binary(name) do
    case current(assigns) do
      %{on: true, open: open, post?: post?} ->
        count = Map.get(open, name, 0)
        href = href(assigns)
        if post? or (count > 0 and is_binary(href)), do: %{count: count, href: href, post?: post?}

      _ ->
        nil
    end
  end

  def of(_assigns, _name), do: nil

  @doc "Whether the open document takes comments."
  def on?(assigns), do: match?(%{on: true}, current(assigns))

  @doc "Whether to draw the composer for this seat."
  def post_allowed?(assigns), do: match?(%{post?: true}, current(assigns))

  @doc "The workspace and project stamped on a comment action."
  def scope(%{current_workspace: %{id: ws}, current_project: %{id: project}})
      when is_binary(ws) and is_binary(project),
      do: {ws, project}

  def scope(_assigns), do: nil

  @doc "The comment cache entry for the editing pane and viewer."
  def current(assigns) do
    key = key(assigns)

    case assigns[:desk_comments] do
      %{key: ^key} = comments -> comments
      _ -> nil
    end
  end

  defp key(%{editing: {_dataset, _type, _id} = doc} = assigns) do
    if scope = scope(assigns) do
      authority = {assigns[:caps], assigns[:desk_publish?]}
      {{scope, doc}, schema?(assigns), assigns[:desk_viewer], assigns[:editor_schema], authority}
    end
  end

  defp key(_assigns), do: nil

  defp href(%{chain: [_ | _] = chain, base: base} = assigns) do
    perspective = Panes.perspective(assigns[:desk_uri])

    HistoryPanel.path(chain, length(chain) - 1, base, perspective, %{
      inspect: "comments",
      rev: nil
    })
  end

  defp href(_assigns), do: nil

  defp open_panel(socket) do
    case href(socket.assigns) do
      nil -> socket
      to -> Phoenix.LiveView.push_patch(socket, to: to)
    end
  end

  # ── Threads ────────────────────────────────────────────────────────────────

  @doc """
  Read threads when the scope, document, comment schema or viewer changes or
  when the Comments inspector opens.
  The desk's dataset menu tells us whether the comment type is available.
  """
  def follow(socket, comments_opened? \\ false), do: load(socket, comments_opened?, nil)

  @doc "Read the threads again, keeping the current field and status."
  def refresh(socket), do: load(socket, true, nil)

  @doc "`refresh/1` that keeps the thread `posted_id` in view when the read is capped."
  def refresh(socket, posted_id) when is_binary(posted_id), do: load(socket, true, posted_id)

  defp load(socket, refresh?, posted_id) do
    case {key(socket.assigns), socket.assigns[:desk_comments]} do
      {nil, _} ->
        socket |> assign(desk_comments: nil, desk_comment_posts: nil) |> forget()

      {key, %{key: key}} when not refresh? ->
        socket

      {{target, _, _, _, _} = key, _} ->
        {socket, ids} =
          case socket.assigns[:desk_comment_posts] do
            {^target, ids} -> {socket, ids}
            _ -> {forget(socket), []}
          end

        ids = if posted_id, do: Enum.take([posted_id | ids], @max_posted_ids), else: ids

        socket
        |> assign(:desk_comment_posts, {target, ids})
        |> read_cache(key, ids)
    end
  end

  defp read_cache(socket, key, posted_ids) do
    assign(socket, :desk_comments, read(socket, key, posted_ids))
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("desk: comments could not be read: #{Exception.message(error)}")
      socket |> assign(:desk_comments, nil) |> forget()
  end

  defp forget(socket), do: assign(socket, desk_comment_field: nil, desk_comments_status: "open")

  defp schema?(%{desk: %{menus: %{@type_name => _}}}), do: true
  defp schema?(_assigns), do: false

  defp read(_socket, {_target, false, _, _, _} = key, _posted_ids),
    do: %{key: key, on: false, open: %{}, threads: [], post?: false}

  defp read(
         socket,
         {{_scope, {dataset, type, id}}, true, viewer, editor_schema, {caps, _}} = key,
         posted_ids
       ) do
    document_id = DraftId.published_id(id)
    scope = ScopeHelpers.scope_opts(socket)
    scope = if viewer, do: Keyword.replace!(scope, :caller_context, viewer), else: scope

    opts =
      scope ++
        [
          perspective: :drafts,
          order: :created_at_asc,
          filter_map: %{"documentId" => document_id, "documentType" => type}
        ]

    access = Caps.desk_comment_access(socket.assigns, caps || %{})
    post? = Caps.desk_comment_allowed?(access, :post)

    with {:ok, schema} <- comment_schema(dataset, scope, viewer) do
      {rows, truncated} = comment_rows(dataset, opts, posted_ids)

      me = CommentActions.email(socket.assigns)
      flags = &Map.merge(&1, CommentActions.flags(&1, access, me))

      threads =
        for thread <- threads_of(rows, type, document_id, schema, viewer) do
          thread
          |> flags.()
          |> Map.update!(:replies, &Enum.map(&1, flags))
          |> Map.put(:change_state?, Caps.desk_comment_allowed?(access, {:state, thread.id}))
        end

      field_names = badge_fields(editor_schema)

      open =
        case truncated do
          :cap -> OpenCounts.count(@type_name, dataset, opts, schema, viewer, field_names)
          nil -> open_badges(threads, MapSet.new(field_names))
        end

      %{key: key, on: true, open: open, threads: threads, post?: post?}
    else
      :error -> %{key: key, on: true, open: %{}, threads: [], post?: post?}
    end
  end

  # A badge can render on any tab, including on fields controlled by visibleWhen.
  defp badge_fields(schema) do
    fields =
      for %{"name" => name} = field <- List.wrap(Map.get(schema || %{}, :fields)),
          is_binary(name) and name not in ["", "title"],
          not FieldVisibility.hidden?(field),
          do: name

    if Editor.title_input?(schema), do: ["title" | fields], else: fields
  end

  defp open_badges(threads, field_names) do
    fields = for %{state: "open", field: field} <- threads, field in field_names, do: field
    Enum.frequencies(fields)
  end

  defp comment_rows(dataset, opts, posted_ids) do
    {rows, truncated} =
      Content.collect_all_documents(
        @type_name,
        dataset,
        opts ++ [page_size: @limit, max_pages: @max_pages]
      )

    rows =
      if truncated == :cap do
        # Keep the oldest pages and a recent page so new activity stays visible.
        recent_opts = Keyword.merge(opts, limit: @limit, order: :created_at_desc)
        rows = Content.list_documents(@type_name, dataset, recent_opts) ++ rows

        rows
        |> retain_posts(dataset, opts, posted_ids)
        |> Enum.uniq_by(&DraftId.published_id(&1.doc_id))
        |> Enum.sort_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.id})
      else
        Enum.uniq_by(rows, &DraftId.published_id(&1.doc_id))
      end

    {rows, truncated}
  end

  defp retain_posts(rows, _dataset, _opts, []), do: rows

  defp retain_posts(rows, dataset, opts, posted_ids) do
    retained = MapSet.new(rows, &DraftId.published_id(&1.doc_id))
    missing = Enum.reject(posted_ids, &MapSet.member?(retained, &1))

    case missing do
      [] ->
        rows

      ids ->
        # Fetch roots by id so a thread with many replies cannot crowd out a
        # different local post. Give replies their own bounded page.
        doc_ids = Enum.flat_map(ids, &[&1, DraftId.draft_id(&1)])
        root_opts = Keyword.update!(opts, :filter_map, &Map.put(&1, "doc_id", %{"in" => doc_ids}))
        roots = Content.list_documents(@type_name, dataset, root_opts ++ [limit: length(ids)])

        replies_opts =
          Keyword.update!(opts, :filter_map, fn filters ->
            Map.merge(filters, %{"threadId" => %{"in" => ids}, "doc_id" => %{"nin" => doc_ids}})
          end)

        replies = Content.list_documents(@type_name, dataset, replies_opts ++ [limit: @limit])
        roots ++ replies ++ rows
    end
  end

  defp comment_schema(_dataset, _scope, nil), do: {:ok, nil}

  defp comment_schema(dataset, scope, _viewer),
    do: Schema.get_schema_for_redaction(@type_name, dataset, scope)

  # The document's threads, oldest first, as TanStack's `threadsOf`: each
  # root (blank `parentCommentId`) on this document type with its replies.
  defp threads_of(docs, type, document_id, schema, viewer) do
    comments =
      for doc <- docs,
          # Default before redaction so a missing legacy value stays distinct
          # from a field the viewer cannot read.
          doc = %{doc | content: Map.merge(@thread_defaults, doc.content || %{})},
          %{content: c} = ViewerClamp.for_viewer(doc, schema, viewer),
          c["documentType"] == type and c["documentId"] == document_id,
          Map.has_key?(c, "parentCommentId"),
          do: comment_of(doc.doc_id, c)

    replies = comments |> Enum.reject(&blank?(&1.parent)) |> Enum.group_by(& &1.parent)

    for c <- comments, blank?(c.parent), is_binary(c.field), c.state != :redacted do
      c
      |> Map.put(:state, if(c.state == "resolved", do: "resolved", else: "open"))
      |> Map.put(:replies, Map.get(replies, c.id, []))
    end
  end

  defp comment_of(doc_id, c) do
    %{
      id: DraftId.published_id(doc_id),
      field: c["fieldPath"],
      parent: c["parentCommentId"],
      state: Map.get(c, "state", :redacted),
      message: comment_body(c["message"]),
      author: comment_text(c["authorEmail"]),
      created_at: comment_text(c["createdAt"]),
      edited_at: comment_text(c["editedAt"]),
      reactions: if(is_list(c["reactions"]), do: c["reactions"], else: [])
    }
  end

  defp comment_body(nil), do: ""
  defp comment_body(value), do: comment_text(value)

  # Stored encrypted fields are envelopes. The inspector only displays text.
  defp comment_text(value) when is_binary(value), do: value
  defp comment_text(_value), do: nil

  defp blank?(value), do: value in [nil, ""]

  @doc "A top-level field's title in the open document's form, by its name."
  def field_title(%{editor_schema: %{fields: fields}}, name) do
    case Enum.find(List.wrap(fields), &(is_map(&1) and &1["name"] == name)) do
      %{"title" => title} when is_binary(title) and title != "" -> title
      _ -> fallback_title(name)
    end
  end

  def field_title(_assigns, name), do: fallback_title(name)

  defp fallback_title("title"), do: gettext("Title")
  defp fallback_title(name), do: name

  # ── The post ───────────────────────────────────────────────────────────────

  @doc """
  `desk-comment-post`: the composer's send, for the document the form was
  drawn for (`PostIdentity.pressed/3`).
  """
  def handle_event("desk-comment-post", params, socket),
    do: PostIdentity.pressed(params, socket, &post/2)

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp post(%{"field" => name, "message" => message}, socket)
       when is_binary(name) and is_binary(message) do
    text = String.trim(message)

    with true <- text != "",
         %{on: true} <- current(socket.assigns),
         {dataset, type, id} <- socket.assigns[:editing],
         true <- field?(socket.assigns, name) do
      comment_id = "comment-" <> Ecto.UUID.generate()
      doc = new_comment(comment_id, DraftId.published_id(id), type, name, text, socket)
      batch = [%{"create" => doc}, %{"publish" => %{"id" => comment_id, "type" => @type_name}}]

      case Content.apply_mutations(batch, dataset, Shared.hook_opts(socket)) do
        # Sanity's: the composer closes, and the Comments inspector shows
        # the new thread at its field (`CommentsPanel`).
        {:ok, _} ->
          {:noreply,
           socket
           |> load(true, comment_id)
           |> assign(desk_comment_field: name, desk_comments_status: "open")
           |> open_panel()
           |> push_event(@posted, %{field: name, identity: PostIdentity.of(socket), message: text})}

        _ ->
          {:noreply, CommentsPanel.warning(socket, gettext("Failed to send."))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  defp post(_params, socket), do: {:noreply, socket}

  @doc """
  A new comment as TanStack's `postComment` writes it: a thread's first
  comment, `state` "open", or with `parent` a reply in that thread, with no
  state of its own.
  """
  def new_comment(id, document_id, type, field, text, socket, parent \\ nil) do
    thread =
      if parent,
        do: %{"threadId" => parent, "parentCommentId" => parent},
        else: %{"threadId" => id, "state" => "open"}

    Map.merge(thread, %{
      "_id" => id,
      "_type" => @type_name,
      "documentId" => document_id,
      "documentType" => type,
      "fieldPath" => field,
      "message" => text,
      "mentions" => mentions(text),
      "authorEmail" => CommentActions.email(socket.assigns),
      "createdAt" =>
        DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
    })
  end

  @doc "The emails a message @-mentions, once each (TanStack's `mentionsIn`)."
  def mentions(text),
    do: @mention |> Regex.scan(text, capture: :all_but_first) |> List.flatten() |> Enum.uniq()

  # A top-level field of the open document's schema, or the form's Title.
  defp field?(%{editor_schema: %{fields: fields}}, name),
    do: name == "title" or Enum.any?(List.wrap(fields), &(is_map(&1) and &1["name"] == name))

  defp field?(_assigns, name), do: name == "title"

  # ── Look ───────────────────────────────────────────────────────────────────

  @doc "The control's and the composer's look: TanStack's `.field-comments` and composer."
  def css do
    """
    .dk .dk-edit .field > .field-comments { display: flex; position: absolute; top: 1px; right: 0; z-index: 2; }
    .dk .dk-edit .field:has(> .field-comments[data-has]) > .field-actions { right: 52px; }
    .dk .dk-edit .field:has(> .field-comments[data-has] > .comment-add) > .field-actions { right: 77px; }
    .dk .dk-edit .field-comments > button { box-sizing: border-box; display: inline-flex; align-items: center; justify-content: center; height: 25px; margin: 0; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; font: inherit; color: var(--bark-base-muted-foreground); cursor: pointer; }
    .dk .dk-edit .field-comments > .comment-add { width: 25px; opacity: 0; }
    .dk .dk-edit .field:is(:hover, :focus-within):not(:has(.field:is(:hover, :focus-within))) > .field-comments > .comment-add, .dk .dk-edit .field-comments > .comment-add:focus-visible { opacity: 1; }
    .dk .dk-edit .field-comments > button:hover { background: var(--bark-base-muted-hover); }
    .dk .dk-edit .field-comments > .comment-count { gap: 2px; padding: 0 6px 0 2px; background: var(--bark-raised-selected); font-size: 12px; font-weight: 500; color: var(--bark-base-foreground); }
    .dk .dk-comment-popover { box-sizing: border-box; inset: auto; margin: 4px 0; width: 320px; padding: 8px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-background); color: var(--bark-base-foreground); box-shadow: 0 0 0 1px var(--bark-raised-input); position-anchor: --dk-comment; position-area: bottom span-left; position-try-fallbacks: flip-block; }
    .dk .dk-composer { display: flex; align-items: flex-end; gap: 4px; min-height: 57px; padding: 4px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); box-shadow: inset 0 0 0 1px var(--bark-base-border); }
    .dk .dk-composer textarea { flex: 1; align-self: stretch; min-width: 0; margin: 0; padding: 4px; border: 0; background: none; font: inherit; color: inherit; resize: none; outline: none; }
    .dk .dk-composer textarea::placeholder { color: var(--bark-base-muted-foreground); }
    .dk .dk-composer button { display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
    .dk .dk-composer button:hover { background: var(--bark-base-muted-hover); }
    @media (hover: none) { .dk .dk-edit .field-comments > .comment-add { opacity: 1; } }
    """
  end
end
