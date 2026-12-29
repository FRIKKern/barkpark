// bp-rejoin-words.js — what was written while the connection was down is
// still there when it is back (task-293499f7e5ae7607), and is saved
// (task-39a0fec32d005c71).
//
// A dropped socket rejoins with one patch of the whole page (RejoinForm draws
// the same form generation). LiveView leaves the value of the input that has
// the focus as the browser holds it, but every other input takes the value
// the server drew. Words A typed into a field while the socket was down, then
// left the field (a click elsewhere, a collapsed row), were drawn over with
// the stored value: gone from the page, never posted, no banner. A's next key
// built on the stored text.
//
// The editor form opts out of LiveView's form recovery (`phx-auto-recover=
// "ignore"`, editor.ex: a rejoin re-posted the whole form, a draft with no
// keystroke). So the page keeps the fields typed in while the socket was down
// itself:
//
//   * a field typed in while the socket was down, or in the last moments
//     before it dropped (a debounced post that never left), or whose post the
//     server never answered (a line that died unnoticed), is remembered;
//   * the rejoin's patch (root.html.heex's `onBeforeElUpdated` hands each
//     patched element here before LiveView's rule runs) leaves such a field
//     showing what was typed, as LiveView leaves the focused one;
//   * once the page is patched, each is sent. The post carries the number and
//     the digest of the value it was typed from (`_bp_seen`), so the server
//     reads it as typed on that value: written when nobody else changed the
//     field, merged or held with the banner when somebody did.
//
// A rich text sits in a phx-update="ignore" wrapper: the patch leaves its
// words on the page, but the post its hidden input made went nowhere, so the
// words were shown and not stored. It is sent too, with its own number and
// digest (bp-rt-remote.js).
//
// One post is one field (`phx-value-_bp_only`): only what was changed here. The
// rest of the form shows values from before the drop, or from before the answer
// to the field sent first, and would be written over what others saved meanwhile.
//
// The server can tell whether somebody else changed the fields the form names in
// `data-bp-words` (`RejoinWords`), and the rich texts of objects and rows. Of any
// other field typed in (a date, a number, a slug, a link, a language) the page
// tells: it knows what the box showed as mine was written, and what I have posted
// since (`bases`). Does the rejoin's patch bring one of those, in the same row,
// nobody else has changed it, and mine is sent (decided 25 December 2026). Else
// theirs is shown and mine is told, as below. In a row with no `_key` nobody can
// tell which row it is: mine is told. So it is when a post of mine there got no
// answer, the document was saved meanwhile (`data-bp-rev`), and the field holds what
// I began to write on: somebody else may have put that back.
//
// A choice made in a list (a drop-down, radio buttons, ticks, a code with
// suggestions) is never sent, neither alone nor beside other words (decided
// 25 December 2026, task-f52ddf06af07cceb): it could be written over somebody
// else's. The page shows the stored choice and tells the server what had been
// chosen, in one post that writes nothing (`phx-value-_bp_told`). The field then
// says that it was not saved, and the person chooses again. A switch, a reference
// and a picture are such choices. The last two sit in an ignored wrapper: what the
// rejoin's patch brought for it is put in the place of the widget there.
//
// A language's rich text sits in one too, at the top, in an object or in a row, and is
// words. The server cannot tell who changed it, so the page itself knows which text
// mine was written on (`bases`). Does the rejoin's patch bring that one, or
// one I posted since, nobody else has written there: mine is sent, alone. Any other
// is somebody else's (or cannot be told from it): it is shown, and all that was
// written is told, to be copied. Not under the caret, though: with the focus in the
// text, the form carries theirs from then on, the text stays as written, and it is
// put away when the focus leaves it (`held`).
//
// A date with a time and a colour sit in a hidden input their hooks put back
// after a patch, for as long as the server shows the value they were set over.
// Such a one is sent, alone. If the hook has let go of it, somebody else set
// another value, or the field is in a row: then it is told, as a choice is.
//
// The line is back when LiveView says so for the main view
// (`phx:page-loading-stop`, after the rejoin's patch and its events), on a page
// with no editor form as well. The posts wait for the microtasks the patch
// left: bp-rt-rename.js gives the inputs of a moved row their new names in one.
// They leave before the next message is read. LiveView then holds the form
// until the server answers, so a redraw as the desk loads cannot put the stored
// value back first.
//
// LiveView can draw the rejoin's patch on a copy of the form. It does when a post of
// the desk (the field each person is in) waits for its answer just then: the panes are
// locked, and the copy is laid over them when the answer is there. What is kept, sent
// and told is then read from the copy, for the field on the page it stands for
// (`onPage`).
//
// Free text the server can tell about, that is not kept and is not what is stored
// either (its row is gone, the field is locked), is told in full (`forgotten`).
//
// Only the rejoin's patch is read this way, and only for the document the
// editor held when the socket dropped. Any other patch draws the server's
// value as before.
(function () {
  "use strict";

  // Inputs whose `value` is not what the person sees or types.
  var NOT_TEXT = /^(checkbox|radio|file|hidden|submit|button|reset|image|range|color)$/;
  // A keystroke this recent when the socket drops may still sit in its
  // debounce (500 ms on the editor) or in a post that got no answer.
  var RECENT_MS = 1500;
  // A pick's own delay (500 ms), and a moment for LiveView's timer. After that
  // its post is marked until it is answered (`unanswered`).
  var PICK_MS = 600;
  var IGNORED = '[phx-update="ignore"]';
  var ONLY = "phx-value-_bp_only";
  var TOLD = "phx-value-_bp_told";

  var down = false; // the socket dropped, and is not back
  var doc = null; // the editor's document when it dropped
  var last = new Map(); // an input of the form -> its last change (`change`)
  var typed = new Map(); // those changed while down, just before, or unanswered
  var kept = []; // fields the rejoin's patch left showing what was typed
  var stored = new Map(); // an input that is not to be sent -> what the patch draws in it
  var fresh = new Map(); // the wrapper of a pick -> the same, as the patch brought it
  var before = new WeakMap(); // a box, or the hidden input of a widget -> what it showed before the change
  var held = new Map(); // the wrapper of a text somebody else wrote in, with the caret in it
  var revs = []; // the document's revision when it dropped, and as the rejoin's patch draws it
  var drew = null; // the document the rejoin's patch draws
  var copied = false; // whether it draws the form on a copy
  var twins = new WeakMap(); // a field, or a widget's wrapper, of a copy -> the one on the page

  function form() {
    return document.getElementById("editor-form");
  }

  function revOf(f) {
    return f ? f.getAttribute("data-bp-rev") : null;
  }

  function docOf(f) {
    return f ? f.getAttribute("phx-value-_bp_doc") : null;
  }

  // An input of the document in the editor form.
  function ours(el) {
    if (!el || el.nodeType !== 1 || !el.name || el.name.indexOf("doc[") !== 0) return false;
    var f = el.form || (el.closest && el.closest("form"));
    return !!f && f.id === "editor-form";
  }

  function field(el) {
    if (!ours(el)) return false;
    return el.tagName === "TEXTAREA" || (el.tagName === "INPUT" && !NOT_TEXT.test(el.type));
  }

  function shape(name) {
    return name.replace(/\[\d+\]/g, "[]");
  }

  // Whether the form names this field as one the server can tell about.
  function named(el) {
    try {
      return JSON.parse(form().getAttribute("data-bp-words") || "[]").indexOf(shape(el.name)) >= 0;
    } catch (_e) {
      return false;
    }
  }

  // Each row on the way to the input has a `_key`: a string deeper than a
  // row's own is found again by those only (`RowPath`).
  function keyed(el) {
    var rows = el.name.match(/\[\d+\]/g) || [];
    if (!rows.length || (rows.length === 1 && /\[\d+\]\.[^.[]+$/.test(el.name))) return true;
    var at = /\[\d+\]/g;
    while (at.exec(el.name)) {
      var key = el.form.elements.namedItem(el.name.slice(0, at.lastIndex) + "._key");
      if (!key || !key.value) return false;
    }
    return true;
  }

  // The hidden input a rich text editor writes its words to. A language's
  // (`data-lang`) is a `pick`: the server cannot tell who changed it.
  function richField(el) {
    if (!ours(el) || el.type !== "hidden" || el.hasAttribute("data-lang")) return false;
    var wrap = el.closest(IGNORED);
    if (!wrap || !wrap.querySelector("bp-rich-text-editor")) return false;
    return wrap.hasAttribute("data-pt-subfield") || named(el);
  }

  function told(el) {
    return richField(el) || (field(el) && named(el) && keyed(el));
  }

  // The hidden input of a reference, a picture or a language's rich text: no
  // patch draws it again, and the server cannot tell who changed it.
  function pick(el) {
    return ours(el) && el.type === "hidden" && !!el.closest(IGNORED) && !richField(el);
  }

  // A choice in a list, or a switch (bp-pending-switch.js draws it back while the
  // line is down). So is a colour in an object or a row: one plain box, no hook.
  function choice(el) {
    if (!ours(el)) return false;
    if (el.tagName === "SELECT" || el.type === "radio" || el.type === "checkbox") return true;
    if (el.type === "color") return true;
    return el.hasAttribute("data-codelist-combobox");
  }

  // The hidden input of a date with a time, or of a colour.
  function instant(el) {
    return ours(el) && (el.hasAttribute("data-datetime-value") || el.hasAttribute("data-color-value"));
  }

  // The radio buttons of one choice.
  function group(el) {
    return Array.prototype.filter.call(el.form.elements, function (one) {
      return one.type === "radio" && one.name === el.name;
    });
  }

  function value(el) {
    if (el.type === "checkbox") return el.checked;
    if (el.type !== "radio") return el.value;
    var on = group(el).filter(function (one) { return one.checked; })[0];
    return on ? on.value : "";
  }

  // What the server drew in it, whatever it shows. LiveView sets the value over
  // it, and a hidden input's value is its attribute: its wrapper has it.
  function drawn(el) {
    if (el.type === "checkbox" || el.type === "radio") return el.hasAttribute("checked");
    if (instant(el)) return el.closest("[data-value]").getAttribute("data-value") || "";
    if (el.tagName !== "SELECT") return el.defaultValue;
    var option = el.querySelector("option[selected]") || el.options[0];
    return option ? option.value : "";
  }

  // Shows what is stored: a drop-down with the focus still shows what was chosen.
  function redraw(el) {
    (el.type === "radio" ? group(el) : [el]).forEach(function (one) {
      var is = stored.has(one) ? stored.get(one) : drawn(one);
      if (typeof is === "boolean") one.checked = is;
      else one.value = is;
    });
  }

  // Words, not a choice.
  function wrote(el) {
    return el.tagName === "TEXTAREA" || (pick(el) && !!el.closest(IGNORED).querySelector("bp-rich-text-editor"));
  }

  // The words of a rich text. A line's end is a space between them.
  function textOf(html) {
    var spaced = html.replace(/<(?=br|\/(p|li|h\d|blockquote|div|td|th)\b)/gi, " <");
    return new DOMParser().parseFromString(spaced, "text/html").body.textContent.trim().replace(/\s+/g, " ");
  }

  // What was chosen, or written in a plain field, as the person reads it. A tick,
  // a reference and a picture have no words of their own.
  function words(el) {
    var text = el.value;
    if (pick(el)) return null;
    if (el.type === "checkbox") {
      var label = el.closest("label");
      var state = label && label.querySelector(el.checked ? ".form-switch-state-on" : ".form-switch-state-off");
      if (!state) return null;
      text = state.textContent;
    }
    if (el.type === "radio") text = (el.closest("label") || el).textContent || text;
    if (el.tagName === "SELECT") text = el.selectedIndex < 0 ? "" : el.options[el.selectedIndex].textContent;
    if (el.hasAttribute("data-datetime-value") && window.BarkparkDatetime)
      text = window.BarkparkDatetime.toText(text) || text;
    return text.trim().replace(/\s+/g, " ");
  }

  // What to tell of a change: words are told in full.
  function line(name, c) {
    var said = { name: name };
    if (c.words !== null) said.mine = c.words;
    if (c.wrote) said.wrote = true;
    return said;
  }

  // The `_key` of each row the input is in: which rows, whatever their places.
  function rows(el) {
    return rowsAt(el.name, el.form);
  }

  function rowsAt(name, f) {
    var keys = [];
    var at = /\[\d+\]/g;
    while (at.exec(name)) {
      var key = f.elements.namedItem(name.slice(0, at.lastIndex) + "._key");
      keys.push((key && key.value) || "");
    }
    return keys.join();
  }

  // What was last done in an input, and where. `plain`: words the server cannot
  // tell about. `free`: free text it can tell about.
  function change(el) {
    var free = told(el);
    var c = { at: now(), choice: choice(el), pick: pick(el), instant: instant(el), plain: field(el) && !free, free: free };
    c.name = el.name;
    c.value = value(el);
    if (!c.choice && !c.pick && !c.instant && !c.plain) return c;
    c.words = words(el);
    c.wrote = wrote(el);
    c.rows = rows(el);
    if (c.plain || (c.pick && c.wrote)) {
      c.down = down;
      c.bases = bases(el);
    }
    // A row with no key, of an object: `doc[rows][0].size`.
    c.loose = !keyedRows(el);
    return c;
  }

  // The values the server can hold when nobody else has written there: the one
  // this change was made on, and each I posted since that it has not answered.
  // None when that is not known.
  function bases(el) {
    var was = last.get(el);
    if (!before.has(el)) return field(el) ? [el.defaultValue] : [];
    var shown = before.get(el);
    // The first change, or another value was drawn in it since mine.
    if (!was || !was.bases || was.value !== shown) return [shown];
    // What was written while the line was down has not left the page.
    if (was.down) return was.bases;
    // Answered: the one posted is the one it holds.
    if (down ? was.answered : answered(el, was)) return [was.value];
    // Nothing is posted while the line is down, however long ago it was written.
    return (down ? was.asked : posted(el, was)) ? was.bases.concat([was.value]) : was.bases;
  }

  // Whether a change has left the page: after its field's delay, or as it blurred.
  function posted(el, c) {
    var delay = el.getAttribute("phx-debounce");
    return c.posted || now() - c.at >= (delay === null ? 0 : parseInt(delay, 10));
  }

  function answered(el, c) {
    return posted(el, c) && !unanswered(el);
  }

  // Whether each row on the way to the input has a `_key`.
  function keyedRows(el) {
    var at = /\[\d+\](?=\.)/g;
    while (at.exec(el.name)) {
      var key = el.form.elements.namedItem(el.name.slice(0, at.lastIndex) + "._key");
      if (!key || !key.value) return false;
    }
    return true;
  }

  // LiveView marks an input from its post until the server's answer.
  function unanswered(el) {
    return el.hasAttribute("data-phx-ref-lock");
  }

  function now() {
    return Date.now();
  }

  document.addEventListener(
    "input",
    function (e) {
      if (!ours(e.target)) return;
      last.forEach(function (_c, el) {
        if (!el.isConnected) last.delete(el);
      });
      var el = e.target;
      var c = change(el);
      last.set(el, c);
      if (c.plain) before.set(el, c.value);
      if (!down) return;
      // The latest is last: of two radio buttons, the one that is on.
      typed.delete(el);
      typed.set(el, c);
      // After LiveView has read the event.
      setTimeout(function () {
        if (down) flush(el, c);
      }, 0);
    },
    true,
  );

  // What a box shows as the focus comes to it: no patch draws another value in it
  // while the focus is there.
  document.addEventListener(
    "focus",
    function (e) {
      if (field(e.target)) before.set(e.target, e.target.value);
    },
    true,
  );

  // The one input of the document in a widget's wrapper.
  function inputOf(wrap) {
    return wrap ? wrap.querySelector('input[name^="doc["]') : null;
  }

  // A widget says that it has changed, before the field bridge writes it to the
  // hidden input. What is written in a text that is held goes nowhere but here.
  // The picker in a text's link row says so too, of a document's id: the text puts
  // the link in, and says so itself after that.
  document.addEventListener(
    "bp-change",
    function (e) {
      var inside = e.target.parentElement;
      if (inside && inside.closest("bp-rich-text-editor")) return;
      var wrap = e.target.closest(IGNORED);
      var h = held.get(wrap);
      if (h) {
        h.mine = e.detail.value;
        e.stopImmediatePropagation();
      } else if (ours(inputOf(wrap))) before.set(inputOf(wrap), inputOf(wrap).value);
    },
    true,
  );

  // The field bridge blurs a hidden input to have it posted at once; and the focus
  // leaves a text.
  document.addEventListener(
    "blur",
    function (e) {
      var c = last.get(e.target);
      if (c && !down) c.posted = true;
      var wrap = held.size && e.target.closest ? e.target.closest(IGNORED) : null;
      // The focus may only have moved in it, or the text in the page.
      if (held.has(wrap)) setTimeout(function () { release(wrap); }, 0);
    },
    true,
  );

  function put(wrap, next) {
    wrap.replaceChildren.apply(wrap, Array.from(next.childNodes));
  }

  // The focus has left a text that was held: theirs is shown, and what was written
  // since it was told is told.
  function release(wrap) {
    var h = held.get(wrap);
    if (!h || down || wrap.contains(document.activeElement)) return;
    held.delete(wrap);
    if (docOf(form()) !== h.doc) return;
    if (document.body.contains(wrap)) put(wrap, h.next);
    if (h.mine !== h.told) tell([{ name: h.name, mine: textOf(h.mine), wrote: true }]);
  }

  // Somebody else's save of a text in an object or a row takes its editor off the
  // page and draws another. Not every browser says that the focus left it then.
  window.addEventListener("bp:patch-end", function () {
    held.forEach(function (_h, wrap) {
      if (!document.body.contains(wrap)) setTimeout(function () { release(wrap); }, 0);
    });
  });

  // LiveView's main view announces a dropped channel this way (`displayError`),
  // and again for each attempt that fails.
  window.addEventListener("phx:page-loading-start", function (e) {
    if (!e.detail || e.detail.kind !== "error" || down) return;
    down = true;
    doc = docOf(form());
    revs = [revOf(form()), revOf(form())];
    drew = doc;
    copied = false;
    twins = new WeakMap();
    var t = now();
    last.forEach(function (c, el) {
      if (!el.isConnected || !ours(el)) return;
      c.answered = answered(el, c);
      c.asked = posted(el, c) && !c.answered;
      if (t - c.at > (c.pick ? PICK_MS : RECENT_MS) && !unanswered(el)) return;
      // Another value is drawn in it since: mine was posted before that.
      if (c.plain && el.value !== c.value) return;
      if (c.free) c.value = el.value;
      typed.set(el, c);
      flush(el, c);
    });
  });

  // LiveView posts a waiting input when it blurs. While the line is down that goes
  // nowhere, so a change's own post is not left to go when it is back.
  function flush(el, c) {
    if (c.choice || c.pick || c.instant || c.plain) el.dispatchEvent(new Event("blur"));
  }

  // It is back, whatever page is open: the next drop is a new one.
  window.addEventListener("phx:page-loading-stop", function (e) {
    if (!down || !e.detail || e.detail.kind !== "initial") return;
    queueMicrotask(settle);
  });

  // As a keystroke would, but alone and without the field's delay: LiveView
  // posts a waiting input when it blurs.
  //
  // `message`: the post is one and no field. It is marked as one field's too: a
  // server rolled back to before the message then writes nothing of the form.
  function send(el, message) {
    var f = el.form;
    f.setAttribute(ONLY, "1");
    if (message) f.setAttribute(TOLD, message);
    try {
      el.dispatchEvent(new Event("input", { bubbles: true }));
      el.dispatchEvent(new Event("blur"));
    } finally {
      f.removeAttribute(ONLY);
      f.removeAttribute(TOLD);
    }
  }

  // The changes that are not saved, each to its field.
  function tell(lines) {
    var seen = form() && form().querySelector('input[name="_bp_seen"]');
    if (lines.length && seen) send(seen, JSON.stringify(lines));
  }

  function here(el) {
    return document.body.contains(el) && ours(el);
  }

  // What to tell of a change that is not sent; null when it is what is stored.
  // The same place in a list can be another row by now.
  function unsaved(el, c) {
    var same = here(el) && shape(el.name) === shape(c.name) && rows(el) === c.rows;
    if (here(el)) {
      if (c.instant && copied && c.now !== undefined) el.value = c.now;
      // The box of a date is its hook's to draw.
      if (c.instant) el.closest("[data-value]").dispatchEvent(new Event("bp-show-stored"));
      else redraw(el);
      // What is typed next would be typed into theirs, and posted.
      if (c.plain && !c.choice && el.value !== c.value && document.activeElement === el) el.blur();
    }
    if (same && (c.instant ? (copied ? c.now : drawn(el)) : value(el)) === c.value) return null;
    var said = line(same ? el.name : c.name, c);
    if (!same) said.gone = true;
    return said;
  }

  // A picture is an object as text, its keys in the order of whoever wrote it.
  function plainly(text) {
    try {
      return JSON.stringify(JSON.parse(text), function (_key, part) {
        if (!part || typeof part !== "object" || Array.isArray(part)) return part;
        return Object.keys(part).sort().reduce(function (all, key) {
          all[key] = part[key];
          return all;
        }, {});
      });
    } catch (_e) {
      return text;
    }
  }

  // Whether the server holds another value than mine, and it is one mine was
  // written on. Not when mine was answered: then another is somebody else's.
  function mineOver(c, now) {
    return now !== c.value && !c.answered && c.bases.indexOf(now) >= 0 && !putBack(c, now);
  }

  // Whether it can be somebody else's, though it is what I began to write on: I have
  // posted there since with no answer, and the document has been saved meanwhile. My
  // post may be what was saved, and then somebody else has put the old value back.
  function putBack(c, now) {
    var mine = c.asked || c.bases.length > 1;
    return mine && c.bases.lastIndexOf(now) === 0 && revs[0] !== revs[1];
  }

  // Whether a language's text is to be sent: in the same row, and one that has a key.
  function untouched(el, c) {
    var now = c.pick && c.bases && !c.loose && here(el) && inputOf(fresh.get(el.closest(IGNORED)));
    return !!now && rows(el) === c.rows && el.value === c.value && mineOver(c, now.value);
  }

  // Whether a box typed in is not to be sent: the page did not keep mine in it, or
  // it is another row's by now. What it is to show is in `stored`.
  function lost(el, c) {
    if (!c.plain || stored.has(el)) return stored.has(el);
    if (here(el) && rows(el) === c.rows && (kept.indexOf(el) >= 0 || c.now === c.value)) return false;
    if (c.now !== undefined) stored.set(el, c.now);
    return true;
  }

  // Whether a date with a time, or a colour, is to be sent: its hook put it back. No
  // hook runs on a copy: there the server shows the value it was set over, and it is in
  // no row.
  function restored(el, c) {
    if (!here(el) || drawn(el) === c.value || el.value !== c.value) return false;
    return !copied || (c.now === drawn(el) && !/\[\d+\]/.test(c.name));
  }

  // Whether free text the server can tell about is neither to be sent nor what is
  // stored. A rich text is sent while its editor is there (`there`), or when no patch
  // came for it.
  function forgotten(el, c) {
    if (!c.free || c.now === c.value) return false;
    if (here(el) && (kept.indexOf(el) >= 0 || (richField(el) && (c.there || (!copied && c.now === undefined))))) return false;
    // Drawn anew, with an input of its own.
    var other = here(el) ? null : form().elements.namedItem(c.name);
    if (other && other.value === c.value) return false;
    c.words = el.type === "hidden" ? textOf(c.value) : c.value.trim();
    c.wrote = true;
    return true;
  }

  // The same of a pick: its widget is put back as the server draws it, unless
  // that is what was picked. One in a row is drawn under another id when another
  // value is stored: then the page has the new widget already, with an input of its
  // own (a list's), or with this one, which LiveView put in it (`keep`).
  function unpicked(el, c) {
    var wrap = here(el) ? el.closest(IGNORED) : null;
    var next = fresh.get(wrap);
    var now = next ? inputOf(next) : form().elements.namedItem(c.name);
    if (wrap && !next) now = { name: el.name, value: c.now };
    // Another row in its place can have what was picked in the one that is gone.
    var same = !!now && rowsAt(now.name, form()) === c.rows;
    if (same && plainly(now.value) === plainly(c.value)) return null;
    if (next && c.wrote && wrap.contains(document.activeElement)) {
      held.set(wrap, { name: c.name, doc: doc, next: next, mine: c.value, told: c.value });
      el.value = now.value;
      last.delete(el);
    } else if (next) put(wrap, next);
    if (c.wrote) c.words = textOf(c.value);
    return line(c.name, c);
  }

  function settle() {
    var others = [];
    var lines = new Map();
    if (docOf(form()) !== doc || drew !== doc) typed.clear();
    typed.forEach(function (c, el) {
      if (c.instant && restored(el, c)) others.push(el);
      else if (untouched(el, c)) others.push(el);
      else if (c.pick) lines.set(c.name, unpicked(el, c));
      // One entry for the radio buttons of a choice, one for each tick.
      else if (c.choice || c.instant || lost(el, c)) lines.set(el.type === "checkbox" ? el : c.name, unsaved(el, c));
      else if (forgotten(el, c)) lines.set(c.name, line(c.name, c));
      else if (richField(el)) others.push(el);
    });
    var fields = kept.filter(function (el) { return !stored.has(el); });
    down = false;
    doc = null;
    typed.clear();
    stored.clear();
    fresh.clear();
    kept = [];

    fields.concat(others).filter(here).forEach(function (el) { send(el); });

    tell(Array.from(lines.values()).filter(Boolean));
    // One the focus left while the line was down.
    Array.from(held.keys()).forEach(release);
  }

  // The same input in the patch. A row that moved gives its inputs the name
  // of its new place; its id names the row.
  function sameInput(fromEl, toEl) {
    if (!toEl || toEl.tagName !== fromEl.tagName || !toEl.name) return false;
    if (toEl.name === fromEl.name) return true;
    return !!fromEl.id && fromEl.id === toEl.id && shape(fromEl.name) === shape(toEl.name);
  }

  // Whether what a box typed in is drawn with is somebody else's, or can be: mine
  // is not sent over it. `now`: as the box would show it.
  function theirs(fromEl, toEl) {
    var c = typed.get(fromEl);
    if (!c || c.pick) return false;
    c.now = toEl.value;
    if (!c.plain) return false;
    return stored.has(fromEl) || (c.now !== c.value && (c.loose || !mineOver(c, c.now)));
  }

  function parts(root) {
    return [root].concat(Array.from(root.querySelectorAll('[name^="doc["], ' + IGNORED)));
  }

  // The field on the page that `el` of a copy stands for; `el` itself when it is no
  // copy's. The top of a copy comes here first, before anything in it is patched: it is
  // just like the page then, so the fields are paired one by one, in order. If any two
  // differ (a copy left from before the drop) none is, and what was written is told.
  // A row that moves in the copy takes its fields with it, and they stay paired.
  function onPage(el) {
    var on = !el.parentNode && el.id && !twins.has(el) && document.getElementById(el.id);
    if (on) {
      var ones = parts(on);
      var copies = parts(el);
      var alike = ones.length === copies.length && copies.every(function (copy, i) {
        var one = ones[i];
        if (copy.tagName !== one.tagName || copy.id !== one.id || copy.name !== one.name) return false;
        return !/\._key$/.test(copy.name) || copy.value === one.value;
      });
      if (alike) copies.forEach(function (copy, i) { twins.set(copy, ones[i]); });
    }
    return twins.get(el) || el;
  }

  // Called for each patched element, before LiveView's own rule. Each view
  // rejoins with its own patch (a nested one, like the server vitals, may
  // come first), and what came for the page meanwhile is drawn after it.
  function keep(patched, toEl) {
    var fromEl = down || held.size ? onPage(patched) : patched;
    // A copy is laid over the page: what is in it has been here.
    if (twins.has(toEl)) return;
    // The newest of theirs, for the form to carry and to be shown.
    if (held.has(fromEl) && inputOf(toEl)) {
      held.get(fromEl).next = toEl.cloneNode(true);
      inputOf(fromEl).value = inputOf(toEl).value;
    }
    if (!down || !toEl || toEl.tagName !== fromEl.tagName) return;
    // The form comes before the fields in it.
    if (fromEl.id === "editor-form") {
      revs[1] = revOf(toEl);
      drew = docOf(toEl);
      copied = !patched.isConnected;
    }
    if (fromEl.matches(IGNORED)) {
      typed.forEach(function (c, el) {
        if (!fromEl.contains(el)) return;
        if (c.pick) fresh.set(fromEl, toEl.cloneNode(true));
        c.there = true;
      });
      return;
    }
    // A pick's input is patched only as it is put in a new wrapper. In a row with no
    // key it can be another row's: then it is not known.
    var picked = typed.get(fromEl);
    if (picked && picked.pick && !picked.loose) picked.now = toEl.value;
    if (choice(fromEl) || theirs(fromEl, toEl)) {
      stored.set(fromEl, drawn(toEl));
      return;
    }
    if (!field(fromEl) || !sameInput(patched, toEl)) return;
    if (!typed.has(fromEl) || fromEl.readOnly || toEl.readOnly || toEl.disabled) return;
    if (docOf(form()) !== doc || drew !== doc) return;
    if (fromEl.value === toEl.value) return;
    toEl.value = fromEl.value;
    if (kept.indexOf(fromEl) < 0) kept.push(fromEl);
  }

  window.BarkparkRejoinWords = keep;
})();
