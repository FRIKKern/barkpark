// node scripts/generate-hero.mjs [--check]
// One bp doc mutate batch patches a PortableDoc paragraph and publishes the post.
// See docs/decisions/0022-field-conflict-422.md and MutateFieldConflictTest.
import { readFileSync, writeFileSync } from 'node:fs';

const file = name => new URL('../' + name, import.meta.url);
const read = name => readFileSync(file(name), 'utf8');
const font = name => readFileSync(file('scripts/hero/' + name + '-var-latin.woff2')).toString('base64');

const light = {
  ink: '#141414', muted: '#525252', page: '#f7f7f7', card: '#ffffff', well: '#efefef',
  edge: '#c1c1c1', rule: '#d4d4d4', shade: '#dedede', hill: '#c1c1c1', pine: '#737373',
  rose: '#e5577a', green: '#2ea043', success: '#176b36', amber: '#965500', notice: '#fff4dc',
};
const dark = {
  ink: '#ededed', muted: '#c1c1c1', page: '#121212', card: '#1f1f1f', well: '#181818',
  edge: '#555555', rule: '#444444', shade: '#2c2c2c', hill: '#444444', pine: '#878787',
  rose: '#e5577a', green: '#3fcf8e', success: '#70dda6', amber: '#f5bc57', notice: '#382c18',
};
const palette = theme => 'svg{' + Object.entries(theme).map(([k, v]) => '--' + k + ':' + v).join(';') + '}';
const join = parts => parts.join('');
const group = (cls, content) => `<g class="${cls}">${content}</g>`;
const at = (x, y, content) => `<g transform="translate(${x} ${y})">${content}</g>`;
const path = (d, fill) => `<path fill="var(--${fill})" d="${d}"/>`;
const rect = (x, y, w, h, color) => path(`M${x} ${y}h${w}v${h}h-${w}Z`, color);
const label = (x, y, copy, cls = 'body', color = 'ink', anchor = 'start') =>
  `<text x="${x}" y="${y}" text-anchor="${anchor}" class="${cls}" fill="var(--${color})">${copy}</text>`;
const mono = (x, y, copy, color = 'muted', anchor) => label(x, y, copy, 'mono', color, anchor);

