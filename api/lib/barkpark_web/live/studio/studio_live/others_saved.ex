defmodule BarkparkWeb.Studio.StudioLive.OthersSaved do
  @moduledoc """
  The line at the bottom of the editing pane that says that somebody else has
  saved the open document since it was opened, in the desk and in the classic
  view.

  Another's save over a form with nothing unsaved is taken in, and the form says
  nothing (task-3bb95fc2c7113518): both changes stand. But the person should know
  it before they write on. The line stands below the form, always in view, so
  nothing in the form moves when it comes, and it never takes the focus.

  - **It comes** at the first save by another person, an agent or the API. The
    news of a save carries who made it (`ListenActor`). This person's own save in
    another tab is not another's, and neither is a write nobody made: a field the
    server works out from the others, after this person's own save.
  - **It goes** with OK, or when the document is opened again. OK is the page's
    own (`JS`): the line is in the page all the time, so what OK hid stays hidden,
    however many times the other saves.
  - Where the conflict box is up (`doc_conflict_banner/1`) it says more, and the
    line is neither shown then nor afterwards.

  "Copy my text" (`bp-others-saved.js`) puts the text of the fields on the page in
  the clipboard, also what is not saved yet.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [attach_hook: 4]

  alias Barkpark.Content.{DraftId, ListenActor}
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.ReadonlyFields
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias Phoenix.LiveView.JS

  @doc """
  From the page's `mount/3`: a person who has been shown the conflict box has
  been told, whoever raised it and whatever takes it away.
  """
  def watch(socket), do: attach_hook(socket, :others_saved, :after_render, &told/1)

  defp told(%{assigns: %{doc_conflict: true}} = socket) do
    said = {PostIdentity.of(socket), :said}

    if socket.assigns[:editor_others_saved] == said,
      do: socket,
      else: assign(socket, editor_others_saved: said)
  end

  defp told(socket), do: socket

  @doc "The page took in the news `msg` of a save of the open document."
  def heard(socket, msg) do
    open = PostIdentity.of(socket)

    if put_away?(socket.assigns) or match?({^open, _}, socket.assigns[:editor_others_saved]) or
         not another?(msg[:actor], socket),
       do: socket,
       else: assign(socket, editor_others_saved: {open, :say})
  end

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

  attr :doc, :map, required: true
  attr :parent_assigns, :map, required: true

  @doc "The line, last in the editor's panel. Drawn empty while there is nothing to say."
  def line(assigns) do
    assigns =
      assign(assigns,
        id: "others-saved-" <> DraftId.published_id(assigns.doc.doc_id),
        say?: say?(assigns.parent_assigns)
      )

    ~H"""
    <style>
      .bp-others-saved { flex: none; display: flex; flex-wrap: wrap; align-items: center; column-gap: 12px; font-size: 13px; line-height: 19px; color: var(--fg-muted); }
      .bp-others-saved[hidden] { display: none; }
      .bp-others-saved.is-on { padding: 6px 20px; border-top: 1px solid var(--border); }
      .bp-others-saved p { margin: 0; }
      .bp-others-saved:not(.is-on) [data-others-saved-copied] { display: none; }
      .bp-others-saved-buttons { display: flex; gap: 4px; margin-left: auto; }
      @media (pointer: coarse) { .bp-others-saved .btn { min-height: 44px; } }
    </style>
    <div
      id={@id}
      class={["bp-others-saved", @say? && "is-on"]}
      data-others-saved
      data-copied={gettext("Copied what is shown here.")}
      data-empty={gettext("There is no text here to copy.")}
      data-refused={gettext("The browser did not let Studio copy. Select the text and copy it yourself.")}
    >
      <p role="status">{if @say?, do: gettext("Someone else has saved this document since you opened it.")}</p>
      <p id={@id <> "-copied"} role="status" phx-update="ignore" data-others-saved-copied></p>
      <div :if={@say?} class="bp-others-saved-buttons">
        <button
          type="button"
          class="btn btn-ghost btn-sm"
          title={gettext("Copies the text of the fields shown here, also what is not saved yet. Fields on other tabs are not in it.")}
          data-others-saved-copy
        >{gettext("Copy my text")}</button>
        <button
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click={JS.set_attribute({"hidden", "hidden"}, to: "[id=\"#{@id}\"]")}
          data-others-saved-ok
        >{gettext("OK")}</button>
      </div>
    </div>
    """
  end

  defp say?(assigns) do
    match?({_, :say}, assigns[:editor_others_saved]) and assigns[:doc_conflict] != true and
      not ReadonlyFields.readonly?(assigns)
  end
end
