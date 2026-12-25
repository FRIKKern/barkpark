// The showroom page as one string. Parts arrive from discovery; proof lights
// arrive from dist/proof.json, written by the check. A light is on only when
// the last run proved it for this part in the same full showroom.
/** The sheet's surfaces; the switch sets data-surface on every part's stage. */
export const SURFACES = ['base', 'raised', 'sunken', 'inverse']

// The lights, by key and label (check/lights.mjs).
import { LIGHTS } from '../check/lights.mjs'
export { LIGHTS }

import { waitLine } from './sheet-waits.mjs'

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

export function lightState(part, proof, foundation, key) {
  const run = proof?.parts?.[part.name]
  if (!run?.lights?.[key]) return { on: false, why: 'not run yet' }
  if (run.hash !== part.hash) return { on: false, why: 'stale: the part folder changed after the run' }
  if (proof.foundation !== foundation) return { on: false, why: 'stale: the full showroom or its check changed after the run' }
  if (run.failed || proof.errors?.length) return { on: false, why: 'the last run failed' }
  const l = run.lights[key]
  return { on: l.pass === true, why: l.detail || (l.pass ? 'proved' : 'failed') }
}

function lights(part, ctx) {
  const items = LIGHTS.map(([key, label]) => {
    const { on, why } = lightState(part, ctx.proof, ctx.foundation, key)
    const text = key === 'skins' ? `${ctx.skins.length} skins` : label
    return `<li class="sr-light" data-light="${key}" data-on="${on}"><span class="sr-dot" aria-hidden="true"></span><span>${esc(text)}</span><span class="sr-state">${on ? 'on' : 'off'}</span><span class="sr-why">${on ? '' : esc(why)}</span></li>`
  })
  // The surfaces the run proved them on; the switch in controls.mjs greys them on any other surface.
  const on = ctx.proof?.parts?.[part.name]?.lights?.skins?.surfaces ?? SURFACES
  const said = on.length === SURFACES.length ? 'every surface' : on.join(', ')
  return `<ul class="sr-lights" data-proved-on="${esc(on.join(' '))}" aria-label="Proof from the last check run">${items.join('')}<li class="sr-proved" data-said="${esc(said)}">proved on ${esc(said)}</li></ul>`
}

/** Plain lines for what the sheet does not deliver yet, from the numbers the check measured. */
function waits(part, proof) {
  const measures = proof?.parts?.[part.name]?.measures ?? {}
  const lines = (measures.waits ?? []).filter((w) => w.now < w.needs).map((w) => `<p class="sr-wait" data-task="${esc(w.task)}">${esc(waitLine(w, w.now))}</p>`)
  // Proof lines: what the check holds every control to, and the controls that say they draw no boundary.
  const run = proof?.parts?.[part.name]
  const bounds = Object.entries(measures).filter(([k]) => k === 'boundary' || k.startsWith('boundary:')).map(([, m]) => m.min)
  const low = Math.min(...bounds)
  if (measures.boundary && low >= 3)
    lines.push(`<p class="sr-wait">control boundary ${low.toFixed(2)}:1 or more on every control${bounds.length > 1 ? ` on all ${bounds.length} surfaces` : ''}, needs 3:1</p>`)
  const bare = (run?.textOnly ?? []).flatMap((t) => t.controls)
  if (bare.length) lines.push(`<p class="sr-wait">text-only, no boundary, label held to text rules: ${bare.map(esc).join(', ')}</p>`)
  const free = proof?.parts?.[part.name]?.paintFree ?? []
  if (free.length) lines.push(`<p class="sr-wait">${free.length} element${free.length === 1 ? '' : 's'} carry no paint: ${free.map((f) => esc(f.selector)).join(', ')}</p>`)
  return lines.join('')
}

function radios(name, label, values, checked) {
  const items = values.map(
    (v) => `<label class="sr-radio"><input type="radio" name="${name}" value="${esc(v)}"${v === checked ? ' checked' : ''}><span>${esc(v)}</span></label>`,
  )
  return `<fieldset class="sr-group"><legend>${label}</legend>${items.join('')}</fieldset>`
}

/** What the part does not cover (part.json "notCovered"), in its one place under the summary; nothing when the
    part covers all of its element. */
