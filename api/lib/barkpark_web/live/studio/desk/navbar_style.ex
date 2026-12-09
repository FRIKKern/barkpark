defmodule BarkparkWeb.Studio.Desk.NavbarStyle do
  @moduledoc "BarkUI styling for the Studio navigation and its popovers."
  use Phoenix.Component

  def sheet(assigns) do
    ~H"""
    <style>
      #studio-bar.navbar {
        --dk-nav-bg: var(--bark-base-background);
        --dk-nav-border: var(--bark-base-input);
        --dk-nav-fg: var(--bark-base-foreground);
        --dk-nav-hover: var(--bark-base-muted-hover);
        --dk-nav-hover-fg: var(--bark-base-foreground);
        --dk-nav-selected: var(--bark-base-selected);
        --dk-nav-selected-fg: var(--bark-base-foreground);
        --dk-nav-focus: var(--bark-base-foreground);
        display: grid;
        /* Keep the right-hand controls inside the bar at the tab breakpoint. */
        grid-template-columns: minmax(0, 1fr) auto minmax(max-content, 1fr);
        gap: 8px;
        height: 52px;
        min-height: 52px;
        padding: 0 12px;
        font-size: 13px;
        line-height: 19px;
        font-weight: 500;
        background: var(--dk-nav-bg);
        color: var(--dk-nav-fg);
        border-bottom: 1px solid var(--dk-nav-border);
      }
      #studio-bar.navbar[data-corner="square"],
      #studio-bar.navbar[data-corner="square"] :where(*, *::before, *::after) {
        --bark-corner: 0px;
        --bark-corner-step: 0px;
        border-radius: var(--bark-corner);
      }
      #studio-bar.navbar .dk {
        --dk-bg: var(--bark-raised-background);
        --dk-fg: var(--bark-raised-foreground);
        --dk-muted: var(--bark-raised-foreground);
        --dk-border: var(--bark-raised-border);
        --dk-icon-muted: var(--bark-raised-foreground);
        --dk-icon-hover: var(--bark-raised-muted-hover);
        --dk-selected: var(--bark-raised-selected);
        --dk-on-selected: var(--bark-raised-foreground);
        --dk-menu-fg: var(--bark-raised-foreground);
        --dk-menu-hover-fg: var(--bark-raised-foreground);
        --dk-menu-hover-icon: var(--bark-raised-foreground);
        --dk-menu-danger: var(--bark-raised-foreground);
        --dk-menu-danger-icon: var(--bark-raised-foreground);
        --dk-menu-danger-hover: var(--bark-raised-selected);
        --dk-menu-danger-hover-icon: var(--bark-raised-foreground);
        --dk-popover-shadow: 0 0 0 1px var(--bark-raised-input);
        --dk-backdrop: color-mix(in srgb, var(--bark-base-background) 75%, transparent);
        --dk-published: var(--bark-base-success-text);
        --dk-caution-dot: var(--bark-base-warning-text);
      }
      #studio-bar.navbar :is(a, button, input, select):focus-visible {
        outline: 2px solid var(--dk-nav-focus);
        outline-offset: 2px;
        box-shadow: 0 0 0 2px var(--dk-nav-bg);
      }
      #studio-bar.navbar .studio-bar-brand { max-width: 100%; }
      #studio-bar.navbar .studio-bar-right { flex-wrap: nowrap; min-width: 0; }
      #studio-bar.navbar .studio-bar-actions { flex-wrap: nowrap; }
      #studio-bar.navbar #api-tester-token { max-width: 13vw; }
      #studio-bar.navbar .studio-bar-actions-label { color: var(--dk-nav-fg); }
      #studio-bar.navbar :is(.btn, .scope-title) {
        background: var(--dk-nav-bg);
        color: var(--dk-nav-fg);
      }
      #studio-bar.navbar :is(.btn, .scope-title):hover { background: var(--dk-nav-hover); }
      #studio-bar.navbar :is(.scope-avatar, .scope-dataset-badge, .scope-menu-item.is-current) {
        background: var(--dk-nav-selected);
        color: var(--dk-nav-selected-fg);
      }
      #studio-bar.navbar :is(.scope-menu, .dataset-menu) {
        background: var(--bark-raised-background);
        color: var(--bark-raised-foreground);
        border: 1px solid var(--bark-raised-input);
      }
      #studio-bar.navbar .scope-menu :is(button, .scope-menu-col-title, .scope-menu-empty) {
        color: var(--bark-raised-foreground);
      }
      #studio-bar.navbar .scope-menu-dot { background: var(--dk-nav-fg); }
      /* Presence also paints document avatars. Keep the navbar initials on
         BarkUI's contrasting surface even when a profile has a custom hue. */
      #studio-bar.navbar :is(.presence-me, .presence-avatar) {
        background: var(--dk-nav-selected) !important;
        color: var(--dk-nav-selected-fg);
      }
      #studio-bar.navbar .dk-menu { padding: 6px; }
      .studio-bar.navbar .dk-nav { align-items: center; gap: 6px; }
      .studio-bar.navbar .dk-nav-tab {
        width: auto;
        height: auto;
        padding: 4px 8px;
        color: var(--dk-nav-fg);
        text-decoration: none;
      }
      .studio-bar.navbar .dk-nav-more {
        box-sizing: border-box;
        width: 30px;
        height: 30px;
        padding: 0;
        display: grid;
        place-items: center;
        border: 0;
        background: var(--dk-nav-bg);
        color: var(--dk-nav-fg);
        cursor: pointer;
      }
      .studio-bar.navbar .dk-nav-more svg { width: 21px; height: 21px; }
      .studio-bar.navbar :is(.dk-nav-tab, .dk-nav-more):hover { background: var(--dk-nav-hover); }
      .studio-bar.navbar .dk-nav-tab[aria-current] { background: var(--dk-nav-selected); }
      .studio-bar.navbar .dk-nav-more-list {
        box-sizing: border-box;
        min-width: 180px;
        max-width: calc(100vw - 16px);
        max-height: calc(100dvh - 65px);
        padding: 6px;
        overflow: auto;
        background: var(--bark-raised-background);
        color: var(--bark-raised-foreground);
        border: 1px solid var(--bark-raised-input);
        position-try-fallbacks: flip-inline;
      }
      .studio-bar.navbar .dk-nav-more-list .dk-nav-item {
        display: flex;
        justify-content: flex-start;
        width: auto;
        height: auto;
        padding: 6px 10px;
        color: inherit;
        text-decoration: none;
      }
      .studio-bar.navbar .dk-nav-more-list a:hover { background: var(--bark-raised-muted-hover); }
      .studio-bar.navbar .dk-nav-more-list a[aria-current] { background: var(--bark-raised-selected); }
      .studio-bar.navbar .dk-nav-more-list .studio-tab-disabled { cursor: not-allowed; font-style: italic; opacity: 1; }
      @media (pointer: coarse) {
        .studio-bar.navbar .dk-nav-tab { min-height: 44px; }
        .studio-bar.navbar .dk-nav-more { width: 44px; height: 44px; }
        .studio-bar.navbar .dk-nav-more-list .dk-nav-item { min-height: 44px; }
      }
      .studio-bar.navbar .dk-nav-more-list .dk-nav-item.dk-nav-narrow { display: none; }
      @media (max-width: 899px) {
        .studio-bar.navbar .dk-nav-tab { display: none; }
        .studio-bar.navbar .dk-nav-more-list .dk-nav-item.dk-nav-narrow { display: flex; }
      }

      .studio-bar.navbar .studio-bar-brand { gap: 8px; }
      .studio-bar.navbar .logo { flex: none; box-sizing: border-box; width: 25px; height: 25px; display: grid; place-items: center; background: var(--dk-nav-selected); color: var(--dk-nav-selected-fg); font-size: 11px; font-weight: 600; line-height: 1; }
      .studio-bar.navbar .logo + .scope-switcher { margin-left: -4px; }
      .studio-bar.navbar .dk-scope { position: relative; min-width: 0; display: flex; }
      .studio-bar.navbar .scope-button { display: inline-flex; align-items: center; gap: 4px; min-width: 0; max-width: 320px; padding: 3px 6px 3px 8px; border: 0; background: none; font: inherit; font-weight: 500; color: var(--dk-nav-fg); cursor: pointer; }
      .studio-bar.navbar .scope-button:hover, .studio-bar.navbar .scope-switcher:has(.scope-popover:popover-open) .scope-button { background: var(--dk-nav-hover); color: var(--dk-nav-hover-fg); }
      .studio-bar.navbar .scope-button svg { flex: none; width: 17px; height: 17px; color: var(--dk-nav-fg); }
      .studio-bar.navbar .brand-name { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .studio-bar.navbar .scope-popover { box-sizing: border-box; width: 280px; padding: 0; border: 0; background: var(--dk-nav-bg); color: var(--dk-nav-fg); box-shadow: var(--dk-popover-shadow); font-weight: 400; }
      .studio-bar.navbar .scope-popover:popover-open { display: flex; flex-direction: column; }
      .studio-bar.navbar .scope-head { display: flex; flex-direction: column; padding: 20px 20px 16px; }
      .studio-bar.navbar .scope-card { display: flex; align-items: center; gap: 8px; }
      .studio-bar.navbar .scope-card-logo { width: 41px; height: 41px; font-size: 15px; }
      .studio-bar.navbar .scope-card-text { display: flex; flex-direction: column; min-width: 0; padding-top: 4px; }
      .studio-bar.navbar .scope-card-where { margin-bottom: -2px; font-size: 10px; line-height: 15px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .studio-bar.navbar .scope-card-name { font-size: 15px; line-height: 23px; font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .studio-bar.navbar .scope-places { border-top: 1px solid var(--dk-nav-border); padding: 8px 0 4px; max-height: 40vh; overflow-y: auto; }
      .studio-bar.navbar .scope-places section + section { margin-top: 8px; }
      .studio-bar.navbar .scope-places-head { margin: 0; padding: 8px 20px; font-size: 10px; line-height: 15px; font-weight: 500; }
      .studio-bar.navbar .scope-list { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 4px; }
      .studio-bar.navbar .scope-place { display: flex; align-items: center; gap: 8px; box-sizing: border-box; width: calc(100% - 36px); margin: 0 20px 0 16px; padding: 4px; border: 0; background: none; font: inherit; color: inherit; text-align: left; cursor: pointer; }
      .studio-bar.navbar .scope-place:hover:not(:disabled) { background: var(--dk-nav-hover); }
      .studio-bar.navbar .scope-place:disabled { cursor: default; color: var(--dk-nav-fg); }
      .studio-bar.navbar .scope-place[aria-current] { background: var(--dk-nav-selected); color: var(--dk-nav-selected-fg); opacity: 1; }
      .studio-bar.navbar .scope-place svg { flex: none; width: 21px; height: 21px; }
      .studio-bar.navbar .scope-place-icon { flex: none; display: grid; place-items: center; width: 25px; height: 25px; background: var(--dk-nav-selected); color: var(--dk-nav-selected-fg); font-size: 13px; font-weight: 500; }
      .studio-bar.navbar .scope-place-text { display: flex; flex-direction: column; min-width: 0; flex: 1; }
      .studio-bar.navbar .scope-place-title { font-size: 13px; line-height: 16px; font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .studio-bar.navbar .scope-place-sub { font-size: 10px; line-height: 12px; font-weight: 500;  overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .studio-bar.navbar .scope-note { margin: 8px 20px; font-size: 12px; color: var(--dk-nav-fg); }
      .studio-bar.navbar .dk.menu-wrap, .studio-bar.navbar .dk.editor { background: none; display: flex; align-items: center; }
      .studio-bar.navbar .icon-btn { position: relative; box-sizing: border-box; width: 25px; height: 25px; margin: 0; padding: 0; display: grid; place-items: center; border: 0; background: none; color: var(--dk-nav-fg); cursor: pointer; }
      .studio-bar.navbar .icon-btn:hover { background: var(--dk-nav-hover); color: var(--dk-nav-hover-fg); }
      .studio-bar.navbar .icon-btn svg { width: 21px; height: 21px; }
      .studio-bar.navbar .avatar { display: grid; place-items: center; width: 25px; height: 25px; background: var(--dk-selected); color: var(--dk-on-selected); font-size: 10px; font-weight: 600; }
      .studio-bar.navbar .update-dot { position: absolute; top: 2px; right: 2px; width: 6px; height: 6px; background: var(--dk-caution-dot); box-shadow: 0 0 0 1.5px var(--dk-nav-bg); }
      .studio-bar.navbar .update-dot[hidden] { display: none; }
      .studio-bar.navbar .user-menu, .studio-bar.navbar .help-menu { min-width: 220px; font-weight: 400; }
      .studio-bar.navbar .user-head { display: flex; align-items: center; gap: 10px; padding: 8px 12px 10px 8px; }
      .studio-bar.navbar .user-head .avatar { width: 33px; height: 33px; font-size: 12px; }
      .studio-bar.navbar .user-who { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
      .studio-bar.navbar .user-name { font-weight: 500; color: var(--dk-fg); }
      .studio-bar.navbar :is(.user-email, .user-role) { color: var(--dk-muted); font-size: 12px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .studio-bar.navbar .dk-user-signout { display: contents; }
      .studio-bar.navbar .dk-menu-item.spread { justify-content: space-between; }
      .studio-bar.navbar .dk-signout-icon { display: flex; color: var(--dk-icon-muted); }
      .studio-bar.navbar .dk-signout-icon svg { width: 21px; height: 21px; }
      .studio-bar.navbar .dk-menu-item.studio-version { align-items: flex-start; justify-content: space-between; gap: 12px; }
      .studio-bar.navbar .version-text { display: flex; flex-direction: column; text-align: left; }
      .studio-bar.navbar .version-text .muted { margin-top: -2px; color: var(--dk-icon-muted); }
      .studio-bar.navbar .version-badge { padding: 1px 5px; background: var(--bark-raised-muted); color: var(--dk-fg); font-size: 12px; text-decoration: none; }
      .studio-bar.navbar .studio-version[data-update] .version-text .muted { color: var(--dk-nav-fg); }
      .studio-bar.navbar .dk-nav-dialog { box-sizing: border-box; padding: 0; border: 0; background: var(--dk-bg); color: var(--dk-fg); box-shadow: var(--dk-popover-shadow); font-weight: 400; }
      .studio-bar.navbar .dk-nav-dialog::backdrop { background: var(--dk-backdrop); }
      .studio-bar.navbar .version-dialog { width: min(320px, calc(100vw - 32px)); }
      .studio-bar.navbar .whats-new-dialog { width: min(560px, calc(100vw - 32px)); }
      .studio-bar.navbar .dk-nav-dialog header { display: flex; align-items: center; justify-content: space-between; padding: 12px 12px 12px 20px; }
      .studio-bar.navbar .dk-nav-dialog h2 { margin: 0; font-size: 15px; font-weight: 600; }
      .studio-bar.navbar .dk-nav-dialog .dialog-body { padding: 8px 20px; }
      .studio-bar.navbar .version-body { display: flex; flex-direction: column; align-items: center; gap: 16px; padding: 32px 20px 12px; text-align: center; }
      .studio-bar.navbar .version-body p { margin: 0; }
      .studio-bar.navbar .version-logo { width: 56px; height: 56px; font-size: 22px; }
      .studio-bar.navbar .version-name { display: flex; align-items: center; gap: 8px; }
      .studio-bar.navbar .version-state { color: var(--dk-muted); }
      .studio-bar.navbar .dk-nav-dialog footer { display: flex; padding: 12px 20px 16px; }
      .studio-bar.navbar .version-dialog footer .publish { flex: 1; justify-content: center; }
      .studio-bar.navbar .whats-new-foot a { color: var(--dk-fg); text-decoration: none; }
      .studio-bar.navbar .icon-btn.who .who-dot { position: absolute; top: 6px; right: 6px; width: 4px; height: 4px; background: var(--dk-published); box-shadow: 0 0 0 1px var(--dk-nav-bg); }
      .studio-bar.navbar .who-menu { box-sizing: border-box; min-width: 260px; max-width: calc(100vw - 8px); position-try-fallbacks: --dk-who-inside; font-weight: 400; }
      @position-try --dk-who-inside { right: 4px; left: auto; }
      .studio-bar.navbar .who-empty { box-sizing: border-box; display: grid; gap: 2px; width: 260px; margin: -4px; padding: 11px 16px; line-height: 19px; white-space: normal; }
      .studio-bar.navbar .who-empty p { margin: 0; color: var(--dk-muted); }
      .studio-bar.navbar .who-empty p:first-child { color: var(--dk-fg); font-weight: 500; }
      .studio-bar.navbar .who-row { gap: 8px; }
      .studio-bar.navbar .who-row .avatar { flex: none; color: var(--dk-on-selected); }
      .studio-bar.navbar .who-row:disabled { cursor: default; }
      .studio-bar.navbar .who-row:disabled .who-name { color: var(--dk-muted); }
      .studio-bar.navbar .who-name { min-width: 0; overflow: hidden; text-overflow: ellipsis; }
      .studio-bar.navbar .who-doc { flex: none; margin-left: auto; max-width: 140px; overflow: hidden; text-overflow: ellipsis; color: var(--dk-muted); font-size: 12px; font-weight: 400; }
      .studio-bar.navbar :is(.who-menu .who-row:hover, .who-menu:not(:hover) .who-row:focus-visible):not(:disabled) .who-doc { color: inherit; }
      @media (max-width: 599px) {
        .studio-bar.navbar .presence-me-group { display: none; }
      }
      @media (pointer: coarse) {
        .studio-bar.navbar button { min-width: 44px; min-height: 44px; }
        .studio-bar.navbar .icon-btn { width: 44px; height: 44px; }
        .studio-bar.navbar .scope-place { min-height: 44px; }
      }

      #studio-bar.navbar :is(.phx-click-loading, .phx-submit-loading) {
        opacity: 1;
        background: var(--dk-nav-hover);
        color: var(--dk-nav-fg);
        cursor: progress;
      }
      #studio-bar.navbar .btn:disabled {
        opacity: 1;
        background: var(--dk-nav-bg);
        transition: none;
      }
      #studio-bar.navbar .scope-title:is(.phx-click-loading, [aria-busy="true"]) .scope-title-caret {
        color: var(--dk-nav-fg);
      }
    </style>
    """
  end
end
