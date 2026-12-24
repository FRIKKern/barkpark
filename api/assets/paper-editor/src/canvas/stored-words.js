import { unseenWords } from "../markdown/reader-inline.js";
import { holdsNodeIds, runToTiptap } from "./run-convert.js";

// A heading or a paragraph remembers the fields its words are stored in (bpHeadingSource, bpParagraphSource). One that was
// turned into something else and back has forgotten, and an undo brings back what it was before the last save. Both take
// the fields of the stored block: written anywhere else, the words would stand beside old ones that a reader takes first.
// Where the stored block is empty nothing stands in the way, and words that come back go where they were. Words that
// nobody sees are always the stored ones: another may have changed them since.
const PROSE_SOURCE = { heading: "bpHeadingSource", paragraph: "bpParagraphSource" };
const readsContent = ({ content }) => Array.isArray(content) && content.length > 0;
export function storeWordsWhereTheyStand(nodes, prevBlocks) {
  const stored = new Map();
  const collect = (blocks) => {
    for (const block of blocks || []) {
      if (block?.id != null && PROSE_SOURCE[block.type]) stored.set(block.id, block);
      for (const key of ["blocks", "children", "steps", "tabs"]) if (Array.isArray(block?.[key])) collect(block[key]);
    }
  };
  collect(prevBlocks);
  const visit = (node) => {
    if (holdsNodeIds(node)) node.content.forEach(visit);
    const key = PROSE_SOURCE[node.type], block = key && stored.get(node.attrs?.bpId);
    const own = node.attrs?.[key];
    if (block?.type !== node.type || own && !block.content?.length && !block.text) return;
    const unseen = unseenWords(block) !== null;
    if (own && ["content", "text"].every((field) => Object.hasOwn(block, field) === Object.hasOwn(own, field)) &&
        (!unseen || readsContent(own) === readsContent(block))) {
      const unread = readsContent(block) ? "text" : "content";
      if (unseen && own[unread] !== block[unread]) node.attrs = { ...node.attrs, [key]: { ...own, [unread]: block[unread] } };
      return;
    }
    node.attrs = { ...node.attrs, [key]: runToTiptap([block]).content[0].attrs[key] };
  };
  nodes.forEach(visit);
}