function notCovered(json) {
  if (!json.notCovered?.length) return ''
  const items = json.notCovered.map((x) => {
    const label = x.case
      ? `${esc(x.name)} (case)`
      : x.name.split(',').map((n) => `<code>${esc(n.trim())}</code>`).join(', ')
    return `<li>${label}: ${esc(x.why)}</li>`
  })
  return `<div class="sr-not-covered"><p>Not covered</p><ul>${items.join('')}</ul></div>`
}

function partSection(part, ctx) {
  const { name, json } = part
  return `<section class="sr-part" id="part-${name}" aria-labelledby="part-${name}-title">
  <header class="sr-part-head">
    <h2 id="part-${name}-title" tabindex="-1">${esc(name)}</h2>
    <p class="sr-meta">${esc(json.family)} · <code>&lt;${esc(json.element)}&gt;</code></p>
    <p class="sr-summary">${esc(json.summary)}</p>
    ${notCovered(json)}
    ${lights(part, ctx)}
    ${waits(part, ctx.proof)}
  </header>
  <div class="sr-stage" data-part="${name}" data-surface="base"${json.react ? ' data-react-face=""' : ''}>
${part.example}
  </div>
  <details class="sr-source"><summary>Markup: parts/${name}/example.html</summary><pre><code>${esc(part.example)}</code></pre></details>
</section>`
}

export function renderPage({ parts, proof, skins, foundation, uiSdkVersion }) {
  const ctx = { proof, skins, foundation }
  const errors = proof?.errors ?? []
  const failed = Object.entries(proof?.parts ?? {}).find(([, r]) => r.failed)
  const at = proof && `<time datetime="${esc(proof.ranAt)}">${esc(proof.ranAt.replace('T', ' ').slice(0, 16))} UTC</time>`
  // Count the entries in a joined proof that still match the parts and full showroom on this page.
  const runs = proof?.runs?.length
  const proved = proof && proof.foundation === foundation
    ? parts.filter((p) => proof.parts?.[p.name]?.hash === p.hash).length
    : 0
  const joined = runs ? ` They join ${runs} group run${runs === 1 ? '' : 's'}, which proved ${proved} of the ${parts.length} part${parts.length === 1 ? '' : 's'} here.` : ''
  const run = errors.length
    ? `${runs > 1 ? 'A check run' : 'The last check run'} failed: it logged errors, so every proof light is off.`
    : failed
    ? `${runs > 1 ? 'A check run' : 'The last check run'} failed for ${esc(failed[0])}. ${esc(failed[1].failed)}`
    : proof
    ? `Proof lights from the ${runs > 1 ? 'check runs ending' : 'check run'} at ${at} in ${esc(proof.browser)}.${joined}`
    : 'No check run yet, so every proof light is off. Run <code>pnpm run check</code>.'
  // Wait for the DOM and hold the first paint so UI SDK writes its initial sheets during startup.
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>BarkUI showroom</title>
<link rel="stylesheet" href="fonts/fonts.css">
<link rel="stylesheet" href="barkui.css">
<link rel="stylesheet" href="tokens.css">
<link rel="stylesheet" href="showroom.css">
<script src="showroom.js" defer blocking="render"></script>
</head>
<body>
<header class="sr-top">
  <div class="sr-title">
    <h1>BarkUI</h1>
    <p>${parts.length} part${parts.length === 1 ? '' : 's'} on UI SDK ${esc(uiSdkVersion)}. ${run}</p>
    ${errors.length ? `<ul>${errors.map((error) => `<li>${esc(error)}</li>`).join('')}</ul>` : ''}
  </div>
  <form class="sr-controls" data-controls hidden aria-label="View">
    ${parts.some((p) => p.json.react) ? radios('face', 'Face', ['react', 'web'], 'react') : ''}
    ${radios('skin', 'Skin', skins, skins[0])}
    ${radios('scheme', 'Scheme', ['light', 'dark', 'system'], 'system')}
    ${radios('surface', 'Surface', SURFACES, 'base')}
    ${radios('width', 'Width', ['desktop', 'phone'], 'desktop')}
    ${radios('corner', 'Corner', ['soft', 'stitch', 'round', 'square', 'smooth'], 'soft')}
    ${radios('profile', 'Profile', ['standard', 'quiet'], 'standard')}
  </form>
</header>
<div class="sr-body">
  <nav class="sr-index" aria-label="Parts"><ul>${parts.map((p) => `<li><a href="#part-${p.name}">${esc(p.name)}</a></li>`).join('')}</ul></nav>
  <main class="sr-main">
${parts.map((p) => partSection(p, ctx)).join('\n')}
  </main>
</div>
</body>
</html>
`
}
