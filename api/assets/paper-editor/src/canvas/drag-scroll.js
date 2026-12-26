// drag-scroll.js — while a block is dragged near the top or bottom of what the reader
// sees of the canvas, the page scrolls that way (block-handle.js).
//
// What scrolls is the canvas itself, a panel around it, or the window: the innermost
// one that can still move, then the next one out. It stops where the canvas ends, so
// the canvas never leaves the screen for what stands above or below it.

const ZONE = 72; // px from the edge where scrolling starts
const EDGE = 2; // px from the edge that count as at it: a pointer can't pass the edge of the screen
const START = 4; // px towards the edge before a drag that began inside the zone scrolls
const SLOW = 60; // px a second at the zone's inner end
const FAST = 1500; // px a second at the edge and outside it
const RAMP = 300; // ms to full speed
const LONGEST_FRAME = 50; // ms: after a pause the page goes on, it does not jump
const AIR = 16; // px shown past the canvas's own end, so the drop line there is whole

// One pixel of the screen, in the page's own: more than 1 when the page is zoomed out.
export const screenPixel = (view) => 1 / (view?.devicePixelRatio || 1);

const outer = (el) => el.assignedSlot || el.parentElement || el.getRootNode?.().host || null;
const shows = (overflow) => !overflow || overflow === "visible";
const clipTo = (a, b) => ({
  top: Math.max(a.top, b.top), bottom: Math.min(a.bottom, b.bottom),
  left: Math.max(a.left, b.left), right: Math.min(a.right, b.right),
});

// The part of an element its content shows in: no borders, no scrollbars.
function innerBox(el) {
  const r = el.getBoundingClientRect();
  const top = r.top + (el.clientTop || 0);
  const left = r.left + (el.clientLeft || 0);
  return { top, bottom: top + el.clientHeight, left, right: left + el.clientWidth };
}

// Whether `el` moved. "instant": a page with `scroll-behavior: smooth` would start each
// small step over again before it got anywhere.
function nudge(el, by) {
  const before = el.scrollTop;
  if (typeof el.scrollTo === "function") el.scrollTo({ top: before + by, behavior: "instant" });
  else el.scrollTop = before + by;
  return el.scrollTop !== before;
}

export class DragScroll {
  // host: the canvas element. content: the editor's own element inside it.
  // startY: where the drag began. onScroll(): after each step that moved something.
  constructor({ host, content, startY, onScroll }) {
    this._host = host;
    this._content = content;
    this._y = startY;
    this._onScroll = onScroll;
    this._frame = null;
    this._far = null; // the longest the pointer has been from each edge
    this.edges = null; // { top, bottom } of what the reader sees of the canvas
    this._rest();
  }

  // The pointer is at y.
  move(y) {
    if (!this._around) this._look();
    if (!this._far) {
      this._measure();
      this._far = { up: -Infinity, down: -Infinity };
      this._pull();
    }
    this._y = y;
    this._measure();
    if (!this._pull()) this._rest();
    else if (this._frame == null) this._frame = requestAnimationFrame((now) => this._tick(now));
  }

  stop() {
    this._rest();
    this._onScroll = null;
  }

  _rest() {
    if (this._frame != null) cancelAnimationFrame(this._frame);
    this._frame = null;
    this._last = null;
    this._direction = 0;
    this._held = 0;
    this._carry = 0;
  }

  _tick(now) {
    this._frame = null;
    this._measure();
    const pull = this._pull();
    if (!pull) { this._rest(); return; }
    if (pull.direction !== this._direction) this._rest();
    const passed = this._last == null ? 0 : Math.min(now - this._last, LONGEST_FRAME);
    this._last = now;
    this._direction = pull.direction;
    this._held += passed;
    const speed = (SLOW + (FAST - SLOW) * pull.depth ** 2) * Math.min(1, this._held / RAMP);
    // Whole pixels, and at least one of the screen's: a browser may round less than that away. The page
    // would stand still, and look as if it was at its end.
    const least = Math.ceil(screenPixel(this._host.ownerDocument.defaultView));
    this._carry += (speed * passed) / 1000;
    const step = Math.floor(this._carry);
    if (step >= least) {
      this._carry -= step;
      if (!this._scroll(pull.direction, step)) { this._rest(); return; }
      this._onScroll?.();
      if (!this._onScroll) return; // the drag ended in there
    }
    this._frame = requestAnimationFrame((time) => this._tick(time));
  }

