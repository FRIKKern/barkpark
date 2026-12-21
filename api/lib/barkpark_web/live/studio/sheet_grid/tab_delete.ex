defmodule BarkparkWeb.Studio.SheetGrid.TabDelete do
  @moduledoc """
  The sheet tab bar's Delete, in two clicks: the first only asks, the second
  deletes. No page loads phoenix_html.js, so the confirm attribute on the button
  never asked and the tab went on one click.

  `tab-delete-ask` names the active tab and sets `tab_delete_ask` to the
  tab's index AND its name (tabs carry no id); the tab bar then draws the
  question with "Yes, delete" and Cancel in place of the button. `tab-delete`
  acts only while the active tab is still at that index with that name. A tab
  switch drops the ask, and so does every refetch (`Ops.refetch/3`: a peer's
  structural change, a missed frame, a session restart), so a peer deleting
  the active tab cannot slide another tab under "Yes, delete". Cancel and
  Escape drop the ask. The ask re-reads write authority the way `send_ops`
  does, and the delete goes through `send_ops`, so both clicks answer to the
  same permission.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Components.TouchConfirm
  alias BarkparkWeb.Studio.SheetGrid.GridData
  alias BarkparkWeb.Studio.StudioLive.Shared

  @doc "One of `tab-delete-ask`, `tab-delete-cancel`, `tab-delete`."
  def event("tab-delete-ask", %{"tab" => idx}, socket, _send_ops) do
    tab = to_int(idx)

    if tab == socket.assigns.tab and write_capable?(socket),
      do: assign(socket, tab_delete_ask: key(socket, tab)),
      else: assign(socket, tab_delete_ask: nil)
  end

  def event("tab-delete-cancel", _params, socket, _send_ops),
    do: assign(socket, tab_delete_ask: nil)

  def event("tab-delete", %{"tab" => idx}, socket, send_ops) do
    tab = to_int(idx)
    ask = socket.assigns[:tab_delete_ask]
    socket = assign(socket, tab_delete_ask: nil)

    if is_map(ask) and ask.tab == tab and tab == socket.assigns.tab and
         key(socket, tab) == ask,
       do: send_ops.(socket, [%{"op" => "delete_tab", "tab" => tab}]),
       else: socket
  end

  def event(_event, _params, socket, _send_ops), do: socket

  @doc "Whether the pending ask is for the tab at `tab`."
  def asked?(%{tab: tab}, tab), do: true
  def asked?(_ask, _tab), do: false

  # The tab at `idx` as the ask holds it: its index and its name, or nil when
  # there is no tab there.
  defp key(socket, idx) when is_integer(idx) do
    case Enum.at(GridData.tabs(socket), idx) do
      %{} = tab -> %{tab: idx, name: Map.get(tab, "name")}
      _ -> nil
    end
  end

  defp key(_socket, _idx), do: nil

  # The same two reads `SheetGrid.send_ops/2` makes before it writes: a socket
  # that is not write-capable never asks, and one with a write context reads
  # its authority again now.
  defp write_capable?(%{assigns: %{write_capable: false}}), do: false

  defp write_capable?(%{assigns: %{write_authz: %{} = ctx}}) do
    {write?, _locks?} = Shared.sheet_write_authority(ctx)
    write?
  end

  defp write_capable?(%{assigns: assigns}), do: assigns[:write_capable] == true

  defp to_int(i) when is_integer(i), do: i

  defp to_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {i, ""} -> i
      _ -> nil
    end
  end

  defp to_int(_), do: nil

  attr :tab, :integer, required: true
  attr :myself, :any, required: true

  @doc """
  The tab strip's Delete button. It stays as it is while the ask is pending:
  the strip must not grow or change because of the ask.
  """
  def button(assigns) do
    ~H"""
    <button
      type="button"
      class="sheet-tab-action"
      phx-click="tab-delete-ask"
      phx-value-tab={@tab}
      phx-target={@myself}
      aria-label={gettext("Delete the active tab")}
      title={gettext("Delete the active tab")}
      data-test-id="sheet-tab-delete"
    >&times;</button>
    """
  end

  attr :tab, :integer, required: true
  attr :ask, :any, required: true
  attr :myself, :any, required: true

  @doc """
  The confirm, on its own full-width row BELOW the tab strip, outside the
  strip's sideways scroll: inline in the strip it squeezed into a narrow
  column and pushed the tabs off a 390 px screen. Drawn only while the ask
  for the active tab is pending.
  """
  def confirm(assigns) do
    ~H"""
    <div
      :if={asked?(@ask, @tab)}
      role="group"
      aria-label={gettext("Delete the active tab")}
      class={TouchConfirm.class()}
      data-test-id="sheet-tab-delete-confirm"
      phx-window-keydown="tab-delete-cancel"
      phx-key="Escape"
      phx-target={@myself}
      style="display: flex; flex-wrap: wrap; align-items: center; gap: 8px; width: 100%; box-sizing: border-box; padding: 6px 12px; border-top: 1px solid var(--border); font-size: 12px;"
    >
      <TouchConfirm.style />
      <span style="flex: 1 1 14em; min-width: 0;">
        {gettext("Delete this tab? Its cells are removed.")}
      </span>
      <button
        type="button"
        class="btn btn-sm btn-destructive"
        phx-click="tab-delete"
        phx-value-tab={@tab}
        phx-target={@myself}
        data-test-id="sheet-tab-delete-yes"
      >
        {gettext("Yes, delete")}
      </button>
      <button
        type="button"
        class="btn btn-sm"
        phx-click="tab-delete-cancel"
        phx-target={@myself}
        data-test-id="sheet-tab-delete-cancel"
      >
        {gettext("Cancel")}
      </button>
    </div>
    """
  end
end
