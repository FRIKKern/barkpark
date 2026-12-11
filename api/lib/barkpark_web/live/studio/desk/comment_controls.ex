defmodule BarkparkWeb.Studio.Desk.CommentControls do
  @moduledoc """
  A comment's controls in the desk's Comments inspector, as TanStack's
  `Comments.tsx` draws them: a thread's Reply box, a comment's reactions
  (each with its count, yours pressed) and Add reaction menu, and, on your
  own comment, Edit and Delete. Each press is an event of
  `Desk.CommentActions`, named for the open document (`PostIdentity`) and
  the inspector's scope; the server decides again.

  A form is keyed by what it changes (the thread's replies of this viewer,
  the comment's message), so a sent reply or a saved edit draws a fresh,
  closed one, and others' live replies leave a reply being typed alone.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Studio.Desk.CommentActions
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  attr :thread, :map, required: true
  attr :identity, :string, default: nil
  attr :scope, :string, default: nil
  attr :me, :string, default: nil

  @doc "A thread's Reply box."
  def reply(assigns) do
    mine = Enum.count(assigns.thread.replies, &(&1.author == assigns.me))

    assigns =
      assign(assigns, id: "comment-#{assigns.thread.id}-reply-#{mine}", key: PostIdentity.key())

    ~H"""
    <form id={@id} phx-submit="desk-comment-reply" class="dk-composer dk-comment-reply">
      <input type="hidden" name={@key} value={@identity} />
      <input type="hidden" name="parent" value={@thread.id} />
      <input type="hidden" name="scope" value={@scope} />
      <textarea
        id={"#{@id}-message"}
        name="message"
        rows="1"
        placeholder={gettext("Reply")}
        aria-label={gettext("Reply")}
        phx-update="ignore"
      ></textarea>
      <button type="submit" class="icon-btn" aria-label={gettext("Send reply")} data-tip={gettext("Send reply")}>
        <svg width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M6.5 6.5l13 6-13 6 2-6zM8.5 12.5h11" /></svg>
      </button>
    </form>
    """
  end

  attr :comment, :map, required: true
  attr :head, :boolean, default: false
  attr :identity, :string, default: nil
  attr :scope, :string, default: nil

  @doc "Add reaction, Edit and Delete, in the comment's header."
  def actions(assigns) do
    c = assigns.comment

    assigns =
      assign(assigns,
        menu: "comment-#{c.id}-reactions",
        edit: "comment-#{c.id}-edit-#{:erlang.phash2(c.message)}",
        key: PostIdentity.key(),
        reactions: CommentActions.reactions(),
        confirm:
          if(assigns.head,
            do: gettext("Delete this thread and its replies?"),
            else: gettext("Delete this comment?")
          )
      )

    ~H"""
    <button
      :if={@comment[:react?]}
      type="button"
      class="icon-btn"
      popovertarget={@menu}
      aria-haspopup="menu"
      aria-label={gettext("Add reaction")}
      data-tip={gettext("Add reaction")}
    ><span aria-hidden="true" class="dk-add-reaction">☺︎</span></button>
    <div :if={@comment[:react?]} id={@menu} popover role="menu" aria-label={gettext("Add reaction")} class="dk-reaction-menu">
      <button
        :for={r <- @reactions}
        type="button"
        role="menuitem"
        aria-label={gettext("React with %{reaction}", reaction: r.title)}
        title={r.title}
        phx-click="desk-comment-react"
        phx-value-id={@comment.id}
        phx-value-reaction={r.short}
        phx-value-_bp_doc={@identity}
        phx-value-scope={@scope}
        popovertarget={@menu}
        popovertargetaction="hide"
      >{r.emoji}</button>
    </div>
    <button
      :if={@comment[:edit?]}
      type="button"
      class="icon-btn"
      popovertarget={@edit}
      aria-label={gettext("Edit comment")}
      data-tip={gettext("Edit comment")}
    >
      <svg width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M15 7L18 10M6 19L7 15L17 5L20 8L10 18L6 19Z" /></svg>
    </button>
    <div :if={@comment[:edit?]} id={@edit} popover class="dk-comment-edit">
      <form phx-submit="desk-comment-edit" class="dk-composer">
        <input type="hidden" name={@key} value={@identity} />
        <input type="hidden" name="comment" value={@comment.id} />
        <input type="hidden" name="scope" value={@scope} />
        <textarea name="message" rows="3" aria-label={gettext("Edit comment")}>{@comment.message}</textarea>
        <button type="submit" class="icon-btn" aria-label={gettext("Save comment")} data-tip={gettext("Save comment")}>
          <svg width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" aria-hidden="true"><path d="M5.5 11.5L10.5 16.5L19.5 7.5" /></svg>
        </button>
      </form>
    </div>
    <button
      :if={@comment[:delete?]}
      type="button"
      class="icon-btn"
      aria-label={gettext("Delete comment")}
      data-tip={gettext("Delete comment")}
      data-confirm={@confirm}
      phx-click="desk-comment-delete"
      phx-value-id={@comment.id}
      phx-value-_bp_doc={@identity}
      phx-value-scope={@scope}
    >
      <svg width="25" height="25" viewBox="0 0 25 25" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" aria-hidden="true"><path d="M7.5 8.5H17.5M10.5 8.5V6.5H14.5V8.5M8.5 8.5L9.5 18.5H15.5L16.5 8.5" /></svg>
    </button>
    """
  end

  attr :comment, :map, required: true
  attr :me, :string, default: nil
  attr :identity, :string, default: nil
  attr :scope, :string, default: nil

  @doc "A comment's reactions, each with its count; a press takes yours back or adds it."
  def reactions(assigns) do
    assigns = assign(assigns, groups: CommentActions.groups(assigns.comment[:reactions]))

    ~H"""
    <div :if={@groups != []} class="dk-comment-reactions">
      <button
        :for={g <- @groups}
        type="button"
        class="dk-reaction"
        aria-pressed={to_string(@me in g.users)}
        aria-label={gettext("%{users} reacted with %{reaction}", users: names(g.users), reaction: g.title)}
        disabled={not (@comment[:react?] == true)}
        phx-click="desk-comment-react"
        phx-value-id={@comment.id}
        phx-value-reaction={g.short}
        phx-value-_bp_doc={@identity}
        phx-value-scope={@scope}
      ><span aria-hidden="true">{g.emoji}</span> {length(g.users)}</button>
    </div>
    """
  end

  defp names(users), do: users |> Enum.map(&name/1) |> Enum.join(", ")

  defp name(email) when is_binary(email) and email != "",
    do: email |> String.split("@", parts: 2) |> hd()

  defp name(_email), do: gettext("Studio")

  @doc "The controls' look in BarkUI tokens."
  def css do
    """
    .dk .comments .dk-comment-actions { gap: 2px; }
    .dk .dk-comment-edited { color: var(--bark-base-muted-foreground); }
    .dk .dk-comment-reply { min-height: 0; }
    .dk .dk-comment-edit { box-sizing: border-box; width: min(320px, calc(100vw - 32px)); padding: 8px; border: 0; background: var(--bark-base-background); color: var(--bark-base-foreground); box-shadow: 0 0 0 1px var(--bark-raised-input); }
    .dk .dk-reaction-menu { inset: auto; margin: 4px 0; padding: 4px; border: 1px solid var(--bark-raised-input); background: var(--bark-raised-background); color: var(--bark-raised-foreground); }
    .dk .dk-reaction-menu:popover-open { display: flex; gap: 2px; }
    .dk .dk-reaction-menu button { width: 32px; height: 32px; padding: 0; border: 0; background: none; font-size: 16px; cursor: pointer; }
    .dk .dk-reaction-menu button:hover { background: var(--bark-raised-muted-hover); }
    .dk .dk-comment-reactions { display: flex; flex-wrap: wrap; gap: 4px; margin-top: 6px; }
    .dk .dk-reaction { display: inline-flex; align-items: center; gap: 4px; height: 25px; padding: 0 8px; border: 1px solid var(--bark-base-border); background: none; font: inherit; font-size: 12px; color: var(--bark-base-foreground); cursor: pointer; }
    .dk .dk-reaction[aria-pressed="true"] { background: var(--bark-base-selected); border-color: var(--bark-base-input); }
    .dk .dk-reaction:disabled { cursor: default; }
    .dk .dk-reaction:not(:disabled):hover { background: var(--bark-base-muted-hover); }
    @media (pointer: coarse) { .dk .dk-reaction, .dk .dk-reaction-menu button { min-width: 44px; min-height: 44px; } }
    """
  end
end
