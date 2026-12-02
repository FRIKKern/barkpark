// bp-reference-picker — Studio reference Web Component (Task #12 WI2 v1).
//
// Typeahead reference picker. Reads `value` (doc id) and `ref-type` — ONE
// type, or several comma-joined (Sanity's `to: [{type}, …]`, Gyldendal parity
// E1.6): a multi-type picker searches across the set (`types=`) and shows the
// type on every hit and on the selected pill.
// (target schema) attributes; optional `dataset` (default "production").
// Search uses `/v1/data/search/:dataset` with optional `type=` filter and
// feeds Barkpark core search intelligence via X-BP-Search-* headers.
// Searches the AUTHORING set (perspective=raw, draft/published pairs
// deduped, drafts badged) — Sanity reference-search semantics, so
// draft-only docs (tasks especially) are pickable.
//
// Selected state renders a Sanity-style pill (.ref-selected) with the
// referenced doc's title and a Remove button. In the desk's edit pane it is
// the TanStack Studio's card instead (.ref-box.ref-row): the type's tile,
// the title and the type, and one "Reference actions" menu with Clear and
// Replace (barkpark-studio RefInput.tsx). The hidden input value
// is always the CANONICAL doc id string (a picked draft stores its id
// without the `drafts.` prefix — Sanity `_ref` semantics; matches v1
// reference-field persistence model) — no JSON, no `_ref`/`_type`
// envelope.
//
// Emits CustomEvent("bp-change", {bubbles:true, detail:{value: docId | ""}})
// caught by BarkparkFieldBridge on the wrapper div.
//
// Contract: docs/studio/web-components.md

// TanStack's icons (barkpark-studio components/icons.tsx: Ellipsis, Trash,
// SyncIcon, Add), drawn at 25 px.
const BP_REF_SVG = '<svg width="25" height="25" viewBox="0 0 25 25" fill="none" xmlns="http://www.w3.org/2000/svg">';
const BP_REF_ICONS = {
  add: BP_REF_SVG.replace("<svg ", '<svg aria-hidden="true" ') + '<path d="M12.5 5V20M5 12.5H20" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/></svg>',
  ellipsis:
    BP_REF_SVG +
    '<path d="M6.5 11C7.33 11 8 11.67 8 12.5C8 13.33 7.33 14 6.5 14C5.67 14 5 13.33 5 12.5C5 11.67 5.67 11 6.5 11Z" fill="currentColor"/>' +
    '<path d="M12.5 11C13.33 11 14 11.67 14 12.5C14 13.33 13.33 14 12.5 14C11.67 14 11 13.33 11 12.5C11 11.67 11.67 11 12.5 11Z" fill="currentColor"/>' +
    '<path d="M18.5 11C19.33 11 20 11.67 20 12.5C20 13.33 19.33 14 18.5 14C17.67 14 17 13.33 17 12.5C17 11.67 17.67 11 18.5 11Z" fill="currentColor"/></svg>',
  trash:
    BP_REF_SVG +
    '<path d="M5 6.5H20M10 6.5V4.5C10 3.95 10.45 3.5 11 3.5H14C14.55 3.5 15 3.95 15 4.5V6.5M12.5 9V17M15.5 9L15 17M9.5 9L10 17M18.5 6.5L17.57 18.58C17.53 19.1 17.1 19.5 16.57 19.5H8.43C7.9 19.5 7.47 19.1 7.43 18.58L6.5 6.5H18.5Z" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/></svg>',
  sync:
    BP_REF_SVG +
    '<path d="M13.5 4.5H12.5C8.08 4.5 4.5 8.08 4.5 12.5C4.5 15.66 6.34 18.4 9 19.7M11.5 20.5H12.5C16.92 20.5 20.5 16.92 20.5 12.5C20.5 9.34 18.66 6.6 16 5.3" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/>' +
    '<path d="M14 17.56L11.5 20.5L14.5 23.06M11 7.44L13.5 4.5L10.5 1.94" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/></svg>',
  // TanStack's HelpCircle: the unavailable card's "why" icon.
  help:
    BP_REF_SVG +
    '<path d="M12.5 13C12.5 11 14 11.5 14 10C14 9.34375 13.5 8.5 12.5 8.5C11.5 8.5 11 9 10.5 9.5M12.5 16V14.5M20.5 12.5C20.5 16.9183 16.9183 20.5 12.5 20.5C8.08172 20.5 4.5 16.9183 4.5 12.5C4.5 8.08172 8.08172 4.5 12.5 4.5C16.9183 4.5 20.5 8.08172 20.5 12.5Z" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/></svg>',
};

function bpRefEsc(s) {
  return String(s || "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/"/g, "&quot;");
}

class BpReferencePicker extends HTMLElement {
  constructor() {
    super();
    this._value = "";
    this._refType = "";
    this._refTypes = [];
    this._dataset = "production";
    this._loading = false;
    this._debounceMs = 350;
    this._debounceTimer = null;
    this._mounted = false;
    this._suggestions = { recent: [], popular: [], nohits: [] };
    this._suggestRecent = [];
    this._suggestPopular = [];
    this._suggestNohits = [];
    this._searchIntel = { clientId: null, parentEventId: null };
    this._lastSearchMatches = [];
    // The id the desk said no document holds (`missing` in desk:ref-targets).
    this._missing = null;
    // One number per typed text: an answer for an older text is dropped, so
    // Enter never picks a result of what the field said before.
    this._searchSeq = 0;
    // ArrowDown while a search is out: Enter then picks its first result.
    this._armed = false;
    // Per-instance dropdown id — an editor can hold SEVERAL reference
    // fields (the task schema has design_doc + parent_id); a shared
    // hardcoded id duplicates DOM ids and breaks LiveView DOM patching.
    BpReferencePicker._seq = (BpReferencePicker._seq || 0) + 1;
    this._listId = "bp-ref-suggest-list-" + BpReferencePicker._seq;
  }

