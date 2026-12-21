// Node views only translate events and ask their editor for the current draft.
export function captureAttrs(editor, getPos, patch, raw = patch) {
  if (!editor.isEditable || editor.isDestroyed) return;
  const pos = getPos?.();
  if (pos == null) return;
  const node = editor.state.doc.nodeAt(pos);
  if (!node) return;
  const pending = editor.options?.pendingInput;
  if (pending) return pending.capture(node, pos, patch, raw);
  // The standalone node-view harness has no canvas session.
  editor.chain().command(({ tr }) => {
    tr.setNodeMarkup(pos, undefined, { ...node.attrs, ...patch });
    return true;
  }).run();
}

export function draftNode(editor, node) {
  const pending = editor.options?.pendingInput;
  if (pending?.installing) return node;
  const entry = pending?.entries.get(node.attrs.bpId);
  if (!entry?.attrs || entry.kind !== node.type.name) return node;
  return node.type.create({ ...node.attrs, ...entry.attrs }, node.content, node.marks);
}

export function projectInput(editor) {
  editor.options?.pendingInput?.project();
}

export function holdInput(editor, getPos, path, value) {
  const pos = getPos?.();
  if (pos == null || !editor.options?.pendingInput) return;
  const top = editor.state.doc.child(editor.state.doc.resolve(pos).index(0));
  editor.options.pendingInput.hold(top, path, value);
}
