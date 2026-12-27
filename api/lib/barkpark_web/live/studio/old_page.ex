defmodule BarkparkWeb.Studio.OldPage do
  @moduledoc """
  A Studio page that was open while the server was updated (task-80969198796a51dd).

  It keeps the editors the former version drew, and `phx-update="ignore"` keeps
  them through every reconnect. One that did not show all of a text posted it
  without what it did not show, and the save took that out of the store. The
  same page has the former version's scripts, so nothing it sends can be trusted
  to mean what it means today.

  ## Which page is old

  The page a server renders carries `@version` in its signed LiveView session
  (`session/1`, `live_session :scoped_studio` in the router). The page sends the
  session back on its first connect and on every reconnect, unchanged for as
  long as it lives, whatever is drawn in it later. None, or another number, is
  a page of another version. A restart or a deploy with the same number is
  noticed by nobody.

  Two versions that serve pages side by side are not covered: a page loaded from
  one and connected to the other is stopped, also when it is new. A deploy boots
  the new server beside the old one but moves all traffic over at once.

  ## What an old page can do

  Nothing that is stored. Every event of the page is stopped first
  (`on_mount/4`), every event of a LiveComponent in it by the same rule
  (`attach_component/1`), and every message to it (`watch/1`): no debounced
  save, no other editor's change, no pick a component sent.

  ## What the person sees

  The page as it was, with a message above it (`notice/1`) that takes its own
  room, so all of the page can still be read, selected and copied. It is never
  loaded again until the person presses Reload: whether they have written
  something that is not stored cannot be known for sure from here.

  An item's dialog holds fields and covers the page, so it draws the message
  too. The desk's other dialogs hold nothing written, and Escape closes them.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  # RAISE THIS when a page of the version before must not write: an editor is
  # drawn otherwise from the same value, or a post of the page means another
  # thing. Every page open during that update is then stopped as above.
  # (`old_page_test.exs` is red when what the text editors draw has changed.)
  @version 1

  @key "studio_page"
  # Of the page's process: the message is drawn deep in a form, too.
  @flag {__MODULE__, :old}

  @doc "The page's number, for the `live_session` that renders Studio."
  def session(_conn), do: %{@key => version()}

  @doc "Whether the page a socket belongs to is of another version."
  def old?(session), do: session[@key] != version()

  # The setting is for tests alone: it updates the server under an open page.
  defp version, do: Application.get_env(:barkpark, __MODULE__, @version)

  @doc "First in the `live_session`: an old page's events reach nothing after this."
  def on_mount(:gate, _params, session, socket) do
    views = [BarkparkWeb.Studio.DeskLive, BarkparkWeb.Studio.StudioLive]

    if connected?(socket) and socket.view in views and old?(session) do
      Process.put(@flag, :arriving)

      {:cont,
       socket
       |> attach_hook(:old_page, :handle_event, &stop/3)
       |> attach_hook(:old_page_params, :handle_params, &params/3)}
    else
      {:cont, socket}
    end
  end

  @doc "Whether this process is an old page's."
  def here?, do: Process.get(@flag) != nil

  @doc """
  From the views' own `mount/3`, after the hooks that end a session (they must
  still hear of it): no other message reaches an old page.
  """
  def watch(socket) do
    if here?(),
      do: attach_hook(socket, :old_page_info, :handle_info, fn _msg, s -> {:halt, s} end),
      else: socket
  end

  @doc """
  The same stop for a LiveComponent's events, which pass none of the page's
  hooks (`ComponentReadMemo.attach/1`, which each of them calls as it mounts).
  """
  def attach_component(socket),
    do: if(here?(), do: attach_hook(socket, :old_page, :handle_event, &stop/3), else: socket)

  defp stop(_event, _params, socket), do: {:halt, socket}

  # The first call loads the document, so the page is drawn as it was. A later
  # one (another document pressed, Back) is not followed: what was written
  # would be gone. The address has moved, and Reload opens it.
  defp params(_params, _uri, socket) do
    case Process.put(@flag, :drawn) do
      :arriving -> {:cont, socket}
      :drawn -> {:halt, socket}
    end
  end

  # With no id the redraw takes the box after the message for it, and the field
  # the person is writing in loses its focus and its words.
  attr :id, :string, required: true

  @doc "The message, on an old page: above it (the Studio layout) and in an item's dialog."
  def notice(assigns) do
    ~H"""
    <div :if={here?()} id={@id} class="bp-update-bar" role="alert" data-old-page>
      <div class="bp-update-bar-main" style="padding-block:8px">
        <span class="bp-update-msg">
          <strong>{gettext("Studio has been updated.")}</strong>
          {gettext("What you write here is no longer saved. Copy anything you wrote just now, then reload.")}
        </span>
        <a class="btn btn-primary btn-sm" href="">{gettext("Reload")}</a>
      </div>
    </div>
    """
  end
end
