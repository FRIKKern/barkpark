defmodule BarkparkWeb.Studio.Desk.TasksStyle do
  @moduledoc """
  The look of the desk's Tasks sidebar (`Desk.TasksPanel`) and its buttons,
  after the TanStack Studio's `styles.css` (`.tasks-panel`, `.tasks-head`,
  `.tasks-tabs`, `.tasks-group`, `.task-row`, `.drawer-tasks`):

  - The sidebar is 360 px at the right under the navbar. Wider than 900 px
    the panes make room for it; up to 900 px it lies over them, and up to
    600 px it takes the whole width (TanStack's `max-width: 900px` and
    `600px`).
  - The bar's Tasks button gives way under 900 px (`max-width: 899px`, as
    TanStack's), where the drawer has one.
  - On a touch screen (`pointer: coarse`) every target in the sidebar is
    44 px.

  The sidebar uses the raised BarkUI surface and the workspace's skin.
  """
  use Phoenix.Component

  def sheet(assigns) do
    ~H"""
    <link rel="stylesheet" href={BarkparkWeb.RootAssets.path("barkui-tokens.css")} />
    <style>
      .studio-shell:has(.dk) .navbar :is(.tasks-btn, .drawer-tasks) { border-radius: 0; }
      .studio-shell:has(.dk) .navbar .tasks-btn[aria-pressed="true"] { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .studio-shell:has(.dk) .navbar .nav-drawer .drawer-tasks { display: none; }
      @media (max-width: 899px) {
        .studio-shell:has(.dk) .navbar .studio-bar-right > .tasks-btn { display: none; }
        .studio-shell:has(.dk) .navbar .nav-drawer .drawer-tasks { display: flex; }
      }
      .dk.dk-tasks-host { position: relative; }
      .dk.dk-tasks-host[data-tasks-open] > .panes { margin-right: 360px; }
      .dk .tasks-panel { box-sizing: border-box; position: absolute; top: 0; right: 0; bottom: 0; z-index: 30; width: 360px; max-width: 100%; display: flex; flex-direction: column; border-left: 1px solid var(--bark-raised-border); background: var(--bark-raised-background); color: var(--bark-raised-foreground); font-size: 13px; }
      .dk .tasks-panel {
        --task-corner-clip: polygon(0 2px, 2px 2px, 2px 0, calc(100% - 2px) 0,
          calc(100% - 2px) 2px, 100% 2px, 100% calc(100% - 2px),
          calc(100% - 2px) calc(100% - 2px), calc(100% - 2px) 100%, 2px 100%,
          2px calc(100% - 2px), 0 calc(100% - 2px));
      }
      .dk .tasks-panel, .dk .tasks-panel :is(button, input, textarea, a, summary) { border-radius: var(--bark-corner); corner-shape: var(--bark-knit); }
      .dk .tasks-head { display: flex; align-items: center; gap: 4px; min-height: 49px; padding: 9px 12px 7px 20px; }
      .dk .tasks-head:has(.tasks-crumbs) { padding-left: 12px; border-bottom: 1px solid var(--bark-raised-border); }
      .dk .tasks-head h2 { flex: 1; min-width: 0; margin: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 15px; font-weight: 600; color: var(--bark-raised-foreground); }
      .dk .tasks-crumbs { flex: 1; min-width: 0; display: flex; align-items: center; gap: 4px; font-size: 13px; }
      .dk .tasks-crumbs h2 { font-size: 13px; line-height: 19px; }
      .dk .tasks-crumbs .btn-text { flex: none; padding: 4px; border: 0; background: none; font: inherit; font-weight: 500; color: var(--bark-raised-muted-foreground); cursor: pointer; }
      .dk .tasks-crumb-sep { display: inline-flex; color: var(--bark-raised-muted-foreground); }
      .dk .tasks-panel .icon-btn { flex: none; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; background: none; color: var(--bark-raised-muted-foreground); cursor: pointer; }
      .dk .tasks-panel .icon-btn:hover, .dk .tasks-crumbs .btn-text:hover { background: var(--bark-raised-muted-hover); color: var(--bark-raised-foreground); }
      .dk .tasks-panel .icon-btn[aria-disabled="true"] { opacity: 0.45; cursor: default; }
      .dk .tasks-panel .icon-btn[aria-disabled="true"]:hover { background: none; color: var(--bark-raised-muted-foreground); }
      .dk .tasks-panel svg { flex: none; width: 21px; height: 21px; }
      .dk .tasks-panel :is(button, a, summary):focus-visible { outline: 2px solid var(--bark-raised-ring-border); outline-offset: 2px; }
      .dk .tasks-tabs { display: flex; gap: 4px; padding: 2px 12px 13px; border-bottom: 1px solid var(--bark-raised-border); }
      .dk .tasks-tabs button { padding: 6px 8px; border: 0; background: none; font: inherit; font-size: 13px; font-weight: 500; color: var(--bark-raised-foreground); cursor: pointer; }
      .dk .tasks-tabs button:hover { background: var(--bark-raised-muted-hover); }
      .dk .tasks-tabs button[aria-selected="true"] { background: var(--bark-raised-selected); }
      .dk .tasks-body { flex: 1; min-height: 0; overflow: auto; padding: 16px; }
      .dk .tasks-empty { padding: 120px 16px; text-align: center; }
      .dk .tasks-empty h3 { margin: 0 0 8px; font-size: 13px; font-weight: 600; color: var(--bark-raised-foreground); }
      .dk .tasks-empty p { margin: 0; color: var(--bark-raised-foreground); }
      .dk .tasks-body > .tasks-group { margin: 5px 4px 0; }
      .dk .tasks-body > .tasks-group.tasks-done { margin-top: 40px; }
      .dk .tasks-group > summary { display: flex; align-items: center; width: max-content; list-style: none; font-weight: 500; line-height: 19px; color: var(--bark-raised-muted-foreground); cursor: pointer; }
      .dk .tasks-group > summary::-webkit-details-marker { display: none; }
      .dk .tasks-group > summary svg { margin-left: -2px; }
      .dk .tasks-group:not([open]) > summary svg { rotate: -90deg; }
      .dk .tasks-list { margin: 0; padding: 9px 0 0; list-style: none; }
      .dk .task-row { display: flex; align-items: flex-start; gap: 12px; padding: 8px 0; }
      .dk .task-state { flex: none; display: grid; place-items: center; width: 19px; height: 19px; color: var(--bark-raised-muted-foreground); }
      .dk [data-done] > .task-state { color: var(--bark-raised-success-text); }
      .dk button.task-status { padding: 0; border: 0; background: none; font: inherit; cursor: pointer; }
      .dk button.task-status:hover { color: var(--bark-raised-foreground); }
      .dk .task-refusal, .dk .task-create-error {
        padding: 8px 12px; border-inline-start: 2px solid var(--bark-raised-warning-text);
        background: var(--bark-raised-warning-soft); color: var(--bark-raised-warning-text); overflow-wrap: anywhere;
      }
      .dk .task-refusal { margin: 8px 12px; }
      .dk .tasks-new { flex: none; display: inline-flex; align-items: center; gap: 4px; padding: 4px 8px; border: 0; font: inherit; font-weight: 500; color: var(--bark-raised-foreground); cursor: pointer; }
      .dk .tasks-panel .btn-primary {
        --task-fill: var(--bark-raised-primary);
        display: inline-flex; align-items: center; gap: 4px; padding: 8px 12px; border: 0;
        color: var(--bark-raised-primary-foreground); font: inherit; font-weight: 500; cursor: pointer;
      }
      .dk .tasks-panel .btn-primary:hover { --task-fill: var(--bark-raised-primary-hover); }
      .dk .tasks-panel .btn-primary:active { --task-fill: var(--bark-raised-primary-pressed); }
      .dk .tasks-empty .btn-primary { margin-top: 16px; }
      .dk .task-create { display: flex; flex-direction: column; gap: 12px; padding: 12px; overflow-y: auto; }
      .dk .task-create :is(input:not([type="hidden"]), textarea) {
        --task-fill: var(--bark-sunken-background);
        --task-edge: var(--bark-raised-input);
        --task-edge-width: 1px;
        box-sizing: border-box; min-width: 0; padding: 8px; border: 0;
        color: var(--bark-sunken-foreground); font: inherit;
      }
      .dk .task-create :is(input, textarea)::placeholder { color: var(--bark-sunken-muted-foreground); opacity: 1; }
      .dk .task-create .task-title-input { font-size: 15px; font-weight: 600; }
      .dk .task-create textarea { resize: vertical; }
      .dk .task-tags { display: flex; flex-direction: column; min-width: 0; gap: 8px; margin: 0; padding: 0; border: 0; }
      .dk .task-tags legend { padding: 0 0 4px; font-weight: 500; color: var(--bark-raised-muted-foreground); }
      .dk .task-tag-row { display: grid; grid-template-columns: minmax(0, 1fr) 64px; gap: 6px; }
      .dk .task-tag-rationale { grid-column: 1 / -1; }
      .dk .task-create-error { margin: 0; }
      .dk .task-create-actions { display: flex; justify-content: flex-end; gap: 8px; }
      .dk .task-create-actions .btn-text { padding: 8px 12px; border: 0; font: inherit; font-weight: 500; color: var(--bark-raised-foreground); cursor: pointer; }
      .dk .tasks-panel :is(.tasks-new, .task-create-actions .btn-text):hover { --task-fill: var(--bark-raised-muted-hover); }

      /* Two crossed rectangles fill each stepped box. The focus edge and the
         surface-coloured gap follow the same cut inside the control. */
      .dk .tasks-panel :is(.btn-primary, .tasks-new, .task-create-actions .btn-text, input:not([type="hidden"]), textarea) {
        --task-fill-ink: linear-gradient(var(--task-fill, var(--bark-raised-background)) 0 0);
        --task-gap-ink: linear-gradient(var(--bark-raised-background) 0 0);
        --task-edge-inset: calc(2 * var(--task-edge-width, 0px));
        --task-gap-inset: calc(var(--task-edge-inset) + 2 * var(--task-gap-width, 0px));
        background-color: var(--task-edge, var(--task-fill, var(--bark-raised-background)));
        background-image: var(--task-fill-ink), var(--task-fill-ink), var(--task-gap-ink), var(--task-gap-ink);
        background-position: center;
        background-repeat: no-repeat;
        background-size:
          calc(100% - var(--task-gap-inset) - 4px) calc(100% - var(--task-gap-inset)),
          calc(100% - var(--task-gap-inset)) calc(100% - var(--task-gap-inset) - 4px),
          calc(100% - var(--task-edge-inset) - 4px) calc(100% - var(--task-edge-inset)),
          calc(100% - var(--task-edge-inset)) calc(100% - var(--task-edge-inset) - 4px);
        clip-path: var(--task-corner-clip);
      }
      .dk .tasks-panel :is(.btn-primary, .tasks-new, .task-create-actions .btn-text, input:not([type="hidden"]), textarea):focus-visible {
        --task-edge: var(--bark-raised-ring-border);
        --task-edge-width: 2px;
        --task-gap-width: 2px;
        outline: none;
        box-shadow: none;
      }
      @media (prefers-contrast: more) {
        .dk .tasks-panel, .dk .tasks-tabs, .dk .tasks-head:has(.tasks-crumbs) { border-color: var(--bark-raised-input); }
        .dk .task-create :is(input, textarea):not(:focus-visible) { --task-edge: var(--bark-sunken-foreground); }
        .dk .task-create-error, .dk .task-refusal { color: var(--bark-raised-foreground); }
      }
      @media (forced-colors: active) {
        .dk .tasks-panel :is(.btn-primary, .tasks-new, .task-create-actions .btn-text, input:not([type="hidden"]), textarea) {
          clip-path: none; background-image: none; border: 1px solid ButtonText;
        }
        .dk .tasks-panel :is(.btn-primary, .tasks-new, .task-create-actions .btn-text, input:not([type="hidden"]), textarea):focus-visible {
          outline: 2px solid Highlight; outline-offset: 2px;
        }
      }
      .dk .task-unchecked { box-sizing: border-box; width: 13px; height: 13px; border: 1px solid currentColor; }
      .dk .task-text { flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 9px; }
      .dk .task-title { padding: 0; border: 0; background: none; font: inherit; font-weight: 600; line-height: 19px; text-align: left; color: var(--bark-raised-foreground); overflow-wrap: anywhere; cursor: pointer; }
      .dk .task-title:hover { text-decoration: underline; }
      .dk .task-row[data-done] .task-title { color: var(--bark-raised-muted-foreground); text-decoration: line-through; }
      .dk .task-meta { display: flex; flex-wrap: wrap; gap: 8px; font-size: 13px; line-height: 19px; color: var(--bark-raised-muted-foreground); }
      .dk .task-meta-target { display: inline-flex; align-items: center; gap: 2px; min-width: 0; margin-left: -2px; font-weight: 500; color: var(--bark-raised-foreground); }
      .dk .task-assignee { flex: none; display: grid; place-items: center; width: 25px; height: 25px; background: var(--bark-raised-selected); font-size: 10px; font-weight: 600; color: var(--bark-raised-foreground); }
      .dk .tasks-more { margin: 8px 0 0; color: var(--bark-raised-muted-foreground); }
      .dk .task-view-title { display: flex; align-items: flex-start; gap: 8px; }
      .dk .task-view-title > .task-state { height: 27px; }
      .dk .task-view-title h3 { margin: 0; font-size: 18px; line-height: 27px; font-weight: 600; color: var(--bark-raised-foreground); overflow-wrap: anywhere; }
      .dk .task-description { margin: 12px 0 0; white-space: pre-wrap; overflow-wrap: anywhere; color: var(--bark-raised-foreground); }
      .dk .task-facts { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 8px 16px; margin: 20px 0 0; }
      .dk .task-facts dt { color: var(--bark-raised-muted-foreground); }
      .dk .task-facts dd { margin: 0; overflow-wrap: anywhere; color: var(--bark-raised-foreground); }
      .dk .task-open { display: inline-flex; align-items: center; margin-top: 20px; color: var(--bark-raised-primary); }
      @media (max-width: 900px) {
        .dk.dk-tasks-host[data-tasks-open] > .panes { margin-right: 0; }
        .dk .tasks-panel { box-shadow: 0 0 0 1px var(--bark-raised-input); }
      }
      @media (max-width: 600px) {
        .dk .tasks-panel { left: 0; width: auto; border-left: 0; }
      }
      @media (pointer: coarse) {
        .dk .tasks-panel .icon-btn { width: 44px; height: 44px; }
        .dk .tasks-tabs button, .dk .tasks-crumbs .btn-text, .dk .tasks-group > summary, .dk .task-open, .dk .tasks-new, .dk .tasks-panel .btn-primary, .dk .task-create-actions .btn-text { min-height: 44px; }
        .dk .tasks-tabs button { min-width: 44px; }
        .dk .tasks-crumbs .btn-text { padding: 4px 8px; }
        .dk .task-row { padding: 0; }
        .dk .task-title { min-height: 44px; padding: 12px 0; }
        .dk .task-text { gap: 0; }
        .dk .task-meta { padding-bottom: 8px; }
        .dk .task-row > .task-state { margin-top: 12px; }
        .dk .task-row > .task-assignee { margin-top: 9px; }
      }
    </style>
    """
  end
end
