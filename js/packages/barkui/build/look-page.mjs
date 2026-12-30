// node build/look-page.mjs: writes dist/look/, one page of real content in both looks, to be seen side by side:
//   clean.html, retro.html   the same markup, letter for letter; only data-look on <html> differs
//   nested.html              each look inside the other, three deep, both ways
// The pages load BarkUI as an app does, from the folder build/dist.mjs writes, and open from disk with no server. The
// words are the README's of this repository. build/look-shots.mjs takes the pictures.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import * as esbuild from 'esbuild'
import { registrationCalls } from '../sdk/registrations.mjs'
import { buildDist } from './dist.mjs'
import { discoverParts } from './parts.mjs'

const root = join(import.meta.dirname, '..')
export const lookDir = join(root, 'dist', 'look')
/** The parts the two looks have so far; the page holds every one of them. */
export const LOOKED = ['button', 'segmented-control', 'text-field', 'menu', 'popover', 'toolbar']
export const LOOKS = ['clean', 'retro']
export const PAGES = [...LOOKS, 'nested']

const icon = (path) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="${path}"/></svg>`

// ---------- the parts, as their example.html writes them ----------
const segmented = (id, label, options) => `<ui-segmented-control id="${id}" default-value="${options[0][0]}" data-slot="segmented-control" aria-label="${label}" role="radiogroup" aria-orientation="horizontal" data-orientation="horizontal">
      ${options.map(([value, text], i) => `<ui-segmented-control-item value="${value}" data-slot="segmented-control-item" role="radio" type="button" aria-checked="${i === 0}" tabindex="${i ? -1 : 0}" ${i ? 'data-unchecked' : 'data-checked'}>${text}</ui-segmented-control-item>`).join('\n      ')}
      <ui-segmented-control-indicator data-slot="segmented-control-indicator" role="presentation" data-orientation="horizontal" data-activation-direction="none"></ui-segmented-control-indicator>
    </ui-segmented-control>`
const item = (value, text, more = '') => `<ui-menu-item value="${value}" data-slot="menu-item" role="menuitem" tabindex="-1" ${more}>${text}</ui-menu-item>`
const menu = (id, words) => `<ui-menu id="${id}">
      <ui-menu-trigger><button id="${id}-trigger" type="button" data-slot="menu-trigger" aria-haspopup="menu" aria-expanded="false" data-closed="">${words}</button></ui-menu-trigger>
      <ui-menu-content id="${id}-content" data-slot="menu-content" side="bottom" align="end" side-offset="6">
        <ui-menu-group data-slot="menu-group">
          <ui-menu-group-label data-slot="menu-group-label">Run it</ui-menu-group-label>
          ${item('self-host', 'Self-host guide')}
          ${item('cloud', 'Set up Cloud')}
          ${item('agent', 'Connect an agent')}
          ${item('vercel', 'One-click Vercel deploy', 'disabled="" aria-disabled="true" data-disabled=""')}
        </ui-menu-group>
        <ui-menu-separator data-slot="menu-separator" role="separator"></ui-menu-separator>
        ${item('decisions', 'Architecture decisions')}
        ${item('guides', 'Developer guides')}
        <ui-menu-separator data-slot="menu-separator" role="separator"></ui-menu-separator>
        <ui-menu-checkbox-item value="token" default-checked data-slot="menu-checkbox-item" role="menuitemcheckbox" aria-checked="true" tabindex="-1" data-checked><ui-menu-item-indicator data-slot="menu-item-indicator" data-checked>${icon('M5 12l5 5L20 7')}</ui-menu-item-indicator>Keep the admin token local</ui-menu-checkbox-item>
      </ui-menu-content>
    </ui-menu>`
const field = (id, { label, value, placeholder, hint, error, readonly, disabled }) => {
  const state = `${readonly ? ' data-readonly=""' : ''}${disabled ? ' data-disabled=""' : ''}${error ? ' data-invalid=""' : ''}`
  return `<ui-field id="${id}-field" data-slot="field"${disabled ? ' data-disabled="" disabled' : ''}${error ? ' data-invalid="" invalid' : ''}>
        <ui-field-label id="${id}-label" data-slot="field-label">${label}</ui-field-label>
        <ui-input${readonly ? ' readonly' : ''}${disabled ? ' disabled' : ''}><input id="${id}" data-slot="input"${state}${error ? ' aria-invalid="true"' : ''}${value ? ` data-filled="" value="${value}"` : ''}${placeholder ? ` placeholder="${placeholder}"` : ''}${readonly ? ' readonly' : ''}${disabled ? ' disabled' : ''}></ui-input>
        ${hint ? `<ui-field-description id="${id}-hint" data-slot="field-description">${hint}</ui-field-description>` : ''}${error ? `<ui-field-error id="${id}-error" data-slot="field-error" data-invalid="">${error}</ui-field-error>` : ''}
      </ui-field>`
}
const popover = (id) => `<ui-popover id="${id}">
      <ui-popover-trigger><button id="${id}-trigger" type="button" data-slot="popover-trigger" aria-haspopup="dialog" aria-expanded="false" data-closed="">Connect</button></ui-popover-trigger>
      <ui-popover-content id="${id}-content" data-slot="popover-content" side="bottom" align="end" side-offset="6">
        <ui-popover-title id="${id}-title" role="heading" aria-level="2" data-slot="popover-title">Connect to a server</ui-popover-title>
        <ui-popover-description id="${id}-description" role="paragraph" data-slot="popover-description">If you already run a server, connect to it with <code>bp setup</code>.</ui-popover-description>
        ${field(`${id}-address`, { label: 'Address', placeholder: 'https://example.com' })}
        <div class="lp-actions">${button('Connect', 'data-variant="solid"')}</div>
        <ui-popover-close><button id="${id}-close" type="button" aria-label="Close" data-slot="popover-close" data-popover-corner=""><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="square" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg></button></ui-popover-close>
      </ui-popover-content>
    </ui-popover>`
const toolbar = (id) => {
  const toggle = (name, text, pressed) => `<ui-toggle${pressed ? ' default-pressed' : ''}><button id="${id}-${name}" type="button" data-slot="toggle" tabindex="${name === 'bold' ? 0 : -1}" aria-pressed="${pressed}"${pressed ? ' data-pressed' : ''} data-orientation="horizontal">${text}</button></ui-toggle>`
  return `<ui-toolbar id="${id}" aria-label="Format" data-slot="toolbar" role="toolbar" aria-orientation="horizontal" data-orientation="horizontal">
      <ui-toolbar-group aria-label="Text style" data-slot="toolbar-group" role="group" data-orientation="horizontal">
        ${toggle('bold', 'Bold', true)}
        ${toggle('italic', 'Italic', false)}
        ${toggle('code', 'Code', false)}
      </ui-toolbar-group>
      <ui-toolbar-separator data-slot="toolbar-separator" role="separator" aria-orientation="vertical" data-orientation="vertical"></ui-toolbar-separator>
      <ui-toolbar-group aria-label="Insert" data-slot="toolbar-group" role="group" data-orientation="horizontal">
        <ui-toolbar-button><button id="${id}-link" type="button" data-slot="toolbar-button" tabindex="-1" data-orientation="horizontal">Link</button></ui-toolbar-button>
        <ui-toolbar-button disabled><button id="${id}-clear" type="button" data-slot="toolbar-button" aria-disabled="true" tabindex="-1" data-disabled data-orientation="horizontal">Clear</button></ui-toolbar-button>
      </ui-toolbar-group>
    </ui-toolbar>`
}
const button = (text, more = '') => `<ui-button><button data-slot="button" type="button" ${more}>${text}</button></ui-button>`

// ---------- the words, from the README ----------
const FAMILY = [
  ['Barkpark', 'Runs the server, API, plugins and bp CLI.'],
  ['Barkpark Studio', 'Opens documents side by side in a browser.'],
  ['PortableDoc', 'Defines document blocks, editing operations and renderers.'],
  ['Agility Editor', 'Edits pages as they appear on the web.'],
  ['Fluid Editor', 'Arranges page blocks on a responsive grid.'],
  ['Barkever', 'Keeps notes and projects on an offline canvas.'],
  ['BarkBot', 'Gives an agent its own computer.'],
  ['Barkdown', 'Brings notes, agents and browsing to one desktop app.'],
  ['MinMacs', 'Helps reclaim CPU and memory from the macOS menu bar.'],
  ['Supervision', 'Tracks news, plans and artwork across the family.'],
]
const THREE = [
  ['Keep your content on your own server.', 'One Postgres database holds your documents and their revision history.'],
  ['Protect a teammate’s edit.', 'A patch can check just the fields it changes and tell you which ones someone else edited.'],
  ['Publish once.', 'A site, an editor and an agent can listen for changes to the same post.'],
]
const AREAS = [
  ['Server', 'Define fields, save drafts and query posts with GROQ.', 'The Docker Compose stack is experimental.'],
  ['Studio', 'Watch two people edit one post in a recorded test.', 'Live editing support varies by app.'],
  ['CLI and agents', 'Share the task queue with an agent.', 'Give new tokens the publish permission only if they need to publish.'],
  ['Sites', 'Read posts with the JavaScript SDK.', 'The SDK packages are previews.'],
  ['Hosting', 'Barkpark Cloud runs the server for you.', 'One-click Vercel deploy still needs a platform token.'],
]

/** The page: a bar, the family at the side, a text with its tools, a dense list and a form. */
const whole = () => `<main class="lp">
  <header class="lp-bar">
    <h1>Barkpark</h1><p>An open-source content server</p>
    <div class="lp-tools">
    ${segmented('lp-room', 'Room between the rows', [['dense', 'Dense'], ['airy', 'Airy']])}
    ${menu('lp-guides', 'Guides')}
    ${popover('lp-connect')}
    ${button('Publish')}
    </div>
  </header>
  <nav class="lp-side" aria-label="The Barkpark family">
    <h2>The Barkpark family</h2>
    <ul>${FAMILY.map(([name, what], i) => `<li><a href="#lp-text"${i ? '' : ' aria-current="page"'} title="${what}">${name}</a></li>`).join('')}</ul>
  </nav>
  <div class="lp-main">
    <section class="lp-text" id="lp-text">
      ${toolbar('lp-format')}
      <h2>Three things matter most</h2>
      <p class="lp-lead">Barkpark is an open-source content server for teams that publish to websites and apps. Run it on your laptop or your own server, then use Studio, the <code>bp</code> command line or an agent to edit the same documents through one API.</p>
      <ol>${THREE.map(([a, b]) => `<li><strong>${a}</strong> ${b}</li>`).join('')}</ol>
    </section>
    <section class="lp-list" aria-labelledby="lp-where">
      <h2 id="lp-where">Where we are</h2>
      <div class="lp-row lp-head" aria-hidden="true"><span>Area</span><span>What you can do today</span><span>Where to take care</span></div>
      <ul>${AREAS.map(([a, b, c]) => `<li class="lp-row"><strong>${a}</strong><span>${b}</span><span>${c}</span></li>`).join('')}</ul>
    </section>
  </div>
  <form class="lp-form" aria-labelledby="lp-form-name" onsubmit="return false">
    <h2 id="lp-form-name">Sunday’s walk</h2>
    ${field('lp-title', { label: 'Title', value: 'Sunday’s walk', hint: 'The site, Studio and an agent all read the same revision.' })}
    ${field('lp-place', { label: 'Meeting point', value: 'Meet at the pines', error: '422 field_conflict. A competing edit to the body stops both operations.' })}
    ${field('lp-base', { label: 'Database', placeholder: 'barkpark_trial', hint: 'Choose a name you haven’t used.' })}
    ${field('lp-revision', { label: 'Revision', value: 'd2a46e1957e76a9d', readonly: true })}
    ${field('lp-kind', { label: 'Type', value: 'post', disabled: true })}
    <div class="lp-actions">${button('Review')}${button('Cancel', 'data-variant="ghost"')}${button('Discard', 'data-variant="destructive"')}</div>
    <div class="lp-actions">${button('Publish the post', 'data-variant="solid" data-size="lg"')}</div>
  </form>
