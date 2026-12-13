defmodule BarkparkWeb.Studio.SheetGrid.TabActions do
  @moduledoc """
  The sheet tab strip's actions (move ◀ ▶, add, duplicate, delete, tab color),
  in ONE group beside the tablist, never inside its sideways scroll.

  At 390 px the tabs and actions together were ~500 px wide in one scroller,
  with Delete near the far end: reaching it scrolled the whole strip, and the
  active tab slid out of view. Now the tablist scrolls on its own
  (`.sheet-tab-list` in root.html.heex) and this group stays put. When the
  tabs need more room than is left beside the group, the group wraps onto its
  own row below the tabs, so on a phone the tabs get the full width and the
  actions sit one row down, all reachable without scrolling. On a wide screen
  everything stays on one row, as before.

  The handlers stay in `SheetGrid` (`tab-move`, `tab-add`, `tab-duplicate`,
  `tab-color-open`, `tab-set-color`) and `SheetGrid.TabDelete`.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Plugins.Sheets.CondFormat
  alias BarkparkWeb.Studio.SheetGrid.TabDelete
  alias BarkparkWeb.Studio.TokensGen

  attr :tab, :integer, required: true
  attr :all_tabs, :list, required: true
  attr :tab_color_open, :boolean, required: true
  attr :myself, :any, required: true

  @doc "The action group. Render it only for an editable sheet."
  def bar(assigns) do
    ~H"""
    <div class="sheet-tab-actions" data-test-id="sheet-tab-actions">
      <button
        type="button"
        class="sheet-tab-action"
        phx-click="tab-move"
        phx-value-dir="left"
        phx-target={@myself}
        disabled={@tab == 0}
        aria-label={gettext("Move sheet left")}
        title={gettext("Move sheet left")}
        data-test-id="sheet-tab-move-left"
      >&#9664;</button>
      <button
        type="button"
        class="sheet-tab-action"
        phx-click="tab-move"
        phx-value-dir="right"
        phx-target={@myself}
        disabled={@tab >= length(@all_tabs) - 1}
        aria-label={gettext("Move sheet right")}
        title={gettext("Move sheet right")}
        data-test-id="sheet-tab-move-right"
      >&#9654;</button>
      <button
        type="button"
        class="sheet-tab-action"
        phx-click="tab-add"
        phx-target={@myself}
        aria-label={gettext("Add tab")}
        title={gettext("Add tab")}
        data-test-id="sheet-tab-add"
      >+</button>
      <button
        type="button"
        class="sheet-tab-action"
        phx-click="tab-duplicate"
        phx-target={@myself}
        aria-label={gettext("Duplicate the active tab")}
        title={gettext("Duplicate the active tab")}
        data-test-id="sheet-tab-duplicate"
      >&#10697;</button>
      <TabDelete.button tab={@tab} myself={@myself} />
      <%!-- Tab-color picker (QL-D2): a toggle + a preset swatch strip that
            mirrors the toolbar set-bg pattern, coloring the ACTIVE tab. A
            read-only sheet shows the swatch dot on the tab but never the
            picker (the same gate as rename/move). --%>
      <span class="sheet-tab-color" style="position: relative; display: inline-flex; align-items: center;">
        <button
          type="button"
          class="sheet-tab-action"
          style={active_tab_color_style(@all_tabs, @tab)}
          phx-click="tab-color-open"
          phx-target={@myself}
          aria-haspopup="true"
          aria-expanded={to_string(@tab_color_open)}
          aria-label={gettext("Set this sheet's tab color")}
          title={gettext("Tab color")}
          data-test-id="sheet-tab-color-btn"
        >&#9679;</button>
        <span
          :if={@tab_color_open}
          class="sheet-bg-swatches"
          role="group"
          aria-label={gettext("Tab color")}
          data-test-id="sheet-tab-color-picker"
        >
          <button
            :for={swatch <- TokensGen.sheet_tab_colors()}
            type="button"
            class="sheet-bg-swatch"
            style={"background: #{swatch};"}
            phx-click="tab-set-color"
            phx-value-color={swatch}
            phx-target={@myself}
            title={gettext("Tab color %{color}", color: swatch)}
            data-test-id={"sheet-tab-color-" <> String.trim_leading(swatch, "#")}
          >
          </button>
          <button type="button" class="btn btn-ghost btn-sm" phx-click="tab-set-color" phx-value-color="" phx-target={@myself} title={gettext("Clear tab color")} data-test-id="sheet-tab-color-clear">⌫</button>
        </span>
      </span>
    </div>
    """
  end

  @doc """
  The tab's color IFF it is a well-formed `#rrggbb` — the render-time guard
  that keeps a legacy/junk stored color (synthesis is lenient, so one can
  survive on a pre-gate document) out of an inline `style` attribute. nil
  for an absent, blank, or malformed color (the swatch/picker glyph simply
  doesn't paint). Routes through the ONE `#rrggbb` owner so what stores is
  what renders, `\\z`-anchored (a trailing-newline color is rejected).
  """
  def tab_color(%{"color" => c}) when is_binary(c) do
    if CondFormat.valid_bg?(c), do: c, else: nil
  end

  def tab_color(_tab), do: nil

  # Tints the picker-toggle glyph with the ACTIVE tab's current color, so the
  # `●` button previews what's set. nil (no inline style) when the active tab
  # is uncolored or the color is malformed.
  defp active_tab_color_style(all_tabs, tab) do
    case tab_color(Enum.at(all_tabs, tab) || %{}) do
      nil -> nil
      c -> "color: #{c};"
    end
  end
end
