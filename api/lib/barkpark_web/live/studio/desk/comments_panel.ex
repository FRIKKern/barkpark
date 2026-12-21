defmodule BarkparkWeb.Studio.Desk.CommentsPanel do
  @moduledoc """
  Sanity's Comments inspector for the document in the desk's edit pane, as
  the TanStack Studio draws it (`Comments.tsx` `CommentsPanel`): a header
  button named "Comments", and beside the form a panel named "Comments"
  with the document's threads grouped by field, Open or Resolved.

  It is open while the pane's URL says so (`inspect=sanity/comments`,
  Sanity's own name), as Validation is: the header button and the close
  button are patches. A field's count (`FieldComments`) opens it at that
  field's threads, and so does a send from the field's composer.

  `FieldComments` reads threads when the document or inspector opens and
  refreshes them when comments change. Resolve and Re-open
  write the root's `state` and publish it, as TanStack's `setThreadStatus`:
  a `:write` event, for a thread of the open document only.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [push_event: 3]

  alias Barkpark.Content
  alias Barkpark.Content.{CommentState, DraftId}
  alias BarkparkWeb.Studio.Desk.CommentActions
  alias BarkparkWeb.Studio.Desk.CommentControls
  alias BarkparkWeb.Studio.Desk.FieldComments
  alias BarkparkWeb.Studio.Desk.FieldGroups
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Desk.ValidationPanel
  alias BarkparkWeb.Studio.PublishReview
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias Phoenix.LiveView.JS

  @toast "desk:field-toast"
  @states ~w(open resolved)

  @doc "Whether `pane` asks for this inspector."
  def open?(%{kind: :doc, inspect: "comments"}), do: true
  def open?(_pane), do: false

  @doc "Whether the open document takes comments: the button and the panel are drawn."
  def on?(assigns), do: FieldComments.on?(assigns)

  attr :id, :string, required: true
  attr :pane, :map, required: true
  attr :chain, :list, required: true
  attr :index, :integer, required: true
  attr :base, :string, required: true
  attr :perspective, :atom, default: :drafts

  @doc "The pane header's Comments button: it opens and closes the inspector."
  def button(assigns) do
    open = open?(assigns.pane)

    assigns =
      assign(assigns,
        open: open,
        toggle: patch(assigns, %{inspect: if(open, do: nil, else: "comments"), rev: nil})
      )

    ~H"""
    <button
      type="button"
      id={@id}
      class="icon-btn comments-btn"
      aria-label={gettext("Comments")}
      data-tip={gettext("Comments")}
      aria-pressed={to_string(@open)}
      phx-click={JS.patch(@toggle)}
    >
      <svg width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M7.5 16.5H9.5V20.5L13.5 16.5H17.5C18.6046 16.5 19.5 15.6046 19.5 14.5V8.5C19.5 7.39543 18.6046 6.5 17.5 6.5H7.5C6.39543 6.5 5.5 7.39543 5.5 8.5V14.5C5.5 15.6046 6.39543 16.5 7.5 16.5Z" /></svg>
    </button>
    """
  end

  attr :id, :string, required: true, doc: "the panel's id (`<pane>-comments`)"
  attr :button, :string, required: true, doc: "the header button's id: the close focuses it"
  attr :parent, :map, required: true, doc: "the page's assigns: threads, schema, the pane's URL"
  attr :pane, :map, required: true
  attr :chain, :list, required: true
  attr :index, :integer, required: true
  attr :base, :string, required: true
  attr :perspective, :atom, default: :drafts

  @doc "The panel beside the form: the threads of one status, by field."
  def holder(assigns), do: holder(assigns, open?(assigns.pane))

  defp holder(assigns, false), do: ~H""

  defp holder(assigns, true) do
    parent = assigns.parent
    status = if parent[:desk_comments_status] == "resolved", do: "resolved", else: "open"
    menu = "#{assigns.id}-status"

    assigns =
      assign(assigns,
        status: status,
        groups: group_threads(threads(parent), status),
        focus: parent[:desk_comment_field],
        identity: identity(parent),
        scope: scope_marker(parent),
        me: CommentActions.email(parent),
        reply?: FieldComments.post_allowed?(parent),
        menu: menu,
        anchor: "--" <> String.replace(menu, ~r/[^A-Za-z0-9_-]/, "-"),
        group:
          FieldGroups.current(parent[:editor_schema], parent[:nav_group], parent[:editor_form]),
        close:
          patch(assigns, %{inspect: nil})
          |> JS.patch()
          |> JS.focus(to: id_selector(assigns.button))
      )

    ~H"""
    <aside
      id={@id}
      class="dk-inspector inspector comments"
      aria-label={gettext("Comments")}
      data-desk-comments-panel
    >
      <header class="dk-inspector-head">
        <h2>{gettext("Comments")}</h2>
        <button
          type="button"
          id={"#{@menu}-button"}
          class="dk-comments-status"
          aria-haspopup="menu"
          aria-expanded="false"
          popovertarget={@menu}
          phx-mounted={JS.ignore_attributes(["aria-expanded"])}
          style={"anchor-name: #{@anchor}"}
        >{if @status == "open", do: pgettext("comment status", "Open"), else: gettext("Resolved")}<svg width="21" height="21" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M17 10.5L12.5 15L8 10.5" /></svg></button>
        <div
          id={@menu}
          popover
          role="menu"
          aria-label={gettext("Comments")}
          class="dk-doc-menu-list dk-comments-menu"
          style={"position-anchor: #{@anchor}; inset: auto; top: anchor(bottom); right: anchor(right); margin: 4px 0 0"}
        >
          <button
            :for={{value, label} <- [{"open", gettext("Open comments")}, {"resolved", gettext("Resolved comments")}]}
            type="button"
            role="menuitemradio"
            tabindex="-1"
            class="menu-item"
            aria-checked={to_string(@status == value)}
            phx-click="desk-comments-status"
            phx-value-status={value}
            popovertarget={@menu}
            popovertargetaction="hide"
          >{label}</button>
        </div>
        <button
          type="button"
          class="dk-inspector-close icon-btn"
          aria-label={gettext("Close comments")}
          data-tip={gettext("Close comments")}
          phx-click={@close}
        >
          <BarkparkWeb.Icons.desk_icon name="close" size={21} />
        </button>
      </header>
      <div
        id={"#{@id}-warning"}
        class="dk-comment-warning"
        role="alert"
        data-desk-comments-warning
        phx-update="ignore"
      ></div>
      <div class="dk-comments-list">
        <div :if={@groups == []} class="dk-comments-empty">
          <p class="title">{if @status == "open", do: gettext("No open comments yet"), else: gettext("No resolved comments yet")}</p>
          <p class="muted">{if @status == "open", do: gettext("Open comments on this document will be shown here."), else: gettext("Resolved comments on this document will be shown here.")}</p>
        </div>
        <section :for={{field, threads} <- @groups} class="dk-comment-group" data-field={field} data-focused={field == @focus}>
          <button
            :for={phone <- [false, true]}
            type="button"
            class="dk-comment-field"
            data-phone={phone}
            aria-label={gettext("Go to %{field} field", field: FieldComments.field_title(@parent, field))}
            phx-click={ValidationPanel.goto(%{path: field, group: group_of(@parent, field), item: nil}, assigns, close_comments: phone)}
          >{FieldComments.field_title(@parent, field)}</button>
          <article :for={thread <- threads} class="dk-comment-thread" data-status={thread.state} data-thread={thread.id}>
            <.item comment={thread} head identity={@identity} scope={@scope} me={@me} />
            <.item
              :for={reply <- thread.replies}
              comment={reply}
              identity={@identity}
              scope={@scope}
              me={@me}
            />
            <CommentControls.reply :if={@reply?} thread={thread} identity={@identity} scope={@scope} me={@me} />
          </article>
        </section>
      </div>
    </aside>
    """
  end

  attr :comment, :map, required: true
  attr :head, :boolean, default: false
  attr :identity, :string, default: nil
  attr :scope, :string, default: nil
  attr :me, :string, default: nil

  # `comment-item` and `comment-meta` are TanStack's names, which its
  # comments journey reads the author by.
  defp item(assigns) do
    ~H"""
    <div
      class="dk-comment-item comment-item"
      id={"comment-#{@comment.id}"}
      style={"anchor-name: #{CommentControls.item_anchor(@comment)}"}
    >
      <span class="dk-comment-avatar" aria-hidden="true">{initial(@comment.author)}</span>
      <div class="dk-comment-body">
        <div class="dk-comment-meta comment-meta">
          <strong>{author(@comment.author)}</strong>
          <time :if={at = created(@comment.created_at)} datetime={@comment.created_at} title={@comment.created_at}>
            {BarkparkWeb.Studio.Desk.DocFooter.ago(at, DateTime.utc_now())}
          </time>
          <span :if={@comment[:edited_at]} class="dk-comment-edited">{gettext("(edited)")}</span>
          <span
            :if={(@head && @comment[:change_state?]) || @comment[:react?] || @comment[:edit?] || @comment[:delete?]}
            class="dk-comment-actions"
          >
            <CommentControls.actions comment={@comment} head={@head} identity={@identity} scope={@scope} />
            <button
              :if={@head and @comment[:change_state?]}
              type="button"
              class="icon-btn"
              aria-label={if @comment.state == "resolved", do: gettext("Re-open"), else: gettext("Mark comment as resolved")}
              data-tip={if @comment.state == "resolved", do: gettext("Re-open"), else: gettext("Mark as resolved")}
              phx-click="desk-comment-state"
              phx-value-id={@comment.id}
              phx-value-state={if @comment.state == "resolved", do: "open", else: "resolved"}
              phx-value-_bp_doc={@identity}
              phx-value-scope={@scope}
            >
              <svg :if={@comment.state != "resolved"} width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" aria-hidden="true"><path d="M5.5 11.5L10.5 16.5L19.5 7.5" /></svg>
              <svg :if={@comment.state == "resolved"} width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" aria-hidden="true"><path d="M5.5 8.5H15.5C17.7091 8.5 19.5 10.2909 19.5 12.5C19.5 14.7091 17.7091 16.5 15.5 16.5H8.5M5.5 8.5L9.5 4.5M5.5 8.5L9.5 12.5" /></svg>
            </button>
          </span>
        </div>
        <p class="dk-comment-message">{@comment.message || gettext("Comment unavailable")}</p>
        <CommentControls.reactions comment={@comment} me={@me} identity={@identity} scope={@scope} />
      </div>
    </div>
    """
  end

  # ── Events ─────────────────────────────────────────────────────────────────

  @doc "Reports a refused or failed comment write."
  def warning(socket, message),
    do: push_event(socket, @toast, %{tone: "warning", target: "comments", title: message})

  @doc """
  The inspector's events: `desk-comments-status` (Open or Resolved),
  `desk-comments-focus` (the field a count opened it at) and
  `desk-comment-state` (Resolve, Re-open). Reply, edit, delete and
  reactions are `CommentActions`.
  """
  def handle_event("desk-comments-status", %{"status" => status}, socket) when status in @states,
    do: {:noreply, Phoenix.Component.assign(socket, :desk_comments_status, status)}

  def handle_event("desk-comments-focus", %{"field" => field}, socket) when is_binary(field),
    do:
      {:noreply,
       Phoenix.Component.assign(socket, desk_comment_field: field, desk_comments_status: "open")}

  def handle_event("desk-comment-state", params, socket),
    do:
      PostIdentity.pressed(params, socket, fn args, socket ->
        PublishReview.press(args, socket, "desk-comment-state", &state(args, &1))
      end)

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp state(%{"id" => id, "state" => state, "scope" => scope}, socket)
       when is_binary(id) and state in @states and is_binary(scope) do
    with ^scope <- scope_marker(socket.assigns),
         {_, _, _} = target <- socket.assigns[:editing],
         true <- Enum.any?(threads(socket.assigns), &(&1.id == id)) do
      case update_state(
             socket.assigns[:desk_comment_state_mode],
             id,
             state,
             target,
             PublishReview.opts(socket, id, Shared.hook_opts(socket))
           ) do
        :review ->
          PublishReview.ask(socket, "desk-comment-state", FieldComments.type_name(), [id], nil, %{
            id: id,
            state: state,
            scope: scope
          })

        {:ok, _} ->
          {:noreply, FieldComments.refresh(socket)}

        _ ->
          {:noreply, warning(socket, gettext("Could not update the comment"))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  defp state(_params, socket), do: {:noreply, socket}

  defp update_state(:write, id, state, {dataset, document_type, document_id} = target, opts) do
    type = FieldComments.type_name()
    document_id = DraftId.published_id(document_id)

    case Content.get_document(DraftId.draft_id(id), type, dataset, opts) do
      {:ok,
       %{
         content: %{"documentType" => ^document_type, "documentId" => ^document_id} = content,
         rev: rev
       }} ->
        cond do
          content["parentCommentId"] not in [nil, ""] ->
            :error

          is_nil(opts[:publish_approval]) ->
            :review

          true ->
            Content.publish_document(
              id,
              type,
              dataset,
              [comment_state: state, expected_draft_rev: rev] ++ opts
            )
        end

      {:error, :not_found} ->
        # A stale confirmation must not fall through to the live-only action.
        with nil <- opts[:publish_approval],
             {:ok, live} <- Content.get_document(id, type, dataset, opts) do
          CommentState.publish(id, state, target, [comment_rev: live.rev] ++ opts)
        else
          _ -> :error
        end

      _ ->
        :error
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] -> :error
  end

  defp update_state(:reader, id, state, target, opts),
    do: CommentState.publish(id, state, target, opts)

  defp update_state(_, _, _, _, _), do: :error

  # ── Helpers ────────────────────────────────────────────────────────────────

  @doc "The open scope as a press names it: a press from another project is refused."
  def scope_marker(assigns) do
    case FieldComments.scope(assigns) do
      {workspace, project} -> Jason.encode!([workspace, project])
      nil -> nil
    end
  end

  defp threads(assigns) do
    case FieldComments.current(assigns) do
      %{threads: threads} -> threads
      _ -> []
    end
  end

  # Prepend on each visit, then restore first-seen fields and oldest-first threads.
  defp group_threads(threads, status) do
    {fields, groups} =
      Enum.reduce(threads, {[], %{}}, fn
        %{state: ^status, field: field} = thread, {fields, groups} ->
          case groups do
            %{^field => group} -> {fields, Map.put(groups, field, [thread | group])}
            %{} -> {[field | fields], Map.put(groups, field, [thread])}
          end

        _thread, acc ->
          acc
      end)

    for field <- Enum.reverse(fields), do: {field, Enum.reverse(Map.fetch!(groups, field))}
  end

  @doc "The open document a press names (`PostIdentity`), or \"\" with none."
  def identity(%{editor_doc: %{doc_id: id, type: type}, dataset: dataset}),
    do: PostIdentity.value(dataset, type, id)

  def identity(_assigns), do: ""

  defp group_of(%{editor_schema: %{fields: fields}}, name) do
    case Enum.find(List.wrap(fields), &(is_map(&1) and &1["name"] == name)) do
      %{"group" => group} when is_binary(group) and group != "" -> group
      %{"group" => [group | _]} when is_binary(group) -> group
      _ -> nil
    end
  end

  defp group_of(_assigns, _name), do: nil

  defp id_selector(id) do
    escaped =
      String.replace(id, ~r/["\\\n\r\f]/, fn <<char>> ->
        "\\#{Integer.to_string(char, 16)} "
      end)

    ~s([id="#{escaped}"])
  end

  defp patch(assigns, params),
    do:
      assigns.chain
      |> Panes.with_params(assigns.index, params, assigns.base)
      |> Panes.keep_perspective(assigns.perspective)

  # TanStack's person: the email's local part; no email is the studio's own
  # (a shared-token session), named as presence names it.
  defp author(email) when is_binary(email) and email != "",
    do: email |> String.split("@", parts: 2) |> hd()

  defp author(_email), do: gettext("Studio")

  defp initial(email), do: email |> author() |> String.first() |> to_string() |> String.upcase()

  defp created(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} -> at
      _ -> nil
    end
  end

  defp created(_iso), do: nil

  @doc "The Comments inspector and its controls in BarkUI tokens."
  def css do
    """
    .dk .dk-edit-body:has(> .dk-inspector.comments) { position: relative; padding-right: max(320px, 33.333%) !important; }
    .dk .dk-edit-body > .dk-inspector.comments {
      --bark-desk-comment-clip: polygon(0 2px, 2px 2px, 2px 0, calc(100% - 2px) 0, calc(100% - 2px) 2px, 100% 2px, 100% calc(100% - 2px), calc(100% - 2px) calc(100% - 2px), calc(100% - 2px) 100%, 2px 100%, 2px calc(100% - 2px), 0 calc(100% - 2px));
      anchor-name: --dk-comments-pane; anchor-scope: --dk-comments-pane;
      position: absolute; top: 0; right: 0; bottom: 0; box-sizing: border-box; display: flex; flex-direction: column; width: max(320px, 33.333%); overflow: auto; padding: 11px 12px 12px; border-left: 1px solid var(--bark-base-border); background: var(--bark-base-background); color: var(--bark-base-foreground); font-size: 13px; line-height: 19px;
    }
    .dk .comments .dk-comment-field[data-phone] { display: none; }
    @media (max-width: 599px) {
      .dk .dk-edit-body:has(> .dk-inspector.comments) { padding-right: 0 !important; }
      .dk .dk-edit-body > .dk-inspector.comments { left: 0; width: auto; border-left: 0; z-index: 2; }
      .dk .dk-edit-body:has(> .dk-inspector.comments) > :not(.dk-inspector, .dk-inspect-layer, [data-desk-dialogs]) { display: none; }
      .dk .comments .dk-comment-field:not([data-phone]) { display: none; }
      .dk .comments .dk-comment-field[data-phone] { display: block; }
    }
    .dk .comments .dk-inspector-head { display: flex; align-items: center; gap: 8px; padding: 0 4px 12px 8px; }
    .dk .comments .dk-inspector-head h2 { flex: 1; margin: 0; font-size: 13px; line-height: 19px; font-weight: 500; }
    .dk .dk-comment-warning:not(:empty) { margin: 0 0 12px; padding: 10px 14px; font-weight: 600; }
    .dk .comments .dk-comments-status { display: inline-flex; align-items: center; height: 25px; padding: 0 4px 0 8px; border: 0; border-radius: 0; background: none; font: inherit; font-weight: 500; color: inherit; cursor: pointer; }
    .dk .dk-comments-menu { box-sizing: border-box; min-width: 180px; max-width: calc(100% - 16px); padding: calc(var(--bark-desk-focus-width) + var(--bark-desk-focus-offset)); border: 1px solid var(--bark-raised-input); border-radius: 0; background: var(--bark-raised-background); color: var(--bark-raised-foreground); clip-path: var(--bark-desk-comment-clip); }
    .dk .dk-comments-menu:popover-open { display: grid; gap: calc(var(--bark-desk-focus-width) + var(--bark-desk-focus-offset)); }
    .dk .dk-comments-menu button { display: flex; align-items: center; justify-content: space-between; gap: 8px; width: 100%; padding: 7px 12px; border: 0; border-radius: 0; background: none; color: inherit; font: inherit; font-size: 13px; text-align: start; cursor: pointer; }
    .dk .dk-comments-menu [aria-checked="true"] { background: var(--bark-raised-selected); }
    .dk .dk-comments-menu [aria-checked="true"]::after { content: "✓"; }
    .dk .dk-comments-menu button:hover { background: var(--bark-raised-muted-hover); }
    .dk .dk-doc > .pane-header .comments-btn, .dk .comments .icon-btn { display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: 0; background: none; color: var(--bark-base-foreground); cursor: pointer; }
    .dk .dk-doc > .pane-header .comments-btn:is(:hover, [aria-pressed="true"]), .dk .comments :is(.icon-btn:hover, .dk-comments-status:hover, .dk-comments-status[aria-expanded="true"]) { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
    .dk .dk-comments-list { display: flex; flex-direction: column; gap: 16px; }
    .dk .dk-comments-list:has(> .dk-comments-empty) { flex: 1; justify-content: center; padding-top: 12px; }
    .dk .dk-comments-empty { box-sizing: border-box; max-width: 320px; margin: 0 auto; padding: 0 20px; text-align: center; line-height: 19.5px; }
    .dk .dk-comments-empty p { margin: 0; color: var(--bark-base-muted-foreground); }
    .dk .dk-comments-empty .title { margin: 0 0 2px; font-weight: 500; color: var(--bark-base-foreground); }
    .dk .dk-comment-group { display: flex; flex-direction: column; gap: 8px; }
    .dk .dk-comment-group[data-focused] .dk-comment-thread { background: var(--bark-base-selected); border-color: var(--bark-base-input); }
    .dk .dk-comment-field { align-self: flex-start; padding: 2px 4px; border: 0; border-radius: 0; background: none; font: inherit; font-size: 12px; font-weight: 600; color: var(--bark-base-foreground); cursor: pointer; }
    .dk .dk-comment-field:hover { background: var(--bark-base-muted-hover); text-decoration: underline; }
    .dk .dk-comment-thread { display: flex; flex-direction: column; gap: 12px; padding: 12px; border: 1px solid var(--bark-base-border); border-radius: 0; clip-path: var(--bark-desk-comment-clip); }
    .dk .dk-comment-item { display: flex; gap: 8px; }
    .dk .dk-comment-avatar { flex: none; display: grid; place-items: center; width: 25px; height: 25px; border-radius: 0; clip-path: var(--bark-desk-comment-clip); background: var(--bark-base-highlight); color: var(--bark-base-foreground); font-size: 11px; font-weight: 600; }
    .dk .dk-comment-body { flex: 1; min-width: 0; }
    .dk .dk-comment-meta { display: flex; flex-wrap: wrap; align-items: center; gap: 2px 6px; min-width: 0; font-size: 12px; color: var(--bark-base-foreground); }
    .dk .dk-comment-meta strong { flex: 0 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: var(--bark-base-foreground); font-weight: 600; }
    .dk .dk-comment-meta time, .dk .dk-comment-meta .dk-comment-edited { flex: none; white-space: nowrap; }
    .dk .dk-comment-actions { display: inline-flex; flex: none; margin-left: auto; }
    .dk .dk-comment-message { margin: 4px 0 0; white-space: pre-wrap; overflow-wrap: anywhere; color: var(--bark-base-foreground); }
    @media (prefers-contrast: more) {
      .dk .dk-edit-body > .dk-inspector.comments, .dk .dk-comment-thread { border-color: var(--bark-base-input); }
      .dk .dk-comments-empty p { color: var(--bark-base-foreground); }
    }
    @media (forced-colors: active) {
      .dk .dk-comments-menu, .dk .dk-comment-thread, .dk .dk-comment-avatar { clip-path: none; }
    }
    @media (pointer: coarse) {
      .dk .dk-doc > .pane-header .comments-btn, .dk .comments .icon-btn, .dk .comments .dk-comments-status, .dk .dk-comments-menu button { min-width: 44px; min-height: 44px; }
    }
    """
  end
end
