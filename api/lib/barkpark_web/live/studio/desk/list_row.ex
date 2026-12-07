defmodule BarkparkWeb.Studio.Desk.ListRow do
  @moduledoc """
  One row of a desk pane's list (`PaneComponent`): a document or a node, a
  plain divider, or a titled divider ("Settings").

  The pane draws its rows with `:for` and a `:key` (the row's id), so
  LiveView tracks each row by key, not by its place in the loop. A long
  list's window (`RowWindow`) that moves 40 rows sends the 40 rows new to it,
  not every row drawn again; a live insert at the top sends the new row.

  Every value a row draws is worked out per row before it gets here (`row`),
  so a row is sent again only when one of its own values changed: a held
  title's keystroke sends the open row alone (task-dfd5b9df60547682).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.PreviewDay
  alias BarkparkWeb.Studio.Desk.BulkBar

  attr :entry, :any,
    required: true,
    doc: "the list entry: a map, `:divider` or `{:divider, title}`"

  attr :pos, :integer, default: nil, doc: "its place among the rows, 1-based (none for a divider)"

  attr :row, :any,
    required: true,
    doc: "what the row draws, worked out by the pane (`false` for a divider)"

  attr :target, :any, required: true, doc: "the list's pane"

  @doc "A list row."
  def row(%{entry: :divider} = assigns), do: ~H|<div class="pane-divider"></div>|

  # A titled divider, as the TanStack root's "Settings": no row, so no Tab or
  # arrow stop.
  def row(%{entry: {:divider, _title}} = assigns),
    do: ~H|<div class="desk-divider">{elem(@entry, 1)}</div>|

  def row(assigns) do
    ~H"""
    <div
      id={@row.id}
      class={["dk-row", @row.lit && "dk-lit", @row.tick && "bulk-row"]}
      data-lit={@row.lit}
      data-picked={@row.tick && @row.picked}
      role={@row.list? && "listitem"}
      aria-posinset={@row.list? && @pos}
      aria-setsize={@row.setsize}
    >
      <div :if={is_nil(@entry.next) and is_nil(@entry[:href])} class="pane-item">
        <span class="pane-item-label">{@entry.title}</span>
      </div>
      <%!-- A plugin's page: the browser follows it, as the old Studio's
           plugin row. No `data-desk-row`, so the desk's script draws no
           pane for it. --%>
      <a :if={@entry[:href]} href={@entry.href} class="pane-item" data-desk-plugin-link>
        <span class="pane-item-label">
          <span class="dk-row-title">{@row.title}</span>
        </span>
        <span class="pane-item-chevron" aria-hidden="true">
          <BarkparkWeb.Studio.Desk.Glyph.glyph name="chevron-right" />
        </span>
      </a>
      <BulkBar.tick
        :if={@row.tick}
        id={@entry.next.id}
        title={@entry.title}
        checked={@row.picked}
        active={@row.active}
        target={@target}
        dom_id={@row.id && @row.id <> "-tick"}
      />
      <%!-- The link and the tick have ids of their row's: without one,
           LiveView keys a node by its place in its parent, and a window's
           move handed row 400's link to row 440. --%>
      <.link
        :if={@entry.next}
        id={@row.id && @row.id <> "-open"}
        patch={@row.patch}
        class={["pane-item", @row.selected && "selected"]}
        aria-current={@row.selected && "true"}
        data-selected={@row.selected}
        data-desk-row
        data-desk-title={@entry[:header]}
        data-desk-opens={@entry.next.kind}
        data-desk-type={@row.framed_type}
        data-testid={@row.list? && @entry.next.kind == :doc && "pane-item"}
      >
        <%!-- The title is an element of its own, as the TanStack row's `.t`:
             a spec finds a row by its title alone. A document row's tile and
             status marks, as the TanStack preview's media and its ring
             (draft) and dot (published). --%>
        <span :if={@entry[:icon]} class="dk-media" aria-hidden="true">
          <img :if={@entry[:media]} src={@entry.media} alt="" loading="lazy" />
          <BarkparkWeb.Icons.desk_icon :if={!@entry[:media]} name={@entry.icon} size={21} />
        </span>
        <span class="pane-item-label">
          <span class="dk-row-title">{@row.title}</span>
          <%!-- A date-time in it is a marker: `PreviewDay` prints the day in
               the workspace's zone and format (06.09.2026). --%>
          <span :if={@entry[:sub]} class="dk-row-sub"><PreviewDay.text text={@entry.sub} /></span>
        </span>
        <%!-- The marks are named, not worded: the row's text is its title
             (and subtitle) alone, as the TanStack row's, which a spec reads to
             tell one row from the next. --%>
        <span :if={@entry[:draft] || @entry[:published]} class="dk-status">
          <span
            :if={@entry[:draft]}
            class="dk-ring dk-draft"
            role="img"
            aria-label={gettext("Draft")}
            title={gettext("Draft")}
          ></span>
          <span
            :if={@entry[:published]}
            class="dk-dot"
            role="img"
            aria-label={gettext("Published")}
            title={gettext("Published")}
          ></span>
        </span>
        <%!-- A singleton on the root opens its document as a pane, so it has
             the chevron too, as the TanStack root's. --%>
        <span :if={@row.chevron} class="pane-item-chevron" aria-hidden="true">
          <BarkparkWeb.Studio.Desk.Glyph.glyph name="chevron-right" />
        </span>
      </.link>
    </div>
    """
  end
end