  connectedCallback() {
    if (this._mounted) {
      // Moved in the page: listen again (disconnectedCallback stopped).
      if (this._onTargets) window.addEventListener("phx:desk:ref-targets", this._onTargets);
      if (this._onEscape) window.addEventListener("keydown", this._onEscape);
      return;
    }
    this._mounted = true;
    // Gyldendal parity E7: workspace-locale strings stamped by the server as
    // `data-strings` (JSON); each key falls back to the English literal.
    try {
      this._strings = this.dataset.strings ? JSON.parse(this.dataset.strings) : {};
    } catch (_e) {
      this._strings = {};
    }
    this._value = this.getAttribute("value") || "";
    this._refType = this.getAttribute("ref-type") || "";
    this._refTypes = this._refType
      .split(",")
      .map((t) => t.trim())
      .filter(Boolean);
    this._selectedType = "";
    this._dataset = this.getAttribute("dataset") || "production";
    // Scoped-surface URL prefix ("/w/<ws>/p/<proj>", tsk-url-p2). "" on
    // the flat surface keeps every fetch byte-identical.
    this._scopePrefix = this.getAttribute("scope-prefix") || "";
    // A reference field's GROQ filter (options.filter, task-281dfb5b6e350517):
    // hits are kept only when the filter matches them. Its parameters ride on
    // the wrapper as `data-filter-params`, which LiveView keeps current.
    this._filter = (this.getAttribute("filter") || "").trim();
    // bp-search-intel.js is a sibling script; a surface that loads the picker
    // without it still gets a working picker, only without search telemetry.
    this._searchIntel.clientId = typeof BpSearchIntel === "undefined"
      ? null
      : BpSearchIntel.clientId("documents", this._dataset);
    // The desk's edit pane draws the picked value as TanStack's card.
    this._box = !!(this.closest && this.closest(".dk-edit"));
    this._render();
    if (this._value) this._loadSelectedTitle();
    // The desk sends the targets it reads for the open document, at once and
    // again when one of them changes: the card follows (a rename elsewhere).
    if (this._box) {
      this._onTargets = (e) => this._followTargets((e.detail && e.detail.refs) || []);
      window.addEventListener("phx:desk:ref-targets", this._onTargets);
      // Escape hides an unavailable card's tip until the pointer or the focus
      // comes back to its icon (TanStack's `Unavailable`).
      this._onEscape = (e) => {
        if (e.key !== "Escape") return;
        for (const help of this.querySelectorAll(".unavailable .help")) help.setAttribute("data-dismissed", "");
      };
      window.addEventListener("keydown", this._onEscape);
    }
  }

  // Only the target this field holds now: an answer for a value replaced or
  // cleared meanwhile is dropped. `_served` keeps a slower read of the same
  // document (the mount's own) from painting an older title over it.
  _followTargets(refs) {
    const field = this.getAttribute("data-input-id");
    const held = this._value || (this._prior && this._prior.value);
    const ref = refs.find((r) => r && r.path === field && r.id === held && (r.missing === true || typeof r.title === "string"));
    if (!field || !held || !ref) return;
    // No document holds the id: the card says so (odd-refs.spec.ts J27). A
    // later answer with a title (the document came back) draws it again.
    if (ref.missing === true) {
      this._missing = held;
      if (this._value === held) this._render();
      return;
    }
    if (this._missing === held) this._missing = null;
    this._served = held;
    if (this._prior && !this._value) {
      this._prior.title = ref.title;
      this._prior.type = ref.type || this._prior.type;
      return;
    }
    this._selectedTitle = ref.title;
    this._selectedType = ref.type || this._selectedType;
    this._paintSelected();
  }

  _t(key, fallback) {
    const strings = this._strings || {};
    return typeof strings[key] === "string" ? strings[key] : fallback;
  }

  // A count in the viewer's words: the singular form for one, else the plural
  // with its %{count} slot filled.
  _count(n, oneKey, one, manyKey, many) {
    return n === 1 ? this._t(oneKey, one) : this._t(manyKey, many).replace("%{count}", String(n));
  }

  disconnectedCallback() {
    if (this._onTargets) window.removeEventListener("phx:desk:ref-targets", this._onTargets);
    if (this._onEscape) window.removeEventListener("keydown", this._onEscape);
    if (this._debounceTimer) clearTimeout(this._debounceTimer);
    this._debounceTimer = null;
  }

  _render() {
    // A pick, a Clear, Replace or its Cancel: whatever ArrowDown armed is gone.
    this._armed = false;
    this.replaceChildren();
    if (this._value) {
      if (this._box) this._renderBox();
      else this._renderSelected();
    } else {
      this._renderSearch();
    }
  }

  _renderSelected() {
    const wrap = document.createElement("div");
    wrap.className = "ref-field bp-ref-selected-wrap";

    const pill = document.createElement("div");
    pill.className = "ref-selected";

    const info = document.createElement("div");
    info.className = "ref-selected-info";

    const title = document.createElement("span");
    title.className = "ref-selected-title";
    title.textContent = this._selectedTitle || this._value;
    info.appendChild(title);

    const typeSpan = document.createElement("span");
    typeSpan.className = "ref-selected-type";
    typeSpan.textContent = this._typeLabel();
    info.appendChild(typeSpan);

    pill.appendChild(info);

    const actions = document.createElement("div");
    actions.style.cssText = "display:flex;gap:6px;";

    const change = document.createElement("button");
    change.type = "button";
    change.className = "btn btn-sm";
    change.textContent = this._t("change", "Change");
    change.addEventListener("click", () => this._switchToSearch());
    actions.appendChild(change);
    this._changeButton = change;

    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "btn btn-destructive btn-sm";
    remove.textContent = this._t("remove", "Remove");
    remove.addEventListener("click", () => this._clear());
    actions.appendChild(remove);

    pill.appendChild(actions);
    wrap.appendChild(pill);
    this.appendChild(wrap);
  }

