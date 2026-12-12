defmodule BarkparkWeb.Studio.SheetGrid.TabDelete do
  @moduledoc """
  The sheet tab bar's Delete, in two clicks: the first only asks, the second
  deletes. No page loads phoenix_html.js, so the confirm attribute on the button
  never asked and the tab went on one click.

  `tab-delete-ask` names the active tab and sets `tab_delete_ask`; the tab bar
  then draws the question with "Yes, delete" and Cancel in place of the
  button. `tab-delete` acts only for the tab the ask named, and only while it
  is still the active tab (a tab switch, or a peer's structural change that
  moves `@tab`, drops the confirm). Cancel and Escape drop the ask. The ask
  re-reads write authority the way `send_ops` does, and the delete goes
  through `send_ops`, so both clicks answer to the same permission.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Studio.StudioLive.Shared

  @doc "One of `tab-delete-ask`, `tab-delete-cancel`, `tab-delete`."
  def event("tab-delete-ask", %{"tab" => idx}, socket, _send_ops) do
    tab = to_int(idx)

    if tab == socket.assigns.tab and write_capable?(socket),
      do: assign(socket, tab_delete_ask: tab),
      else: assign(socket, tab_delete_ask: nil)
  end

  def event("tab-delete-cancel", _params, socket, _send_ops),
    do: assign(socket, tab_delete_ask: nil)

  def event("tab-delete", %{"tab" => idx}, socket, send_ops) do
    tab = to_int(idx)
    ask = socket.assigns[:tab_delete_ask]
    socket = assign(socket, tab_delete_ask: nil)

    if is_integer(ask) and ask == tab and tab == socket.assigns.tab,
      do: send_ops.(socket, [%{"op" => "delete_tab", "tab" => tab}]),
      else: socket
  end

  def event(_event, _params, socket, _send_ops), do: socket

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
  attr :ask, :any, required: true
  attr :myself, :any, required: true

  @doc "The tab bar's Delete button, or its confirm while the ask is pending."
  def control(assigns) do
    ~H"""
    <button
      :if={@ask != @tab}
      type="button"
      class="sheet-tab-action"
      phx-click="tab-delete-ask"
      phx-value-tab={@tab}
      phx-target={@myself}
      aria-label={gettext("Delete the active tab")}
      title={gettext("Delete the active tab")}
      data-test-id="sheet-tab-delete"
    >&times;</button>
    <span
      :if={@ask == @tab}
      role="group"
      aria-label={gettext("Delete the active tab")}
      data-test-id="sheet-tab-delete-confirm"
      phx-window-keydown="tab-delete-cancel"
      phx-key="Escape"
      phx-target={@myself}
      style="display: inline-flex; flex-wrap: wrap; align-items: center; gap: 6px; font-size: 12px;"
    >
      <span>{gettext("Delete this tab? Its cells are removed.")}</span>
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
    </span>
    """
  end
end