</main>`

/** A piece with one of each, for the nested page; `id` starts every id in it. The words of the retro choice are of uneven
    length, so a box that does not follow its own word cuts it. */
const piece = (id, look, inner = '') => `<section class="lp-piece" data-look="${look}" data-piece="${id}">
  <h2>${look === 'clean' ? 'Clean' : 'Retro'}</h2>
  ${toolbar(`${id}-format`)}
  ${field(`${id}-place`, { label: 'Meeting point', value: 'Meet at the pines' })}
  <div class="lp-actions">${look === 'clean'
    ? segmented(`${id}-on`, 'Where it is read', [['site', 'Site'], ['studio', 'Studio'], ['agent', 'Agent']])
    : segmented(`${id}-on`, 'Which posts are shown', [['all', 'All'], ['drafts', 'Drafts'], ['review', 'Waiting for review']])}</div>
  <div class="lp-actions">${button('Publish', 'data-variant="solid"')}${button('Review')}${menu(`${id}-guides`, 'Guides')}</div>
  ${inner}
</section>`
const nested = () => `<main class="lp-nested">
${piece('a', 'clean', piece('b', 'retro', piece('c', 'clean')))}
${piece('d', 'retro', piece('e', 'clean', piece('f', 'retro')))}
</main>`

export function renderLookPage(name) {
  if (!PAGES.includes(name)) throw new Error(`look-page: no page named ${name}`)
  const html = `<!doctype html>