  // TanStack's reference card (RefInput.tsx, RefMenu): a preview row (the
  // type's tile, the title, the type under it) and a "…" button whose menu
  // holds Clear and Replace. Replace is Change (the old pick comes back on
  // Cancel or Escape); Clear is Remove.
  _renderBox() {
    const box = document.createElement("div");
    box.className = "ref-field ref-box ref-row";
    box.tabIndex = -1;

    // The preview opens the document in the next pane, as TanStack's
    // (DocPreview in RefInput.tsx): a link LiveView patches to. A target no
    // document holds has no pane to open: its card says so instead.
    const unavailable = this._missing === this._value;
    const href = unavailable ? null : this._openHref();
    const preview = document.createElement(href ? "a" : "div");
    preview.className = "ref-preview preview";
    if (href) {
      preview.href = href;
      preview.setAttribute("data-phx-link", "patch");
      preview.setAttribute("data-phx-link-state", "push");
      preview.style.textDecoration = "none";
      // The panes can change under a card LiveView never redraws (a split
      // opened or closed, an inspector): the href is read again as the link
      // is reached, before LiveView's own click handler on window.
      const fresh = () => preview.setAttribute("href", this._openHref() || href);
      for (const on of ["pointerdown", "focus", "click", "contextmenu"]) preview.addEventListener(on, fresh);
    }
    const media = document.createElement("span");
    media.className = "dk-media";
    media.setAttribute("aria-hidden", "true");
    media.innerHTML = this._typeIconSvg(this._selectedType || this._refTypes[0] || "") || "";
    const text = document.createElement("span");
    text.className = "text";
    const title = document.createElement("span");
    title.className = "ref-selected-title t";
    title.textContent = this._selectedTitle || this._value;
    const type = document.createElement("span");
    type.className = "ref-selected-type s";
    type.textContent = this._typeLabel();
    text.append(title, type);
    preview.append(media, text);
    const shown = unavailable ? this._unavailablePreview() : preview;

    const wrap = document.createElement("div");
    wrap.className = "menu-wrap";
    const button = document.createElement("button");
    button.type = "button";
    button.className = "icon-btn";
    button.setAttribute("aria-label", this._t("reference_actions", "Reference actions"));
    button.setAttribute("aria-haspopup", "menu");
    button.setAttribute("aria-expanded", "false");
    button.innerHTML = BP_REF_ICONS.ellipsis;

    const menu = document.createElement("div");
    menu.className = "dk-menu ref-menu";
    menu.setAttribute("role", "menu");
    menu.tabIndex = -1;
    menu.hidden = true;
    const item = (label, icon, run, cls) => {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "dk-menu-item" + (cls ? " " + cls : "");
      b.setAttribute("role", "menuitem");
      b.tabIndex = -1;
      b.innerHTML = '<span class="dk-menu-icon" aria-hidden="true">' + icon + "</span>";
      b.append(label);
      b.addEventListener("click", () => {
        close(false);
        run();
      });
      return b;
    };
    menu.append(
      item(this._t("clear", "Clear"), BP_REF_ICONS.trash, () => this._clear(), "danger"),
      item(this._t("replace", "Replace"), BP_REF_ICONS.sync, () => this._switchToSearch())
    );

    const close = this._wireMenu(wrap, button, menu, true);
    wrap.append(button, menu);

    box.append(shown, wrap);
    this.appendChild(box);
    this._changeButton = button;
    this._openLink = href ? preview : null;
  }

  // A button that opens a menu of `[role=menuitem]` buttons beside it, as
  // TanStack's menus: Escape, a click outside and Tab close it, the arrows
  // walk it. `focusMenu`: a click focuses the menu itself, no item lit (the
  // card's RefMenu); otherwise its first item (CreateMenu). The close it
  // returns takes whether to give the button the focus back.
  _wireMenu(wrap, button, menu, focusMenu) {
    const items = () => Array.from(menu.querySelectorAll('[role="menuitem"]'));
    const outside = (e) => {
      if (!wrap.contains(e.target)) close(false);
    };
    const open = (first) => {
      menu.hidden = false;
      button.setAttribute("aria-expanded", "true");
      document.addEventListener("mousedown", outside);
      (first || !focusMenu ? items()[0] : menu).focus();
    };
    const close = (refocus) => {
      if (menu.hidden) return;
      menu.hidden = true;
      button.setAttribute("aria-expanded", "false");
      document.removeEventListener("mousedown", outside);
      if (refocus) button.focus();
    };
    button.addEventListener("click", (e) => (menu.hidden ? open(e.detail === 0) : close(true)));
    button.addEventListener("keydown", (e) => {
      if (e.key === "ArrowDown" && menu.hidden) {
        // Not on to the menu's own arrow keys below: it would move past the first item.
        e.preventDefault();
        e.stopPropagation();
        open(true);
      }
    });
    wrap.addEventListener("keydown", (e) => {
      if (menu.hidden) return;
      const list = items();
      const at = list.indexOf(document.activeElement);
      if (e.key === "Escape") {
        e.preventDefault();
        e.stopPropagation();
        close(true);
      } else if (e.key === "ArrowDown") {
        e.preventDefault();
        list[(at + 1) % list.length].focus();
      } else if (e.key === "ArrowUp") {
        e.preventDefault();
        list[(at - 1 + list.length) % list.length].focus();
      } else if (e.key === "Tab") {
        close(false);
      }
    });
    wrap.addEventListener("focusout", (e) => {
      if (!wrap.contains(e.relatedTarget)) close(false);
    });
    return close;
  }

  // The ways to start a new document of this field's types, as the desk's
  // own Create new offers them (`data-new-choices` on the panes, from
  // `NewDocMenu.all/2`): `[{type, id, title}]`. None outside the desk's edit
  // pane, or for a field the host gave no path (one inside an object or an
  // array), which the desk cannot point a new document's pane at.
  _createChoices() {
    if (!this._box || !this.getAttribute("data-input-id")) return [];
    const host = this.closest && this.closest("[data-new-choices]");
    let all = {};
    try {
      all = JSON.parse((host && host.getAttribute("data-new-choices")) || "{}") || {};
    } catch (_e) {
      all = {};
    }
    return this._refTypes.flatMap((type) =>
      (Array.isArray(all[type]) ? all[type] : []).map((c) => ({ type, id: c.id, title: c.title }))
    );
  }

  // TanStack's Create beside the search (RefSearch in RefInput.tsx): one way
  // to start is one button; several are "Create…", a menu of them. Each is
  // the desk's own Create new (`new-document`, `EditorHost`), opened in the
  // pane after this one, with this field's path and the search text: the
  // page names the field in the new pane's URL (`parentRefPath`) and starts
  // the new document's title from the text.
  _renderCreate(input) {
    const choices = this._createChoices();
    if (!choices.length) return null;
    const paneEl = this.closest("[data-pane-index]");
    const send = (el, choice) => {
      el.setAttribute("phx-click", "new-document");
      el.setAttribute("phx-value-type", choice.type);
      el.setAttribute("phx-value-template", choice.id);
      if (paneEl) el.setAttribute("phx-value-desk-pane", paneEl.getAttribute("data-pane-index"));
      el.setAttribute("phx-value-ref-path", this.getAttribute("data-input-id"));
      // Read as it is pressed, before LiveView's own click handler on window.
      el.addEventListener("click", () => el.setAttribute("phx-value-ref-title", input.value.trim()));
    };
    const button = document.createElement("button");
    button.type = "button";
    button.className = "bp-ref-create";
    button.innerHTML = BP_REF_ICONS.add;
    if (choices.length === 1) {
      button.append(this._t("create", "Create"));
      send(button, choices[0]);
      return button;
    }
    button.append(this._t("create_menu", "Create…"));
    button.setAttribute("aria-haspopup", "menu");
    button.setAttribute("aria-expanded", "false");
    const wrap = document.createElement("div");
    wrap.className = "menu-wrap bp-ref-create-wrap";
    const menu = document.createElement("div");
    menu.className = "dk-menu ref-menu";
    menu.setAttribute("role", "menu");
    menu.tabIndex = -1;
    menu.hidden = true;
    const close = this._wireMenu(wrap, button, menu, false);
    for (const choice of choices) {
      const item = document.createElement("button");
      item.type = "button";
      item.className = "dk-menu-item";
      item.setAttribute("role", "menuitem");
      item.tabIndex = -1;
      item.textContent = choice.title;
      send(item, choice);
      item.addEventListener("click", () => close(false));
      menu.appendChild(item);
    }
    wrap.append(button, menu);
    return wrap;
  }

