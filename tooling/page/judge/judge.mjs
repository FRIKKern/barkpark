// The page judge: a separate grader that proves a page holds before it may
// publish. judge(snapshot) is pure: it reads a recorded measurement (boxes per
// frame and width, content sizes, sections, headings, colour pairs; no browser)
// and returns a proof bundle shaped by proof-bundle.schema.json.
//
// CLI: node judge.mjs [mutations-dir] checks the seeded faults: clean/ must
// pass, every other folder must fail exactly the law it is named after, and a
// folder with no mutations exits 1.
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';

export const JUDGE_VERSION = '0.1.0';
export const LAWS = [
  'clipped-text', 'overlap', 'horizontal-scroll', 'skipped-heading-level', 'contrast',
  'focal-outside-crop', 'missing-alt', 'empty-heading', 'reading-order', 'box-outside-section',
];
const NARROW = 320;

const channel = (v) => { const c = v / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
const luminance = (hex) => {
  const n = parseInt(hex.replace('#', ''), 16);
  return 0.2126 * channel((n >> 16) & 255) + 0.7152 * channel((n >> 8) & 255) + 0.0722 * channel(n & 255);
};
// WCAG 2 contrast ratio of two #rrggbb colours.
export function contrastRatio(fg, bg) {
  const [hi, lo] = [luminance(fg), luminance(bg)].sort((a, b) => b - a);
  return (hi + 0.05) / (lo + 0.05);
}

const inside = (p, r) => p.x >= r.x && p.x <= r.x + r.w && p.y >= r.y && p.y <= r.y + r.h;
const contains = (r, b) => b.x >= r.x && b.y >= r.y && b.x + b.w <= r.x + r.w && b.y + b.h <= r.y + r.h;
const overlaps = (a, b) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;

export function judge(snapshot, { now = snapshot.measured_at } = {}) {
  const blocks = new Map(snapshot.blocks.map((b) => [b.id, b]));
  const pinned = (a, b) => (blocks.get(a)?.pinned_with ?? []).includes(b) || (blocks.get(b)?.pinned_with ?? []).includes(a);
  const count = Object.fromEntries(LAWS.map((id) => [id, 0]));
  const boxes = {};
  let narrowSeen = false;

  for (const [frame, widths] of Object.entries(snapshot.frames)) {
    boxes[frame] = {};
    for (const [width, m] of Object.entries(widths)) {
      boxes[frame][width] = m.boxes.map(({ block, x, y, w, h }) => ({ block, x, y, w, h }));
      if (Number(width) === NARROW) {
        narrowSeen = true;
        if (m.scroll_w > NARROW) count['horizontal-scroll'] += 1;
      }
      m.boxes.forEach((box, i) => {
        const block = blocks.get(box.block) ?? {};
        if (box.content_w > box.w || box.content_h > box.h) count['clipped-text'] += 1;
        const section = m.sections[block.section];
        if (!section || !contains(section, box)) count['box-outside-section'] += 1;
        if (block.focal && box.crop && !inside(block.focal, box.crop)) count['focal-outside-crop'] += 1;
        for (const other of m.boxes.slice(i + 1)) {
          if (!pinned(box.block, other.block) && overlaps(box, other)) count.overlap += 1;
        }
      });
    }
  }
  // No 320 px measurement means the narrow law was never checked: that fails.
  if (!narrowSeen) count['horizontal-scroll'] += 1;

  const headings = snapshot.blocks.filter((b) => b.kind === 'heading');
  let previous = 0;
  for (const h of headings) {
    if (h.level > previous + 1) count['skipped-heading-level'] += 1;
    if (!String(h.text ?? '').trim()) count['empty-heading'] += 1;
    previous = h.level;
  }
  for (const b of snapshot.blocks) {
    if (b.kind === 'image' && !b.decorative && !String(b.alt ?? '').trim()) count['missing-alt'] += 1;
  }
  const reading = snapshot.reading_order ?? [];
  const order = snapshot.blocks.map((b) => b.id);
  if (reading.length !== order.length || reading.some((id, i) => id !== order[i])) count['reading-order'] += 1;

  const contrast = (snapshot.colors ?? []).map(({ fg, bg, where, large }) => {
    const ratio = contrastRatio(fg, bg);
    const min = large ? 3 : 4.5;
    if (ratio < min) count.contrast += 1;
    return { fg, bg, ratio: Math.round(ratio * 100) / 100, min, where };
  });

  const laws = LAWS.map((id) => ({ id, status: count[id] ? 'fail' : 'pass', measured: count[id], threshold: 0 }));
  return {
    doc_id: snapshot.doc_id,
    rev: snapshot.rev,
    judge_version: JUDGE_VERSION,
    judged_at: now,
    status: laws.some((l) => l.status === 'fail') ? 'fail' : 'pass',
    laws,
    boxes,
    outline: headings.map((h) => ({ level: h.level, text: String(h.text ?? '').trim() })),
    reading_order: reading,
    contrast,
    stress: snapshot.stress ?? [],
    diffs: snapshot.diffs ?? [],
  };
}

// A mutation file names its base snapshot ("extends") and the fields it sets
// ("set", dotted paths), so the seeded fault is its only difference from clean.
export function loadSnapshot(file) {
  const raw = JSON.parse(readFileSync(file, 'utf8'));
  if (!raw.extends) return raw;
  const snapshot = loadSnapshot(join(dirname(file), raw.extends));
  for (const [path, value] of Object.entries(raw.set ?? {})) {
    const keys = path.split('.');
    const last = keys.pop();
    const parent = keys.reduce((node, key) => node[key], snapshot);
    if (!(last in parent)) throw new Error(`${file}: ${path} is not in the base snapshot`);
    parent[last] = value;
  }
  return { ...snapshot, doc_id: raw.doc_id ?? snapshot.doc_id };
}

export function checkMutations(dir) {
  const names = existsSync(dir)
    ? readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory()).map((e) => e.name).sort()
    : [];
  const problems = [];
  if (!names.includes('clean')) problems.push('no clean/ snapshot');
  if (!names.some((n) => n !== 'clean')) problems.push('no mutations');
  for (const name of names) {
    const bundle = judge(loadSnapshot(join(dir, name, 'snapshot.json')));
    const failed = bundle.laws.filter((l) => l.status === 'fail').map((l) => l.id);
    const held = name === 'clean' ? bundle.status === 'pass' : failed.join() === name;
    if (!held) problems.push(`${name}: failed [${failed.join(', ')}]`);
  }
  return { names, problems };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { names, problems } = checkMutations(process.argv[2] ?? join(import.meta.dirname, 'mutations'));
  for (const p of problems) console.error(`judge: ${p}`);
  if (!problems.length) console.log(`judge: ${names.length} snapshots held`);
  process.exit(problems.length ? 1 : 0);
}
