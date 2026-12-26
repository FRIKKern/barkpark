// typing-rules.js — what Tiptap makes of typed characters (`# `, `**bold**`, `--`, `example.com `),
// with the canvas's say.
//
// The veto (vocabulary.js) drops the change a rule makes when the field's vocabulary refuses it, but
// Tiptap still counts the rule as run: `#` and Enter gave no heading, and no new line either. Such a
// rule now answers null, Tiptap's word for "not mine", so the key does what it always does. The same
// answer turns every rule off for a host that asks (`typing-rules`, host-switches.js), at once and
// for as long as it asks. A mark that turns a whole block (`# `, `- `) also answers null in a block the
// turn-into keys leave alone, such as a callout, whose title would go: there the letters stay letters, and
// the page says why.
import { canTurn, sayNotTurned, whyNotTurned } from "./block-handle.js";
import { inCell } from "./cell-paste.js";
import { typingRulesOff } from "./host-switches.js";
import { markAllowed, parseVocabulary, transactionVetoesVocabulary } from "./vocabulary.js";
import { Extension, getExtensionField } from "@tiptap/core";
import { Plugin } from "@tiptap/pm/state";

export function withTypingRules(host, extensions) {
  const wrap = (extension) => {
    const own = (field, context) => getExtensionField(extension, field, context)?.() ?? [];
    if (extension.name !== "link" && !["addInputRules", "addExtensions"].some((field) => getExtensionField(extension, field))) return extension;
    const askPlugins = { link: askLinks, orderedList: askPastedLists }[extension.name];
    const wrapped = extension.extend({
      addExtensions() { return own("addExtensions", this).map(wrap); },
      addInputRules() { return own("addInputRules", this).map((rule) => ask(host, rule, extension.type === "node")); },
      ...(askPlugins && { addProseMirrorPlugins() { return askPlugins(host, own("addProseMirrorPlugins", this), this.type); } }),
    });
    // As Tiptap's configure(): the same extension, not a child that runs its fields twice, and no
    // way back to this canvas from an extension every canvas shares.
    wrapped.parent = extension.parent;
    extension.child = null;
    return wrapped;
  };
  return [...extensions.map(wrap), marksToType(host)];
}

// Mod+B with nothing selected marks what is typed next. A mark the field refuses would have the veto
// drop those letters, so it never waits there: such a press changes nothing. After an edit the marks of
// the text around the caret may still wait, as in bold text the document came with.
function marksToType(host) {
  return Extension.create({
    name: "bpMarksToType",
    addProseMirrorPlugins: () => [new Plugin({
      appendTransaction(changes, before, { storedMarks, selection, tr }) {
        const vocab = storedMarks?.length ? parseVocabulary(host.getAttribute("data-vocabulary")) : null;
        if (!vocab) return null;
        const around = selection.$from.marks();
        const kept = storedMarks.filter((mark) => markAllowed(mark.type.name, vocab) || mark.isInSet(around));
        if (kept.length === storedMarks.length) return null;
        const pressed = !changes.some((change) => change.docChanged) && before.selection.eq(selection);
        return tr.setStoredMarks(pressed ? before.storedMarks : kept);
      },
    })],
  });
}

function ask(host, rule, turnsBlock) {
  const { handler } = rule;
  rule.handler = (props) => {
    if (typingRulesOff(host)) return null;
    const editor = host._editor;
    const { doc } = editor.state;
    // Asked before Enter moves the caret on. Another rule may still turn the line, `# ` into a heading 2 where the field
    // has no heading 1: then the sign is gone.
    const why = turnsBlock && whyNotTurned(editor);
    const say = () => sayNotTurned(editor, why, () => editor.state.doc.textContent.length >= doc.textContent.length);
    if (turnsBlock && !canTurn(editor)) {
      say();
      return null;
    }
    const answer = handler(props);
    const vocab = parseVocabulary(host.getAttribute("data-vocabulary"));
    const refused = !!vocab && transactionVetoesVocabulary(props.state.tr, editor.state, vocab);
    // A lock drops the change after this, and the typed character with it.
    if (why && (refused || (answer !== null && props.state.tr.docChanged))) say();
    return refused ? null : answer;
  };
  return rule;
}

// Tiptap's `autolink` makes a link of a typed address and lets a link take in the letter typed after
// it. It settles both when the editor is made; here the host's answer counts each time.
function askLinks(host, plugins, type) {
  const { inclusive } = type.spec;
  Object.defineProperty(type.spec, "inclusive", { get: () => inclusive && !typingRulesOff(host) });
  for (const { spec } of plugins) {
    const { appendTransaction } = spec;
    if (!appendTransaction) continue;
    spec.appendTransaction = function (...change) {
      return typingRulesOff(host) ? null : appendTransaction.apply(this, change);
    };
  }
  return plugins;
}

// Tiptap makes a numbered list of pasted plain text whose lines start `1.` or `A.`. Where the field holds
// none the list was refused and the text (`A. Hansen wrote`) went with it, so there it is left as text. So it is in a
// table's cell, which holds no list: the table was taken apart to make room for one.
function askPastedLists(host, plugins) {
  for (const { props } of plugins) {
    const { handlePaste } = props;
    if (!handlePaste) continue;
    props.handlePaste = (...paste) => {
      const vocab = parseVocabulary(host.getAttribute("data-vocabulary"));
      return (!vocab || vocab.lists.includes("number")) && !inCell(paste[0].state.selection) && handlePaste(...paste);
    };
  }
  return plugins;
}