  // TanStack's card for a reference no document holds (RefInput.tsx
  // `Unavailable`): "Document unavailable", and a help icon whose tip says
  // why on hover or focus. The id sits in a <code> inside the sentence.
  _unavailablePreview() {
    const box = document.createElement("div");
    box.className = "preview unavailable";
    const text = document.createElement("span");
    text.className = "text";
    text.textContent = this._t("unavailable", "Document unavailable");
    const help = document.createElement("span");
    help.className = "help";
    help.tabIndex = 0;
    help.setAttribute("role", "img");
    const notFound = this._t("not_found", "Not found");
    help.setAttribute("aria-label", notFound);
    const tipId = this._listId + "-tip";
    help.setAttribute("aria-describedby", tipId);
    help.innerHTML = BP_REF_ICONS.help;
    const tip = document.createElement("span");
    tip.className = "tip";
    tip.setAttribute("role", "tooltip");
    tip.id = tipId;
    const head = document.createElement("b");
    head.textContent = notFound;
    const sentence = this._t(
      "unavailable_why",
      "The referenced document does not exist (ID: %{id}). You can either remove the reference or replace it with another document."
    );
    const at = sentence.indexOf("%{id}");
    const code = document.createElement("code");
    code.textContent = this._value;
    tip.append(head);
    if (at < 0) tip.append(sentence);
    else tip.append(sentence.slice(0, at), code, sentence.slice(at + "%{id}".length));
    help.appendChild(tip);
    const show = () => help.removeAttribute("data-dismissed");
    help.addEventListener("mouseenter", show);
    help.addEventListener("focus", show);
    box.append(text, help);
    return box;
  }

  // The path that opens the picked document in the pane after this one, in
  // the desk's pane grammar (`Desk.Panes.open_after/4`):
  // `<panes up to this one>;<id>,type=<type>,parentRefPath=<field>`. Pane 0
  // has no segment; a segment holds one pane, and one more per `|` sibling.
  // Null outside a desk pane, or for a field the host gave no path.
  _openHref() {
    const field = this.getAttribute("data-input-id");
    const pane = this.closest && this.closest("[data-pane-index]");
    if (!field || !pane || !this._value) return null;
    const path = window.location.pathname;
    const cut = path.lastIndexOf("/");
    const segments = path.slice(cut + 1).split(";");
    const index = Number(pane.getAttribute("data-pane-index"));
    let keep = 0;
    for (let panes = 0; keep < segments.length && panes < index; keep++) {
      panes += segments[keep].split(/\||%7C/i).length;
    }
    const type = this._selectedType || (this._refTypes.length === 1 ? this._refTypes[0] : "");
    return (
      path.slice(0, cut + 1) +
      // The browser's pathname prints a split's `|` as %7C; the server prints `|`.
      segments.slice(0, keep).join(";").replace(/%7C/gi, "|") +
      ";" +
      encodeURIComponent(this._value) +
      (type ? ",type=" + encodeURIComponent(type) : "") +
      ",parentRefPath=" +
      encodeURIComponent(field)
    );
  }

  // One declared type reads as before; several read as the PICKED type
  // (resolved with the title) until it is known, then the declared set.
  _typeLabel() {
    return this._refTypes.length > 1
      ? (this._selectedType ? this._typeWord(this._selectedType) : this._typeWords().join(" · "))
      : this._typeWord(this._refType);
  }

  // The word a type reads as for people: Studio stamps a {type => word} map
  // (its plugin word or schema title) on the shell (task-a3bedc86f8a6a517).
  // Elsewhere, or for a type it does not list, the type's own name.
  _typeWord(type) {
    if (!this._typeLabelMap) {
      let map = {};
      try {
        const host = this.closest && this.closest("[data-type-labels]");
        map = JSON.parse((host && host.getAttribute("data-type-labels")) || "{}") || {};
      } catch (_e) {
        map = {};
      }
      this._typeLabelMap = map;
    }
    return typeof this._typeLabelMap[type] === "string" ? this._typeLabelMap[type] : type;
  }

  // A type's icon as SVG markup: Studio stamps a {type => svg} map on the
  // shell (task-835fe5219585ca80), built server side from the schema's icon
  // name and the Studio's own icon tables. A type without an icon draws the
  // map's "*" entry, the document icon. Outside Studio there is no map: null.
  _typeIconSvg(type) {
    if (!this._typeIconMap) {
      let map = {};
      try {
        const host = this.closest && this.closest("[data-type-icons]");
        map = JSON.parse((host && host.getAttribute("data-type-icons")) || "{}") || {};
      } catch (_e) {
        map = {};
      }
      this._typeIconMap = map;
    }
    const own = this._typeIconMap[type];
    const svg = typeof own === "string" && own ? own : this._typeIconMap["*"];
    return typeof svg === "string" && svg ? svg : null;
  }

  _typeWords() {
    return this._refTypes.map((type) => this._typeWord(type));
  }

  // A resolved title lands in the pill in place. A full render would replace
  // the Change button a keyboard user may already be on, dropping focus to
  // the page just as the title arrives.
  _paintSelected() {
    // The card changes shape when its target goes missing or comes back.
    if (this._box && !!this.querySelector(".preview.unavailable") !== (this._missing === this._value)) {
      this._render();
      return;
    }
    const title = this.querySelector(".ref-selected-title");
    const type = this.querySelector(".ref-selected-type");
    if (!title || !type) {
      this._render();
      return;
    }
    title.textContent = this._selectedTitle || this._value;
    type.textContent = this._typeLabel();
    const media = this._box && this.querySelector(".ref-box .dk-media");
    if (media) media.innerHTML = this._typeIconSvg(this._selectedType || this._refTypes[0] || "") || "";
    const link = this._box && this.querySelector("a.ref-preview");
    if (link) link.href = this._openHref() || link.href;
  }