<html lang="en" data-look="${name === 'nested' ? 'clean' : name}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>BarkUI, ${name}</title>
<link rel="stylesheet" href="barkui/tokens.css">
<link rel="stylesheet" href="barkui/fonts.css">
<link rel="stylesheet" href="barkui/barkui.css">
<link rel="stylesheet" href="look.css">
<script src="look.js" defer blocking="render"></script>
</head>
<body>
${name === 'nested' ? nested() : whole()}
</body>
</html>
`
  const ids = [...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])
  const twice = ids.find((id, i) => ids.indexOf(id) !== i)
  if (twice) throw new Error(`look-page: ${name} prints id "${twice}" more than once`)
  return html
}

export async function buildLookPages({ out = lookDir } = {}) {
  const parts = discoverParts().filter((p) => LOOKED.includes(p.name))
  if (parts.length !== LOOKED.length) throw new Error(`look-page: ${LOOKED.length - parts.length} of the parts ${LOOKED.join(', ')} are not here`)
  mkdirSync(out, { recursive: true })
  buildDist({ out: join(out, 'barkui') })
  writeFileSync(join(out, 'look.css'), readFileSync(join(import.meta.dirname, 'look-page.css')))
  for (const name of PAGES) writeFileSync(join(out, `${name}.html`), renderLookPage(name))
  // Ready when the parts are defined and every face the page asks for has loaded; a face that fails is said, not hidden.
  const ready = `document.fonts.ready
    .then(() => Promise.all([...document.fonts].map((f) => f.load())))
    .then(() => requestAnimationFrame(() => document.documentElement.setAttribute('data-ready', '')))
    .catch((e) => document.documentElement.setAttribute('data-failed', String(e?.message ?? e)))`
  await esbuild.build({
    stdin: { contents: [...registrationCalls(parts), ready].join('\n'), resolveDir: root, sourcefile: 'look-entry.js' },
    bundle: true,
    format: 'iife',
    minify: true,
    define: { 'process.env.NODE_ENV': '"production"' },
    target: 'es2022',
    legalComments: 'none',
    outfile: join(out, 'look.js'),
    logLevel: 'warning',
  })
  return { out, files: PAGES.map((name) => join(out, `${name}.html`)) }
}

if (process.argv[1] === import.meta.filename) {
  buildLookPages().then(({ files }) => console.log(`look: ${files.join(', ')}`), (e) => {
    console.error(`look-page: ${e.message}`)
    process.exit(1)
  })
}
