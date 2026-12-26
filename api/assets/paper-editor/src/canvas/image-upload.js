// image-upload.js: sends a pasted or dropped picture to the host's uploader, and sends it again.
//
// Each picture has one key (`uploadKey`) and one receipt in `host._uploadResults`, which says how
// its latest try stands. A node with that key is brought into step with the receipt after every
// change, so an undo or a redo never puts an old failure back over a newer try:
//
//   sending ─► failed ─► "Try again" ─► sending ─► landed (the node loses its key)
//
// A failed receipt holds the file and its local preview. Both are let go when the picture lands,
// when the canvas closes or gets another paper, and when the block is gone from the page and no
// undo or redo can bring it back.
import { t } from "../i18n.js";
import { historyOf } from "./undo-notes.js";

// What a node still lacks to be in step with its receipt, or null. A URL or an alt text
// written by a person wins over the uploader's.
function lacks(node, receipt) {
  const patch = { ...receipt.patch };
  if (node.attrs.src || node.attrs.uploadSrcEdited) delete patch.src;
  if (node.attrs.uploadAltEdited || node.attrs.alt !== receipt.initialAlt) delete patch.alt;
  return Object.keys(patch).some((name) => node.attrs[name] !== patch[name]) ? patch : null;
}

// Every picture with this key that is out of step: a copy of a block has the same key.
export function outOfStep(doc, key, receipt) {
  const found = [];
  doc.descendants((node, pos) => {
    const patch = node.type.name === "bpImage" && node.attrs.uploadKey === key ? lacks(node, receipt) : null;
    if (patch) found.push({ node, pos, patch });
  });
  return found;
}

export async function uploadImage(host, key, file, previewUrl) {
  const uploader = host._mediaUploader;
  const editor = host._editor;
  const seed = host._pendingInput.seed;
  const before = host._uploadResults.get(key);
  const release = () => { if (previewUrl) { try { URL.revokeObjectURL(previewUrl); } catch (_) {} } };
  const receipt = {
    editor, file, previewUrl, release,
    initialAlt: before ? before.initialAlt : host._findUploadNode(key)?.node.attrs.alt,
    patch: { uploading: true, uploadError: null },
  };
  host._uploadResults.set(key, receipt);
  const settle = (patch) => {
    // An answer belongs to the try that asked, in the editor and the paper it asked from.
    if (host._editor !== editor || editor.isDestroyed || seed !== host._pendingInput.seed ||
        host._uploadResults.get(key) !== receipt) return false;
    receipt.patch = patch;
    if (patch.src) receipt.file = null;
    host._patchUploadNode(key, receipt);
    return true;
  };
  if (typeof uploader !== "function") {
    settle({ uploading: null, uploadError: t("no media uploader is connected") });
    return;
  }
  if (before) host._patchUploadNode(key, receipt);
  try {
    const result = await uploader(file);
    const src = result && typeof result === "object" ? result.src || result.url || "" : String(result || "");
    if (!src) throw new Error(t("the uploader returned no url"));
    const patch = { src, uploading: null, uploadError: null, previewUrl: null, uploadKey: null };
    if (result && result.alt) patch.alt = String(result.alt);
    settle(patch);
    // Let the <img> switch to the uploaded source before the object URL goes.
    setTimeout(release, 2000);
  } catch (e) {
    if (!settle({ uploading: null, uploadError: (e && e.message) || String(e) })) release();
  }
}

const hostOf = (editor) => editor.options?.pendingInput?.host;

// Can this picture be sent again? Not without its file, while it is being sent, once it has a
// URL, in a read-only paper or on a locked block.
export function canRetryUpload(editor, attrs) {
  if (!attrs.uploadError || attrs.uploading || attrs.src || attrs.locked === true || !editor.isEditable) return false;
  const receipt = hostOf(editor)?._uploadResults?.get(attrs.uploadKey);
  return !!receipt?.file && !receipt.patch.uploading;
}

export function retryUpload(editor, getPos) {
  const host = hostOf(editor);
  if (!host || editor.isDestroyed) return;
  // What is typed and not yet in the document counts too.
  host._pendingInput.project();
  const pos = getPos?.();
  const node = pos == null ? null : editor.state.doc.nodeAt(pos);
  if (node?.type.name !== "bpImage" || !canRetryUpload(editor, node.attrs)) return;
  // A URL written and taken out again is no longer a choice against the upload.
  if (node.attrs.uploadSrcEdited) {
    editor.view.dispatch(editor.state.tr
      .setNodeMarkup(pos, undefined, { ...node.attrs, uploadSrcEdited: null })
      .setMeta("addToHistory", false));
  }
  const { file, previewUrl } = host._uploadResults.get(node.attrs.uploadKey);
  void host._uploadImage(node.attrs.uploadKey, file, previewUrl);
}

// Let go of the files of failed pictures that are gone for good. The history is read only
// when such a picture is not on the page.
export function dropLostUploads(host) {
  const failed = [...host._uploadResults].filter(([, receipt]) => receipt.file && !receipt.patch.uploading);
  if (!failed.length) return;
  const { state } = host._editor;
  const keys = new Set();
  const look = (node) => { if (node.attrs.uploadKey) keys.add(node.attrs.uploadKey); };
  state.doc.descendants(look);
  if (failed.every(([key]) => keys.has(key))) return;
  const { done, undone } = historyOf(state)?.getState(state) || {};
  for (const branch of [done, undone]) {
    branch?.items.forEach((item) => { item.step?.slice?.content.descendants(look); });
  }
  for (const [key, receipt] of failed) {
    if (keys.has(key)) continue;
    receipt.release();
    receipt.file = null;
    // A copy pasted from the clipboard later still says that it failed, without a dead preview.
    receipt.patch = { ...receipt.patch, previewUrl: null };
  }
}

export function forgetUploads(host) {
  for (const receipt of host._uploadResults.values()) receipt.release();
  host._uploadResults.clear();
}
