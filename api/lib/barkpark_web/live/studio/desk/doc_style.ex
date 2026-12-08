defmodule BarkparkWeb.Studio.Desk.DocStyle do
  @moduledoc """
  Desk document forms, field controls and read-only previews use BarkUI.
  The form stays centred at up to 600 px and follows the editor pane's width.
  Field-action toasts live on the body so form patches keep them visible.
  """

  use Phoenix.Component

  def sheet(assigns) do
    ~H"""
    <style>
      .dk .dk-edit { --bg: var(--bark-base-background); background: var(--bg); }
      .dk :is(.dk-edit, .dk-docframe) > .doc-title-bar { box-sizing: border-box; height: 50px; flex: none; display: flex; align-items: center; padding: 0 20px; font-size: 13px; line-height: 19px; font-weight: 600; color: var(--bark-base-foreground); }
      .dk :is(.dk-edit, .dk-docframe) > .doc-title-bar:has(.view-tabs) { height: 85px; flex-direction: column; align-items: flex-start; justify-content: center; gap: 15px; padding: 2px 12px 0 20px; }
      .dk .dk-edit > .doc-title-bar:not(:has(*)) { display: none; }
      .dk :is(.dk-edit, .dk-docframe) > .doc-title-bar > .title-row { max-width: 100%; display: flex; min-width: 0; }
      .dk .dk-edit > .doc-title-bar .title { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk :is(.dk-edit, .dk-docframe) .view-tabs { display: flex; gap: 4px; margin-left: -8px; }
      .dk .dk-edit .view-tabs [role=tab], .dk .dk-docframe .view-tabs > span { font: inherit; font-size: 13px; font-weight: 500; padding: 3px 8px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-edit .view-tabs [role=tab]:hover { background: var(--bark-base-muted-hover); }
      .dk .dk-edit .view-tabs [role=tab][aria-selected="true"], .dk .dk-docframe .view-tabs > .is-on { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-edit fieldset.bp-field-array, .dk .dk-edit .bp-field-composite, .dk .dk-edit .bp-field-codelist, .dk .dk-edit .bp-field-localized, .dk .dk-edit .bp-array-row, .dk .dk-edit .ref-selected { background: var(--bark-base-background); }
      .dk .dk-docframe .bp-field-composite { background: var(--bark-base-background); }
      .dk :is(.dk-edit, .dk-docframe) .editor-body.editor-panel-main { max-width: none; padding: 28px max(20px, calc(50% - 300px)) 161px; }
      .dk :is(.dk-edit, .dk-docframe) .editor-meta { display: block; margin: 0 0 52px; color: var(--bark-base-muted-foreground); font-size: 13px; line-height: 19px; }
      .dk :is(.dk-edit, .dk-docframe) .dk-kind { font-size: 13px; line-height: 19px; color: var(--bark-base-muted-foreground); }
      .dk :is(.dk-edit, .dk-docframe) .dk-big-title { margin: 8px 0 0; font-size: 33px; line-height: 41px; font-weight: 700; color: var(--bark-base-foreground); overflow-wrap: anywhere; }
      .dk .dk-edit[data-desk-document] .dk-kind { display: none; }
      .dk .dk-edit[data-desk-document] .dk-big-title { margin-top: -2px; }
      @container panel (max-width: 600px) { .dk :is(.dk-edit, .dk-docframe) .dk-big-title { font-size: 27px; line-height: 35px; } }
      @container panel (max-width: 464px) { .dk :is(.dk-edit, .dk-docframe) .dk-big-title { font-size: 21px; line-height: 29px; } }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab-bar { gap: 8px; padding: 0; margin: -7px 0 79px; border-bottom: 0; }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab { padding: 3px 8px; margin: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); font-size: 13px; line-height: 19px; font-weight: 500; color: var(--bark-base-muted-foreground); }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab .bp-tab-label { line-height: 19px; }
      .dk .dk-edit .bp-tab:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-muted-foreground); }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab.is-active { background: var(--bark-base-selected); color: var(--bark-base-foreground); font-weight: 500; }
      .dk :is(.dk-edit, .dk-docframe) .editor-field, .dk .dk-edit .editor-field-self-titled { margin-bottom: 59px; }
      .dk :is(.dk-edit, .dk-docframe) .editor-field-label, .dk :is(.dk-edit, .dk-docframe) .bp-field > legend { display: block; margin: 0 0 15px; padding: 0; font-size: 13px; line-height: 19px; font-weight: 500; letter-spacing: 0; text-transform: none; color: var(--bark-base-foreground); }
      .dk .dk-edit .field-required { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
      .dk .dk-edit .editor-field-description, .dk .dk-edit .bp-field-description { margin: -9px 0 11px; font-size: 13px; line-height: 19px; color: var(--bark-base-muted-foreground); }
      .dk .dk-edit .form-input { height: auto; min-height: 35px; padding: 6px 12px; font-size: 15px; line-height: 23px; color: var(--bark-base-foreground); background: var(--bg); border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-edit textarea.form-input { padding: 6px 12px; line-height: 23px; }
      .dk .dk-edit .form-input::placeholder { color: var(--bark-base-muted-foreground); }
      .dk .dk-edit .form-input:hover:not(:focus, :disabled, [readonly]) { box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-edit .form-input[readonly] { background: var(--bark-base-muted); }
      .dk .dk-edit .form-input:focus { outline: none; box-shadow: inset 0 0 0 1px var(--bark-base-ring-border); }
      .dk .dk-edit .editor-field.has-error .form-input { box-shadow: inset 0 0 0 1px var(--bark-base-danger-text); }
      .dk .dk-edit button[phx-click="slug-generate"] { box-sizing: border-box; flex: none; height: 35px; padding: 0 12px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-muted); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-foreground); font-size: 13px; line-height: 19px; font-weight: 500; }
      .dk .dk-edit button[phx-click="slug-generate"]:hover:not(:disabled) { background: var(--bark-base-muted-hover); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-foreground); }
      .dk .dk-edit .field-errors, .dk .dk-edit .field-error { font-size: 13px; color: var(--bark-base-danger-text); }
      .dk .dk-edit .ref-box { box-sizing: border-box; display: flex; align-items: center; gap: 4px; padding: 5px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-edit .ref-box > .preview { flex: 1; min-width: 0; display: flex; align-items: center; gap: 8px; box-sizing: border-box; min-height: 49px; padding: 5px 8px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); font-size: 13px; line-height: 19px; color: var(--bark-base-foreground); }
      .dk .dk-edit .ref-box > .preview > .text { flex: 1; min-width: 0; margin-right: 20px; display: flex; flex-direction: column; }
      .dk .dk-edit .ref-box .t { font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-edit .ref-box .s { margin-top: -2px; color: var(--bark-base-muted-foreground); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-edit .ref-box .dk-media svg { width: 21px; height: 21px; }
      .dk .dk-edit .ref-box > .menu-wrap { position: relative; flex: none; }
      .dk .dk-edit .ref-box .icon-btn { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); }
      .dk .dk-edit .ref-box .icon-btn svg { width: 21px; height: 21px; }
      .dk .dk-edit .ref-box .icon-btn:hover { background: var(--bark-base-muted-hover); }
      .dk .dk-edit .ref-box .icon-btn[aria-expanded="true"] { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-edit .ref-box .ref-menu { position: absolute; z-index: 10; right: 0; top: 30px; display: flex; flex-direction: column; gap: 4px; }
      .dk .dk-edit .ref-box .ref-menu[hidden] { display: none; }
      .dk .dk-edit .ref-box:has(.unavailable) .icon-btn { color: var(--bark-base-danger-text); }
      .dk .dk-edit .ref-box > .preview.unavailable { gap: 6px; min-height: 35px; padding: 5px 4px; font-size: 15px; line-height: 23px; color: var(--bark-base-danger-text); }
      .dk .dk-edit .ref-box > .preview.unavailable > .text { flex: 0 1 auto; display: block; }
      .dk .dk-edit .unavailable .help { position: relative; display: inline-flex; color: var(--bark-base-danger-text); outline: none; }
      .dk .dk-edit .unavailable .help > svg { width: 25px; height: 25px; }
      .dk .dk-edit .unavailable .help .tip { display: none; position: absolute; left: -12px; top: calc(100% + 8px); z-index: 20; width: 420px; padding: 8px 12px; background: var(--bark-base-background); color: var(--bark-base-foreground); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); box-shadow: 0 0 0 1px var(--bark-base-input), 0 6px 16px color-mix(in srgb, var(--bark-base-foreground) 16%, transparent); font-size: 13px; line-height: 1.5; }
      .dk .dk-edit .unavailable .help .tip b { display: block; font-weight: 500; }
      .dk .dk-edit .unavailable .help:is(:hover, :focus) .tip { display: block; }
      .dk .dk-edit .unavailable .help[data-dismissed] .tip { display: none; }
      @media (max-width: 768px) {
        .dk .dk-edit .ref-box > .preview.unavailable { position: relative; }
        .dk .dk-edit .unavailable .help .tip { left: 0; width: min(420px, 100%); overflow-wrap: anywhere; }
      }
      @media (max-width: 768px) and (pointer: coarse) {
        .dk .dk-edit .unavailable .help { position: static; min-width: 44px; min-height: 44px; align-items: center; justify-content: center; }
      }
      .dk .dk-edit bp-media-picker[chrome="bar"] { display: block; container-type: inline-size; }
      .dk .dk-edit bp-media-picker:is([data-bar-empty], [data-bar-filled]) .bp-mp-actions { display: none; }
      .dk .dk-edit .bp-mp-bar { box-sizing: border-box; margin: 1px; display: flex; align-items: center; justify-content: space-between; gap: 8px; min-height: 43px; padding: 8px 13px 8px 12px; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-sunken-background); box-shadow: inset 0 0 0 1px var(--bark-base-input); font-size: 13px; line-height: 19px; color: var(--bark-base-muted-foreground); }
      .dk .dk-edit bp-media-picker.bp-mp-drag-over .bp-mp-bar { box-shadow: inset 0 0 0 1px var(--bark-base-ring-border); }
      .dk .dk-edit .bp-mp-bar-hint { color: var(--bark-sunken-foreground); display: inline-flex; align-items: center; gap: 6px; margin-left: -1px; }
      .dk .dk-edit .bp-mp-bar-actions { display: inline-flex; gap: 4px; }
      .dk .dk-edit .bp-mp-bar button { display: inline-flex; align-items: center; gap: 0; padding: 2px 8px 2px 4px; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; box-shadow: none; font: inherit; font-size: 13px; line-height: 19px; font-weight: 500; color: var(--bark-base-foreground); cursor: pointer; }
      .dk .dk-edit .bp-mp-bar button:hover:not(:disabled) { background: var(--bark-base-muted-pressed); }
      /* The shared editor and media picker render their controls independently. */
      .dk :is(.dk-edit, .dk-docframe) :is(bp-rich-text-editor, .bp-rte-btn, .bp-mp-empty, .bp-mp-upload, .bp-mp-browse) {
        border-radius: var(--bark-corner);
        corner-shape: var(--bark-knit);
      }
      .dk .dk-edit :is(bp-rich-text-editor, .bp-mp-empty, .bp-mp-upload, .bp-mp-browse) {
        border-color: var(--bark-base-input);
      }
      .dk .dk-edit .bp-mp-bar svg { flex: none; width: 21px; height: 21px; }
      @container (max-width: 439px) {
        .dk .dk-edit .bp-mp-bar { flex-direction: column; align-items: stretch; gap: 14px; padding: 7px 12px 13px 12px; }
        .dk .dk-edit .bp-mp-bar-actions { display: flex; justify-content: center; }
      }
      .dk .dk-edit .bp-mp-frame { position: relative; display: grid; place-items: center; height: 270px; overflow: hidden; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-muted); }
      .dk .dk-edit .bp-mp-frame .bp-mp-preview-img { display: block; max-width: 100%; max-height: 270px; object-fit: contain; border: 0; border-radius: 0; background: none; }
      .dk .dk-edit .bp-mp-frame-actions { position: absolute; top: 6px; right: 6px; display: flex; gap: 4px; }
      .dk .dk-edit .bp-mp-options { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-edit .bp-mp-options svg { width: 21px; height: 21px; }
      @media (max-width: 768px) and (pointer: coarse) { .dk .dk-edit .bp-mp-bar button { min-height: 44px; } .dk .dk-edit .bp-mp-options { width: 44px; height: 44px; } }
      .dk .dk-edit .field { position: relative; }
      .dk .dk-edit .field > .field-actions { position: absolute; top: 0; right: 25px; z-index: 2; opacity: 0; }
      .dk .dk-edit .field:is(:hover, :focus-within):not(:has(.field:is(:hover, :focus-within))) > .field-actions, .dk .dk-edit .field > .field-actions:focus-within, .dk .dk-edit .field > .field-actions:has(> [aria-expanded="true"]) { opacity: 1; }
      .dk .dk-edit .field-actions > .icon-btn { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; margin: 0; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-edit .field-actions > .icon-btn::before { content: ""; width: 2.5px; height: 2.5px; border-radius: 50%; background: currentColor; box-shadow: -5px 0 currentColor, 5px 0 currentColor; }
      .dk .dk-edit .field-actions > .icon-btn:hover { background: var(--bark-base-muted-hover); }
      .dk .dk-edit .field > button.change-bar { position: absolute; top: 34px; bottom: 0; right: -5px; width: 1px; padding: 0; border: 0; border-radius: 0; background: var(--bark-base-warning-text); opacity: .5; cursor: pointer; }
      .dk .dk-edit .field > button.change-bar:is(:hover, :focus-visible), .dk .dk-edit .field:focus-within > button.change-bar { opacity: 1; outline: none; }
      .dk .dk-edit .field > button.change-bar::before { content: ""; position: absolute; top: 0; bottom: 0; left: -7px; width: 15px; }
      .dk .dk-edit .field-actions > .icon-btn[aria-expanded="true"] { background: var(--bark-base-selected); color: var(--bark-base-foreground); }
      .dk .dk-edit .dk-field-menu { inset: auto; margin: 4px; min-width: 0; position-anchor: --dk-field-actions; position-area: right center; position-try-fallbacks: top; }
      .dk .dk-edit:is([data-desk-save="Save failed"], [data-desk-save="Save cancelled"], [data-desk-save="Read-only"], [data-desk-conflict]) .editor-actions .save-status { color: var(--bark-base-warning-text); font-weight: 500; opacity: 1; }
      @media (hover: none) { .dk .dk-edit .field > .field-actions { opacity: 1; } }
      @media (max-width: 768px) and (pointer: coarse) { .dk .dk-edit .field > .field-actions { top: -10px; right: 44px; } .dk .dk-edit .field-actions > .icon-btn { width: 44px; height: 44px; } }
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.TagsStyle.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.CodelistStyle.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.DatetimeStyle.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.LocalizedStyle.css()) %>
      .dk-field-toast { box-sizing: border-box; inset: auto 16px 56px auto; margin: 0; max-width: min(420px, calc(100vw - 32px)); padding: 10px 14px; border: 1px solid var(--bark-raised-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); color: var(--bark-raised-foreground); font-size: 13px; line-height: 19px; }
      .dk-field-toast strong { display: block; font-weight: 600; }
      .dk-field-toast[data-tone="caution"] strong { color: var(--bark-raised-warning-text); }
      .dk-field-toast[data-tone="warning"], .dk-comment-warning:not(:empty) { border: 1px solid var(--bark-raised-warning-text); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-warning-soft); color: var(--bark-raised-warning-text); }
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.Fieldsets.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.ArrayItemStyle.css()) %>
    </style>
    """
  end
end
