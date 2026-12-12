defmodule BarkparkWeb.Studio.Desk.CommentActions do
  @moduledoc """
  What a person does with a comment in the desk's Comments inspector, as the
  TanStack Studio (`lib/comments.ts`): reply to a thread, edit or delete a
  comment of their own, and add or take back a reaction.

  Every write is a `studioComment` in TanStack's shape, so both studios read
  the same threads:

    * a reply is a new comment with `parentCommentId` and `threadId` set to
      the thread's first comment, and no `state` (`postComment`);
    * an edit sets `message`, `mentions` and `editedAt` (`editComment`);
    * a delete removes the comment; the first comment takes its thread's
      replies with it, read here, never named by the page (`deleteComment`).
      The trash button only asks (`desk-comment-delete-ask`): the desk's own
      dialog (`delete_dialog/1`, `DocDialog.frame/1`, as Delete document)
      says what goes, and only its red button sends `desk-comment-delete`;
      Cancel, Close, Escape and the backdrop send `desk-comment-delete-cancel`;
    * a reaction toggles one `{_key, shortName, userId, addedAt}` in
      `reactions`: one per emoji per person (`toggleReaction`).

  WHO MAY. `Caps` gates each event first (the seat and the schema's
  `readerWrites`), and the handler asks again under the row lock: only the
  author edits or deletes. The author is the comment's `authorEmail`, the
  signed-in person's email; a session with no email owns no comment. A read
  seat deletes nothing, as the mutate API refuses it (`ReaderWrites`).

  The comment must be one the open inspector shows (`FieldComments`), so a
  comment of another document, project or workspace, or one the viewer may
  not read, is refused before any read. Writes broadcast, and other viewers
  read the threads again (`FieldComments.refresh/1`).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias Barkpark.Content.{CommentState, DraftId}
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.CommentsPanel
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.Desk.FieldComments
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.StudioLive.Shared

  @events ~w(desk-comment-reply desk-comment-edit desk-comment-delete desk-comment-react
             desk-comment-delete-ask desk-comment-delete-cancel)
  # Sanity's six (COMMENT_REACTION_OPTIONS), in its order, as TanStack's REACTIONS.
  @reactions [
    {":+1:", "👍"},
    {":-1:", "👎"},
    {":heart:", "❤️"},
    {":rocket:", "🚀"},
    {":heavy_plus_sign:", "➕"},
    {":eyes:", "👀"}
  ]
  @short_names Enum.map(@reactions, &elem(&1, 0))
  @replies_page 1000

  @doc "The events this module handles."
  def events, do: @events

  @doc "The reactions, in Sanity's order: short name, emoji and title."
  def reactions do
    titles = %{
      ":+1:" => gettext("Thumbs up"),
      ":-1:" => gettext("Thumbs down"),
      ":heart:" => gettext("Heart"),
      ":rocket:" => gettext("Rocket"),
      ":heavy_plus_sign:" => gettext("Heavy plus sign"),
      ":eyes:" => gettext("Eyes")
    }

    for {short, emoji} <- @reactions, do: %{short: short, emoji: emoji, title: titles[short]}
  end

  @doc """
  `reactions` with `user`'s `short` added, or taken back when they gave it:
  TanStack's `toggleReaction`. A short name outside the six changes nothing.
  """
  def toggle(reactions, short, user, now \\ now())

  def toggle(reactions, short, user, now) when short in @short_names do
    reactions = for %{} = r <- List.wrap(reactions), do: r
    mine? = &(&1["shortName"] == short and &1["userId"] == user)

    if Enum.any?(reactions, mine?) do
      Enum.reject(reactions, mine?)
    else
      key = String.replace("#{short}-#{now}", ~r/[^\w-]/u, "")
      reactions ++ [%{"_key" => key, "shortName" => short, "userId" => user, "addedAt" => now}]
    end
  end

  def toggle(reactions, _short, _user, _now), do: reactions

  @doc "Reactions grouped as Sanity shows them: in its order, each with who gave it."
  def groups(reactions) do
    reactions = for %{"shortName" => short} = r <- List.wrap(reactions), do: {short, r["userId"]}

    for r <- reactions(),
        users = for({short, user} <- reactions, short == r.short, do: user),
        users != [],
        do: Map.put(r, :users, users)
  end

  @doc "The signed-in person's email: the author a write stamps and the owner it checks."
  def email(%{current_user: %{email: email}}) when is_binary(email) and email != "", do: email
  def email(_assigns), do: nil

  @doc """
  What the seat may do with one comment, for drawing: `edit?`, `delete?` and
  `react?`. The server asks again when it is pressed.
  """
  def flags(comment, access, me) do
    own? = is_binary(me) and comment.author == me

    %{
      edit?: own? and allowed?(access, {:edit, comment.id}),
      delete?: own? and allowed?(access, {:delete, comment.id}),
      react?: react?(access, comment, own?)
    }
  end

  defp react?({:reader, policy, _, _} = access, comment, own?),
    do:
      "reactions" in (policy["patchFields"] || []) or
        (own? and allowed?(access, {:react, comment.id}))

  defp react?(access, comment, _own?), do: allowed?(access, {:react, comment.id})

  defp allowed?(access, action), do: BarkparkWeb.Studio.Caps.desk_comment_allowed?(access, action)

  # ── Delete question ──────────────────────────────────────────────────────

  @doc """
  The comment the delete question is open for, while the inspector still
  shows it and the seat may delete it: `%{comment, thread?}`, or nil.
  """
  def pending_delete(assigns) do
    with id when is_binary(id) <- assigns[:desk_comment_delete],
         %{delete?: true} = comment <- shown(assigns, id) do
      %{comment: comment, thread?: Map.has_key?(comment, :replies)}
    else
      _ -> nil
    end
  end

  attr :id, :string, required: true
  attr :parent, :map, required: true, doc: "the desk's assigns"

  @doc """
  The delete question, in the desk's own dialog (`DocDialog.frame/1`, as
  Delete document): a thread's first comment says its replies go with it.
  The focus starts on Cancel. Nothing is drawn while no question is open.
  """
  def delete_dialog(assigns) do
    assigns = assign(assigns, pending: pending_delete(assigns.parent))

    ~H"""
    <.ask :if={@pending} id={@id} pending={@pending} parent={@parent} />
    """
  end

  attr :id, :string, required: true
  attr :pending, :map, required: true
  attr :parent, :map, required: true

  defp ask(assigns) do
    assigns =
      assign(assigns,
        title:
          if(assigns.pending.thread?,
            do: gettext("Delete this thread and its replies?"),
            else: gettext("Delete this comment?")
          ),
        comment: assigns.pending.comment,
        identity: CommentsPanel.identity(assigns.parent),
        scope: CommentsPanel.scope_marker(assigns.parent)
      )

    ~H"""
    <DocDialog.frame id={@id} name="comment-delete" title={@title} close="desk-comment-delete-cancel">
      <div class="dk-dialog-preview" data-comment={@comment.id}>
        <span class="t">{@comment.message || gettext("Comment unavailable")}</span>
      </div>
      <:actions>
        <button type="button" class="dk-dialog-btn btn" phx-click="desk-comment-delete-cancel" data-modal-focus>
          {gettext("Cancel")}
        </button>
        <button
          type="button"
          class="dk-dialog-btn btn danger"
          phx-click="desk-comment-delete"
          phx-value-id={@comment.id}
          phx-value-_bp_doc={@identity}
          phx-value-scope={@scope}
          data-desk-confirm="comment-delete"
        >
          {gettext("Delete")}
        </button>
      </:actions>
    </DocDialog.frame>
    """
  end

  # ── Events ─────────────────────────────────────────────────────────────────

  @doc """
  `desk-comment-reply`, `-edit`, `-delete`, `-delete-ask` and `-react`, for
  the open document only; `desk-comment-delete-cancel` closes the question.
  """
  def handle_event("desk-comment-delete-cancel", _params, socket),
    do: {:noreply, assign(socket, :desk_comment_delete, nil)}

  def handle_event(event, params, socket) when event in @events,
    do: PostIdentity.pressed(params, socket, &run(event, &1, &2))

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp run(event, %{"scope" => scope} = params, socket) when is_binary(scope) do
    with ^scope <- CommentsPanel.scope_marker(socket.assigns),
         {_, _, _} = target <- socket.assigns[:editing],
         {:noreply, _} = done <- write(event, params, target, socket) do
      done
    else
      _ -> {:noreply, socket}
    end
  end

  defp run(_event, _params, socket), do: {:noreply, socket}

  defp write("desk-comment-reply", %{"parent" => parent, "message" => message}, target, socket)
       when is_binary(parent) and is_binary(message) do
    {dataset, type, id} = target
    text = String.trim(message)

    with true <- text != "",
         %{field: field, replies: _} <- shown(socket.assigns, parent) do
      reply_id = "comment-" <> Ecto.UUID.generate()
      document_id = DraftId.published_id(id)

      doc =
        FieldComments.new_comment(reply_id, document_id, type, field, text, socket, parent)

      batch = [
        %{"create" => doc},
        %{"publish" => %{"id" => reply_id, "type" => FieldComments.type_name()}}
      ]

      case Content.apply_mutations(batch, dataset, Shared.hook_opts(socket)) do
        {:ok, _} -> {:noreply, FieldComments.refresh(socket, parent)}
        _ -> {:noreply, CommentsPanel.warning(socket, gettext("Failed to send."))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  defp write("desk-comment-edit", %{"comment" => id, "message" => message}, target, socket)
       when is_binary(id) and is_binary(message) do
    text = String.trim(message)
    me = email(socket.assigns)

    with true <- text != "",
         %{} <- shown(socket.assigns, id) do
      update(socket, id, target, fn content, _live ->
        if own?(content, me) do
          {:ok,
           %{
             "message" => text,
             "mentions" => FieldComments.mentions(text),
             "editedAt" => now()
           }}
        else
          :error
        end
      end)
    else
      _ -> {:noreply, socket}
    end
  end

  defp write("desk-comment-react", %{"id" => id, "reaction" => short}, target, socket)
       when is_binary(id) and short in @short_names do
    me = email(socket.assigns)

    case shown(socket.assigns, id) do
      %{} ->
        update(socket, id, target, fn content, _live ->
          {:ok, %{"reactions" => toggle(content["reactions"], short, me)}}
        end)

      nil ->
        {:noreply, socket}
    end
  end

  defp write("desk-comment-delete-ask", %{"id" => id}, _target, socket) when is_binary(id) do
    case shown(socket.assigns, id) do
      %{delete?: true} -> {:noreply, assign(socket, :desk_comment_delete, id)}
      _ -> {:noreply, socket}
    end
  end

  defp write("desk-comment-delete", %{"id" => id}, target, socket) when is_binary(id) do
    socket = assign(socket, :desk_comment_delete, nil)

    with %{} <- shown(socket.assigns, id),
         :ok <- delete(id, target, socket) do
      {:noreply, FieldComments.refresh(socket)}
    else
      nil -> {:noreply, socket}
      _ -> {:noreply, CommentsPanel.warning(socket, gettext("Could not delete the comment"))}
    end
  end

  defp write(_event, _params, _target, socket), do: {:noreply, socket}

  defp update(socket, id, target, change) do
    case CommentState.update(id, target, Shared.hook_opts(socket), change) do
      {:ok, _} -> {:noreply, FieldComments.refresh(socket)}
      _ -> {:noreply, CommentsPanel.warning(socket, gettext("Could not update the comment"))}
    end
  end

  # Only the author, by the stored row: never what the page sent or drew.
  defp own?(content, me), do: is_binary(me) and content["authorEmail"] === me

  # The row is read draft-first, as a patch reads it, and the delete is fenced
  # on that revision, so a comment changed after this check is not deleted.
  defp delete(id, {dataset, type, document_id}, socket) do
    opts = Shared.hook_opts(socket)
    comment_type = FieldComments.type_name()
    document_id = DraftId.published_id(document_id)
    me = email(socket.assigns)

    with false <- DraftId.draft?(id),
         {:ok, %{content: content, rev: rev}} <- current(id, comment_type, dataset, opts),
         %{"documentType" => ^type, "documentId" => ^document_id} <- content,
         true <- own?(content, me),
         true <- is_binary(rev) and rev != "",
         {:ok, replies} <- replies(content, id, dataset, socket) do
      deletes =
        [%{"id" => id, "type" => comment_type, "force" => true, "ifRevisionID" => rev}] ++
          for(reply <- replies, do: %{"id" => reply, "type" => comment_type, "force" => true})

      case Content.apply_mutations(Enum.map(deletes, &%{"delete" => &1}), dataset, opts) do
        {:ok, _} -> :ok
        _ -> :error
      end
    else
      _ -> :error
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] -> :error
  end

  defp current(id, type, dataset, opts) do
    case Content.get_document(DraftId.draft_id(id), type, dataset, opts) do
      {:error, :not_found} -> Content.get_document(id, type, dataset, opts)
      result -> result
    end
  end

  # A reply takes nothing with it. A thread's first comment takes every reply
  # on it, read in the open scope, the viewer's clamp aside: a reply the
  # viewer cannot read is still the thread's.
  defp replies(%{"parentCommentId" => parent}, _id, _dataset, _socket)
       when parent not in [nil, ""],
       do: {:ok, []}

  defp replies(content, id, dataset, socket) do
    filters = %{
      "parentCommentId" => id,
      "documentId" => content["documentId"],
      "documentType" => content["documentType"]
    }

    opts =
      ScopeHelpers.scope_opts(socket) ++
        [perspective: :drafts, filter_map: filters, page_size: @replies_page, max_pages: 20]

    case Content.collect_all_documents(FieldComments.type_name(), dataset, opts) do
      {rows, nil} -> {:ok, rows |> Enum.map(&DraftId.published_id(&1.doc_id)) |> Enum.uniq()}
      _ -> :error
    end
  end

  # A comment the open inspector shows: a thread's first comment or a reply.
  defp shown(assigns, id) do
    case FieldComments.current(assigns) do
      %{threads: threads} ->
        Enum.find_value(threads, fn thread ->
          if thread.id == id, do: thread, else: Enum.find(thread.replies, &(&1.id == id))
        end)

      _ ->
        nil
    end
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
end