  _renderSearch() {
    const wrap = document.createElement("div");
    wrap.className = "ref-field bp-ref-search-wrap";
    wrap.style.cssText = "position:relative;";

    const input = document.createElement("input");
    input.type = "text";
    input.className = "form-input bp-ref-search-input";
    input.placeholder = this._t("search", "Search %{types}…").replace("%{types}", this._refTypes.length ? this._typeWords().join(", ") : this._t("documents", "documents"));
    input.autocomplete = "off";
    // A combobox over the listbox below (task-06efa9925540f212): the input
    // announced as a plain textbox, arrows did nothing, and the options only
    // answered mousedown, so a reference could not be chosen without a mouse.
    input.setAttribute("role", "combobox");
    input.setAttribute("aria-autocomplete", "list");
    input.setAttribute("aria-expanded", "false");
    input.setAttribute("aria-controls", this._listId);
    // A host that shows the field's label beside the picker names the search
    // after it (the Paper canvas field node view).
    const fieldLabel = this.getAttribute("data-field-label");
    if (fieldLabel) input.setAttribute("aria-label", fieldLabel);
    // A host that names a field's input by its path (the desk: `related`,
    // as Sanity's Studio does) hands that id to the search box.
    const inputId = this.getAttribute("data-input-id");
    if (inputId) input.id = inputId;
    // The search box is not a field of the document. Its input and change
    // events stop here: bubbling to the editor form, each keystroke posted
    // phx-change="autosave" and wrote a draft (task-32d983d47299e137). Only a
    // pick or a Remove changes the value, through bp-change.
    input.addEventListener("input", (e) => {
      e.stopPropagation();
      this._armed = false;
      this._onSearchInput(e.target.value);
    });
    input.addEventListener("change", (e) => e.stopPropagation());
    input.addEventListener("focus", () => {
      this._armed = false;
      this._onSearchInput(input.value);
    });
    input.addEventListener("keydown", (e) => {
      if (e.key === "Escape") {
        // The first Escape closes an open list; the next one, after Change,
        // takes the field back to the document it held.
        if (this._prior && (!this._dropdown || this._dropdown.hidden)) {
          e.preventDefault();
          this._cancelChange();
          return;
        }
        this._closeList();
      }
      if (e.key === "ArrowDown") {
        const first = this._options()[0];
        if (first) {
          e.preventDefault();
          first.focus();
        } else if (this._box) {
          // The desk's, as TanStack's: nothing to move to yet, so the first
          // hit is lit as it comes, and Enter picks it.
          e.preventDefault();
          this._armed = true;
        }
      }
      if (e.key === "Enter" && this._box && this._armed) {
        e.preventDefault();
        const first = this._options()[0];
        if (first) first.click();
      }
    });
    wrap.appendChild(input);

    if (this._prior) {
      const cancel = document.createElement("button");
      cancel.type = "button";
      cancel.className = "btn btn-sm bp-ref-cancel";
      cancel.textContent = this._t("cancel", "Cancel");
      cancel.addEventListener("click", () => this._cancelChange());
      wrap.appendChild(cancel);
    }

    const create = this._renderCreate(input);
    if (create) wrap.appendChild(create);

    const dropdown = document.createElement("div");
    dropdown.className = "bp-ref-dropdown";
    dropdown.id = this._listId;
    dropdown.hidden = true;
    dropdown.setAttribute("role", "listbox");
    // Arrows walk the options; Up from the first, and Escape, return to the
    // input. Enter/Space are the options' own click.
    dropdown.addEventListener("keydown", (e) => {
      const options = this._options();
      const at = options.indexOf(e.target);
      if (at < 0) return;
      if (e.key === "ArrowDown" && at < options.length - 1) {
        e.preventDefault();
        options[at + 1].focus();
      } else if (e.key === "ArrowUp") {
        e.preventDefault();
        (at > 0 ? options[at - 1] : input).focus();
      } else if (e.key === "Escape") {
        e.preventDefault();
        this._hideDropdown();
        input.focus();
      }
    });
    wrap.appendChild(dropdown);

    // The result count, for a screen reader (the list itself is silent).
    const status = document.createElement("div");
    status.className = "bp-ref-status";
    status.setAttribute("role", "status");
    status.setAttribute("aria-live", "polite");
    status.style.cssText =
      "position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap;";
    wrap.appendChild(status);

    // The list belongs to the field: once focus leaves the input and its
    // options (Tab, Shift+Tab, a click elsewhere) it closes instead of
    // floating over the fields below (task-99bc7de193ae9efe).
    wrap.addEventListener("focusout", (e) => {
      if (wrap.contains(e.relatedTarget) || this._inHostEditor(e.relatedTarget)) return;
      this._closeList();
    });

    this.appendChild(wrap);
    this._searchWrap = wrap;
    this._searchInput = input;
    this._dropdown = dropdown;
    this._status = status;
  }

  _options() {
    return this._dropdown ? Array.from(this._dropdown.querySelectorAll('[role="option"]')) : [];
  }

  _announce(text) {
    if (this._status) this._status.textContent = text;
  }

  // Change keeps the pick it replaces until a new one lands, so Cancel or
  // Escape can bring it back: the stored value never changed, and nothing
  // is emitted.
  _switchToSearch() {
    this._prior = { value: this._value, title: this._selectedTitle, type: this._selectedType };
    this._value = "";
    this._selectedTitle = "";
    this._render();
    const input = this._searchInput;
    if (!input) return;
    // The desk's Replace, as TanStack's: the current title, selected, so the
    // list shows it and typing starts a new search (refs.spec.ts J08).
    if (this._box && this._prior.title && this._prior.title !== this._prior.value) input.value = this._prior.title;
    input.focus();
    input.select();
  }

  _cancelChange() {
    const prior = this._prior;
    this._prior = null;
    if (!prior) return;
    this._hideDropdown();
    this._value = prior.value;
    this._selectedTitle = prior.title;
    this._selectedType = prior.type;
    this._render();
    this._focusPicked();
  }

  // The pick is back or new: land on the card's link, so Enter opens it (as
  // TanStack's focusPreview); with no link, on the Change or menu button.
  _focusPicked() {
    const to = (this._box && this._openLink) || this._changeButton;
    if (to) to.focus();
  }

  _clear() {
    this._prior = null;
    this._value = "";
    this._selectedTitle = "";
    this._render();
    // Remove took the focused button with it: land on the search input.
    if (this._searchInput) this._searchInput.focus();
    this._emit("");
  }

  _select(doc) {
    this._prior = null;
    const idx = this._lastSearchMatches.findIndex((d) => d.id === doc.id);
    this._recordSearchInteraction(doc.id, idx >= 0 ? idx : null);
    // Store the CANONICAL id even when the picked row is a draft — Sanity's
    // `_ref` semantics: the reference resolves once the target publishes,
    // and never dangles on a `drafts.` id after publish deletes the draft.
    this._value = doc.id.startsWith("drafts.")
      ? doc.id.slice("drafts.".length)
      : doc.id;
    this._selectedTitle = doc.title || doc.id;
    this._selectedType = doc.type || "";
    this._hideDropdown();
    this._render();
    // The picked option is gone from the DOM; keep focus in the field.
    this._focusPicked();
    this._emit(this._value);
  }

