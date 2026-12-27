// bp-rt-rename — a row's rich text editor posts under the row's place now
// (task-d24c493daaefc627).
//
// The editor sits in a phx-update="ignore" wrapper ([data-pt-subfield]).
// On the desk a keyed row's wrapper id names the row by its `_key`, not
// its index, so when another editor's save reorders the rows, LiveView
// moves the wrapper with its row: the text it shows is that row's own. The
// inputs inside are not patched, though, and kept the name of the index the
// row had. The page posts the whole form, so A's next edit anywhere put
// each moved row's rich text under the other's index, with no banner.
//
// The wrapper's own `data-pt-subfield` is patched (only its children are
// ignored), so it names the row's index now. Each input inside follows it:
// the hidden value input, the name in the `_bp_rt_owner[]` entry (its key
// and draw digest stay: they say what the editor was drawn on), and the
// name in `_bp_rt_seen[]` and `_bp_rt_drew[]`. The editor is not remounted, so words not posted
// yet stay. The names are given as the patch ends (`bp:patch-end`), so the next
// post reads the new ones. A change outside such a patch is followed by the
// MutationObserver's own callback, a microtask: before any timer or key.
//
// One post did not wait for that (task-3ac37cde7539502e). When a row above is
// removed, LiveView moves the rows below it in the page. An editor that has the
// focus loses it as it is moved, in the middle of the patch, and the loss of
// focus posts the words waiting there at once: with some rows under their new
// places and the hidden inputs under their old ones. The server wrote a row's
// text into the row that had come to that place. Such a post now waits until the
// patch is done and the inputs have their names. An input the patch took off the
// page posts nothing here; bp-rt-leaving.js sends its words.
//
// An image in a row is the same: its wrapper ([data-pick-subfield]) goes with the
// row, and the picker writes every change (library, upload, focal point, alt
// text) to the one hidden input inside. That input follows here too, with the
// name in its `_bp_drawn_in[]` entry. For a choice whose own row is gone, see
// bp-media-picker.js.

(() => {
  if (window.__bpRtRename) return;
  window.__bpRtRename = true;

  const WRAP = "[data-pt-subfield], [data-pick-subfield]";
  const VALUE = 'input[type="hidden"][id^="bp-rt-hidden-"], input[type="hidden"][id^="bp-mp-hidden-"]';

  const follow = (w) => {
    const name = w.dataset.ptSubfield || w.dataset.pickSubfield;
    const input = name && [...w.children].find((el) => el.matches(VALUE));
    if (!input || input.name === name) return;
    const was = input.name;
    input.name = name;

    const owner = w.querySelector(':scope > input[name="_bp_rt_owner[]"], :scope > input[name="_bp_drawn_in[]"]');
    if (owner) {
      try {
        const entry = JSON.parse(owner.value);
        if (Array.isArray(entry) && entry[0] === was) {
          entry[0] = name;
          owner.value = JSON.stringify(entry);
        }
      } catch (_e) {
        // Not an entry this file reads: left as the server drew it.
      }
    }

    for (const report of w.querySelectorAll(":scope > input[data-bp-rt-seen], :scope > input[data-bp-rt-drew]"))
      if (report.value.startsWith(was + "|")) report.value = name + report.value.slice(was.length);
  };

  const followAll = () => {
    for (const w of document.querySelectorAll(WRAP)) follow(w);
  };

  const followed = (records) => {
    for (const r of records) if (r.target.matches && r.target.matches(WRAP)) follow(r.target);
  };
  const observer = new MutationObserver(followed);
  observer.observe(document.documentElement, {
    subtree: true,
    attributes: true,
    attributeFilter: ["data-pt-subfield", "data-pick-subfield"],
  });

  // root.html.heex brackets each patch with these two (task-3469c917634da9d3).
  let patching = false;
  const late = new Set();

  // A patch runs to its end in one go, so a microtask comes after all of it (and
  // after one that follows it at once) and before a click, a timer or the page
  // being left.
  //
  // The names do not wait for it: a post can come right after the patch.
  const done = () => {
    followed(observer.takeRecords());
    patching = false;
    if (!late.size) return;
    queueMicrotask(() => {
      const inputs = [...late];
      late.clear();
      followAll();
      for (const input of inputs) if (input.isConnected) input.dispatchEvent(new Event("blur"));
    });
  };

  // An error in the middle of a patch leaves it without its end.
  window.addEventListener("bp:patch-start", () => {
    patching = true;
    queueMicrotask(() => patching && done());
  });
  window.addEventListener("bp:patch-end", done);

  // The blur that posts at once is sent on the hidden input (the field bridge).
  // Caught on its way down, before LiveView's own listener on the input.
  window.addEventListener(
    "blur",
    (e) => {
      const el = e.target;
      if (!patching || !el || typeof el.matches !== "function") return;
      if (!el.matches(VALUE) || !el.closest(WRAP)) return;
      e.stopImmediatePropagation();
      late.add(el);
    },
    true,
  );

  followAll();
})();
