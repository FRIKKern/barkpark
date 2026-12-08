defmodule BarkparkWeb.Studio.Desk.Style do
  @moduledoc """
  BarkUI surfaces and shared chrome for the Desk panes, search, and menus.
  The pane widths, narrow layout and resize handles are managed by bp-desk.js.
  """

  use Phoenix.Component

  attr :barkui_loaded?, :boolean, default: false

  def sheet(assigns) do
    ~H"""
    <link :if={!@barkui_loaded?} rel="stylesheet" href="/barkui/tokens.css" />
    <style>
      /* Desk uses a right-angle corner step. Browsers without corner-shape draw square corners. */
      html:has(#desk-panes) { --bark-corner: 0px; --bark-knit: notch; }
      @supports (corner-shape: notch) {
        html:has(#desk-panes), #desk-panes [data-corner="soft"] { --bark-corner: 4px; }
        html:has(#desk-panes)[data-corner="stitch"], #desk-panes [data-corner="stitch"] { --bark-corner: 2px; }
        html:has(#desk-panes)[data-corner="round"], #desk-panes [data-corner="round"] { --bark-corner: 6px; }
        html:has(#desk-panes)[data-corner="square"], #desk-panes [data-corner="square"] { --bark-corner: 0px; }
      }

      /* The current navbar sheets read these on the top bar. The panes read BarkUI directly. */
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) {
        --dk-nav-bg: var(--bark-base-background);
        --dk-nav-fg: var(--bark-base-foreground);
        --dk-nav-border: var(--bark-base-input);
        --dk-nav-focus: var(--bark-base-ring-border);
        --dk-nav-hover: var(--bark-base-muted-hover);
        --dk-nav-hover-fg: var(--bark-base-foreground);
        --dk-nav-selected: var(--bark-base-selected);
        --dk-nav-selected-fg: var(--bark-base-foreground);
        --dk-bg: var(--bark-raised-background);
        --dk-fg: var(--bark-raised-foreground);
        --dk-muted: var(--bark-raised-foreground);
        --dk-border: var(--bark-raised-border);
        --dk-icon-muted: var(--bark-raised-foreground);
        --dk-icon-hover: var(--bark-raised-muted-hover);
        --dk-menu-fg: var(--bark-raised-foreground);
        --dk-avatar-fg: var(--bark-raised-primary-foreground);
        --dk-selected: var(--bark-raised-primary);
        --dk-on-selected: var(--bark-raised-primary-foreground);
        --dk-published: var(--bark-base-success-text);
        --dk-caution-dot: var(--bark-base-warning-text);
        --dk-popover-shadow: 0 0 0 1px var(--bark-raised-input);
        --dk-backdrop: color-mix(in srgb, var(--bark-base-background) 65%, transparent);
      }

      /* The older navbar uses these layout rules until the shared navbar takes over. */
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) { height: 52px; min-height: 52px; padding-inline: 12px; font-size: 13px; line-height: 19px; font-weight: 500; background: var(--bark-base-background); border-bottom: 1px solid var(--bark-base-input); }
      html[data-width-bucket="narrow"] .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]), html[data-width-bucket="phone"] .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) { height: auto; }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav { align-items: center; gap: 4px; }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-tab { width: auto; height: auto; padding: 3px 8px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); color: var(--bark-base-foreground); text-decoration: none; transition: none; }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-tab:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-tab.active, .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-tab.active:hover { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-more { box-sizing: border-box; width: 25px; height: 25px; margin: 0; padding: 0; display: grid; place-items: center; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-foreground); cursor: pointer; }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-more:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-more svg { display: block; width: 21px; height: 21px; }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list { min-width: 180px; padding: 4px; background: var(--bark-raised-background); color: var(--bark-raised-foreground); border: 1px solid var(--bark-raised-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .dk-nav-item { display: flex; align-items: center; justify-content: flex-start; width: auto; height: auto; padding: 6px 10px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); color: inherit; text-decoration: none; }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .dk-nav-item:hover, .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .dk-nav-item.active { background: var(--bark-raised-selected); }
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .studio-tab-disabled { opacity: 0.45; cursor: not-allowed; }
      @media (pointer: coarse) {
        .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-tab { min-height: 44px; display: inline-flex; align-items: center; }
        .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-more { width: 44px; height: 44px; }
        .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .dk-nav-item { min-height: 44px; }
      }
      /* The More menu carries the tabs below 900 px. */
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .dk-nav-item.dk-nav-narrow { display: none; }
      @media (max-width: 899px) {
        .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav .dk-nav-tab { display: none; }
        .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner]) .dk-nav-more-list .dk-nav-item.dk-nav-narrow { display: flex; }
      }

      /* The navbar components on main still use rounded corners. */
      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner])
        :where(.logo, .btn, .scope-button, .scope-place, .scope-place-icon, .scope-popover,
               .icon-btn, .version-badge, .dk-nav-dialog, .drawer-item, .perspective-picker) {
        border-radius: var(--bark-corner);
        corner-shape: var(--bark-knit);
      }

      .studio-shell:has(#desk-panes) .studio-bar.navbar:not([data-corner])
        :is(.presence-me, .presence-avatar, .who-row .avatar) {
        background: var(--bark-base-selected) !important;
        color: var(--bark-base-foreground);
      }

      /* Shared buttons animate all properties. Paint focus as soon as the key lands. */
      body:has(#desk-panes) :is(.dk, .dk-search-dialog, .dk-toasts, .studio-bar.navbar) .btn {
        transition-property: background-color, border-color, color, box-shadow;
      }

      :is(.dk, .dk-search-dialog, .dk-toasts, .studio-bar.navbar:not([data-corner])) {
        --bark-desk-focus-width: 2px;
        --bark-desk-focus-offset: 2px;
        --bark-desk-focus-ink: var(--bark-base-ring-border);
      }
      :is(.dk .dk-menu, .dk .dk-inspector, .dk dialog, .dk-search-dialog,
          .dk-search-dialog .dk, .dk-toasts) {
        --bark-desk-focus-ink: var(--bark-raised-ring-border);
      }
      @media (prefers-contrast: more) {
        :is(.dk, .dk-search-dialog, .dk-toasts, .studio-bar.navbar:not([data-corner])) {
          --bark-desk-focus-width: 3px;
          --bark-desk-focus-offset: 3px;
          --bark-desk-focus-ink: var(--bark-base-foreground);
        }
      }
      [data-contrast="more"] :is(.dk, .dk-search-dialog, .dk-toasts, .studio-bar.navbar:not([data-corner])) {
        --bark-desk-focus-width: 3px;
        --bark-desk-focus-offset: 3px;
        --bark-desk-focus-ink: var(--bark-base-foreground);
      }
      body:has(#desk-panes) :is(.dk, .dk-search-dialog, .dk-toasts, .studio-bar.navbar:not([data-corner])) :focus-visible {
        outline: var(--bark-desk-focus-width) solid var(--bark-desk-focus-ink);
        outline-offset: var(--bark-desk-focus-offset);
      }
      @media (forced-colors: active) {
        body:has(#desk-panes) :is(.dk, .dk-search-dialog, .dk-toasts, .studio-bar.navbar:not([data-corner])) :focus-visible { outline-color: Highlight; }
      }

      body:has(#desk-panes) { background: var(--bark-base-background); }
      .dk fieldset.dk-revision-form,
      .dk fieldset.dk-readonly-fields { display: contents; margin: 0; padding: 0; border: 0; min-width: 0; }
      .dk fieldset.dk-revision-form > .dk-form-box { display: contents; }
      .dk-search-dialog::backdrop { background: color-mix(in srgb, var(--bark-base-background) 65%, transparent); }
      .dk { background: var(--bark-base-background); color: var(--bark-base-foreground); }
      .dk .dk-pane { box-sizing: border-box; flex: 1 1 0; width: auto; min-width: 321px; max-width: 351px; border-right-color: var(--bark-base-border); background: var(--bark-base-background); }
      .dk .dk-doc { width: auto; min-width: 320px; max-width: none; flex: 1 1 600px; border-right: 0; }
      .studio-shell:has(.dk) > .studio-footer { display: none; }
      .dk .dk-edit .editor-panel { min-width: 0; }
      .dk .dk-edit .editor-panel .bp-paper-surface, .dk .dk-edit .editor-panel .editor-body, .dk .dk-edit .editor-panel .editor-body.editor-panel-main:not(.bp-paper-body) { min-inline-size: 0; }
      .dk a.pane-item { text-decoration: none; box-sizing: border-box; }
      .dk h2.pane-header-title { margin: 0; }
      .dk a.pane-item:hover { color: var(--bark-base-foreground); }
      .dk [data-lit] > a.pane-item:not(.selected) { background: var(--bark-base-muted-hover); }
      .dk .pane-item-chevron, .dk .pane-item:hover .pane-item-chevron, .dk .pane-item.selected .pane-item-chevron { opacity: 0.5; color: inherit; display: flex; margin-right: -2px; }
      .dk .pane-item-chevron svg { width: 21px; height: 21px; }
      /* The rows' containing block: a row's sr-only words (position: absolute) must not escape the pane's scroll area and make the page scroll. */
      .dk .dk-rows { position: relative; padding: 0 12px 12px; }
      .dk .list-rows[data-windowed] { overflow-anchor: none; }
      .dk .dk-row > .pane-item { box-sizing: border-box; display: flex; align-items: center; gap: 8px; margin: 0 0 4px; padding: 7px 8px; height: 33px; min-height: 33px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); font-size: 13px; line-height: 19px; font-weight: 500; color: var(--bark-base-foreground); background: none; }
      .dk [data-pane-kind="list"] .dk-row > a.pane-item[data-desk-opens="doc"] { padding: 5px 8px; height: auto; min-height: 49px; }
      /* A row is selected, or loses the selection, in one frame. The Studio's 150 ms background transition (`.pane-item`) ran under a colour that changes at once: white words on a clear row for a frame, then a pale row. A click's dim (`.phx-click-loading`) is no answer here either: `bp-desk.js` selects the row and draws the pane it opens at once. */
      .dk .dk-row > a.pane-item { transition: none; }
      .dk .dk-row > a.pane-item.phx-click-loading, .dk a[data-desk-ref].phx-click-loading { opacity: 1; }
      .dk .dk-row > a.pane-item:hover:not(.selected) { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk [data-pane-kind="list"] .dk-row > a.pane-item[data-desk-opens="doc"]:hover:not(.selected) .dk-row-title { color: var(--bark-base-foreground); }
      .dk [data-pane-kind="list"] .dk-row > a.pane-item[data-desk-opens="doc"]:hover:not(.selected) .dk-row-sub { color: var(--bark-base-muted-foreground); }
      .dk .dk-row > a.pane-item.selected { background: var(--bark-base-primary); color: var(--bark-base-primary-foreground); }
      .dk .dk-row > a.pane-item.selected .dk-row-sub { color: var(--bark-base-primary-foreground); }
      .dk [data-pane-index]:has(~ [data-pane-index]:not([data-desk-leaving]) ~ [data-pane-index]:not([data-desk-leaving])) .dk-row > a.pane-item.selected { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk [data-pane-index]:has(~ [data-pane-index]:not([data-desk-leaving]) ~ [data-pane-index]:not([data-desk-leaving])) .dk-row > a.pane-item.selected[data-desk-opens="doc"] { background: var(--bark-base-muted-pressed); color: var(--bark-base-foreground); }
      .dk [data-pane-index]:has(~ [data-pane-index]:not([data-desk-leaving]) ~ [data-pane-index]:not([data-desk-leaving])) .dk-row > a.pane-item.selected .dk-row-sub { color: var(--bark-base-muted-foreground); }
      .dk .dk-note { padding: 16px; color: var(--bark-base-muted-foreground); font-size: var(--text-sm); overflow-wrap: anywhere; }
      .dk .list-rows:has(> p.dk-note:only-child) { display: grid; place-items: center; padding: 0 12px; }
      .dk .list-rows > p.dk-note:only-child { margin: 16px 8px; padding: 0; color: var(--bark-base-muted-foreground); font-size: 15px; line-height: 23px; text-align: center; }
      .dk .dk-lost { padding-top: 0; }
      .dk .dk-lost summary { cursor: pointer; color: var(--bark-base-foreground); }
      .dk .dk-lost-text { margin: 8px 0; padding: 6px 10px; border-left: 2px solid var(--bark-base-border); color: var(--bark-base-foreground); white-space: pre-wrap; max-height: 12em; overflow: auto; }
      .dk .dk-lost-copy { border: 1px solid var(--bark-base-border); background: none; color: var(--bark-base-foreground); font: inherit; padding: 4px 10px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); cursor: pointer; }
      .dk .dk-lost-copy:hover { background: var(--bark-base-selected); }
      .dk .dk-doc:not(.dk-edit) > .pane-body { container: dk-ro / inline-size; }
      .dk .dk-ro { padding: 28px max(20px, calc(50% - 300px)) 161px; }
      .dk .dk-ro .dk-kind { font-size: 13px; line-height: 19px; color: var(--bark-base-muted-foreground); }
      .dk .dk-ro .dk-big-title { margin: 8px 0 52px; font-size: 33px; line-height: 41px; font-weight: 700; color: var(--bark-base-foreground); overflow-wrap: anywhere; }
      @container dk-ro (max-width: 600px) { .dk .dk-ro .dk-big-title { font-size: 27px; line-height: 35px; } }
      @container dk-ro (max-width: 464px) { .dk .dk-ro .dk-big-title { font-size: 21px; line-height: 29px; } }
      .dk .dk-fields { display: grid; gap: 59px; margin: 0; padding: 0; }
      .dk .dk-fields dt { margin: 0 0 15px; font-size: 13px; line-height: 19px; font-weight: 500; color: var(--bark-base-foreground); }
      .dk .dk-fields dd { box-sizing: border-box; min-height: 35px; margin: 0; padding: 6px 12px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-sunken-background); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-foreground); font-size: 15px; line-height: 23px; white-space: pre-wrap; overflow-wrap: anywhere; }
      .dk .dk-fields dd.dk-refs { display: grid; gap: 8px; min-height: 0; padding: 0; background: none; box-shadow: none; white-space: normal; }
      .dk .dk-fields .dk-refs > * { box-sizing: border-box; display: block; min-width: 0; min-height: 35px; margin: 0; padding: 6px 12px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-sunken-background); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-foreground); font-size: 15px; line-height: 23px; overflow-wrap: anywhere; text-decoration: none; }
      .dk .dk-fields .dk-refs > .dk-ref-missing, .dk .dk-fields .dk-refs > .dk-ref-none { color: var(--bark-base-muted-foreground); }
      .dk .dk-fields .dk-refs > .ref-box { display: flex; align-items: center; gap: 4px; padding: 5px; }
      .dk .dk-fields .ref-box > .preview { flex: 1; min-width: 0; display: flex; align-items: center; gap: 8px; box-sizing: border-box; min-height: 49px; padding: 5px 8px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); font-size: 13px; line-height: 19px; color: var(--bark-base-foreground); }
      .dk .dk-fields .ref-box .text { flex: 1; min-width: 0; margin-right: 20px; display: flex; flex-direction: column; }
      .dk .dk-fields .ref-box .t { font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-fields .ref-box .s { margin-top: -2px; color: var(--bark-base-muted-foreground); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-fields a.dk-ref:hover { background: var(--bark-sunken-background); box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-fields a.dk-ref[aria-current] { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-close { color: var(--bark-base-muted-foreground); text-decoration: none; padding: 4px 8px; }
      .dk .dk-doc-menu { margin-left: auto; }
      .dk .dk-split { margin-left: auto; display: inline-flex; align-items: center; color: var(--bark-base-muted-foreground); padding: 4px 8px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); }
      .dk .dk-split:hover { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-split + .dk-split, .dk .dk-split + .dk-doc-menu, .dk .dk-doc-menu + .dk-doc-menu, .dk .dk-doc-menu + .dk-split { margin-left: 0; }
      .dk[data-narrow] .dk-doc > .pane-header :is([data-desk-split-right], [data-desk-close-split]) { display: none; }
      .dk .dk-share-menu .dk-doc-menu-button { display: inline-flex; align-items: center; }
      .dk button.dk-focus { border: 0; background: none; font: inherit; cursor: pointer; }
      .dk .dk-focus-crumbs { display: flex; align-items: center; gap: 4px; min-width: 0; font-size: 13px; font-weight: 400; color: var(--bark-base-foreground); }
      .dk .dk-crumb { flex: none; font: inherit; padding: 4px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: inherit; cursor: pointer; white-space: nowrap; }
      .dk button.dk-crumb:hover { background: var(--bark-base-selected); }
      .dk .dk-crumb.current { flex: 0 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; cursor: default; }
      .dk .dk-toast { inset: auto; left: 50%; bottom: 56px; transform: translateX(-50%); margin: 0; max-width: calc(100vw - 32px); padding: 8px 14px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); color: var(--bark-base-foreground); border: 1px solid var(--bark-base-border); font-size: var(--text-sm); }
      .dk .dk-edit-footer { flex: none; box-sizing: border-box; min-height: 49px; display: flex; align-items: flex-start; gap: 8px; padding: 12px 16px; font-size: 13px; line-height: 19px; color: var(--bark-base-muted-foreground); }
      .dk .dk-footer-status { flex: 1 1 0; min-width: 0; padding: 3px 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk button.dk-footer-status { border: 0; background: none; font: inherit; color: inherit; text-align: left; cursor: default; }
      .dk .dk-edit:is([data-desk-save="Save failed"], [data-desk-save="Save cancelled"], [data-desk-conflict]) .dk-edit-footer button.dk-footer-status .save-state { color: var(--bark-base-warning-text); font-weight: 500; }
      .dk .dk-publish { display: inline-flex; align-items: center; gap: 2px; min-height: 25px; padding: 2px 8px 2px 2px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-primary); color: var(--bark-base-primary-foreground); font: inherit; font-size: 13px; font-weight: 500; white-space: nowrap; cursor: pointer; }
      .dk .dk-publish:disabled { background: var(--bark-base-muted); color: var(--bark-base-muted-foreground); cursor: default; }
      .dk .dk-publish svg { width: 21px; height: 21px; margin: 0; }
      .dk .dk-edit-footer .dk-doc-menu { margin-left: 4px; }
      .dk .dk-edit-footer .dk-doc-menu-button { display: inline-grid; place-items: center; box-sizing: border-box; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); font-size: 17px; line-height: 1; cursor: pointer; }
      .dk .dk-edit-footer .dk-doc-menu-button:hover { background: var(--bark-base-muted-hover); }
      .dk .form-switch input[type="checkbox"] { left: 0; top: 50%; width: 34px; height: 20px; margin: -10px 0 0; z-index: 1; cursor: pointer; }
      /* The form anchors Inspect and stays unpositioned so Studio dialogs keep their page-wide backdrop. */
      .dk .dk-edit-body { anchor-name: --dk-edit-body; }
      .dk .dk-inspect-layer { position: absolute; position-anchor: --dk-edit-body; top: anchor(top); right: anchor(right); bottom: anchor(bottom); left: anchor(left); z-index: 60; box-sizing: border-box; display: grid; place-items: center stretch; grid-template-rows: minmax(0, 1fr); padding: 12px; background: color-mix(in srgb, var(--bark-base-background) 65%, transparent); }
      .dk .dk-inspect-layer:not(:has(> dialog[open])) { display: none; }
      @media (max-width: 599px) { .dk .dk-inspect-layer { position: fixed; inset: 0; } }
      .dk .dk-inspect { position: static; margin: 0; width: auto; max-height: 100%; min-height: 0; padding: 0; border: 1px solid var(--bark-raised-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); color: var(--bark-raised-foreground); font-size: 13px; line-height: 19px; }
      /* No anchor positioning (Safari before 26, Firefox before 147, Firefox ESR 140): the
         card as it was before it moved into the pane, centred on the page over a dimmed
         window, so it is never drawn unplaced. */
      @supports not (anchor-name: --x) { .dk .dk-inspect-layer { position: fixed; inset: 0; place-items: center; padding: 16px; } .dk .dk-inspect { width: min(774px, calc(100vw - 32px)); max-height: calc(100vh - 64px); } }
      .dk .dk-inspect[open] { display: flex; flex-direction: column; }
      .dk .dk-inspect-head { display: flex; align-items: center; gap: 8px; padding: 12px 12px 0 20px; }
      .dk .dk-inspect-head h2 { flex: 1 1 auto; margin: 0; font-size: 13px; line-height: 19px; font-weight: 600; color: var(--bark-base-foreground); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-inspect-head h2 em { font-style: italic; }
      .dk .dk-inspect-close { display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-inspect-close:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk .dk-inspect-tabs { display: flex; gap: 4px; padding: 12px; border-bottom: 1px solid var(--bark-base-border); }
      .dk .dk-inspect-tabs [role="tab"] { border: 0; background: none; color: var(--bark-base-muted-foreground); font: inherit; font-size: 13px; line-height: 19px; font-weight: 500; padding: 3px 8px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); cursor: pointer; }
      .dk .dk-inspect-tabs [role="tab"]:hover { background: var(--bark-base-muted-hover); }
      .dk .dk-inspect-tabs [role="tab"][aria-selected="true"] { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-inspect-body { flex: 1 1 auto; min-height: 0; overflow: auto; padding: 19px 20px 16px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; line-height: 19px; }
      .dk .dk-inspect-panel { padding: 0; }
      .dk .dk-inspect-panel pre { margin: -6px 0 0; font: inherit; white-space: pre; color: var(--bark-base-muted-foreground); }
      .dk .dk-inspect-panel pre code { font: inherit; }
      .dk .dk-inspect-tree { list-style: none; margin: 0; padding: 0; }
      .dk .dk-inspect-tree .dk-inspect-tree { padding-left: 20px; }
      .dk .dk-inspect-tree li { overflow-wrap: anywhere; }
      .dk .dk-inspect-tree summary { display: block; list-style: none; cursor: pointer; }
      .dk .dk-inspect-tree summary::-webkit-details-marker { display: none; }
      .dk .dk-inspect-tree summary::before { content: "▸"; display: inline-block; width: 1.5ch; margin-left: -1.5ch; color: var(--bark-base-muted-foreground); }
      .dk .dk-inspect-tree details[open] > summary::before { content: "▾"; }
      .dk .dk-inspect-tree summary:hover { background: var(--bark-base-muted-hover); }
      .dk .dk-inspect-key { margin-right: 1ch; color: var(--bark-base-info-text); }
      .dk .dk-inspect-count, .dk .dk-inspect-value { color: var(--bark-base-warning-text); }
      .dk .dk-inspect-value[data-type="string"] { color: var(--bark-base-success-text); }
      .dk .dk-inspect-search { position: relative; display: block; margin-bottom: 12px; font: 15px/23px 'Inter Variable', Inter, -apple-system, system-ui, sans-serif; }
      .dk .dk-inspect-search > svg { position: absolute; left: 6px; top: 50%; width: 21px; height: 21px; transform: translateY(-50%); color: var(--bark-base-muted-foreground); pointer-events: none; }
      .dk .dk-inspect-search-input { box-sizing: border-box; display: block; width: 100%; margin: 0; padding: 6px 12px 6px 35px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-background); color: var(--bark-base-foreground); font: inherit; box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-inspect-search-input::placeholder { color: var(--bark-base-muted-foreground); }
      .dk .dk-inspect-search-input:hover:not(:focus) { box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-inspect-search-input:focus { outline: none; box-shadow: inset 0 0 0 1px var(--bark-base-ring-border); }
      .dk .dk-inspect-tree li[hidden] { display: none; }
      .dk .dk-doc-menu-button { border: 0; background: none; color: var(--bark-base-muted-foreground); font: inherit; line-height: 1; padding: 4px 8px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); cursor: pointer; }
      .dk .dk-doc-menu-button:hover, .dk .dk-doc-menu-button[aria-expanded="true"] { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-create-new, .dk .dk-list-options { margin-left: auto; display: inline-flex; align-items: center; }
      .dk .dk-create-new + .dk-list-options { margin-left: 0; }
      .dk .dk-create-new[hidden] { display: none; }
      .dk .dk-create-new[hidden] + .dk-list-options { margin-left: auto; }
      .dk .dk-menu { box-sizing: border-box; min-width: 160px; padding: calc(var(--bark-desk-focus-width) + var(--bark-desk-focus-offset)); border: 1px solid var(--bark-raised-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); color: var(--bark-raised-foreground); }
      .dk .dk-menu:popover-open { display: flex; flex-direction: column; gap: 4px; }
      .dk .dk-menu .dk-menu-label { padding: 10px 12px 6px; font-size: 9.5px; line-height: 11px; letter-spacing: 0.5px; font-weight: 600; text-transform: uppercase; color: var(--bark-base-foreground); }
      .dk .dk-menu .dk-menu-sep { width: 100%; margin: 0; border: 0; border-top: 1px solid var(--bark-base-border); }
      .dk .dk-menu-item { box-sizing: border-box; display: flex; align-items: center; gap: 6px; width: 100%; padding: 7px 12px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-raised-foreground); font: inherit; font-size: 13px; line-height: 19px; font-weight: 500; text-align: start; text-decoration: none; white-space: nowrap; cursor: pointer; }
      .dk .dk-menu-item:focus { outline: none; }
      .dk .dk-menu-icon { order: -1; display: flex; margin: -1px 0 -1px -6px; color: var(--bark-base-muted-foreground); }
      .dk .dk-menu-icon svg { width: 21px; height: 21px; }
      .dk .dk-menu-icon svg[stroke-width] { stroke-width: 1.4; }
      .dk .dk-menu-item[aria-checked="true"]::after { content: "✓"; margin-left: auto; padding-left: 16px; color: var(--bark-base-muted-foreground); }
      .dk .dk-menu-item[aria-disabled="true"] { background: none; cursor: default; color: var(--bark-raised-muted-foreground); }
      .dk .dk-menu-item.danger { color: var(--bark-raised-danger-text); }
      .dk .dk-menu-item.danger .dk-menu-icon { color: var(--bark-raised-danger-text); }
      .dk :is(.dk-menu .dk-menu-item:hover, .dk-menu:not(:hover) .dk-menu-item:focus-visible):not(:disabled, [aria-disabled="true"]) { background: var(--bark-raised-primary); color: var(--bark-raised-primary-foreground); }
      .dk :is(.dk-menu .dk-menu-item:hover, .dk-menu:not(:hover) .dk-menu-item:focus-visible):not(:disabled, [aria-disabled="true"]) .dk-menu-icon { color: var(--bark-raised-primary-foreground); }
      .dk :is(.dk-menu .dk-menu-item:hover, .dk-menu:not(:hover) .dk-menu-item:focus-visible):not(:disabled, [aria-disabled="true"])::after { color: inherit; }
      .dk :is(.dk-menu .dk-menu-item.danger:hover, .dk-menu:not(:hover) .dk-menu-item.danger:focus-visible):not(:disabled, [aria-disabled="true"]) { background: var(--bark-raised-danger-soft-hover); color: var(--bark-raised-danger-text); }
      .dk :is(.dk-menu .dk-menu-item.danger:hover, .dk-menu:not(:hover) .dk-menu-item.danger:focus-visible):not(:disabled, [aria-disabled="true"]) .dk-menu-icon { color: var(--bark-raised-danger-text); }
      .dk .dk-new-doc { position-anchor: --dk-new-doc; inset: auto; top: anchor(bottom); left: anchor(center); margin: 4px 0 0; width: 320px; max-width: calc(100vw - 32px); max-height: 420px; padding: 0; overflow: hidden; translate: -50% 0; font-weight: 400; }
      .dk .dk-new-doc-head { display: none; }
      .dk .dk-new-doc-list { display: flex; flex-direction: column; gap: 4px; padding: 4px; overflow: auto; }
      .dk .dk-new-doc .dk-menu-item { min-height: 33px; color: var(--bark-base-foreground); font-weight: 400; }
      .dk .dk-new-doc:popover-open { display: flex; flex-direction: column; }
      .dk .dk-new-doc-find { position: relative; flex: none; padding: 8px 8px 8px 13px; border-bottom: 1px solid var(--bark-base-border); }
      .dk .dk-new-doc-find .search-icon { position: absolute; left: 11px; top: 50%; translate: 0 -50%; color: var(--bark-base-muted-foreground); pointer-events: none; }
      .dk .dk-new-doc-find .search-icon > svg { display: block; width: 21px; height: 21px; }
      .dk .dk-new-doc-find input { box-sizing: border-box; width: 100%; margin: 0; padding: 3px 8px 3px 24px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); outline: none; background: none; font: inherit; font-size: 13px; line-height: 19px; color: var(--bark-base-foreground); }
      .dk .dk-new-doc-find input::placeholder { color: var(--bark-base-muted-foreground); }
      .dk .dk-new-doc-list[hidden], .dk .dk-new-doc-list > [hidden], .dk .dk-new-doc-empty[hidden] { display: none; }
      .dk .dk-new-doc .dk-new-doc-list > .dk-menu-item:is(:hover, :focus-visible, [aria-selected="true"]):not(:disabled) { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk .dk-new-doc-empty { margin: 0; padding: 16px; text-align: center; color: var(--bark-base-muted-foreground); }
      .dk .dk-new-doc-empty strong { color: var(--bark-base-foreground); font-weight: 600; }
      @media (max-width: 599px) { .dk .dk-new-doc { inset: 12px 12px auto; margin: 0; width: auto; max-width: none; max-height: calc(100dvh - 24px); translate: none; padding: 0 20px 16px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); } .dk .dk-new-doc-head { display: flex; align-items: center; justify-content: space-between; gap: 8px; padding: 12px 0 8px; } .dk .dk-new-doc-head h2 { margin: 0; font-size: 15px; line-height: 21px; font-weight: 600; } }
      .dk .dk-bone { display: block; height: 10px; width: 60%; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-border); }
      .dk .dk-skeleton .pane-item { cursor: default; }
      .dk .dk-skeleton .pane-item:nth-child(even) .dk-bone { width: 42%; }
      /* A document's loading form (`Desk.DocFrame`): the editor's markup and rules (`Desk.DocStyle`), with a bone where each input will be, as tall as that input when empty. */
      .dk .dk-docframe { container: panel / inline-size; }
      .dk .dk-docframe .dk-bone { width: 100%; height: 35px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); }
      .dk .dk-docframe .doc-title-bar .title .dk-bone { width: 160px; height: 19px; }
      .dk .dk-docframe .dk-big-title .dk-bone { width: 60%; height: 1lh; }
      .dk .dk-docframe .dk-docframe-date { height: 37px; }
      .dk .dk-docframe .dk-docframe-text { height: 87px; }
      .dk .dk-docframe .dk-docframe-rich { height: 95px; }
      .dk .dk-docframe .dk-docframe-box { height: 45px; }
      .dk .dk-docframe .dk-docframe-block { height: 59px; }
      .dk .dk-docframe .dk-docframe-media { height: 140px; }
      .dk .dk-docframe .dk-docframe-codelist { height: 58px; }
      .dk .dk-docframe .dk-docframe-localized { height: 104px; }
      .dk .dk-docframe .dk-docframe-sub { height: 32px; }
      .dk .dk-docframe .dk-docframe-chip { width: 40%; }
      .dk .dk-docframe .dk-docframe-switch { width: 60px; height: 20px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); }
      /* The switch's line box is 6px taller than the switch: the field's padding, as the bone's margin would fold into the field's. */
      .dk .dk-docframe .editor-field:has(> .dk-docframe-switch) { padding-bottom: 6px; }
      /* A pane a click closes, before the server answers (`bp-desk.js`). The id outranks every pane's own display, as `.dk .dk-edit`'s flex: the closing editor stayed drawn beside the new pane's frame. */
      .dk [data-desk-leaving], #desk-panes > [data-desk-leaving] { display: none; }
      .dk .dk-pane:not(.dk-doc) > .pane-header { box-sizing: border-box; height: 49px; min-height: 49px; padding: 0 12px 0 20px; gap: 4px; border-bottom: 0; }
      .dk .dk-pane:not(.dk-doc) > .pane-header .pane-header-title { flex: 1; min-width: 0; font-size: 13px; line-height: 19px; font-weight: 600; color: var(--bark-base-foreground); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-pane:not(.dk-doc) > .pane-header .icon-btn { box-sizing: border-box; flex: none; width: 25px; height: 25px; margin: 0; padding: 0; display: grid; place-items: center; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); }
      .dk .dk-pane:not(.dk-doc) > .pane-header .icon-btn:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk .dk-pane:not(.dk-doc) > .pane-header .icon-btn svg { width: 21px; height: 21px; }
      .dk:not([data-narrow]) .dk-pane:not(.dk-doc) > .pane-header .dk-close:not(:focus-visible) { position: absolute; width: 1px; height: 1px; min-width: 0; min-height: 0; margin: -1px; padding: 0; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
      /* A list's box sits right under its 49 px header and the first row 12 px under it, as TanStack's `.pane.list > .search`: the row at the pane's top + 86. */
      .dk .dk-list-search { position: relative; margin: 0 12px 12px; padding: 0; border: 0; }
      .dk .dk-list-search .search-icon { position: absolute; left: 2px; top: 2px; color: var(--bark-base-muted-foreground); pointer-events: none; }
      .dk .dk-list-search .search-icon > svg { display: block; width: 21px; height: 21px; }
      .dk .dk-list-search input { box-sizing: border-box; width: 100%; height: auto; min-height: 0; margin: 0; border: 0; outline: none; box-shadow: none; background: none; font: inherit; font-size: 13px; line-height: 19px; padding: 3px 8px 3px 29px; color: var(--bark-base-foreground); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); }
      .dk .dk-list-search input::placeholder { color: var(--bark-base-muted-foreground); }
      .dk .dk-list-search input::-webkit-search-cancel-button { display: none; }
      .dk .dk-list-search .search-clear { position: absolute; right: 2px; top: 0; box-sizing: border-box; width: 25px; height: 25px; margin: 0; padding: 0; display: grid; place-items: center; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-list-search .search-clear:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk .dk-list-search .search-clear svg { display: block; width: 21px; height: 21px; }
      .dk .pane-divider { margin: 4px 0; padding: 0; border: 0; border-top: 1px solid var(--bark-base-border); }
      .dk .dk-media { box-sizing: border-box; width: 33px; height: 33px; flex: none; display: grid; place-items: center; overflow: hidden; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); box-shadow: inset 0 0 0 1px var(--bark-base-border); color: var(--bark-base-muted-foreground); background: var(--bark-base-background); }
      .dk .dk-media svg { width: 21px; height: 21px; }
      .dk .dk-media img { width: 100%; height: 100%; object-fit: cover; }
      .dk .dk-media:has(> img) { box-shadow: none; background: none; }
      .dk .dk-status { display: flex; align-items: center; flex: none; }
      .dk .dk-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--bark-base-success-text); margin: 0 7px 0 12px; }
      .dk .dk-ring { width: 7px; height: 7px; border-radius: 50%; box-shadow: inset 0 0 0 1.5px var(--bark-base-warning-text); margin-left: 8px; }
      .dk .dk-ring + .dk-dot { margin-left: 8px; }
      .dk .dk-row > a.pane-item.selected .dk-media { background: transparent; color: var(--bark-base-primary-foreground); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--bark-base-primary-foreground) 30%, transparent); }
      .dk .dk-row > a.pane-item.selected .dk-dot { background: var(--bark-base-primary-foreground); }
      .dk .dk-row > a.pane-item.selected .dk-ring { box-shadow: inset 0 0 0 1.5px var(--bark-base-primary-foreground); }
      .dk [data-pane-index]:has(~ [data-pane-index]:not([data-desk-leaving]) ~ [data-pane-index]:not([data-desk-leaving])) .dk-row > a.pane-item.selected .dk-media { background: var(--bark-base-background); color: var(--bark-base-muted-foreground); box-shadow: inset 0 0 0 1px var(--bark-base-border); }
      .dk [data-pane-index]:has(~ [data-pane-index]:not([data-desk-leaving]) ~ [data-pane-index]:not([data-desk-leaving])) .dk-row > a.pane-item.selected .dk-dot { background: var(--bark-base-success-text); }
      .dk [data-pane-index]:has(~ [data-pane-index]:not([data-desk-leaving]) ~ [data-pane-index]:not([data-desk-leaving])) .dk-row > a.pane-item.selected .dk-ring { box-shadow: inset 0 0 0 1.5px var(--bark-base-warning-text); }
      .dk .dk-row-title { display: block; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-row-sub { display: block; margin-top: -2px; font-weight: 400; font-size: 13px; line-height: 19px; color: var(--bark-base-muted-foreground); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .desk-divider { margin: 4px 0 8px; padding: 7px 8px 6px; border-bottom: 1px solid var(--bark-base-border); font-size: 13px; line-height: 19px; font-weight: 600; color: var(--bark-base-muted-foreground); }
      .dk .dk-sort { display: flex; align-items: center; gap: 8px; padding: 8px 16px; border-bottom: 1px solid var(--bark-base-border); font-size: var(--text-xs); color: var(--bark-base-muted-foreground); }
      .dk .dk-more { margin: 12px 16px; }
      .dk .sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); }
      .dk .dk-edit { display: flex; flex-direction: column; min-width: 0; }
      .dk .dk-edit > .pane-layout { flex: 1 1 auto; min-height: 0; }
      .dk fieldset.editor-field { border: 0; margin-inline: 0; padding: 0; min-width: 0; }
      .dk fieldset.editor-field > legend { padding: 0; }
      /* A field's Field actions button (`Desk.FieldActions`) is drawn by `Desk.DocStyle`, with the rest of the edit pane. */
      .dk-search-dialog { box-sizing: border-box; inset: 0; width: min(800px, calc(100vw - 32px)); max-width: none; height: fit-content; max-height: min(735px, calc(88vh - 20px)); margin: 12vh auto auto; padding: 0; border: 1px solid var(--bark-raised-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); color: var(--bark-raised-foreground); overflow: hidden; font-size: 13px; line-height: 19px; }
      .dk-search-dialog[open] { display: flex; flex-direction: column; }
      .dk-search { display: flex; flex-direction: column; min-height: 0; }
      .dk .dk-search-bar { display: flex; align-items: center; gap: 4px; padding: calc(var(--bark-desk-focus-width) + var(--bark-desk-focus-offset)) 8px; border-bottom: 1px solid var(--bark-base-border); color: var(--bark-base-muted-foreground); }
      .dk .dk-search-bar > svg { flex: none; margin: 0 2px; }
      .dk .dk-search-bar > form:first-of-type { flex: 1; min-width: 0; display: flex; }
      .dk .dk-search-bar input[type="search"] { flex: 1; min-width: 0; padding: 7px 0; border: 0; outline: none; background: none; color: var(--bark-base-foreground); font: inherit; font-size: 13px; font-weight: 400; }
      .dk .dk-search-bar input[type="search"]::placeholder { color: var(--bark-base-muted-foreground); }
      .dk .dk-search-bar input[type="search"]::-webkit-search-cancel-button { appearance: none; }
      .dk .dk-search-close { display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-search-close:hover { background: var(--bark-base-muted-hover); }
      .dk-search-hits { position: static; width: auto; display: flex; flex-direction: column; min-height: 0; padding: 8px; }
      .dk .dk-search-hits > [role="listbox"] { flex: 0 1 auto; min-height: 0; overflow: auto; display: flex; flex-direction: column; gap: 4px; }
      .dk .dk-search-empty { margin: 4px; font-size: 13px; color: var(--bark-base-muted-foreground); }
      .dk a.dk-search-hit { box-sizing: border-box; display: flex; align-items: center; gap: 8px; min-height: 49px; margin: 0; padding: 5px 8px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-foreground); font-size: 13px; line-height: 19px; font-weight: 400; text-decoration: none; }
      .dk a.dk-search-hit .pane-item-label { flex: 1; min-width: 0; }
      .dk a.dk-search-hit .dk-status { justify-content: center; width: 17px; }
      .dk a.dk-search-hit .dk-status > * { flex: none; margin: 0; }
      .dk a.dk-search-hit .dk-row-title { display: block; font-weight: 500; color: var(--bark-base-foreground); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk a.dk-search-hit:is(:hover, [aria-selected="true"]) { background: var(--bark-base-muted-hover); }
      .dk a.dk-search-hit:is(:hover, [aria-selected="true"]) .dk-row-title { color: var(--bark-base-foreground); }
      .dk a.dk-search-hit:is(:hover, [aria-selected="true"]) .dk-media { color: var(--bark-base-muted-foreground); }
      .dk .dk-badge { flex: none; margin-right: -3px; padding: 0 4px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-selected); color: var(--bark-raised-foreground); font-size: 13px; font-weight: 400; line-height: 17px; }
      .dk a.dk-search-hit[aria-selected="true"] .dk-badge { background: var(--bark-base-highlight); color: var(--bark-raised-foreground); }
      @media (max-width: 599px) { .dk-search-dialog { width: 100%; height: 100%; max-height: none; margin: 0; border-radius: 0; box-shadow: none; } }
      .dk .dk-refs { display: flex; flex-wrap: wrap; gap: 6px; font-size: var(--text-sm); }
      .dk .dk-ref { padding: 2px 8px; border: 1px solid var(--bark-base-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); color: var(--bark-base-foreground); text-decoration: none; }
      .dk .dk-ref:hover, .dk .dk-ref[aria-current] { background: var(--bark-base-selected); border-color: var(--bark-base-primary); }
      .dk .dk-ref-missing { color: var(--bark-base-muted-foreground); }
      .dk .dk-doc > .pane-header { flex: none; box-sizing: border-box; height: 51px; min-height: 51px; gap: 4px; padding: 0 12px; border-bottom: 0; font-size: 13px; line-height: 19px; font-weight: 600; color: var(--bark-base-foreground); }
      .dk .dk-doc > .pane-header > .pane-header-title { flex: 1 1 0; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-doc:has(.dk-big-title) > .pane-header > .pane-header-title:not(:has(nav)) { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); }
      .dk .dk-doc > .pane-header .icon-btn { display: inline-grid; place-items: center; box-sizing: border-box; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); font-size: 17px; line-height: 1; text-decoration: none; }
      .dk .dk-doc > .pane-header .icon-btn svg { width: 21px; height: 21px; }
      .dk .dk-doc > .pane-header .icon-btn:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk .dk-chips { display: flex; align-items: center; gap: 4px; min-width: 0; margin-right: auto; }
      .dk .dk-chips .p-avatars { display: inline-flex; align-items: center; flex: none; margin: 0 6px 0 0; }
      .dk :is(.dk-chips, .dk-presence-layer) .p-avatar { box-sizing: border-box; width: 23px; height: 23px; flex: none; display: inline-grid; place-items: center; border-radius: 50%; box-shadow: 0 0 0 2px var(--bark-base-background); color: var(--bark-raised-foreground); font-size: 10px; font-weight: 600; line-height: 1; }
      .dk :is(.dk-chips, .dk-presence-layer) .p-avatar + .p-avatar { margin-left: -6px; }
      .dk :is(.dk-chips, .dk-presence-layer) .p-avatar.more { width: auto; min-width: 23px; padding: 0 6px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-background); color: var(--bark-base-foreground); box-shadow: 0 0 0 2px var(--bark-base-background), inset 0 0 0 1px var(--bark-base-border); font-weight: 500; }
      /* The others in this document (`bp-desk-presence.js`): avatars on their fields, and
         TanStack's above/below hints. The layer is the origin the script places them from. */
      .dk .dk-presence-layer { position: absolute; top: 0; left: 0; width: 0; height: 0; z-index: 5; }
      .dk .dk-presence-layer .p-avatars { position: absolute; display: inline-flex; align-items: center; }
      .dk .dk-presence-layer .presence-hint { position: absolute; transform: translateX(-50%); display: flex; align-items: center; gap: 4px; padding: 2px 8px 2px 6px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-background); box-shadow: 0 0 0 1px var(--bark-raised-input); font: inherit; font-size: 12px; color: var(--bark-base-muted-foreground); cursor: pointer; white-space: nowrap; }
      .dk .dk-presence-layer .presence-hint .p-avatars { position: static; }
      .dk .dk-chip { display: inline-flex; align-items: center; gap: 8px; min-width: 0; padding: 3px 10px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); font-size: 13px; line-height: 19px; font-weight: 500; white-space: nowrap; color: var(--bark-base-foreground); box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-chip-label { min-width: 0; overflow: hidden; text-overflow: ellipsis; }
      .dk .dk-chip[data-selected] { color: var(--bark-base-foreground); }
      .dk .dk-chip[data-active] { background: var(--bark-base-warning-soft); box-shadow: none; }
      .dk .dk-chip[data-tone="positive"] { color: var(--bark-base-success-text); }
      .dk .dk-chip[data-off] { color: var(--bark-base-muted-foreground); background: var(--bark-base-muted); box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-chip-dot { flex: none; width: 5px; height: 5px; border-radius: 50%; }
      .dk .dk-chip-dot-published { background: var(--bark-base-success-text); }
      .dk .dk-chip-dot-draft { background: var(--bark-base-warning-text); }
      .dk .dk-chip[data-off] .dk-chip-dot { background: var(--bark-base-input); }
      .dk .dk-edit .editor-panel[role=main] > .editor-header { visibility: hidden; height: 0; min-height: 0; padding: 0; border: 0; overflow: hidden; }
      .dk .dk-edit .editor-panel[role=main] > .editor-header h1 { visibility: visible; }
      .dk .dk-doc-menu-list a[role="menuitem"] { box-sizing: border-box; text-decoration: none; }
      @media (pointer: coarse) {
        .dk .pane-item { min-height: 44px; }
        .dk .dk-row > .pane-item { height: auto; min-height: 44px; }
        .dk .dk-list-search .search-clear { width: 44px; height: 44px; top: -10px; }
        .dk:not([data-narrow]) .dk-pane:not(.dk-doc) > .pane-header .dk-close:not(:focus-visible) { position: static; width: auto; height: auto; min-width: 44px; min-height: 44px; margin: 0 -12px 0 0; padding: 4px 8px; overflow: visible; clip-path: none; white-space: normal; }
        .dk .dk-close { display: inline-flex; align-items: center; justify-content: center; box-sizing: border-box; min-width: 44px; min-height: 44px; margin-right: -12px; }
        .dk[data-narrow] .dk-doc > .pane-header .dk-close { margin-right: 0; }
        .dk .dk-split { justify-content: center; box-sizing: border-box; min-width: 44px; min-height: 44px; }
        .dk .dk-doc-menu-button { display: inline-flex; align-items: center; justify-content: center; box-sizing: border-box; min-width: 44px; min-height: 44px; }
        .dk .dk-menu-item { min-height: 44px; }
        .dk .dk-new-doc-find input, .dk .dk-new-doc .dk-new-doc-list > .dk-menu-item { min-height: 44px; }
        .dk .dk-new-doc-head .icon-btn { display: inline-flex; align-items: center; justify-content: center; box-sizing: border-box; min-width: 44px; min-height: 44px; margin-right: -12px; }
        .dk .dk-inspect-close, .dk .dk-inspect-tabs [role="tab"] { min-width: 44px; min-height: 44px; }
        .dk .dk-ref { display: inline-flex; align-items: center; justify-content: center; box-sizing: border-box; min-width: 44px; min-height: 44px; }
      }
      @media (max-width: 480px) and (pointer: coarse) { .dk .dk-doc > .pane-header { padding-left: 6px; padding-right: 2px; } .dk[data-narrow] .dk-doc > .pane-header > .pane-header-title:has(> nav) { display: none; } }
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.BulkBar.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.SlugInUse.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.FieldComments.css()) %>
    </style>
    """
  end
end