  _onSearchInput(term) {
    if (this._debounceTimer) clearTimeout(this._debounceTimer);
    this._searchSeq++;
    // The desk says "Searching…" with no options while a typed text is out,
    // as TanStack's: an option of the old text is never there to pick.
    if (this._box && (term || "").trim()) this._renderWaiting();
    this._debounceTimer = setTimeout(() => this._search(term), this._debounceMs);
  }

  _searchHeaders(opts) {
    opts = opts || {};
    if (typeof BpSearchIntel === "undefined") return { Accept: "application/json" };
    return BpSearchIntel.searchHeaders(this._searchIntel, {
      source: "studio-picker",
      record: opts.record
    });
  }

  _captureSearchEventId(body) {
    if (typeof BpSearchIntel === "undefined") return;
    BpSearchIntel.captureEventId(this._searchIntel, body);
  }

  _recordSearchInteraction(objectId, position) {
    if (typeof BpSearchIntel === "undefined") return;
    BpSearchIntel.trackInteraction(
      "documents",
      this._dataset,
      this._searchIntel,
      objectId,
      position,
      { source: "studio-picker" }
    );
  }

  async _search(term) {
    const t = (term || "").trim();
    const seq = this._searchSeq;

    if (!t) {
      await this._fetchSuggestions("");
      if (seq === this._searchSeq && this._focusInField()) this._renderSuggestDropdown();
      return;
    }

    try {
      const matches = await this._fetchSearchResults(t);
      // An answer that lands after focus left the field must not reopen it;
      // one for a text the field no longer holds is dropped.
      if (seq === this._searchSeq && this._focusInField()) this._renderResultDropdown(matches, t);
    } catch (_e) {
      if (seq === this._searchSeq) this._hideDropdown();
    }
  }

  // Inside the paper canvas the picker sits in a node view, and the editor
  // can take focus back while a search is in flight; that editor is the
  // field's own context, so its answer still lands there.
  _focusInField() {
    const active = document.activeElement;
    return !!(this._searchWrap && this._searchWrap.contains(active)) || this._inHostEditor(active);
  }

  _inHostEditor(el) {
    const editor = this.closest('[contenteditable="true"]');
    return !!(editor && el && editor.contains(el));
  }

  _searchUrl(query) {
    // Sanity-style reference search: the AUTHORING set, not just published.
    // `raw` sees both drafts.* and published rows (most docs in an authoring
    // workspace — tasks especially — only exist as drafts); the fetch path
    // dedupes draft/published pairs of the same doc, draft state preferred.
    // `preview=1`: each hit carries its type's list_preview subtitle,
    // description and media (`_preview`), the text its desk row shows, so
    // editions with one title can be told apart (task-75cb2cac1e875214).
    const params = new URLSearchParams({
      q: query,
      perspective: "raw",
      // A filtered field drops hits after the search, so it searches deeper.
      limit: this._filter ? "100" : "50",
      preview: "1"
    });
    if (this._refTypes.length === 1) params.set("type", this._refTypes[0]);
    else if (this._refTypes.length > 1) params.set("types", this._refTypes.join(","));
    return (
      (this._scopePrefix || "") +
      "/v1/data/search/" +
      encodeURIComponent(this._dataset) +
      "?" +
      params.toString()
    );
  }

  async _fetchSearchResults(query) {
    const res = await fetch(this._searchUrl(query), {
      credentials: "same-origin",
      headers: this._searchHeaders({ record: true })
    });
    if (!res.ok) return [];
    const body = await res.json();
    this._captureSearchEventId(body);
    let docs = body.documents || [];
    if (this._filter) {
      const allowed = await this._filterIds(docs.map((d) => d._id || d.id || "").filter(Boolean));
      docs = docs.filter((d) => allowed.has(d._id || d.id || ""));
    }
    // One row per document: a doc mid-edit exists as BOTH drafts.<id> and
    // <id>; key on the canonical id and prefer the draft row (the authoring
    // state — what Sanity's reference search shows).
    const byCanonical = new Map();
    for (const d of docs) {
      const rawId = d._id || d.id || "";
      if (!rawId) continue;
      const draft = rawId.startsWith("drafts.");
      const canonical = draft ? rawId.slice("drafts.".length) : rawId;
      const prev = byCanonical.get(canonical);
      if (!prev || (draft && !prev.draft)) {
        byCanonical.set(canonical, {
          id: canonical,
          title: d.title || rawId,
          type: d._type || d.type || "",
          draft: draft,
          preview: d._preview || null
        });
      }
    }
    this._lastSearchMatches = this._rank(Array.from(byCanonical.values()), query);
    return this._lastSearchMatches;
  }

  // The desk's order for a typed search, as TanStack's (lib/ref-rank.ts) and
  // Sanity's: the hits whose title has a word starting with each query word
  // first, then by title with numbers in order ("post 2" before "post 10").
  // Elsewhere the server's order stands.
  _rank(hits, query) {
    const terms = this._box ? query.toLowerCase().split(/\s+/).filter(Boolean) : [];
    if (!terms.length) return hits;
    const score = (hit) => {
      const words = hit.title.toLowerCase().split(/[^\p{L}\p{N}]+/u);
      return terms.filter((q) => words.some((w) => w.startsWith(q))).length;
    };
    return hits
      .map((hit) => ({ hit, score: score(hit) }))
      .sort((a, b) => b.score - a.score || a.hit.title.localeCompare(b.hit.title, undefined, { numeric: true }))
      .map((x) => x.hit);
  }

  _filterParams() {
    const host = this.closest("[data-filter-params]");
    const raw = (host && host.getAttribute("data-filter-params")) || this.getAttribute("filter-params") || "{}";
    try {
      const parsed = JSON.parse(raw);
      return parsed && typeof parsed === "object" ? parsed : {};
    } catch (_e) {
      return {};
    }
  }

  // The ids among `ids` the field's filter matches, as one GROQ read on the
  // scoped query endpoint. A failed read keeps none: a filtered field never
  // offers a document the filter was not checked against.
  async _filterIds(ids) {
    if (!ids.length) return new Set();
    const params = new URLSearchParams({
      query: "*[_id in $bpCandidateIds && (" + this._filter + ")]._id",
      perspective: "raw",
      returnQuery: "false"
    });
    params.set("$bpCandidateIds", JSON.stringify(ids));
    for (const [name, value] of Object.entries(this._filterParams())) {
      if (name === "bpCandidateIds") continue;
      params.set("$" + name, JSON.stringify(value === undefined ? null : value));
    }
    const url =
      (this._scopePrefix || "") +
      "/v2025-02-19/data/query/" +
      encodeURIComponent(this._dataset) +
      "?" +
      params.toString();
    try {
      const res = await fetch(url, { credentials: "same-origin" });
      if (!res.ok) return new Set();
      const body = await res.json();
      return new Set(Array.isArray(body.result) ? body.result : []);
    } catch (_e) {
      return new Set();
    }
  }

