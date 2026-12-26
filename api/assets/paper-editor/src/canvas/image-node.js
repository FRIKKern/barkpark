import { captureAttrs, draftNode, projectInput } from "./pending-control.js";
// image-node.js — the `image` block as a canvas ATOM that paints itself.
//
// `image` is the element the markdown importer, the BPML parser and agents write
// (`{ type:"image", src, alt, width?, height? }`, plus the doctrine template's locked
// `role:"featured"` image at block 1 of every new paper). Until now it was a run
// BOUNDARY: in Studio the typed-leaf picker owns it, and in a whole-paper canvas
// (Barkdown) it mounted as a read-only bpOpaque chip an author could not touch.
//
// This node is the figure atom's shape (figure-node.js) with the server paint
// removed: an <img> needs no producer, so the node-view shows the picture itself
// (or an honest "no image" frame when the asset is missing — the reader skips such a
// block, compose.ex's asset-less doctrine) and offers two non-PM inputs, ALT and
// URL. Both write back to typed attrs through setNodeMarkup, so run-convert emits
// ONE patch-block{src, alt}; every other key (width, height, role, unknown) rides
// verbatim on `bpRest` and is never patched. Uploads (paste / drop → Barkpark media)
// are the next plan item; this node is what they will land in.
//
// DOM-aware (the node-view builds real DOM) but the Node SCHEMA object loads in
// plain Node: `document` is touched only inside addNodeView, which the pure-Node
// harness never runs (__image.test.mjs imports run-convert.js and this NAME only).

import { Node, mergeAttributes } from "@tiptap/core";
import { configControlHidden } from "../contract.js";
import { selectAtomNode, wireAtomAccessibility } from "./embed-node.js";
import { cardMoreButton, wireCardMenu } from "./card-menu.js";
import { canRetryUpload, retryUpload } from "./image-upload.js";
import { safeUrl } from "../safe-url.js";
import { t } from "../i18n.js";

// The TipTap node NAME is `bpImage`; the portable-doc `bpType` stays "image"
// (run-convert.js maps a block.type "image" to this node and back).
export const BP_IMAGE_NODE_NAME = "bpImage";

