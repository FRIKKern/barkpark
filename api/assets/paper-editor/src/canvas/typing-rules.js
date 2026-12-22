// typing-rules.js — what Tiptap makes of typed characters (`# `, `**bold**`, `--`, `example.com `),
// with the canvas's say.
//
// The veto (vocabulary.js) drops the change a rule makes when the field's vocabulary refuses it, but
// Tiptap still counts the rule as run: `#` and Enter gave no heading, and no new line either. Such a
// rule now answers null, Tiptap's word for "not mine", so the key does what it always does. The same
// answer turns every rule off for a host that asks (`typing-rules`, host-switches.js), at once and
// for as long as it asks.
import { typingRulesOff } from "./host-switches.js";
import { parseVocabulary, transactionVetoesVocabulary } from "./vocabulary.js";
import { getExtensionField } from "@tiptap/core";

export function withTypingRules(host, extensions) {
  const wrap = (extension) => {
    const own = (field, context) => getExtensionField(extension, field, context)?.() ?? [];
    const links = extension.name === "link";
    if (!links && !["addInputRules", "addExtensions"].some((field) => getExtensionField(extension, field))) return extension;
    const wrapped = extension.extend({
      addExtensions() { return own("addExtensions", this).map(wrap); },
      addInputRules() { return own("addInputRules", this).map((rule) => ask(host, rule)); },
      ...(links && { addProseMirrorPlugins() { return askLinks(host, this.type, own("addProseMirrorPlugins", this)); } }),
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
    if (typingRulesOff(host)) return null;
    const answer = handler(props);
    const vocab = parseVocabulary(host.getAttribute("data-vocabulary"));
    return vocab && transactionVetoesVocabulary(props.state.tr, host._editor.state, vocab) ? null : answer;
  };
  return rule;
}

// Tiptap's `autolink` makes a link of a typed address and lets a link take in the letter typed after
// it. It settles both when the editor is made; here the host's answer counts each time.
function askLinks(host, type, plugins) {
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