function knit(x, y, w, h, fill) {
  return at(x, y, group('surface', path(`M4 0H${w-4}v2h2v2h2V${h-4}h-2v2h-2v2H4v-2H2v-2H0V4h2V2h2Z`, fill)));
}
function card(x, y, w, h) {
  return knit(x + 2, y + 3, w, h, 'shade') + knit(x, y, w, h, 'edge')
    + knit(x + 1, y + 1, w - 2, h - 2, 'card');
}
function glyph(x, y, rows, color = 'ink', size = 2) {
  let d = '';
  rows.forEach((row, j) => {
    for (const m of row.matchAll(/#+/g)) {
      const len = m[0].length * size;
      d += `M${x + m.index * size} ${y + j * size}h${len}v${size}h-${len}Z`;
    }
  });
  return path(d, color);
}

// All state changes share one clock. Each stepped track's default style is the
// value at the payoff, so disabling animation needs no negative delay or script.
const loop = 22, still = 18, reset = 20.8;
const styles = new Map();
function track(points, base, easing = 'steps(1,end)') {
  const frames = points.map(([t, value]) => `${+(100 * t / loop).toFixed(4)}%{${value}}`).join('');
  const key = [frames, base, easing].join('|');
  if (!styles.has(key)) {
    const id = 't' + styles.size;
    styles.set(key, { id, css: `.${id}{${base};animation:${id} ${loop}s ${easing} infinite}@keyframes ${id}{${frames}}` });
  }
  return styles.get(key).id;
}
function states(changes, render) {
  const values = [...new Set(changes.map(([, value]) => value))];
  const rest = changes.findLast(([t]) => t <= still)[1];
  return join(values.map(value => {
    if (value === null) return '';
    const visibility = current => 'opacity:' + Number(current === value);
    const keys = changes.map(([t, v]) => [t, visibility(v)]);
    return group(track([...keys, [loop, keys.at(-1)[1]]], visibility(rest)), render(value));
  }));
}
const show = (a, b, content) => states([[0, null], [a, 1], [b, null]], () => content);
const swap = (t, before, after) => states([[0, before], [t, after], [reset, before]], value => value);
function rise(t, body) {
  const y = dy => 'transform:translateY(' + dy + 'px)';
  return group(track([[0, y(6)], [t, y(6)], [t + .22, y(0)], [loop, y(0)]], y(0),
    'cubic-bezier(.2,.8,.2,1)'), body);
}

// Draw each check in columns of two pixels, never a partially clipped stitch.
function check(x, y, t) {
  return join([6, 8, 10, 8, 6, 4, 2, 0].map((dy, i) =>
    show(t + i * .035, reset, rect(x + i * 2, y + dy, 2, 4, 'green'))));
}
const terminalIcon = ['#........', '.#.......', '..#......', '...#.....', '..#......', '.#.......', '#...#####'];
const postIcon = ['#######..', '#.....##.', '#.....###', '#.......#', '#.#####.#', '#.......#', '#.###...#', '#.......#', '#########'];
const boat = ['......#.....','.....##.....','....###.....','...####.....','..#####.....','......#.....','############','.##########.','..########..'];
const pine = ['....#....','...###...','..#####..','...###...','..#####..','.#######.','..#####..','.#######.','#########','....#....','....#....'];

// Maske is the house spitz. Reuse the actual stitched poses, keeping the rose
// tongue in both themes. The two sizes sit on the same grid as the wordmark.
const mark = read('docs/readme/mark.svg');
function dog(frame, scale) {
  const pose = mark.match(new RegExp(`<g id="f${frame}"[^>]*>([\\s\\S]*?)</g>`))[1];
  return `<g transform="scale(${scale})">${pose.trim().replaceAll('#f2f2f2', 'var(--ink)')}</g>`;
}

function landscape() {
  const poses = [[0, 0], [1.2, 14], [1.34, 0], [3.24, 1], [3.36, 2], [3.66, 3], [3.82, 0],
    [5.3, 14], [5.46, 0], [8, 8], [8.18, 0], [9.55, 1], [9.68, 2], [9.94, 3], [10.06, 0],
    [12.7, 14], [12.84, 0], [18.3, 14], [18.44, 0]];
  for (const start of [10.6, 14, 14.8, 15.6]) {
    [4, 5, 6, 7, 8, 9, 0].forEach((pose, i) => poses.push([start + i * .1, pose]));
  }
  const mountains = path('M0 62h10v-6h10v-6h12v-6h12v6h8v6h12v6h12v6h28v-6h10v-6h8v-6h8v-6h10v-6h10v-6h10v6h12v6h8v6h10v6h12v36H0Z', 'shade');
  const ground = path('M0 74h18v4h18v4h20v4h84v-4h20v-4h18v-4h24v30H0Z', 'hill');
  const pier = rect(0, 68, 202, 36, 'hill') + glyph(14, 38, boat, 'pine', 3)
    + rect(0, 86, 146, 6, 'pine') + rect(36, 76, 6, 28, 'pine') + rect(134, 76, 6, 28, 'pine')
    + rect(16, 72, 16, 2, 'page') + rect(158, 74, 20, 2, 'page') + rect(182, 82, 12, 2, 'page')
    + rect(148, 92, 14, 2, 'page') + rect(168, 96, 10, 2, 'page');
  const cloud = glyph(14, 20, ['.....####.....','....######....','.###########..','##############'], 'hill');
  const sun = glyph(154, 10, ['..###..','.#####.','#######','#######','#######','.#####.','..###..'], 'rose', 3);
  const grove = glyph(4, 44, pine, 'pine', 3) + glyph(32, 60, pine, 'pine')
    + glyph(166, 36, pine, 'pine', 4) + glyph(150, 58, pine, 'pine');
  const grass = [[18,90],[46,94],[58,88],[142,92],[182,88]].map(([x,y]) => rect(x,y,6,2,'pine'));
  return rect(0, 0, 202, 104, 'page') + cloud + sun + mountains
    + swap(commit, pier, ground + grove + join(grass))
    + rect(70, 86, 64, 2, 'pine') + at(58, 10, states(poses.sort(([a], [b]) => a - b), id => dog(id, 4)))
    + show(14.3, reset, glyph(140, 76, ['.#.','###','.#.'], 'rose') + rect(142,82,2,6,'pine'));
}

const [{ patch }] = JSON.parse(read('docs/readme/walk.json')).mutations;
const oldLine = 'Meet at the pier', newLine = patch.set['body[0].text'];
const previous = '81cf20', reviewed = patch.ifRevisionID.slice(0, 6), published = 'be037f';
const rejected = 3.7, review = 6.6, sent = 9.1, commit = 12.2, deliver = 15.2;

function shell() {
  const command = 'bp doc mutate -f walk.json';
  const type = [[0, 0]];
  for (let i = 1; i <= command.length; i++) type.push([.26 + i * .08, i]);
  type.push([reset, 0]);
  const input = states(type, count => label(30, 79, command.slice(0, count), 'cmd')
    + show(.05, 2.82, rect(31 + Math.round(count * 8.4), 66, 2, 16, 'rose')));
  const retry = show(8.15, sent, rect(250, 66, 2, 16, 'rose'));
  const editor = rect(1, 98, 268, 1, 'rule') + glyph(16, 116, postIcon, 'muted')
    + label(44, 131, 'walk.json', 'title') + mono(254, 130, 'patch + publish', 'muted', 'end')
    + mono(16, 162, 'ifRevisionID')
    + swap(review, label(254, 162, previous, 'cmd', 'ink', 'end'), rise(review, label(254, 162, reviewed, 'cmd', 'ink', 'end')))
    + mono(16, 186, 'fence') + label(254, 186, patch.fence, 'cmd', 'ink', 'end')
    + knit(14, 201, 242, 70, 'page')
    + mono(26, 228, '−') + swap(review, label(46, 228, 'Meet at the gate', 'cmd', 'muted'), rise(review, label(46, 228, oldLine, 'cmd', 'muted')))
    + mono(26, 254, '+', 'success') + label(46, 254, newLine, 'cmd', 'success');
  const result = states([[0, 'Ready'], [2.82, 'Checking revision'], [rejected, '422 field_conflict'],
    [review, 'Reviewed latest edit'], [sent, 'Checking revision'], [10.56, 'Revision matches'],
    [commit, '200 OK'], [reset, 'Ready']], value => {
    if (value === '422 field_conflict') return knit(14, 282, 242, 30, 'notice')
      + label(26, 302, value, 'cmd', 'amber') + mono(242, 302, 'body', 'amber', 'end');
    if (value === '200 OK') return check(18, 290, commit) + label(44, 302, value, 'cmd', 'success')
      + mono(254, 302, 'published', 'muted', 'end');
    return label(16, 302, value, 'body', 'muted');
  });
  return card(0, 0, 270, 322) + glyph(16, 16, terminalIcon) + label(44, 30, 'bp CLI', 'title')
    + mono(254, 30, '~/walks', 'muted', 'end') + rect(1, 46, 268, 1, 'rule')
    + label(14, 79, '$', 'cmd', 'muted') + input + retry + editor + result;
}

function core() {
  const plug = ['..#...#..','..#...#..','#########','.#######.','.#######.','..#####..','....#....','....#....','....###..'];
  return card(0, 0, 204, 322)
    + label(102, 28, 'Barkpark core', 'title', 'ink', 'middle')
    + mono(102, 48, 'Elixir · Phoenix', 'muted', 'middle')
    + at(1, 62, landscape())
    + glyph(16, 184, postIcon) + label(44, 199, 'PortableDoc', 'title')
    + swap(commit, label(16, 228, oldLine), rise(commit, label(16, 228, newLine)))
    + rect(1, 248, 202, 1, 'rule') + glyph(16, 266, plug, 'muted')
    + label(44, 281, 'Plugin hooks', 'body') + check(172, 268, 13.26)
    + mono(44, 303, ':after_publish');
}

const readers = [
  ['Sites', ['..######..','.#..##..#.','#..#..#..#','#..#..#..#','##########','#..#..#..#','#..#..#..#','.#..##..#.','..######..']],
  ['Desk / Studio', ['##########','#..#.....#','#..#.###.#','#..#.....#','#..#.##..#','#..#.....#','#..#.....#','#..#.....#','##########']],
  ['Agents', ['....##....','....##....','.########.','#........#','#.##..##.#','#.##..##.#','#........#','.########.','...#..#...']],
];

function reader([name, icon], i) {
  const render = (line, rev) => {
    const thumbnail = line === oldLine
      ? glyph(22, 44, boat, 'ink', 3) + rect(16, 74, 36, 2, 'pine') + rect(54, 78, 10, 2, 'pine')
      : glyph(16, 52, pine, 'pine') + glyph(32, 41, pine, 'ink', 3) + rect(14, 74, 50, 2, 'pine');
    const value = [
      () => thumbnail + label(74, 69, line, 'title'),
      () => knit(14, 44, 200, 40, 'rule') + knit(15, 45, 198, 38, 'page')
        + label(26, 69, line) + glyph(188, 56, ['......##','.....###','....###.','...###..','..###...','.###....','###.....','##......'], 'muted'),
      () => mono(16, 55, 'body[0].text') + label(16, 79, '“' + line + '”', 'cmd'),
    ][i]();
    return mono(188, 28, rev, 'muted', 'end') + value;
  };
  return at(576, 86 + i * 112, card(0, 0, 228, 98) + glyph(16, 12, icon)
    + label(42, 28, name, 'reader') + swap(deliver, render(oldLine, reviewed), rise(deliver, render(newLine, published)))
    + check(200, 14, deliver + .22 + i * .11));
}

// One incoming stitch and a three-way seam. Paired branches travel at the
// same speed. All readers replace the paragraph on exactly the same frame.
function wiring() {
  let paths = '';
  for (let i = 0; i < 5; i++) {
    const piece = rect(296 + i * 6, 246, 4, 2, 'edge');
    const active = rect(296 + i * 6, 244, 4, 6, 'rose');
    paths += piece + show(2.86 + i * .12, 3.12 + i * .12, active)
      + show(sent + i * .12, sent + .26 + i * .12, active);
  }
  function stitch(x, y, t) {
    paths += rect(x, y, 4, 4, 'edge') + show(t, t + .19, rect(x, y, 4, 4, 'rose'))
      + show(t + .19, reset, rect(x, y, 4, 4, 'green'));
  }
  for (let i = 0; i < 5; i++) stitch(530 + i * 4, 246, 13.58 + i * .06);
  for (const sign of [-1, 1]) {
    for (let j = 0; j < 14; j++) stitch(550, 246 + sign * (j + 1) * 8, 13.88 + j * .065);
  }
  stitch(550, 246, 13.88);
  for (const y of [134, 246, 358]) {
    for (let i = 0; i < 3; i++) stitch(558 + i * 6, y, 14.74 + i * .1);
  }
  return paths;
}

function windowBar() {
  return at(24, 14, dog(0, 2)) + label(74, 42, 'Barkpark', 'title')
    + label(162, 42, '/', 'body', 'muted') + label(184, 42, 'Posts', 'body', 'muted')
    + label(236, 42, '/', 'body', 'muted') + label(258, 42, 'Sunday walk', 'title')
    + knit(666, 22, 138, 30, 'well') + rect(680, 34, 8, 8, 'green')
    + label(700, 42, 'production', 'cmd') + rect(11, 64, 808, 1, 'rule');
}

function footer() {
  const captions = [
    [0, 'Edit the first paragraph of Sunday walk.'],
    [2.82, 'Check the draft against the saved revision.'],
    [rejected, 'A teammate changed the text. Their edit stays.'],
    [review, 'Review their edit before sending the patch again.'],
    [sent, 'Try again with the current revision.'],
    [10.56, 'Publish the revised paragraph.'],
    [commit, 'Saved. The publish hook runs.'],
    [13.58, 'Live readers receive the change.'],
    [deliver + .76, 'All three readers show the same revision.'],
    [reset, 'Edit the first paragraph of Sunday walk.'],
  ];
  return rect(11, 430, 808, 1, 'rule') + knit(26, 444, 56, 28, 'ink')
    + label(54, 463, 'POST', 'cmd', 'card', 'middle') + label(94, 463, '/v1/data/mutate/production', 'cmd')
    + states(captions, value => label(802, 463, value, 'body', 'ink', 'end'));
}

const scene = [
  card(10, 8, 810, 480), rect(11, 65, 808, 365, 'page'), windowBar(),
  wiring(), at(26, 86, shell()), at(324, 86, core()), ...readers.map(reader), footer(),
].join('\n');

const stylesheet = `
@font-face{font-family:Geist;src:url(data:font/woff2;base64,${font('Geist')}) format("woff2");font-weight:100 900}
@font-face{font-family:"Geist Mono";src:url(data:font/woff2;base64,${font('GeistMono')}) format("woff2");font-weight:100 900}
path{shape-rendering:crispEdges}
.surface path{shape-rendering:geometricPrecision}
text{font-family:Geist,system-ui,sans-serif;font-weight:500}
.title{font-size:16px;font-weight:650}
.body{font-size:15px}
.reader{font-size:14px;font-weight:650}
.mono,.cmd{font-family:"Geist Mono",monospace;font-size:12px}
.cmd{font-size:14px}
${[...styles.values()].map(s => s.css).join('\n')}
@media (prefers-reduced-motion: reduce){*{animation:none !important}}
`;

function hero(theme) {
  return `<svg xmlns="http://www.w3.org/2000/svg" width="830" height="500" viewBox="0 0 830 500" role="img" aria-labelledby="title desc">
<title id="title">Barkpark publishes a new meeting point for the Sunday walk</title>
<desc id="desc">bp sends a patch and publish batch. A teammate has edited the body, so the field check returns 422 field_conflict. After review, bp uses the new revision. The Elixir and Phoenix server publishes the PortableDoc paragraph, runs plugin hooks and notifies live readers. Sites, Desk and agents all read “Meet at the pines”. Revision IDs are shortened.</desc>
<!-- Generated by scripts/generate-hero.mjs. Geist and Geist Mono, The Geist Project Authors, SIL OFL 1.1. See scripts/hero/Geist-OFL.txt. -->
<style>${theme}${stylesheet}</style>
${scene}
</svg>
`;
}

for (const [name, colors] of [
  ['brand/hero-light.svg', palette(light)],
  ['brand/hero-dark.svg', palette(dark)],
  ['hero.svg', palette(light) + '@media (prefers-color-scheme: dark){' + palette(dark) + '}'],
]) {
  const target = 'docs/images/' + name;
  const svg = hero(colors);
  if (process.argv.includes('--check')) {
    if (read(target) !== svg) {
      console.error(target + ' is stale. Run node scripts/generate-hero.mjs');
      process.exitCode = 1;
    }
  } else {
    writeFileSync(file(target), svg);
    console.log(target);
  }
}