// The name an image card shows over the picture (Sanity: its asset's file name). Barkpark
// stores an upload as `<slug>-<8 hex>.<ext>` (Media.unique_filename): the 8 hex go, so a
// media URL reads as the file that was uploaded. Any other URL shows its last segment;
// an upload in flight (no src yet) its alt, the file name it came with.
export function imageFileName(src, alt) {
  let name = "";
  if (src && !/^(data|blob):/i.test(src)) {
    name = String(src).split(/[?#]/)[0].split("/").pop() || "";
    try { name = decodeURIComponent(name); } catch (_) {}
    if (/\/media\/files\//.test(src)) name = name.replace(/-[0-9a-f]{8}(\.[A-Za-z0-9]{1,16})?$/, "$1");
  }
  return name || alt || t("Image");
}


const stringAttr = (name) => ({
  default: null,
  parseHTML: (el) => (el.hasAttribute(name) ? el.getAttribute(name) : null),
  renderHTML: (attrs) => {
    const key = name.replace(/^data-/, "");
    const v = attrs[key];
    return v != null && v !== "" ? { [name]: v } : {};
  },
});

export const Image = Node.create({
  name: BP_IMAGE_NODE_NAME,
  group: "block",
  // An atom leaf: no PM interior. The picture and the two inputs live outside
  // ProseMirror, so the node is one indivisible unit (select + Backspace deletes).
  atom: true,
  selectable: true,
  draggable: true,

  addAttributes() {
    return {
      bpId: {
        default: null,
        parseHTML: (el) => el.getAttribute("data-bp-id"),
        renderHTML: (attrs) => (attrs.bpId ? { "data-bp-id": attrs.bpId } : {}),
      },
      bpType: {
        default: "image",
        parseHTML: (el) => el.getAttribute("data-bp-type") || "image",
        renderHTML: (attrs) => (attrs.bpType ? { "data-bp-type": attrs.bpType } : {}),
      },
      // The two editable data. "" and absent both read as null so a src-less
      // template image round-trips without inventing a key.
      src: stringAttr("data-src"),
      alt: stringAttr("data-alt"),
      // Doctrine template identity (locked title / featured image): carried so the
      // locked-block guard in index.js recognizes the node; never patched.
      locked: {
        default: null,
        parseHTML: (el) => (el.getAttribute("data-locked") === "true" ? true : null),
        renderHTML: (attrs) => (attrs.locked === true ? { "data-locked": "true" } : {}),
      },
      role: {
        default: null,
        parseHTML: (el) => el.getAttribute("data-role"),
        renderHTML: (attrs) => (attrs.role != null ? { "data-role": attrs.role } : {}),
      },
      // The rendered width in px (the reader's `width` attr); null = natural size.
      width: {
        default: null,
        parseHTML: (el) => { const n = parseInt(el.getAttribute("data-width"), 10); return Number.isFinite(n) ? n : null; },
        renderHTML: (attrs) => (attrs.width != null ? { "data-width": String(attrs.width) } : {}),
      },
      // Upload state — TRANSIENT (never persisted, never in the stable key): an image
      // pasted or dropped shows its local preview while the file uploads, then `src`
      // lands and these clear; a failure stays on the node, not in a toast.
      uploading: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      previewUrl: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      uploadError: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      uploadFileAlt: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      uploadKey: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      // Native history carries deliberate field choices while an upload settles.
      // These flags are transient, like uploadKey, and never enter PortableDoc.
      uploadSrcEdited: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      uploadAltEdited: { default: null, parseHTML: () => null, renderHTML: () => ({}) },
      // Every other block key (height, unknown) verbatim, as JSON.
      bpRest: {
        default: null,
        parseHTML: (el) => {
          const raw = el.getAttribute("data-bp-rest");
          if (raw == null || raw === "") return null;
          try {
            return JSON.parse(raw);
          } catch (_) {
            return null;
          }
        },
        renderHTML: (attrs) =>
          attrs.bpRest != null ? { "data-bp-rest": JSON.stringify(attrs.bpRest) } : {},
      },
    };
  },

  parseHTML() {
    return [{ tag: "figure[data-bp-type='image']" }];
  },

  // Schema-level fallback render (no node-view mounted): the typed wrapper with the
  // picture inside, so a non-editable export still shows it.
  renderHTML({ HTMLAttributes, node }) {
    const src = node && node.attrs ? node.attrs.src : null;
    const img = src
      ? ["img", { src, alt: (node.attrs && node.attrs.alt) || "", loading: "lazy" }]
      : ["div", { class: "bp-canvas-image-empty" }, "No image"];
    return ["figure", mergeAttributes(HTMLAttributes, { "data-bp-type": "image", class: "bp-canvas-image" }), img];
  },

  addNodeView() {
    return ({ node, editor, getPos }) => {
      const dom = document.createElement("figure");
      dom.className = "bp-canvas-image";
      dom.setAttribute("data-bp-type", "image");
      dom.setAttribute("contenteditable", "false");
      dom.setAttribute("data-test-id", "paper-image");

      // The card's head, as Sanity's block object (contract 1.11.0, shown on a canvas
      // with `block-cards`): the file name, and a … menu with Edit and Remove.
      const head = document.createElement("div");
      head.className = "bp-canvas-image-head";
      const name = document.createElement("span");
      name.className = "bp-canvas-image-name";
      const more = cardMoreButton("bp-canvas-image-more");
      head.appendChild(name);
      head.appendChild(more);
      dom.appendChild(head);

      // The picture, or the empty frame.
      const frame = document.createElement("div");
      frame.className = "bp-canvas-image-frame";
      const img = document.createElement("img");
      img.className = "bp-canvas-image-img";
      img.setAttribute("data-bp-conformance-root", "");
      img.setAttribute("data-bp-lightboxable", "true");
      // The reader's lazy-media hints (#22965), as attributes so read = edit.
      img.setAttribute("loading", "lazy");
      img.setAttribute("decoding", "async");
      img.draggable = false;
      const empty = document.createElement("div");
      empty.className = "bp-canvas-image-empty";
      empty.textContent = t("No image yet — paste or drop a picture, or enter a URL below");
      const badge = document.createElement("div");
      badge.className = "bp-canvas-image-badge";
      const badgeText = document.createElement("span");
      // A picture that did not upload is sent again with the same file (image-upload.js).
      const retry = document.createElement("button");
      retry.type = "button";
      retry.className = "bp-canvas-image-retry";
      retry.textContent = t("Try again");
      retry.hidden = true;
      retry.setAttribute("contenteditable", "false");
      retry.addEventListener("mousedown", (e) => e.preventDefault());
      retry.addEventListener("click", (e) => {
        e.preventDefault();
        // The second click of a double click is the same press, also when the first try
        // failed in between.
        if (e.detail < 2) retryUpload(editor, getPos);
      });
      badge.appendChild(badgeText);
      badge.appendChild(retry);
      frame.appendChild(img);
      frame.appendChild(empty);
      frame.appendChild(badge);
      dom.appendChild(frame);

      // The two edit inputs, in a row that hides at rest like the figure caption.
      const chrome = document.createElement("div");
      chrome.className = "bp-canvas-image-chrome";
      const mkInput = (cls, placeholder, label) => {
        const input = document.createElement("input");
        input.type = "text";
        input.className = cls;
        input.placeholder = placeholder;
        input.setAttribute("aria-label", label);
        input.setAttribute("contenteditable", "false");
        input.spellcheck = false;
        return input;
      };
      const altInput = mkInput("bp-canvas-image-alt", t("alt text"), t("image alt text"));
      const srcInput = mkInput("bp-canvas-image-src", t("image url"), t("image url"));
      const widthInput = mkInput("bp-canvas-image-width", t("width px"), t("image width in pixels"));
      widthInput.type = "number";
      widthInput.min = "16";
      chrome.appendChild(altInput);
      chrome.appendChild(srcInput);
      chrome.appendChild(widthInput);
      // The host's picker (mediaPicker): shown only when the canvas has one
      // (bp-paper-canvas[data-media-picker]); the canvas runs it for this node.
      const pick = document.createElement("button");
      pick.type = "button";
      pick.className = "bp-canvas-image-pick";
      // "Select" is also the name of a field type, so this one has a key of its own; the slot is always empty.
      pick.textContent = t("Select%{image}", { image: "" });
      pick.setAttribute("contenteditable", "false");
      pick.addEventListener("mousedown", (e) => e.preventDefault());
      pick.addEventListener("click", (e) => {
        e.preventDefault();
        if (!editor.isEditable || typeof getPos !== "function") return;
        const pos = getPos();
        if (pos == null) return;
        dom.dispatchEvent(new CustomEvent("bp-canvas-image-pick", { detail: { pos }, bubbles: true }));
      });
      chrome.appendChild(pick);
      dom.appendChild(chrome);

      let hovered = false;
      let focused = false;
      const syncChrome = () => {
        const hide = configControlHidden({
          // With no src the chrome is the only affordance, so it never hides then.
          value: srcInput.value === "" ? "" : altInput.value + srcInput.value,
          hovered: hovered && editor.isEditable,
          focused: focused && editor.isEditable,
        });
        chrome.style.display = hide && srcInput.value !== "" ? "none" : "";
        // A card (block-cards) keeps them for Edit, as Sanity edits an image in a dialog:
        // CSS shows them while one has the focus, or while there is no picture.
        dom.classList.toggle("bp-canvas-image--focused", focused && editor.isEditable);
      };

      const syncRetry = (attrs) => {
        const hide = !canRetryUpload(editor, attrs);
        if (hide && !retry.hidden && dom.getRootNode().activeElement === retry) {
          // The picture takes the focus the button had, once this change is done.
          queueMicrotask(() => {
            const active = dom.getRootNode().activeElement;
            if (retry.hidden && (active === retry || active === dom.ownerDocument.body)) dom.focus({ preventScroll: true });
          });
        }
        retry.hidden = hide;
      };

      let shownNode = node;
      const paint = (n) => {
        shownNode = n;
        n = draftNode(editor, n);
        const a = n.attrs || {};
        const src = a.src || "";
        const alt = a.alt || "";
        // A stored src takes the reader's allowlist; the transient local previewUrl (a blob:
        // of the file being uploaded, never persisted) is the editor's own.
        const shown = src ? safeUrl(src) : a.previewUrl || "";
        if (srcInput.value !== src) srcInput.value = src;
        if (altInput.value !== alt) altInput.value = alt;
        const w = a.width != null ? String(a.width) : "";
        if (widthInput.value !== w) widthInput.value = w;
        if (shown) {
          if (img.getAttribute("src") !== shown) img.setAttribute("src", shown);
          img.alt = alt;
          img.style.display = "";
          img.style.removeProperty("width");
          img.style.maxWidth = "100%";
          img.style.height = "auto";
          if (a.width != null) img.setAttribute("width", String(a.width));
          else img.removeAttribute("width");
          if (a.bpRest?.height != null) img.setAttribute("height", String(a.bpRest.height));
          else img.removeAttribute("height");
          empty.style.display = "none";
        } else {
          img.removeAttribute("src");
          img.style.display = "none";
          empty.style.display = "";
        }
        if (a.uploading) { badgeText.textContent = t("Uploading…"); badge.style.display = ""; badge.className = "bp-canvas-image-badge"; }
        else if (a.uploadError) { badgeText.textContent = t("Upload failed: %{reason}", { reason: a.uploadError }); badge.style.display = ""; badge.className = "bp-canvas-image-badge bp-canvas-image-badge--error"; }
        else { badge.style.display = "none"; }
        syncRetry(a);
        const locked = a.locked === true;
        const label = imageFileName(src, alt);
        if (name.textContent !== label) name.textContent = label;
        name.title = label;
        more.hidden = !editor.isEditable || locked;
        dom.classList.toggle("bp-canvas-image--empty", !shown);
        dom.classList.toggle("bp-canvas-image--locked", locked);
        srcInput.readOnly = altInput.readOnly = widthInput.readOnly = !editor.isEditable;
        pick.disabled = !editor.isEditable || !!a.uploading;
        syncChrome();
      };
      paint(node);
      const onEditable = () => syncRetry(draftNode(editor, shownNode).attrs);
      dom.addEventListener("bp-canvas-editable", onEditable);
      // The Enter that pressed Try again may still be held down when the picture gets the
      // focus. Held, it must not go on to select the block.
      dom.addEventListener("keydown", (e) => {
        if (e.target === dom && e.repeat) e.stopImmediatePropagation();
      });

      const onEnter = () => { hovered = true; syncChrome(); };
      const onLeave = () => { hovered = false; syncChrome(); };
      const onFocusIn = () => { focused = true; syncChrome(); };
      const onFocusOut = (e) => {
        if (e && e.relatedTarget && dom.contains(e.relatedTarget)) return;
        focused = false;
        syncChrome();
      };
      dom.addEventListener("mouseenter", onEnter);
      dom.addEventListener("mouseleave", onLeave);
      dom.addEventListener("focusin", onFocusIn);
      dom.addEventListener("focusout", onFocusOut);

      // The … menu: Edit opens the image's own inputs (alt, URL, width, Select), Remove
      // takes the block out in one undoable step. A body portal like the block menu, so
      // the canvas's scroll box never clips it; under the button, centred, as Sanity's.
      const edit = () => {
        focused = true;
        syncChrome();
        altInput.focus();
      };
      const remove = () => {
        if (!editor.isEditable || typeof getPos !== "function") return;
        const pos = getPos();
        const cur = pos == null ? null : editor.state.doc.nodeAt(pos);
        if (!cur || cur.type.name !== BP_IMAGE_NODE_NAME) return;
        editor.chain().command(({ tr }) => (tr.delete(pos, pos + cur.nodeSize), true)).focus().run();
      };
      // The … menu (card-menu.js): Edit opens the image's own inputs (alt, URL, width,
      // Select), Remove takes the block out in one undoable step. Its top at the head's
      // foot (Sanity's: 33 px under the card's top).
      const closeMenu = wireCardMenu(more, {
        dom,
        menuClass: "bp-canvas-image-menu",
        items: () => ["edit", "remove"],
        onPick: (action) => (action === "edit" ? edit() : remove()),
        top: (r) => Math.max(r.bottom + 4, head.getBoundingClientRect().bottom),
        enabled: () => editor.isEditable,
      });
      // A click on the card's head or picture selects it, as Sanity's (its ring turns blue);
      // the inputs and buttons keep their own clicks.
      dom.addEventListener("click", (e) => {
        if (!dom.closest("bp-paper-canvas[block-cards]") || !editor.isEditable) return;
        if (e.target.closest("input, button, .bp-canvas-image-chrome")) return;
        selectAtomNode(editor, getPos);
      });

      wireAtomAccessibility(dom, {
        block: { type: "image", locked: node.attrs && node.attrs.locked === true },
        chipText: t("Image"),
        editor,
        getPos,
      });

      const scheduleWrite = ({ target }) => {
        const node = editor.state.doc.nodeAt(getPos());
        if (!node) return;
        const upload = node.attrs.uploadKey || node.attrs.uploadError;
        if (target === srcInput) {
          captureAttrs(editor, getPos, { src: target.value.trim() || null, ...(upload ? { uploadSrcEdited: true } : {}) });
        } else if (target === altInput) {
          captureAttrs(editor, getPos, { alt: target.value || null, ...(upload ? { uploadAltEdited: true } : {}) });
        } else {
          const width = parseInt(target.value, 10);
          captureAttrs(editor, getPos, { width: Number.isFinite(width) && width >= 16 ? width : null });
        }
      };
      const flushWrite = () => projectInput(editor);
      const onKey = (e) => {
        // Enter commits the URL at once so the picture appears without the debounce.
        if (e.key === "Enter") {
          e.preventDefault();
          flushWrite();
        }
      };
      altInput.addEventListener("input", scheduleWrite);
      srcInput.addEventListener("input", scheduleWrite);
      widthInput.addEventListener("input", scheduleWrite);
      srcInput.addEventListener("keydown", onKey);
      altInput.addEventListener("keydown", onKey);
      widthInput.addEventListener("keydown", onKey);
      dom.addEventListener("bp-flush-node", flushWrite);

      return {
        dom,
        update: (updated) => {
          if (updated.type.name !== BP_IMAGE_NODE_NAME) return false;
          paint(updated);
          return true;
        },
        // The island contract: a keystroke in an input never becomes a PM
        // transaction; the frame's DOM is ours.
        stopEvent: () => true,
        ignoreMutation: () => true,
        destroy: () => {
          closeMenu(false);
          dom.removeEventListener("bp-flush-node", flushWrite);
          dom.removeEventListener("bp-canvas-editable", onEditable);
          altInput.removeEventListener("input", scheduleWrite);
          srcInput.removeEventListener("input", scheduleWrite);
          widthInput.removeEventListener("input", scheduleWrite);
          srcInput.removeEventListener("keydown", onKey);
          altInput.removeEventListener("keydown", onKey);
          widthInput.removeEventListener("keydown", onKey);
          dom.removeEventListener("mouseenter", onEnter);
          dom.removeEventListener("mouseleave", onLeave);
          dom.removeEventListener("focusin", onFocusIn);
          dom.removeEventListener("focusout", onFocusOut);
        },
      };
    };
  },
});