  // Which way the pointer pulls, and how hard (0..1), or null. A drag that begins inside
  // the zone pulls only once the pointer has gone further towards the edge.
  _pull() {
    if (!this.edges) return null;
    const { top, bottom } = this.edges;
    const zone = Math.min(ZONE, (bottom - top) / 3);
    const depth = (side, distance) => {
      this._far[side] = Math.max(this._far[side], distance);
      if (distance <= EDGE) return 1;
      const from = Math.min(zone, this._far[side] - START);
      return distance < from ? (from - distance) / (from - EDGE) : 0;
    };
    const up = depth("up", this._y - top);
    const down = depth("down", bottom - this._y);
    if (!up && !down) return null;
    return up > down ? { direction: -1, depth: up } : { direction: 1, depth: down };
  }

  // The boxes around the canvas that cut it off or scroll it, innermost first.
  _look() {
    const doc = this._host.ownerDocument;
    const root = doc.documentElement;
    const flow = (el) => getComputedStyle(el).overflowY;
    const pageFlow = shows(flow(root)) ? flow(doc.body) : flow(root);
    this._around = new Set();
    for (let el = this._host; el; el = outer(el)) this._around.add(el);
    this._boxes = [];
    let fixed = false; // the page does not move what is fixed to the screen
    let skip = false; // an absolute box passes by the static ones around it
    for (const el of this._around) {
      if (el === root) break;
      const { position, overflowY } = getComputedStyle(el);
      if (skip && (!position || position === "static")) continue;
      // The window takes over the body's overflow when the root has none.
      const isPage = el === doc.body && shows(flow(root));
      if (!shows(overflowY) && !isPage) this._boxes.push({ el, scrolls: /auto|scroll|overlay/.test(overflowY) });
      fixed = position === "fixed";
      if (fixed) break;
      skip = position === "absolute";
    }
    this._page = fixed || /hidden|clip/.test(pageFlow) ? null : doc.scrollingElement || root;
  }

  _measure() {
    const host = this._host.getBoundingClientRect();
    const view = this._host.ownerDocument.defaultView || window;
    let canvas = { top: host.top, bottom: host.bottom, left: host.left, right: host.right };
    if (this._boxes[0]?.el !== this._host) {
      // A canvas held to a height its words run past.
      const words = this._content.getBoundingClientRect();
      if (words.bottom > words.top) canvas = { ...canvas, top: Math.min(host.top, words.top), bottom: Math.max(host.bottom, words.bottom) };
    }
    let clip = { top: 0, bottom: view.innerHeight, left: 0, right: view.innerWidth };
    for (const box of this._boxes) {
      box.inner = innerBox(box.el);
      clip = clipTo(clip, box.inner);
    }
    this._canvas = canvas;
    const seen = clipTo(clip, canvas);
    if (!(seen.bottom > seen.top && seen.right > seen.left)) { this.edges = null; return; }
    const top = this._uncovered(seen, seen.top, 1);
    const bottom = this._uncovered(seen, seen.bottom, -1);
    this.edges = { top: top === seen.top ? clip.top : top, bottom: bottom === seen.bottom ? clip.bottom : bottom };
  }

  // Where the canvas shows from, when a bar lies over its top (inwards 1) or bottom (-1).
  _uncovered(seen, from, inwards) {
    const tree = this._host.getRootNode?.();
    if (typeof tree?.elementFromPoint !== "function") return from;
    const middle = (seen.top + seen.bottom) / 2;
    const end = (x) => {
      let y = from;
      for (let i = 0; i < 8; i++) {
        const over = tree.elementFromPoint(x, y + inwards);
        if (!over || this._around.has(over) || this._host.contains(over)) return y;
        const r = over.getBoundingClientRect();
        y = inwards > 0 ? Math.max(y + 1, r.bottom) : Math.min(y - 1, r.top);
        if ((middle - y) * inwards <= 0) return from; // over the whole canvas: not a bar
      }
      return y;
    };
    // A bar crosses the canvas. A small thing that floats over it is at one of the two.
    const width = seen.right - seen.left;
    const ends = [end(seen.left + width / 4), end(seen.left + (width * 3) / 4)];
    return inwards > 0 ? Math.min(...ends) : Math.max(...ends);
  }

  _scroll(direction, step) {
    let shown = this._canvas;
    const room = () => Math.floor(AIR + (direction > 0 ? shown.bottom - this.edges.bottom : this.edges.top - shown.top));
    for (const { el, scrolls, inner } of this._boxes) {
      const by = el === this._host ? step : Math.min(step, room());
      if (scrolls && by > 0 && nudge(el, by * direction)) return true;
      shown = clipTo(shown, inner);
    }
    const by = Math.min(step, room());
    return !!this._page && by > 0 && nudge(this._page, by * direction);
  }
}
