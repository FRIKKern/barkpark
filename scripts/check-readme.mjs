// Offline. Use the same Node and Python 3 already present in PR meta gates.
import { execFileSync } from 'node:child_process';
import { readFileSync, realpathSync, statSync } from 'node:fs';
import { relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = realpathSync(fileURLToPath(new URL('../', import.meta.url)));
const run = (command, args) => execFileSync(command, args, { cwd: root, stdio: 'inherit' });
run(process.execPath, ['scripts/generate-hero.mjs', '--check']);

const readme = readFileSync(resolve(root, 'README.md'), 'utf8');
const fail = message => { throw new Error('README.md — ' + message); };
const rot = readme.match(/\b(?:TBD|TODO|FIXME|placeholder|Claude|GPT|Gemini|Astra|Opus|Fable|Neon)(?=\b|\d)|\/Users\//i);
if (rot) fail('remove ' + rot[0]);

const svgs = new Set();
const paths = new Set();
const badge = 'https://barkpark.cloud/button.svg';

function checkLink(raw, image = false) {
  // The hosted deploy badge has its own dimensions and is served from this tree.
  if (raw === badge) raw = 'cloud/priv/static/button.svg';
  if (/^(?:https?:|mailto:|\/\/)/i.test(raw)) {
    if (image) fail('use a repository image instead of ' + raw);
    return;
  }
  if (!raw || /^[\w+.-]+:/.test(raw)) fail('invalid link ' + raw);
  const path = decodeURIComponent(raw.split(/[?#]/, 1)[0]);
  if (!path && !image) return; // same-page anchor
  const full = resolve(root, path.replace(/^\//, ''));
  const info = statSync(full, { throwIfNoEntry: false });
  if (!info || (image && !info.isFile())) fail('missing ' + raw);
  const local = relative(root, realpathSync(full));
  if (local === '..' || local.startsWith('../')) fail('outside this repo ' + raw);
  paths.add(local);
  if (/\.svg$/i.test(local)) svgs.add(local);
}

// Check destinations in inline Markdown, linked badges and reference definitions.
// Ignore examples in fenced code. A link can have an optional title.
const prose = readme.replace(/^(?:\x60{3,}|~~~).*?^(?:\x60{3,}|~~~)\s*$/gms, '');
for (const m of prose.matchAll(/\]\(\s*(?:<([^>]+)>|((?:[^\s()]|\([^()]*\))*))\s*(?:["'][^"']*["'])?\s*\)/g)) {
  const start = prose.lastIndexOf('[', m.index);
  checkLink(m[1] ?? m[2], prose[start - 1] === '!' && prose[m.index - 1] !== ')');
}
for (const m of prose.matchAll(/^\s{0,3}\[[^\]]+\]:\s*(?:<([^>]+)>|(\S+))/gm)) checkLink(m[1] ?? m[2]);

if (!readme.includes('<!-- news:start -->') || !readme.includes('<!-- news:end -->')) fail('missing news markers');

const pictures = new Set();
let pair;
for (const [, closing, name, attributes] of prose.matchAll(/<(\/?)(picture|img|source|a)\b([^>]*)>/gi)) {
  const attrs = Object.fromEntries([...attributes.matchAll(/([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/g)]
    .map(([, k, a, b, c]) => [k.toLowerCase(), a ?? b ?? c]));
  if (name.toLowerCase() === 'picture') {
    if (closing) {
      if (!pair?.dark || !pair.light || pair.light === pair.dark) fail('picture needs distinct dark and light images');
      if (!pair.light.endsWith('-light.svg') || pair.dark !== pair.light.replace(/-light\.svg$/, '-dark.svg')) {
        fail('mismatched dark and light artwork for ' + pair.light);
      }
      pictures.add(pair.light);
      pair = undefined;
    } else {
      if (pair) fail('nested picture');
      pair = {};
    }
    continue;
  }
  if (closing) continue;
  if (attrs.href !== undefined) checkLink(attrs.href);
  if (attrs.src !== undefined) checkLink(attrs.src, true);
  if (attrs.srcset !== undefined) {
    for (const candidate of attrs.srcset.split(',')) checkLink(candidate.trim().split(/\s+/)[0], true);
  }
  if (name.toLowerCase() === 'img') {
    if (!attrs.src || !attrs.alt?.trim()) fail('img needs src and descriptive alt text');
    if (pair) pair.light = attrs.src;
  }
  if (pair && /prefers-color-scheme:\s*dark/i.test(attrs.media)) pair.dark = attrs.srcset;
}
if (pair) fail('unclosed picture');
for (const file of ['readme/wordmark', 'readme/milestones', 'images/brand/hero', 'readme/architecture', 'readme/park-scene']) {
  if (!pictures.has('docs/' + file + '-light.svg')) fail('missing picture for ' + file);
}
if (!svgs.has('docs/images/hero.svg')) fail('missing link to the adaptive hero');
run('python3', ['scripts/hero/check-svg.py', ...svgs]);
console.log('README OK · ' + paths.size + ' local paths · ' + svgs.size + ' SVGs · generated heroes current');
