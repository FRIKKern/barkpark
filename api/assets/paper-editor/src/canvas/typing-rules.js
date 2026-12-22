// typing-rules.js — Tiptap's typing shorthands (`# `, `**bold**`, …), with the canvas's say.
//
// The veto (vocabulary.js) drops the change a rule makes when the field's vocabulary refuses it, but
// Tiptap still counts the rule as run: `#` and Enter gave no heading, and no new line either. Such a
// rule now answers null, Tiptap's word for "not mine", so the key does what it always does.
import { parseVocabulary, transactionVetoesVocabulary } from "./vocabulary.js";
import { getExtensionField } from "@tiptap/core";

export function withTypingRules(host, extensions) {
  const wrap = (extension) => {
    if (!getExtensionField(extension, "addInputRules") && !getExtensionField(extension, "addExtensions")) return extension;
    const wrapped = extension.extend({
      addExtensions() { return (getExtensionField(extension, "addExtensions", this)?.() ?? []).map(wrap); },
      addInputRules() {
        return (getExtensionField(extension, "addInputRules", this)?.() ?? []).map((rule) => ask(host, rule));
      },
    });
    // As Tiptap's configure(): the same extension, not a child that runs its fields twice.
    wrapped.parent = extension.parent;
    return wrapped;
  };
  return extensions.map(wrap);
}

function ask(host, rule) {
  const { handler } = rule;
  rule.handler = (props) => {
    const answer = handler(props);
    const vocab = parseVocabulary(host.getAttribute("data-vocabulary"));
    return vocab && transactionVetoesVocabulary(props.state.tr, host._editor.state, vocab) ? null : answer;
  };
  return rule;
}
