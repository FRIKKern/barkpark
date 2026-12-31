import { Extension } from "@tiptap/core";
import { Plugin } from "@tiptap/pm/state";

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

// Why the stored form has no place for something in this document, or null.
export function cannotStore(doc) {
  let message = null;
  doc.descendants((node, _pos, parent) => {
    if (node.type.name === "hardBreak" && !["paragraph", "heading"].includes(parent?.type.name)) {
      message = "Line breaks are not supported in this field yet. This edit was not applied.";
    } else if (isListItem(node) && !itemHolds(node)) {
      message = ONE_LINE;
    }
  });
  return message;
}

// Says why something was not done. It goes with the next change that is taken.
export function showTextBoundaryNotice(host, message) {
  let notice = host.querySelector("[data-bp-text-boundary]");
  if (!notice) {
    notice = document.createElement("div");
    notice.dataset.bpTextBoundary = "";
    notice.className = "bp-canvas-constraint-notice";
    notice.setAttribute("role", "status");
    host.appendChild(notice);
  }
  notice.textContent = message;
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
        let message;
        const type = singleBlockType();
        if (type) {
          const allowed = type === "list" ? ["bulletList", "orderedList"]
            : type === "heading" ? ["heading"] : ["paragraph"];
          if (tr.doc.childCount !== 1 || !allowed.includes(tr.doc.firstChild?.type.name)) {
            message = "This field edits one block. Add the next block with + Add block below. This edit was not applied.";
          }
        }
        message = cannotStore(tr.doc) ?? message;
        if (!message) {
          host.querySelector("[data-bp-text-boundary]")?.remove();
          return true;
        }
        showTextBoundaryNotice(host, message);
        return false;
      },
    })],
  });
}
