import { Extension } from "@tiptap/core";
import { Plugin } from "@tiptap/pm/state";
import { t } from "./i18n.js";

const ITEMS = ["listItem", "taskItem"];
const LISTS = ["bulletList", "orderedList", "taskList"];

export const isList = (node) => LISTS.includes(node.type.name);
export const isListItem = (node) => ITEMS.includes(node.type.name);

// One line, and then only lists.
const itemHolds = (item) => {
  let holds = item.firstChild?.type.name === "paragraph";
  item.forEach((child, _offset, index) => { if (index > 0 && !isList(child)) holds = false; });
  return holds;
};

export const ONE_LINE = "Multiple paragraphs per list item are not supported yet. Use one paragraph followed by nested lists. This edit was not applied.";

// What the page says of each refusal, in English. It is read in the page's language when it is shown, not before.
const REFUSALS = {
  lineBreak: "Line breaks are not supported in this field yet. This edit was not applied.",
  oneLine: ONE_LINE,
  oneBlock: "This field edits one block. Add the next block with + Add block below. This edit was not applied.",
};

// Why the stored form has no place for something in this document (a key of REFUSALS), or null.
export function cannotStore(doc) {
  let why = null;
  doc.descendants((node, _pos, parent) => {
    if (node.type.name === "hardBreak" && !["paragraph", "heading"].includes(parent?.type.name)) {
      why = "lineBreak";
    } else if (isListItem(node) && !itemHolds(node)) {
      why = "oneLine";
    }
  });
  return why;
}

// PortableDoc list items hold one inline body followed by nested lists. Its inline
// serializer stores inline breaks as newline text. Reject other shapes before they can
// look saved locally while disappearing in the persisted projection.
export function portableTextBoundary(host, singleBlockType = () => null) {
  return Extension.create({
    name: "bpPortableTextBoundary",
    addProseMirrorPlugins: () => [new Plugin({
      filterTransaction(tr) {
        if (!tr.docChanged) return true;
        let why;
        const type = singleBlockType();
        if (type) {
          const allowed = type === "list" ? ["bulletList", "orderedList"]
            : type === "heading" ? ["heading"] : ["paragraph"];
          if (tr.doc.childCount !== 1 || !allowed.includes(tr.doc.firstChild?.type.name)) {
            why = "oneBlock";
          }
        }
        why = cannotStore(tr.doc) ?? why;
        let notice = host.querySelector("[data-bp-text-boundary]");
        if (!why) {
          notice?.remove();
          return true;
        }
        if (!notice) {
          notice = document.createElement("div");
          notice.dataset.bpTextBoundary = "";
          notice.className = "bp-canvas-constraint-notice";
          notice.setAttribute("role", "status");
          host.appendChild(notice);
        }
        notice.textContent = t(REFUSALS[why]);
        return false;
      },
    })],
  });
}
