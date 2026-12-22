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
// yet stay. A MutationObserver callback runs as a microtask right after the
// patch that changed the attribute, before any timer or input event, so the
// next post (the 500 ms debounce, a click) reads the new names.

(() => {
  if (window.__bpRtRename) return;
  window.__bpRtRename = true;

  const WRAP = "[data-pt-subfield]";

  const follow = (w) => {
    const name = w.dataset.ptSubfield;
    const input = name && w.querySelector(':scope > input[type="hidden"][id^="bp-rt-hidden-"]');
    if (!input || input.name === name) return;
    const was = input.name;
    input.name = name;

    const owner = w.querySelector(':scope > input[name="_bp_rt_owner[]"]');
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

    for (const said of w.querySelectorAll(":scope > input[data-bp-rt-seen], :scope > input[data-bp-rt-drew]")) {
      if (said.value.startsWith(was + "|")) said.value = name + said.value.slice(was.length);
    }
  };

  const followAll = () => {
    for (const w of document.querySelectorAll(WRAP)) follow(w);
  };

  new MutationObserver((records) => {
    for (const r of records) if (r.target.matches && r.target.matches(WRAP)) follow(r.target);
  }).observe(document.documentElement, {
    subtree: true,
    attributes: true,
    attributeFilter: ["data-pt-subfield"],
  });

  followAll();
})();