  async _fetchSuggestions(prefix) {
    const params = new URLSearchParams({ limit: "8" });
    if (prefix) params.set("q", prefix);
    const url =
      (this._scopePrefix || "") +
      "/v1/data/search/" +
      encodeURIComponent(this._dataset) +
      "/suggestions?" +
      params.toString();

    try {
      const res = await fetch(url, {
        credentials: "same-origin",
        headers: this._searchHeaders()
      });
      if (!res.ok) return;
      const data = await res.json();
      this._suggestions = (data && data.result) || {
        recent: [],
        popular: [],
        nohits: []
      };
    } catch (_e) {
      /* optional */
    }
  }

  _renderSuggestDropdown() {
    if (!this._dropdown) return;
    this._dropdown.setAttribute("role", "listbox");
    if (this._searchInput) this._searchInput.removeAttribute("aria-busy");

    const recent = this._suggestions.recent || [];
    const popular = this._suggestions.popular || [];
    const nohits = this._suggestions.nohits || [];

    this._suggestRecent = recent;
    this._suggestPopular = popular;
    this._suggestNohits = nohits;

    if (!recent.length && !popular.length && !nohits.length) {
      this._hideDropdown();
      return;
    }

    let html = "";

    if (recent.length) {
      html +=
        '<div class="bp-ref-suggest-section"><div class="bp-ref-suggest-title">' +
        bpRefEsc(this._t("recent", "Recent")) +
        "</div>" +
        recent.map((item, i) => this._suggestRow(item, "recent", i)).join("") +
        "</div>";
    }

    if (popular.length) {
      html +=
        '<div class="bp-ref-suggest-section"><div class="bp-ref-suggest-title">' +
        bpRefEsc(this._t("popular", "Popular")) +
        "</div>" +
        popular.map((item, i) => this._suggestRow(item, "popular", i, item.count)).join("") +
        "</div>";
    }

    if (nohits.length) {
      html +=
        '<div class="bp-ref-suggest-section"><div class="bp-ref-suggest-title">' +
        bpRefEsc(this._t("no_matches_before", "No matches before")) +
        "</div>" +
        nohits
          .map((item, i) =>
            this._suggestRow({ query: item.query, filters: {} }, "nohits", i, item.count)
          )
          .join("") +
        "</div>";
    }

    this._dropdown.innerHTML = html;
    this._dropdown.hidden = false;
    if (this._searchInput) this._searchInput.setAttribute("aria-expanded", "true");

    this._dropdown.querySelectorAll(".bp-ref-suggest-item").forEach((btn) => {
      // mousedown keeps focus in the picker; click (mouse, Enter, Space) acts.
      btn.addEventListener("mousedown", (e) => e.preventDefault());
      btn.addEventListener("click", () => {
        const section = btn.dataset.section;
        const idx = parseInt(btn.dataset.index, 10);
        let payload = null;
        if (section === "popular") payload = this._suggestPopular[idx];
        else if (section === "recent") payload = this._suggestRecent[idx];
        else if (section === "nohits") {
          const row = this._suggestNohits[idx];
          if (row) payload = { query: row.query, filters: {} };
        }
        if (payload && payload.query) {
          if (this._searchInput) this._searchInput.value = payload.query;
          this._search(payload.query);
        }
      });
    });
  }

  _suggestRow(item, section, index, count) {
    const label = bpRefEsc(item.query || "");
    const meta =
      typeof count === "number"
        ? '<span class="bp-ref-suggest-meta">' +
          bpRefEsc(this._count(count, "one_search", "1 search", "n_searches", "%{count} searches")) +
          "</span>"
        : item.resultCount != null
          ? '<span class="bp-ref-suggest-meta">' +
            bpRefEsc(this._count(item.resultCount, "one_doc", "1 doc", "n_docs", "%{count} docs")) +
            "</span>"
          : "";
    return (
      '<button type="button" class="bp-ref-suggest-item" role="option" data-section="' +
      section +
      '" data-index="' +
      index +
      '"><span class="bp-ref-suggest-label">' +
      label +
      "</span>" +
      meta +
      "</button>"
    );
  }

  // TanStack's waiting state (RefSearch): the list says "Searching…" and
  // holds no options, as a status, not a listbox.
  _renderWaiting() {
    if (!this._dropdown || !this._focusInField()) return;
    const waiting = document.createElement("div");
    waiting.className = "bp-ref-dropdown-empty";
    waiting.textContent = this._t("searching", "Searching…");
    this._dropdown.replaceChildren(waiting);
    this._dropdown.setAttribute("role", "status");
    this._dropdown.hidden = false;
    this._searchInput.setAttribute("aria-expanded", "true");
    this._searchInput.setAttribute("aria-busy", "true");
  }

  _renderResultDropdown(matches, term) {
    if (!this._dropdown) return;
    this._dropdown.replaceChildren();
    this._dropdown.setAttribute("role", matches.length || !this._box ? "listbox" : "status");
    if (this._searchInput) this._searchInput.removeAttribute("aria-busy");

    if (!matches.length) {
      const empty = document.createElement("div");
      empty.className = "bp-ref-dropdown-empty";
      if (this._box) {
        // TanStack's words: No results for “<text>” (odd-refs.spec.ts J27).
        const quoted = document.createElement("b");
        quoted.textContent = this._t("quoted", "“%{query}”").replace("%{query}", term || "");
        empty.append(this._t("no_results_for", "No results for") + " ", quoted);
      } else {
        empty.textContent = this._t("no_matches", "No matches");
      }
      this._dropdown.appendChild(empty);
      // In the desk the list is that status itself: said once, not twice.
      this._announce(this._box ? "" : empty.textContent);
      this._dropdown.hidden = false;
      if (this._searchInput) this._searchInput.setAttribute("aria-expanded", "true");
      return;
    }

    for (const doc of matches) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "bp-ref-dropdown-item";
      btn.setAttribute("role", "option");
      if (!this._renderHitPreview(btn, doc)) this._renderHitTitle(btn, doc);
      if (this._refTypes.length > 1 && doc.type) {
        // Sanity shows the hit's type when a reference may point at several.
        this._appendHitMeta(btn, "bp-ref-suggest-meta bp-ref-hit-type", this._typeWord(doc.type));
      }
      if (doc.draft) {
        // Sanity-style draft indicator on unpublished candidates.
        this._appendHitMeta(btn, "bp-ref-suggest-meta", this._t("draft", "draft"));
      }
      btn.addEventListener("mousedown", (e) => e.preventDefault());
      btn.addEventListener("click", () => this._select(doc));
      this._dropdown.appendChild(btn);
    }

