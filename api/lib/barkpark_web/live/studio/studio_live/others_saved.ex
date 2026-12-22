defmodule BarkparkWeb.Studio.StudioLive.OthersSaved do
  @moduledoc """
  The line at the bottom of the editing pane that says that somebody else has
  saved the open document, in the desk and in the classic view.

  Another's save over a form with nothing unsaved is taken in, and the form says
  nothing (task-3bb95fc2c7113518). But a page where somebody else has saved is
  read against what it showed before, and a box in use may not have taken the
  change. So the person is told before they write on, and opens the page anew.

  - **It comes** after a save by another person, an agent or the API, once
    something can be lost: a field is not saved here, held or refused (`data-must`),
    or, as `bp-others-saved.js` sees it, a box is in use. Where that script does
    not run the line is shown. The news of a save carries who made it
    (`ListenActor`): this person's own save in another tab is not another's, and
    neither is a write nobody made, a field the server works out from the others.
  - **It goes** with its cross, and is back at the next save when five minutes
    have passed, or at once when a field is held or refused after that. The
    conflict box (`doc_conflict_banner/1`) says more: while it is up, and for five
    minutes after it, the line is not shown.
  - **Reload** opens the same address anew, in a new page process: every box is
    drawn from the store. It asks once first when something here is not saved.
  - "Copy my text" puts the text of the fields on the page in the clipboard, also
    what is not saved yet.

  The line stands below the form, always in view, so nothing in the form moves
  when it comes, and it never takes the focus.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [attach_hook: 4, push_navigate: 2]

  alias Barkpark.Content.{DraftId, ListenActor}
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.ReadonlyFields
  alias BarkparkWeb.Studio.StudioLive.{PostIdentity, RefusedSave}
  alias Phoenix.LiveView.JS

  # After the conflict box; after the cross it is the page's (`QUIET_MS`).
  @quiet_ms 5 * 60_000
  # A second press of a double click is no answer to a question it has not seen.
  @answer_ms 700

  @doc """
  From the page's `mount/3`: a person who has been shown the conflict box has
  been told, whoever raised it and whatever takes it away.
  """
  def watch(socket), do: attach_hook(socket, :others_saved, :after_render, &told/1)

  defp told(%{assigns: %{doc_conflict: true}} = socket),
    do: assign(socket, editor_others_saved: %{doc: PostIdentity.of(socket), told: now()})

  defp told(socket), do: socket

  @doc "The page took in the news `msg` of a save of the open document."
  def heard(socket, msg) do
    open = PostIdentity.of(socket)

    note =
      case socket.assigns[:editor_others_saved] do
        %{doc: ^open} = note -> note
        _ -> %{doc: open}
      end

    if put_away?(socket.assigns) or quiet?(note) or not another?(msg[:actor], socket),
      do: socket,
      else:
        assign(socket, editor_others_saved: note |> Map.delete(:told) |> Map.put(:news, now()))
  end

  defp quiet?(%{told: at}), do: now() - at < @quiet_ms
  defp quiet?(_note), do: false

  # The desk keeps the last document it edited, and hears of it, after its pane
  # is closed.
  defp put_away?(assigns), do: is_binary(assigns[:desk_base]) and is_nil(assigns[:editing])

  @doc "The editor holds what the address names; `was` is the document it held."
  def opened(socket, was) do
    if PostIdentity.of(socket) == was, do: socket, else: assign(socket, editor_others_saved: nil)
  end

  defp another?(%{actor_kind: kind, actor_id: id}, socket) do
    mine = socket |> ScopeHelpers.scope_opts() |> ListenActor.stamp()
    is_nil(id) or not match?(%{actor_kind: ^kind, actor_id: ^id}, mine)
  end

  defp another?(_nobody, _socket), do: false

  @doc """
  The line's own presses: Reload, its answer (`sure`) and the cross while it
  asks (`stay`). The words waiting in the field left for the button are posted
  before the press, so what is not saved then is refused, held or not landed.
  """
  def reload(%{"stay" => _}, socket), do: ask(socket, nil)

  def reload(params, socket) do
    asked = (socket.assigns[:editor_others_saved] || %{})[:asked]
    sure? = params["sure"] != nil and is_integer(asked) and now() - asked >= @answer_ms

    if sure? or unsaved(socket.assigns) == [],
      do: push_navigate(socket, to: address(socket.assigns)),
      else: ask(socket, asked || now())
  end

  defp ask(socket, at) do
    note = socket.assigns[:editor_others_saved] || %{doc: PostIdentity.of(socket), news: now()}
    assign(socket, editor_others_saved: Map.put(note, :asked, at))
  end

  defp address(assigns) do
    %URI{path: path, query: query} =
      URI.parse(assigns[:desk_uri] || assigns[:studio_leave_uri] || assigns[:current_path])

    if query, do: path <> "?" <> query, else: path
  end

  # What of this page's is not stored: held under a conflict or a refusal, or on
  # its way. A block's window has a copy of its own.
  defp unsaved(assigns) do
    named =
      Enum.concat([
        assigns[:editor_unsaved_keys] || [],
        RefusedSave.keys(assigns),
        Map.keys(assigns[:editor_rt_held] || %{}),
        if(assigns[:object_dialog], do: ["window"], else: [])
      ])

    if named == [] and assigns[:editor_dirty] == true, do: ["unsaved"], else: Enum.uniq(named)
  end

  defp now, do: System.monotonic_time(:millisecond)

  attr :doc, :map, required: true
  attr :parent_assigns, :map, required: true

  @doc "The line, last in the editor's panel. Drawn empty while there is nothing to say."
  def line(assigns) do
    parent = assigns.parent_assigns
    note = parent[:editor_others_saved] || %{}

    say? =
      is_map_key(note, :news) and parent[:doc_conflict] != true and
        not ReadonlyFields.readonly?(parent)

    unsaved = if say?, do: unsaved(parent), else: []

    assigns =
      assign(assigns,
        id: "others-saved-" <> DraftId.published_id(assigns.doc.doc_id),
        say?: say?,
        news: say? && note.news,
        must: unsaved != [] && Enum.join(unsaved, " "),
        asks?: say? and unsaved != [] and note[:asked] != nil
      )

    ~H"""
    <style>
      .bp-others-saved { position: relative; flex: none; font-size: 13px; line-height: 19px; color: var(--fg); }
      .bp-others-saved.is-on:not([data-shown="off"]) { padding: 6px 20px; border-top: 1px solid var(--border); }
      .dk .bp-others-saved.is-on:not([data-shown="off"]) { padding-inline: 16px; }
      .bp-others-saved-row { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 12px; }
      .bp-others-saved[data-shown="off"] .bp-others-saved-row { display: none; }
      .bp-others-saved-words { flex: 1 1 260px; display: flex; gap: 8px; margin: 0; }
      .bp-others-saved-words svg { flex: none; margin-top: 2px; color: var(--fg-muted); }
      .bp-others-saved-copied { margin: 0; color: var(--fg-muted); }
      .bp-others-saved-buttons { display: flex; align-items: center; gap: 4px; margin-left: auto; }
      .bp-others-saved .btn { color: var(--fg); }
      @media (pointer: coarse) { .bp-others-saved .btn { min-height: 44px; min-width: 44px; } }
    </style>
    <div
      id={@id}
      class={["bp-others-saved", @say? && "is-on"]}
      data-others-saved
      data-news={@news}
      data-must={@must}
      data-copied={gettext("Copied what is shown here.")}
      data-empty={gettext("There is no text here to copy.")}
      data-refused={gettext("The browser did not let Studio copy. Select the text and copy it yourself.")}
    >
      <%!-- In the page all the time, or a screen reader does not read what is put in it. --%>
      <p id={@id <> "-said"} class="sr-only" role="status" phx-update="ignore" data-others-saved-said></p>
      <div :if={@say?} class="bp-others-saved-row">
        <p class="bp-others-saved-words">
          <BarkparkWeb.Icons.icon name="users" size={15} />
          <span data-others-saved-words>{if @asks?, do: question(), else: sentence()}</span>
        </p>
        <p id={@id <> "-copied"} class="bp-others-saved-copied" role="status" phx-update="ignore" data-others-saved-copied></p>
        <div class="bp-others-saved-buttons">
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            title={gettext("Copies the text of the fields shown here, also what is not saved yet. Fields on other tabs are not in it.")}
            data-others-saved-copy
          >{gettext("Copy my text")}</button>
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            phx-click={JS.push("others-saved-reload", value: if(@asks?, do: %{sure: true}, else: %{}))}
            data-others-saved-reload
          >{if @asks?, do: gettext("Reload anyway"), else: gettext("Reload")}</button>
          <button
            type="button"
            class="btn btn-ghost btn-sm btn-icon"
            aria-label={gettext("Close")}
            title={gettext("Close")}
            phx-click={@asks? && JS.push("others-saved-reload", value: %{stay: true})}
            data-others-saved-close
          ><BarkparkWeb.Icons.icon name="x" size={14} /></button>
        </div>
      </div>
    </div>
    """
  end

  defp sentence,
    do:
      gettext(
        "Someone else has saved this document. Copy your text, then reload before you write on."
      )

  defp question,
    do:
      gettext(
        "Some of what you wrote here is not saved, and is gone when you reload. Copy your text first."
      )
end
