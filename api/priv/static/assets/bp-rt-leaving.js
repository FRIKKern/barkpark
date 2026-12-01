// bp-rt-leaving — words typed into a row's rich text editor still go out
// when another editor's save takes that editor off the page
// (task-e20451ac7538b5ce).
//
// The editor sits in a phx-update="ignore" wrapper ([data-pt-subfield]); its
// hidden input posts the editor form after a 500 ms debounce. LiveView drops
// a debounced change whose input has left the page, so words typed in those
// 500 ms were lost with no banner when a patch removed the wrapper. Rows that
// share a `_key` are told apart by which copy of the key each is
// (`CompositeField.row_token/3`): when another editor drops a copy in front
// of A's row, A's row becomes the first copy, the page keeps the dropped
// row's wrapper there, and A's is removed. Which remaining row is A's cannot
// be told on the server when the copies hold the same text, so nothing is
// guessed here: the words go out as the page held them.
//
// root.html.heex brackets each patch with window events: `bp:patch-start`
// and `bp:patch-end`, whose detail carries the `liveSocket`
// (task-3469c917634da9d3). Any script can listen without another line in
// root.html.heex. They are sent at once, so a listener runs right before and
// right after LiveView changes the page. Before it (`start`), while a row's
// rich text input still waits on its debounce, the form is read as the page
// drew it, with the words typed. After it (`end`), when such an input left
// the page, that reading is posted as the form's own `autosave`, under
// `_bp_left` (`LeftPost`, which decodes it as LiveView decodes a form). The
// server reads it as a post of the page before the patch, as it reads one
// that was on its way: the words are kept, written or shown in the banner.
// An input that stayed posts as before, and one whose debounce has run, or
// that blurred (LiveView posts it then, and Chrome blurs a focused editor as
// a patch removes it; Firefox does not), is not pending.

(() => {
  if (window.BarkparkRtLeaving) return;

  // Longer than the debounce, so an input still counts while LiveView's own
  // timer may not have run yet: a post sent twice is read twice the same way,
  // one never sent is lost.
  const SLACK_MS = 100;
  const pending = new Map(); // hidden input -> the timer that forgets it
  let read = null; // {form, query, inputs}: the form before the patch

  const editorForm = () => document.getElementById("editor-form");

  const rowInput = (el) =>
    !!el &&
    el.nodeType === 1 &&
    el.tagName === "INPUT" &&
    typeof el.id === "string" &&
    el.id.startsWith("bp-rt-hidden-") &&
    !!el.form &&
    el.form.id === "editor-form" &&
    !!el.closest("[data-pt-subfield]");

  const wait = (el) => {
    const ms = parseInt(el.getAttribute("phx-debounce"), 10);
    return (Number.isNaN(ms) ? 300 : ms) + SLACK_MS;
  };

  const forget = (el) => {
    clearTimeout(pending.get(el));
    pending.delete(el);
  };

  document.addEventListener(
    "input",
    (e) => {
      const el = e.target;
      if (!rowInput(el)) return;
      clearTimeout(pending.get(el));
      pending.set(
        el,
        setTimeout(() => pending.delete(el), wait(el)),
      );
    },
    true,
  );

  // LiveView posts a waiting input at once when it blurs (the field bridge's
  // focusout, bp-array-focus.js) and drops it when its form submits.
  document.addEventListener("blur", (e) => pending.has(e.target) && forget(e.target), true);
  document.addEventListener(
    "submit",
    (e) => {
      if (e.target === editorForm()) for (const el of [...pending.keys()]) forget(el);
    },
    true,
  );

  // The form as LiveView serialises it (files aside), with the name of the
  // document it was drawn for, which LiveView sends from the form's
  // phx-value-_bp_doc, and the input that changed.
  const query = (form, target) => {
    const params = new URLSearchParams();
    for (const [name, value] of new FormData(form)) {
      if (typeof value === "string") params.append(name, value);
    }
    const doc = form.getAttribute("phx-value-_bp_doc");
    if (doc != null) params.set("_bp_doc", doc);
    params.set("_target", target);
    return params;
  };

  const start = () => {
    read = null;
    if (!pending.size) return;
    const form = editorForm();
    if (!form) return;
    const inputs = [...pending.keys()].filter((el) => el.form === form);
    if (inputs.length) read = { form, params: query(form, inputs[0].name), inputs };
  };

  const end = (liveSocket) => {
    const was = read;
    read = null;
    if (!was) return;
    // An input that blurred during the patch was posted by LiveView while it
    // was still on the page (Chrome blurs a focused element it removes).
    const left = was.inputs.filter((el) => pending.has(el) && !document.body.contains(el));
    if (!left.length) return;
    for (const el of left) forget(el);
    // The whole form is in one post; it names the first input that left.
    was.params.set("_target", left[0].name);
    const value = { _bp_left: was.params.toString() };
    // After LiveView has finished the patch it is in.
    setTimeout(() => {
      const form = editorForm();
      if (!form || !liveSocket || typeof liveSocket.execJS !== "function") return;
      liveSocket.execJS(form, JSON.stringify([["push", { event: "autosave", value }]]));
    }, 0);
  };

  window.addEventListener("bp:patch-start", start);
  window.addEventListener("bp:patch-end", (e) => end(e.detail?.liveSocket));
  window.BarkparkRtLeaving = { start, end };
})();