    this._dropdown.hidden = false;
    if (this._searchInput) this._searchInput.setAttribute("aria-expanded", "true");
    this._announce(
      this._count(matches.length, "one_result", "1 result", "n_results", "%{count} results"),
    );
  }

  // A hit with no list preview: the title in the same column a preview's
  // title sits in, so a type word or draft badge after it stands apart at the
  // row's end (task-522073bdad4a7ad2: main drew "RettsdataVirksomhet").
  _renderHitTitle(btn, doc) {
    const main = document.createElement("span");
    main.className = "bp-ref-hit-main";
    const title = document.createElement("span");
    title.className = "bp-ref-hit-title";
    title.textContent = doc.title || doc.id;
    main.appendChild(title);
    btn.appendChild(main);
  }

  // A trailing word on a hit row (its type, a draft badge). The space before
  // it does not render inside the flex row; it keeps the row's text and its
  // accessible name as separate words.
  _appendHitMeta(btn, className, text) {
    const span = document.createElement("span");
    span.className = className;
    span.textContent = text;
    btn.appendChild(document.createTextNode(" "));
    btn.appendChild(span);
  }

  // A hit whose type declares a list preview reads like its desk row: the
  // thumbnail, the title, then the subtitle and description lines. Returns
  // false when the hit carries none, so the row stays the bare title.
  // A hit with no media draws its type's icon in the media box, as Sanity
  // does (task-835fe5219585ca80): the document icon when the type has none.
  _renderHitPreview(btn, doc) {
    const p = doc.preview || {};
    const icon = p.media ? null : this._typeIconSvg(doc.type || this._refType);
    if (!(p.subtitle || p.description || p.media || icon)) return false;
    btn.classList.add("bp-ref-hit");
    if (p.media) {
      const media = document.createElement("span");
      media.className = "bp-ref-hit-media";
      media.setAttribute("aria-hidden", "true");
      const img = document.createElement("img");
      img.src = p.media;
      img.alt = "";
      img.loading = "lazy";
      media.appendChild(img);
      btn.appendChild(media);
    } else if (icon) {
      const media = document.createElement("span");
      media.className = "bp-ref-hit-media bp-ref-hit-icon";
      media.setAttribute("aria-hidden", "true");
      // Server-built markup from the Studio's own icon tables, never document data.
      media.innerHTML = icon;
      btn.appendChild(media);
    }
    const main = document.createElement("span");
    main.className = "bp-ref-hit-main";
    const title = document.createElement("span");
    title.className = "bp-ref-hit-title";
    title.textContent = doc.title || doc.id;
    main.appendChild(title);
    for (const line of [p.subtitle, p.description]) {
      if (!line) continue;
      const sub = document.createElement("span");
      sub.className = "bp-ref-hit-sub";
      sub.textContent = line;
      main.appendChild(sub);
    }
    btn.appendChild(main);
    return true;
  }

  // The list closed by the person (Escape, focus gone): nothing armed, and a
  // search still out is dropped when it answers, so it cannot open it again.
  _closeList() {
    if (this._debounceTimer) clearTimeout(this._debounceTimer);
    this._debounceTimer = null;
    this._searchSeq++;
    this._armed = false;
    this._hideDropdown();
  }

  _hideDropdown() {
    if (!this._dropdown) return;
    this._dropdown.hidden = true;
    this._dropdown.replaceChildren();
    this._dropdown.setAttribute("role", "listbox");
    if (this._searchInput) {
      this._searchInput.setAttribute("aria-expanded", "false");
      this._searchInput.removeAttribute("aria-busy");
    }
  }

  async _loadSelectedTitle() {
    if (!this._refType || this._refTypes.length > 1) {
      await this._loadSelectedTitleViaSearch();
      return;
    }
    try {
      const url =
        (this._scopePrefix || "") +
        "/v1/data/doc/" +
        encodeURIComponent(this._dataset) +
        "/" +
        encodeURIComponent(this._refType) +
        "/" +
        encodeURIComponent(this._value);
      const res = await fetch(url, { credentials: "same-origin" });
      if (!res.ok) {
        // A canonical id whose target only exists as a draft (the common
        // case for tasks) 404s on the published doc endpoint — resolve the
        // pill title through the raw-perspective search instead.
        await this._loadSelectedTitleViaSearch();
        return;
      }
      const body = await res.json();
      const doc = (body && body.result) || body || {};
      const title = doc.title || doc._id || "";
      if (title && this._value && this._served !== this._value) {
        this._selectedTitle = title;
        if (this._mounted && this._value) this._paintSelected();
      }
    } catch (_e) {
      /* pill keeps id */
    }
  }

  async _loadSelectedTitleViaSearch() {
    const id = (this._value || "").trim();
    if (!id) return;
    try {
      const res = await fetch(this._searchUrl(id), {
        credentials: "same-origin",
        headers: this._searchHeaders()
      });
      if (!res.ok) return;
      const body = await res.json();
      const docs = body.documents || [];
      // Prefix-agnostic: the stored value is canonical, the matching row
      // may be its drafts.* counterpart (or vice versa). No match keeps the
      // id: a dangling reference must never borrow another document's title.
      const canon = (v) =>
        v && v.startsWith("drafts.") ? v.slice("drafts.".length) : v || "";
      const match =
        docs.find((d) => canon(d._id || d.id) === canon(id)) || null;
      const title = match && (match.title || match._id || match.id);
      if (title && this._value && this._served !== this._value) {
        this._selectedTitle = title;
        this._selectedType = (match && (match._type || match.type)) || "";
        if (this._mounted && this._value) this._paintSelected();
      }
    } catch (_e) {
      /* pill keeps id */
    }
  }

  _emit(value) {
    this.dispatchEvent(
      new CustomEvent("bp-change", {
        bubbles: true,
        composed: false,
        detail: { value }
      })
    );
  }

  get value() {
    return this._value;
  }

  set value(v) {
    if (v === this._value) return;
    this._prior = null;
    this._value = v || "";
    // Before connectedCallback the element has no config (ref-type, dataset,
    // strings) to render with. Keep the value; connectedCallback renders it.
    if (!this._mounted) {
      this.setAttribute("value", this._value);
      return;
    }
    this._render();
    if (this._value) this._loadSelectedTitle();
  }
}

customElements.define("bp-reference-picker", BpReferencePicker);
