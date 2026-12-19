// Runs the shipped `Hooks.PressAnswer` object (cut out of root.html.heex by
// `BarkparkWeb.PressAnswer`) over a rendered page, without a browser.
//
//   node press_answer_harness.mjs <dir>
//
// <dir>/hook.js  the object literal, `{ … }`
// <dir>/in.json  { tree, location, target }: LazyHTML's tree as
//                {t, a, c} / text nodes, the page URL, and the element to
//                click, as a list of compound selectors read left to right
//                as descendants
//
// Prints {"before": …, "after": …}, the text of #bp-press-answer either side
// of one plain click. The DOM is a stub: elements, attributes, text, parent
// links and the selectors the hook asks for. A selector it cannot read throws,
// so a hook that starts asking something new fails the test instead of
// quietly matching nothing.
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const dir = process.argv[2];
const hookSrc = fs.readFileSync(path.join(dir, "hook.js"), "utf8");
const input = JSON.parse(fs.readFileSync(path.join(dir, "in.json"), "utf8"));

class Text {
  constructor(text, parent) { this.data = text; this.parentNode = parent; }
  get textContent() { return this.data; }
}

class El {
  constructor(tag, attrs, parent) {
    this.tagName = tag.toUpperCase();
    this.attrs = attrs;
    this.parentNode = parent;
    this.childNodes = [];
  }
  getAttribute(n) { return Object.prototype.hasOwnProperty.call(this.attrs, n) ? this.attrs[n] : null; }
  hasAttribute(n) { return Object.prototype.hasOwnProperty.call(this.attrs, n); }
  removeAttribute(n) { delete this.attrs[n]; }
  setAttribute(n, v) { this.attrs[n] = String(v); }
  get id() { return this.getAttribute("id") || ""; }
  get ownerDocument() { return document; }
  get target() { return this.getAttribute("target") || ""; }
  get href() { return new URL(this.getAttribute("href") || "", input.location).href; }
  get dataset() {
    const out = {};
    for (const [k, v] of Object.entries(this.attrs)) {
      if (k.startsWith("data-")) out[k.slice(5).replace(/-([a-z])/g, (_m, c) => c.toUpperCase())] = v;
    }
    return out;
  }
  get children() { return this.childNodes.filter((n) => n instanceof El); }
  get textContent() { return this.childNodes.map((n) => n.textContent).join(""); }
  set textContent(v) { this.childNodes = v === "" ? [] : [new Text(String(v), this)]; }
  matches(sel) { return sel.split(",").some((one) => matchCompound(this, one.trim())); }
  closest(sel) {
    for (let n = this; n instanceof El; n = n.parentNode) if (n.matches(sel)) return n;
    return null;
  }
  contains(other) {
    for (let n = other; n; n = n.parentNode) if (n === this) return true;
    return false;
  }
  querySelectorAll(sel) {
    const out = [];
    const walk = (n) => { for (const c of n.children) { if (c.matches(sel)) out.push(c); walk(c); } };
    walk(this);
    return out;
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
}

// tag, #id, .class, [attr], [attr="v"] — compound only.
function matchCompound(el, sel) {
  const re = /^([a-zA-Z][\w-]*)?((?:#[\w-]+|\.[\w-]+|\[[\w-]+(?:="[^"]*")?\])*)$/;
  const m = sel.match(re);
  if (!m || sel === "") throw new Error("press_answer_harness: unsupported selector " + JSON.stringify(sel));
  if (m[1] && m[1].toUpperCase() !== el.tagName) return false;
  const parts = m[2].match(/#[\w-]+|\.[\w-]+|\[[\w-]+(?:="[^"]*")?\]/g) || [];
  return parts.every((p) => {
    if (p[0] === "#") return el.getAttribute("id") === p.slice(1);
    if (p[0] === ".") return (el.getAttribute("class") || "").split(/\s+/).includes(p.slice(1));
    const [, name, val] = p.match(/^\[([\w-]+)(?:="([^"]*)")?\]$/);
    return val === undefined ? el.hasAttribute(name) : el.getAttribute(name) === val;
  });
}

function build(node, parent) {
  if (typeof node === "string") return new Text(node, parent);
  const el = new El(node.t, node.a, parent);
  el.childNodes = node.c.map((c) => build(c, el));
  return el;
}

const root = new El("html", {}, null);
root.childNodes = input.tree.map((n) => build(n, root));

const listeners = {};
const document = {
  getElementById: (id) => root.querySelector("#" + id),
  querySelectorAll: (sel) => root.querySelectorAll(sel),
  addEventListener: (type, fn) => { (listeners[type] ||= []).push(fn); },
  removeEventListener() {},
};
let timer = 0;
const window = {
  setTimeout: () => ++timer,
  clearTimeout() {},
  setInterval: () => ++timer,
  clearInterval() {},
  addEventListener() {},
  removeEventListener() {},
  requestAnimationFrame: () => ++timer,
};
const ctx = { document, window, location: { href: input.location }, URL, JSON, console };
vm.createContext(ctx);
const hookDef = vm.runInContext("(" + hookSrc + ")", ctx);

const bar = document.getElementById("studio-bar");
if (!bar) throw new Error("press_answer_harness: no #studio-bar on the page");
const region = document.getElementById("bp-press-answer");
if (!region) throw new Error("press_answer_harness: no #bp-press-answer on the page");

const hook = Object.assign(Object.create(null), hookDef, { el: bar });
hook.mounted();

let target = root;
for (const sel of input.target) {
  target = target.querySelector(sel);
  if (!target) throw new Error("press_answer_harness: nothing matches " + JSON.stringify(input.target));
}

const before = region.textContent;
const ev = { type: "click", target, defaultPrevented: false, metaKey: false, ctrlKey: false, shiftKey: false, altKey: false, button: 0 };
for (const fn of listeners.click || []) fn(ev);

process.stdout.write(JSON.stringify({ before, after: region.textContent }));
