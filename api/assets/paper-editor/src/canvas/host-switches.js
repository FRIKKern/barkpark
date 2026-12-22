// host-switches.js — what a host can turn off on <bp-paper-canvas>, each with `<name>="off"`
// (EMBED-CONTRACT.md, Inbound). `helpers="off"` answers for every switch the host leaves out; a
// switch it does set wins.

export function isOff(host, name) {
  return (host.getAttribute(name) ?? host.getAttribute("helpers")) === "off";
}

// What the canvas makes of typed characters: Tiptap's input rules and links (typing-rules.js), and
// the canvas's own `> `, `---`, code fence, `> [!note] `, `[[Title]]` and `:` emoji menu.
export const typingRulesOff = (host) => isOff(host, "typing-rules");

// The switch over the canvas shortcut this key is, or null.
function shortcutOf({ key, metaKey, ctrlKey, altKey, shiftKey }) {
  if (!(metaKey || ctrlKey) || altKey) return null;
  if (shiftKey && (key === "ArrowUp" || key === "ArrowDown")) return "move-key";
  if (shiftKey) return key === "m" || key === "M" ? "markdown-key" : null;
  if (key === "d" || key === "D") return "duplicate-key";
  return key === "p" || key === "P" ? "palette-key" : null;
}

// True: the shortcut is off, so the key is the host's. Asked before ProseMirror's own keydown, which
// would otherwise take some of these keys itself (Ctrl+D deletes forward on a Mac).
export function shortcutForHost(host, event) {
  const name = shortcutOf(event);
  return name !== null && isOff(host, name);
}
