// bp-paper-field-words.js: which words in a paper's field are unsaved, and
// when they are saved. Nothing calls this yet: the pages only load it. The
// next step, once every server has this file, lets each BarkparkFieldBridge
// hook (bp-paper-editor-hooks.js, loaded right after it) call it once as it
// mounts. It puts `_hasUnsentWords`, `_scheduleAutosave`, `_markWords` and
// `_keepWords` on the hook, and returns the listener for the form's own
// `input` and `change`.
window.BarkparkPaperFieldWords = (hook) => {
  const trackFormChange = () => {
    hook._formVersion += 1;
    hook._dirty = true;
    hook._exitCoordinator?.markDirty(hook.el);
  };
  // The PaperFieldBlock form owns its autosave. LiveView's window-level
  // phx-change binding would send an UNCORRELATED `inner-change` per
  // keystroke: the server persists it, the canvas echo then carries a
  // revision no queued mutation owns, and the coordinator — seeing this
  // form dirty — reads the author's own save as "changed elsewhere",
  // pausing every later save. Stop that binding and send one debounced,
  // correlated `inner-flush` through the mutation queue instead, so each
  // field save advances the confirmed revision.
  hook._autosaveTimer = null;
  // Words no save carries yet. `_dirty` alone is also true for words whose
  // save waits in the queue; saving those again would store them twice.
  hook._hasUnsentWords = () => hook._dirty && hook._sentVersion !== hook._formVersion;
  hook._scheduleAutosave = () => {
    clearTimeout(hook._autosaveTimer);
    const rawDelay = hook.el.getAttribute("phx-debounce");
    const delay = /^\d+$/.test(rawDelay || "") ? Number(rawDelay) : 400;
    hook._autosaveTimer = setTimeout(() => {
      hook._autosaveTimer = null;
      if (!hook._hasUnsentWords() || !hook.el.isConnected) return;
      if (hook._pendingSaves.size) {
        // One save at a time from this form: the next one carries the
        // whole form, so wait for the one in flight and send after it.
        Promise.allSettled([...hook._pendingSaves]).then(() => {
          if (hook._hasUnsentWords() && !hook._autosaveTimer) hook._scheduleAutosave();
        });
        return;
      }
      hook._dirty = false;
      hook._pushForm();
    }, delay);
  };
  const formSnapshot = () => {
    try {
      return JSON.stringify([...new FormData(hook._paperForm)]);
    } catch (_) {
      return null;
    }
  };
  hook._lastFormSnapshot = hook._paperForm ? formSnapshot() : null;
  // The words no answer has said are saved, by input name. The server draws
  // the whole form in its answer to a save, over words written since in any
  // input without the focus; they are put back (`_keepWords`). Not in a
  // list: its inputs are named by place (`[0]`, `tags[1].name`), and after
  // Undo or another person's change a place can hold another row.
  hook._unsavedWords = new Map();
  // LiveView calls `updated` only for a form whose HTML differs from the
  // drawing, and an input's words are not in the HTML. This is.
  hook._markWords = () =>
    hook.el.toggleAttribute("data-paper-field-words", hook._unsavedWords.size > 0);
  hook._keepWords = () => {
    hook._unsavedWords.forEach(({ values }, name) => {
      const left = [...values];
      for (const control of hook._paperForm.elements) {
        if (control.name !== name) continue;
        if (control.type === "checkbox" || control.type === "radio") {
          control.checked = values.includes(control.value);
        } else {
          const value = left.shift() ?? "";
          if (control.value !== value) control.value = value;
        }
      }
    });
    hook._markWords();
  };
  return (event) => {
    event.stopPropagation();
    // A text field's blur `change` repeats the value its `input` events
    // already carried; a second save of the same value would only mint a
    // revision other drafts were not authored against.
    const snapshot = formSnapshot();
    if (event.type === "change" && snapshot != null &&
        snapshot === hook._lastFormSnapshot) return;
    hook._lastFormSnapshot = snapshot;
    trackFormChange();
    const { name } = event.target;
    if (name && !name.includes("[")) hook._unsavedWords.set(name, {
      version: hook._formVersion,
      values: new FormData(hook._paperForm).getAll(name),
    });
    hook._markWords();
    hook._scheduleAutosave();
  };
};
