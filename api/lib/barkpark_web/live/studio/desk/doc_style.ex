defmodule BarkparkWeb.Studio.Desk.DocStyle do
  @moduledoc """
  The desk's document pane, drawn as the TanStack Studio draws it
  (barkpark-studio `app/src/styles.css`), over the Studio's own editor
  markup, which stays as the old Studio has it. Only rules under
  `.dk .dk-edit` are here, so the old Studio is not touched.

  The values are TanStack's, measured from its CSS (the form column
  `.doc-form`, the type label `.kind` and title `h1`, `.field`, its label and
  description, `.input`, the group tabs `.group-tabs [role=tab]`), light and
  dark. Its colours are its own tokens (`--fg`, `--muted`, `--line`, …),
  carried here as `--dk-*` properties on the edit pane; they are written as
  `rgb()` values from its hex.

    * The form is one centred column, 600 px wide, 28 px from the top.
    * Over it, the type's name and the document's title, large (the
      title heading mirrors the title field; the pane's heading is the
      Studio's own). A singleton has no type line, as TanStack's.
    * Group tabs are pills, not underlined.
    * A label is the field's name as written, 13 px, 500; a required
      field's mark is kept for screen readers only, as TanStack shows none.
    * 59 px under each field; 15 px from a label to its input.
    * The title steps down with the pane, not the 600 px column: 27 px at
      600 px and under, 21 px at 464 and under. TanStack queries its
      `.doc-column`; here that is the Studio's `.editor-panel`, already a
      container named `panel` (root.html.heex), as wide as the pane less any
      preview beside it.
    * An input is ringed, not bordered: a 1 px inset ring, darker under the
      pointer, blue with the focus. Generate is TanStack's secondary
      button (35 px, filled, ringed). A focused button, link or tab is
      outlined in the same blue, as TanStack's, not the Studio's green.
    * Under the header, TanStack's title bar: the title, 13 px 600, 50 px;
      85 px with its view tabs under it (Editor and JSON), pills as the
      group tabs.
    * The pane is TanStack's page colour (`--dk-bg`, light and dark), and
      inputs sit on it. In dark, the boxed fields (array, object, code
      list, localized), an array's rows and a chosen reference sit on it
      too, not on the Studio's near-black card.
    * A picked reference is TanStack's card (`.ref-box`, :677, :739-745):
      a 1 px inset ring, 5 px in, the type's tile, the title and the type,
      and one "…" menu with Clear and Replace. bp-reference-picker draws it
      in the edit pane; the menu wears the desk's `.dk-menu`. A target no
      document holds is TanStack's unavailable card (`.preview.unavailable`,
      :1407-1426): "Document unavailable" in the muted error tone, and a
      25 px help icon whose 420 px tip says why on hover or focus.
      Searching, the field has TanStack's Create beside its search
      (`.btn-create`): 35 px, the secondary button's fill and ring, the add
      icon 6 px in. Its "Create…" opens the ways to start under it. Under
      480 px it takes its own row, 33 px, as TanStack's.
    * An empty image is TanStack's bar (`.image-empty-box`, styles.css
      :1894-1898, :1952-1956, :2485-2487): one 43 px box on the upload
      fill, the image icon and "Drag or paste image here", then ghost
      Upload and Select. bp-media-picker draws it for `chrome="bar"`.
      Set, it is TanStack's frame (`.image-preview`, :1899-1907): 270 px
      on the soft fill, the image contained, a 25 px "…" on the glass
      fill 6 px in from the top right.
    * A field's "…" (`Desk.FieldActions`) is TanStack's `.field-actions`
      rule: 25 px, at the field's top right, 25 px in,
      its three dots drawn here (Sanity's ellipsis at 21 px: 2.5 px dots,
      5 px apart), shown under the pointer or the focus and while its menu is open;
      always drawn where nothing hovers, 44 px on a touch phone. Its menu
      opens to its right, above it where the pane leaves no room.
    * A save that did not land (`data-desk-save` "Save failed" or "Save
      cancelled", so "Not saved: <field>" or "Save failed: <reason>") draws
      the form's save status in TanStack's caution words (`.save-state`
      `[data-state=refused]`: `--warn-fg`, 500), at full strength. So do
      two more refusals, each in the tone TanStack gives it:
      "Read-only" (a write this person may not make, such as a checked-out
      asset's metadata: TanStack's caution toast, "read-only for you: the
      change was not saved"; the form's status only ever says it after a
      refused write) and another user's save over edits not saved here
      (`data-desk-conflict`, while the conflict banner is up: TanStack's
      `refused`). Taken in by a form with nothing unsaved, "Updated by
      another user" stays as it was, as do "Saved" and the old Studio.
    * `.dk-field-toast` is the one rule outside the edit pane: the words
      `bp-desk-field-actions.js` shows for a copy or a paste, bottom right
      as TanStack's toasts, over the pane's footer. It is on the page's body, so no patch of the
      form takes it down; out there the desk's `--dk-*` colours do not
      reach it, so it wears the page's own tokens.
  """

  use Phoenix.Component

  def sheet(assigns) do
    ~H"""
    <style>
      .dk .dk-edit {
        --dk-fg: rgb(37 40 55); --dk-muted: rgb(81 88 112); --dk-line: rgb(227 228 232); --dk-input-fg: rgb(13 14 18);
        --dk-selected-fill: rgb(238 238 241); --dk-tab-selected-fg: rgb(99 103 118); --dk-icon-muted: rgb(106 110 125); --dk-tag-x: rgb(102 106 121); --dk-fg-strong: rgb(13 14 18);
        --dk-icon-btn-hover: rgb(246 246 248); --dk-focus-ring: rgb(85 107 252); --dk-input-hover-ring: rgb(187 189 201);
        --dk-danger-text: rgb(189 51 40); --dk-placeholder: rgb(148 153 173);
        --dk-error-muted: rgb(168 85 79); --dk-error-icon: rgb(204 39 25); --dk-tip-shadow: rgba(0, 0, 0, 0.12);
        --dk-upload-fill: rgb(246 246 248); --dk-upload-ring: rgb(219 220 226); --dk-ghost-fg: rgb(56 61 81); --dk-hover-strong: rgb(233 234 238); --dk-glass: rgb(255 255 255 / 0.88);
        --bg: var(--dk-bg); background: var(--bg);
      }
      html[data-theme="dark"] .dk .dk-edit {
        --dk-fg: rgb(228 229 233); --dk-muted: rgb(151 156 176); --dk-line: rgb(61 66 88); --dk-input-fg: rgb(228 229 233);
        --dk-selected-fill: rgb(42 45 63); --dk-tab-selected-fg: rgb(157 159 174); --dk-icon-muted: rgb(147 148 159); --dk-tag-x: rgb(144 145 155); --dk-fg-strong: rgb(255 255 255);
        --dk-icon-btn-hover: rgb(33 35 47); --dk-focus-ring: rgb(89 111 252); --dk-input-hover-ring: rgb(61 66 88);
        --dk-danger-text: rgb(255 123 114); --dk-placeholder: rgb(85 92 117);
        --dk-error-muted: rgb(199 138 133); --dk-error-icon: rgb(248 124 111); --dk-tip-shadow: rgba(0, 0, 0, 0.5);
        --dk-upload-fill: rgb(13 14 18); --dk-upload-ring: rgb(37 40 55); --dk-ghost-fg: rgb(189 191 203); --dk-hover-strong: rgb(42 45 63); --dk-glass: rgb(19 20 27 / 0.85);
      }
      .dk :is(.dk-edit, .dk-docframe) > .doc-title-bar { box-sizing: border-box; height: 50px; flex: none; display: flex; align-items: center; padding: 0 20px; font-size: 13px; line-height: 19px; font-weight: 600; color: var(--dk-head-fg); }
      .dk :is(.dk-edit, .dk-docframe) > .doc-title-bar:has(.view-tabs) { height: 85px; flex-direction: column; align-items: flex-start; justify-content: center; gap: 15px; padding: 2px 12px 0 20px; }
      .dk .dk-edit > .doc-title-bar:not(:has(*)) { display: none; }
      .dk :is(.dk-edit, .dk-docframe) > .doc-title-bar > .title-row { max-width: 100%; display: flex; min-width: 0; }
      .dk .dk-edit > .doc-title-bar .title { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk :is(.dk-edit, .dk-docframe) .view-tabs { display: flex; gap: 4px; margin-left: -8px; }
      .dk .dk-edit .view-tabs [role=tab], .dk .dk-docframe .view-tabs > span { font: inherit; font-size: 13px; font-weight: 500; padding: 3px 8px; border: 0; border-radius: 3px; background: none; color: var(--dk-icon-muted); cursor: pointer; }
      .dk .dk-edit .view-tabs [role=tab]:hover { background: var(--dk-icon-btn-hover); }
      .dk .dk-edit .view-tabs [role=tab][aria-selected="true"], .dk .dk-docframe .view-tabs > .is-on { background: var(--dk-selected-fill); color: var(--dk-tab-selected-fg); }
      html[data-theme="dark"] .dk .dk-edit fieldset.bp-field-array, html[data-theme="dark"] .dk .dk-edit .bp-field-composite, html[data-theme="dark"] .dk .dk-edit .bp-field-codelist, html[data-theme="dark"] .dk .dk-edit .bp-field-localized, html[data-theme="dark"] .dk .dk-edit .bp-array-row, html[data-theme="dark"] .dk .dk-edit .ref-selected { background: var(--dk-bg); }
      html[data-theme="dark"] .dk .dk-docframe .bp-field-composite { background: var(--dk-bg); }
      .dk :is(.dk-edit, .dk-docframe) .editor-body.editor-panel-main { max-width: none; padding: 28px max(20px, calc(50% - 300px)) 161px; }
      .dk :is(.dk-edit, .dk-docframe) .editor-meta { display: block; margin: 0 0 52px; color: var(--dk-muted); font-size: 13px; line-height: 19px; }
      .dk :is(.dk-edit, .dk-docframe) .dk-kind { font-size: 13px; line-height: 19px; color: var(--dk-muted); }
      .dk :is(.dk-edit, .dk-docframe) .dk-big-title { margin: 8px 0 0; font-size: 33px; line-height: 41px; font-weight: 700; color: var(--dk-fg); overflow-wrap: anywhere; }
      .dk .dk-edit[data-desk-document] .dk-kind { display: none; }
      .dk .dk-edit[data-desk-document] .dk-big-title { margin-top: -2px; }
      @container panel (max-width: 600px) { .dk :is(.dk-edit, .dk-docframe) .dk-big-title { font-size: 27px; line-height: 35px; } }
      @container panel (max-width: 464px) { .dk :is(.dk-edit, .dk-docframe) .dk-big-title { font-size: 21px; line-height: 29px; } }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab-bar { gap: 8px; padding: 0; margin: -7px 0 79px; border-bottom: 0; }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab { padding: 3px 8px; margin: 0; border: 0; border-radius: 3px; font-size: 13px; line-height: 19px; font-weight: 500; color: var(--dk-icon-muted); }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab .bp-tab-label { line-height: 19px; }
      .dk .dk-edit .bp-tab:hover { background: var(--dk-icon-btn-hover); color: var(--dk-icon-muted); }
      .dk :is(.dk-edit, .dk-docframe) .bp-tab.is-active { background: var(--dk-selected-fill); color: var(--dk-tab-selected-fg); font-weight: 500; }
      .dk .dk-edit .bp-tab:focus-visible { outline: none; box-shadow: inset 0 0 0 1px var(--dk-focus-ring); }
      .dk :is(.dk-edit, .dk-docframe) .editor-field, .dk .dk-edit .editor-field-self-titled { margin-bottom: 59px; }
      .dk :is(.dk-edit, .dk-docframe) .editor-field-label, .dk :is(.dk-edit, .dk-docframe) .bp-field > legend { display: block; margin: 0 0 15px; padding: 0; font-size: 13px; line-height: 19px; font-weight: 500; letter-spacing: 0; text-transform: none; color: var(--dk-fg); }
      .dk .dk-edit .field-required { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
      .dk .dk-edit .editor-field-description, .dk .dk-edit .bp-field-description { margin: -9px 0 11px; font-size: 13px; line-height: 19px; color: var(--dk-muted); }
      .dk .dk-edit .form-input { height: auto; min-height: 35px; padding: 6px 12px; font-size: 15px; line-height: 23px; color: var(--dk-input-fg); background: var(--bg); border: 0; border-radius: 3px; box-shadow: inset 0 0 0 1px var(--dk-line); }
      .dk .dk-edit textarea.form-input { padding: 6px 12px; line-height: 23px; }
      .dk .dk-edit .form-input::placeholder { color: var(--dk-placeholder); }
      .dk .dk-edit .form-input:hover:not(:focus, :disabled, [readonly]) { box-shadow: inset 0 0 0 1px var(--dk-input-hover-ring); }
      .dk .dk-edit .form-input[readonly] { background: var(--dk-bg-soft); }
      .dk .dk-edit .form-input:focus { outline: none; box-shadow: inset 0 0 0 1px var(--dk-focus-ring); }
      .dk .dk-edit .editor-field.has-error .form-input { box-shadow: inset 0 0 0 1px var(--destructive); }
      .dk .dk-edit button[phx-click="slug-generate"] { box-sizing: border-box; flex: none; height: 35px; padding: 0 12px; border: 0; border-radius: 3px; background: var(--dk-bg-soft); box-shadow: inset 0 0 0 1px var(--dk-btn2-ring); color: var(--dk-btn2-fg); font-size: 13px; line-height: 19px; font-weight: 500; }
      .dk .dk-edit button[phx-click="slug-generate"]:hover:not(:disabled) { background: var(--dk-btn2-hover-bg); box-shadow: inset 0 0 0 1px var(--dk-btn2-hover-ring); color: var(--dk-btn2-hover-fg); }
      .dk .dk-edit :where(button, a, [role=tab], [tabindex]):focus-visible { outline: 1px solid var(--dk-focus-ring); outline-offset: -1px; }
      .dk .dk-edit .field-errors, .dk .dk-edit .field-error { font-size: 13px; color: var(--dk-danger-text); }
      .dk .dk-edit .ref-box { box-sizing: border-box; display: flex; align-items: center; gap: 4px; padding: 5px; border-radius: 3px; box-shadow: inset 0 0 0 1px var(--dk-line); }
      .dk .dk-edit .ref-box:focus-visible { outline: none; box-shadow: 0 0 0 1px var(--dk-focus-ring); }
      .dk .dk-edit .ref-box > .preview { flex: 1; min-width: 0; display: flex; align-items: center; gap: 8px; box-sizing: border-box; min-height: 49px; padding: 5px 8px; border-radius: 3px; font-size: 13px; line-height: 19px; color: var(--dk-fg); }
      .dk .dk-edit .ref-box > .preview > .text { flex: 1; min-width: 0; margin-right: 20px; display: flex; flex-direction: column; }
      .dk .dk-edit .ref-box .t { font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-edit .ref-box .s { margin-top: -2px; color: var(--dk-muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .dk .dk-edit .ref-box .dk-media svg { width: 21px; height: 21px; }
      .dk .dk-edit .ref-box > .menu-wrap { position: relative; flex: none; }
      .dk .dk-edit .ref-box .icon-btn { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: 3px; background: none; color: var(--dk-icon-muted); }
      .dk .dk-edit .ref-box .icon-btn svg { width: 21px; height: 21px; }
      .dk .dk-edit .ref-box .icon-btn:hover { background: var(--dk-icon-btn-hover); }
      .dk .dk-edit .ref-box .icon-btn[aria-expanded="true"] { background: var(--dk-selected-fill); color: var(--dk-fg); }
      .dk .dk-edit .ref-box .ref-menu { position: absolute; z-index: 10; right: 0; top: 30px; display: flex; flex-direction: column; gap: 4px; }
      .dk .dk-edit .ref-box .ref-menu[hidden] { display: none; }
      .dk .dk-edit .ref-box:has(.unavailable) .icon-btn { color: var(--dk-error-muted); }
      .dk .dk-edit .ref-box > .preview.unavailable { gap: 6px; min-height: 35px; padding: 5px 4px; font-size: 15px; line-height: 23px; color: var(--dk-error-muted); }
      .dk .dk-edit .ref-box > .preview.unavailable > .text { flex: 0 1 auto; display: block; }
      .dk .dk-edit .unavailable .help { position: relative; display: inline-flex; color: var(--dk-error-icon); outline: none; }
      .dk .dk-edit .unavailable .help > svg { width: 25px; height: 25px; }
      .dk .dk-edit .unavailable .help .tip { display: none; position: absolute; left: -12px; top: calc(100% + 8px); z-index: 20; width: 420px; padding: 8px 12px; background: var(--dk-bg); color: var(--dk-fg); border-radius: 4px; box-shadow: 0 0 0 1px var(--dk-line), 0 6px 16px var(--dk-tip-shadow); font-size: 13px; line-height: 1.5; }
      .dk .dk-edit .unavailable .help .tip b { display: block; font-weight: 500; }
      .dk .dk-edit .unavailable .help:is(:hover, :focus) .tip { display: block; }
      .dk .dk-edit .unavailable .help[data-dismissed] .tip { display: none; }
      .dk .dk-edit .unavailable .help:focus-visible { outline: 2px solid var(--dk-focus-ring); outline-offset: 2px; }
      @media (max-width: 768px) {
        .dk .dk-edit .ref-box > .preview.unavailable { position: relative; }
        .dk .dk-edit .unavailable .help .tip { left: 0; width: min(420px, 100%); overflow-wrap: anywhere; }
      }
      @media (max-width: 768px) and (pointer: coarse) {
        .dk .dk-edit .unavailable .help { position: static; min-width: 44px; min-height: 44px; align-items: center; justify-content: center; }
      }
      .dk .dk-edit .bp-ref-search-wrap { display: flex; flex-wrap: wrap; gap: 4px; container-type: inline-size; }
      .dk .dk-edit .bp-ref-search-wrap > .bp-ref-search-input { flex: 1; min-width: 0; width: auto; }
      .dk .dk-edit .bp-ref-create { box-sizing: border-box; flex: none; display: inline-flex; align-items: center; gap: 6px; height: 35px; padding: 0 12px 0 6px; border: 0; border-radius: 3px; background: var(--dk-bg-soft); box-shadow: inset 0 0 0 1px var(--dk-btn2-ring); color: var(--dk-btn2-fg); font: inherit; font-size: 13px; font-weight: 500; cursor: pointer; }
      .dk .dk-edit .bp-ref-create:hover { background: var(--dk-btn2-hover-bg); box-shadow: inset 0 0 0 1px var(--dk-btn2-hover-ring); color: var(--dk-btn2-hover-fg); }
      .dk .dk-edit .bp-ref-create > svg { width: 21px; height: 21px; color: var(--dk-btn2-icon); }
      .dk .dk-edit .bp-ref-create-wrap { position: relative; flex: none; }
      .dk .dk-edit .bp-ref-create-wrap > .ref-menu { position: absolute; z-index: 10; right: 0; top: 39px; display: flex; flex-direction: column; gap: 4px; }
      .dk .dk-edit .bp-ref-create-wrap > .ref-menu[hidden] { display: none; }
      @container (max-width: 479px) {
        .dk .dk-edit .bp-ref-search-wrap > :is(.bp-ref-create, .bp-ref-create-wrap) { flex: 1 0 100%; }
        .dk .dk-edit .bp-ref-search-wrap .bp-ref-create { width: 100%; height: 33px; justify-content: center; }
      }
      .dk .dk-edit bp-media-picker[chrome="bar"] { display: block; container-type: inline-size; }
      .dk .dk-edit bp-media-picker:is([data-bar-empty], [data-bar-filled]) .bp-mp-actions { display: none; }
      .dk .dk-edit .bp-mp-bar { box-sizing: border-box; margin: 1px; display: flex; align-items: center; justify-content: space-between; gap: 8px; min-height: 43px; padding: 8px 13px 8px 12px; border-radius: 3px; background: var(--dk-upload-fill); box-shadow: inset 0 0 0 1px var(--dk-upload-ring); font-size: 13px; line-height: 19px; color: var(--dk-muted); }
      .dk .dk-edit .bp-mp-bar:focus-visible { outline: 2px solid var(--dk-focus-ring); outline-offset: 1px; }
      .dk .dk-edit bp-media-picker.bp-mp-drag-over .bp-mp-bar { box-shadow: inset 0 0 0 1px var(--dk-focus-ring); }
      .dk .dk-edit .bp-mp-bar-hint { display: inline-flex; align-items: center; gap: 6px; margin-left: -1px; }
      .dk .dk-edit .bp-mp-bar-actions { display: inline-flex; gap: 4px; }
      .dk .dk-edit .bp-mp-bar button { display: inline-flex; align-items: center; gap: 0; padding: 2px 8px 2px 4px; border: 0; border-radius: 3px; background: none; box-shadow: none; font: inherit; font-size: 13px; line-height: 19px; font-weight: 500; color: var(--dk-ghost-fg); cursor: pointer; }
      .dk .dk-edit .bp-mp-bar button:hover:not(:disabled) { background: var(--dk-hover-strong); }
      .dk .dk-edit .bp-mp-bar svg { flex: none; width: 21px; height: 21px; }
      @container (max-width: 439px) {
        .dk .dk-edit .bp-mp-bar { flex-direction: column; align-items: stretch; gap: 14px; padding: 7px 12px 13px 12px; }
        .dk .dk-edit .bp-mp-bar-actions { display: flex; justify-content: center; }
      }
      .dk .dk-edit .bp-mp-frame { position: relative; display: grid; place-items: center; height: 270px; overflow: hidden; border-radius: 3px; background: var(--dk-bg-soft); }
      .dk .dk-edit .bp-mp-frame:focus-visible { outline: 2px solid var(--dk-focus-ring); outline-offset: 1px; }
      .dk .dk-edit .bp-mp-frame .bp-mp-preview-img { display: block; max-width: 100%; max-height: 270px; object-fit: contain; border: 0; border-radius: 0; background: none; }
      .dk .dk-edit .bp-mp-frame-actions { position: absolute; top: 6px; right: 6px; display: flex; gap: 4px; }
      .dk .dk-edit .bp-mp-options { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: 3px; background: var(--dk-glass); box-shadow: inset 0 0 0 1px var(--dk-line); color: var(--dk-icon-muted); cursor: pointer; }
      .dk .dk-edit .bp-mp-options svg { width: 21px; height: 21px; }
      @media (max-width: 768px) and (pointer: coarse) { .dk .dk-edit .bp-mp-bar button { min-height: 44px; } .dk .dk-edit .bp-mp-options { width: 44px; height: 44px; } }
      .dk .dk-edit .field { position: relative; }
      .dk .dk-edit .field > .field-actions { position: absolute; top: 0; right: 25px; z-index: 2; opacity: 0; }
      .dk .dk-edit .field:is(:hover, :focus-within):not(:has(.field:is(:hover, :focus-within))) > .field-actions, .dk .dk-edit .field > .field-actions:focus-within, .dk .dk-edit .field > .field-actions:has(> [aria-expanded="true"]) { opacity: 1; }
      .dk .dk-edit .field-actions > .icon-btn { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; margin: 0; padding: 0; border: 0; border-radius: 3px; background: none; color: var(--dk-icon-muted); cursor: pointer; }
      .dk .dk-edit .field-actions > .icon-btn::before { content: ""; width: 2.5px; height: 2.5px; border-radius: 50%; background: currentColor; box-shadow: -5px 0 currentColor, 5px 0 currentColor; }
      .dk .dk-edit .field-actions > .icon-btn:hover { background: var(--dk-icon-btn-hover); }
      .dk .dk-edit .field > button.change-bar { position: absolute; top: 34px; bottom: 0; right: -5px; width: 1px; padding: 0; border: 0; border-radius: .5px; background: var(--dk-caution-dot); opacity: .5; cursor: pointer; }
      .dk .dk-edit .field > button.change-bar:is(:hover, :focus-visible), .dk .dk-edit .field:focus-within > button.change-bar { opacity: 1; outline: none; }
      .dk .dk-edit .field > button.change-bar::before { content: ""; position: absolute; top: 0; bottom: 0; left: -7px; width: 15px; }
      .dk .dk-edit .field-actions > .icon-btn[aria-expanded="true"] { background: var(--dk-selected-fill); color: var(--dk-fg); }
      .dk .dk-edit .dk-field-menu { inset: auto; margin: 4px; min-width: 0; position-anchor: --dk-field-actions; position-area: right center; position-try-fallbacks: top; }
      .dk .dk-edit:is([data-desk-save="Save failed"], [data-desk-save="Save cancelled"], [data-desk-save="Read-only"], [data-desk-conflict]) .editor-actions .save-status { color: var(--dk-warn-fg); font-weight: 500; opacity: 1; }
      @media (hover: none) { .dk .dk-edit .field > .field-actions { opacity: 1; } }
      @media (max-width: 768px) and (pointer: coarse) { .dk .dk-edit .field > .field-actions { top: -10px; right: 44px; } .dk .dk-edit .field-actions > .icon-btn { width: 44px; height: 44px; } }
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.TagsStyle.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.CodelistStyle.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.DatetimeStyle.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.LocalizedStyle.css()) %>
      .dk-field-toast { box-sizing: border-box; inset: auto 16px 56px auto; margin: 0; max-width: min(420px, calc(100vw - 32px)); padding: 10px 14px; border: 0; border-radius: 6px; background: var(--surface-raised); color: var(--text); box-shadow: 0 0 0 0.5px rgba(110, 116, 142, 0.3), 0 3px 5px -2px rgba(114, 120, 146, 0.1), 0 6px 10px 0 rgba(114, 120, 146, 0.07), 0 1px 18px 1px rgba(114, 120, 146, 0.06); font-size: 13px; line-height: 19px; }
      .dk-field-toast strong { display: block; font-weight: 600; }
      .dk-field-toast[data-tone="critical"] { box-shadow: inset 3px 0 0 var(--danger), 0 0 0 0.5px rgba(110, 116, 142, 0.3), 0 6px 10px 0 rgba(114, 120, 146, 0.07); }
      .dk-field-toast[data-tone="caution"] { box-shadow: inset 3px 0 0 var(--warn), 0 0 0 0.5px rgba(110, 116, 142, 0.3), 0 6px 10px 0 rgba(114, 120, 146, 0.07); }
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.Fieldsets.css()) %>
      <%= Phoenix.HTML.raw(BarkparkWeb.Studio.Desk.ArrayItemStyle.css()) %>
    </style>
    """
  end
end
