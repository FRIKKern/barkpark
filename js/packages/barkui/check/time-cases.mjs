// Checks the group's proof page, the stages that affect its readings, and the timing lines it prints.
import { appendFileSync, cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { partsDir } from '../build/parts.mjs'
import { PART_MS, runCheck } from './check.mjs'
import { copyAs, edit } from './copy.mjs'
import { split } from './jobs.mjs'
import { TOLERANCE } from './stage-tolerance.mjs'

const ONLY = ['noscript']
const PRESSED = ['pressed']
const OTHER = 'other-button'

/** Runs a job of `names` (the button alone) over a folder of the button, a copy of it (OTHER, which follows it on the
    page of every part) and the copies `more`. `plant` changes the copy `at` and `plantCss` styles the page. */
async function job(plant = () => {}, only = ONLY, more = [], at = OTHER, names = ['button'], { plantCss = '', checkOverlap = false } = {}) {
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-time-case-'))
  try {
    const dir = join(scratch, 'parts')
    cpSync(join(partsDir, 'button'), join(dir, 'button'), { recursive: true })
    for (const name of [OTHER, ...more]) copyAs(join(dir, 'button'), name)
    plant(join(dir, at))
    const logs = []
    const out = join(scratch, 'out')
    const { ok, proof } = await runCheck({ dir, out, proofFile: join(scratch, 'proof.json'), names, only, plantCss, checkOverlap, surfaces: false, motion: false, states: false, log: (l) => logs.push(l) })
    let html = ''
    try {
      html = readFileSync(join(out, 'index.html'), 'utf8')
    } catch {}
    return { ok, proof, logs, html }
  } finally {
    rmSync(scratch, { recursive: true, force: true })
  }
}

const say = (what, held) => (held ? true : (console.log(`    ${what}`), false))

async function readsOverlap() {
  // other-button follows button, but is two stages after aa-button. Its decoration can cover either stage.
  const css = `
[data-part="${OTHER}"]::after {
  content: '';
  position: fixed;
  top: 60px;
  left: 25vw;
  width: 50vw;
  height: 16px;
  background: magenta;
  z-index: 100;
}`
  const { ok, proof, logs } = await job(() => {}, ONLY, ['aa-button'], OTHER, ['aa-button', 'button'], { plantCss: css, checkOverlap: true })
  const earlier = proof?.parts?.['aa-button']
  const next = proof?.parts?.button
  return (
    say(`the check missed the stage painting over aa-button: ${logs.join(' | ')}`, !ok && earlier?.failed?.startsWith(`${OTHER}'s stage paints over aa-button's stage`) && earlier?.lights?.noscript?.pass === false) &&
    say(`the check counted the stage that follows button: ${next?.failed ?? logs.join(' | ')}`, next?.lights?.noscript?.pass === true)
  )
}

async function readsFaintOverlapOnTheShowroom() {
  // The real showroom, every part folder. The tooltip's stage is neither the checkbox nor the stage that follows it.
  // Its bar is as faint as the design's faintest shadow (--ui-shadow's 6% black), above the raster noise the
  // comparison lets through, so a viewer would see it on the checkbox.
  const barTop = 40
  const barHeight = 24
  const css = `
[data-part="tooltip"]::after {
  content: '';
  position: fixed;
  top: ${barTop}px;
  left: 0;
  width: 100vw;
  height: ${barHeight}px;
  background: rgb(0 0 0 / 0.06);
  z-index: 100;
}`
  const scratch = mkdtempSync(join(tmpdir(), 'barkui-time-case-'))
  try {
    const logs = []
    const { ok, proof } = await runCheck({ dir: partsDir, out: join(scratch, 'out'), proofFile: join(scratch, 'proof.json'), names: ['checkbox'], only: ONLY, plantCss: css, checkOverlap: true, surfaces: false, motion: false, states: false, log: (l) => logs.push(l) })
    const failed = proof?.parts?.checkbox?.failed ?? ''
    const hit = /^tooltip's stage paints over checkbox's stage at 1440px in neutral light: \d+ pixels change by up to (\d+) of 255/.exec(failed)
    const most = Number(hit?.[1])
    const rows = /at page coordinates \(\d+, (\d+)\) to \(\d+, (\d+)\) \(viewport top at page y (\d+)\)$/.exec(failed)
    const [first, last, top] = rows?.slice(1).map(Number) ?? []
    return (
      say(`the check missed the tooltip's faint bar over the checkbox on the showroom: ${failed || logs.join(' | ')}`, !ok && most > TOLERANCE && most < 32) &&
      say(`the box falls outside the tooltip's ${barHeight}px band at viewport y ${barTop}: ${failed}`,
        first >= top + barTop && first <= last && last < top + barTop + barHeight)
    )
  } finally {
    rmSync(scratch, { recursive: true, force: true })
  }
}

const FOREIGN = 'zz-button'
const BUTTON_JOB = split(['button', OTHER, FOREIGN], 1).find((g) => g.parts.includes('button')).parts
const PRIMARY_STEP = 'Tab reaches #button-primary'

function primaryStep(dir) {
  writeFileSync(join(dir, 'press.mjs'), `export const steps = [{
    name: ${JSON.stringify(PRIMARY_STEP)},
    keys: ['Tab'],
    expect: (root) => document.activeElement === root.querySelector('#button-primary') || 'the primary button lost its Tab stop',
  }]
`)
}

// The foreign part is beyond the button's follower, so a page of just the job and its follower loses it.
const crossGroupJob = (plant, only) => job(plant, only, [FOREIGN], 'button', BUTTON_JOB)

async function crossGroupPress(plant) {
  const { ok, proof, logs } = await crossGroupJob((d) => {
    primaryStep(d)
    plant(d)
  }, PRESSED)
  const part = proof?.parts?.button
  const held = !ok && part?.steps.some((s) => s.name === PRIMARY_STEP && !s.pass && s.detail === 'the primary button lost its Tab stop')
  return say(`the button's step did not fail by name: ${part?.lights?.pressed?.detail ?? logs.join(' | ')}`, held)
}

export const TIME_CASES = [
  {
    name: "a job's page prints its parts' stages and the one that follows each of them on the page of every part, and no other stage",
    only: ONLY,
    direct: async () => {
      // On the page of every part: aa-button, button, other-button, zz-button. The job reads the button.
      const one = await job((d) => {
        // Within the same stage, two options can use one name. Separate forms can also reuse a field name.
        appendFileSync(join(d, 'example.html'), '\n<div hidden><input type="radio" name="choice"><input type="radio" name="choice"><form><input name="email"></form></div>\n')
        appendFileSync(join(d, '..', 'zz-button', 'example.html'), '\n<form hidden><input name="email"></form>\n')
      }, ONLY, ['aa-button', 'zz-button'], 'button')
      // On the page of every part: aa-button, ab-button, button, other-button, zz-button. The job reads aa-button and
      // the button, which are no run of neighbours there (check/jobs.mjs split): ab-button follows aa-button.
      const two = await job(() => {}, ONLY, ['aa-button', 'ab-button', 'zz-button'], OTHER, ['aa-button', 'button'])
      const printed = (r, n) => r.html.includes(`data-part="${n}"`)
      return (
        say(`the job did not pass: ${one.logs.join(' | ')}`, one.ok) &&
        say('the proof page holds no button', printed(one, 'button')) &&
        say(`the proof page holds no ${OTHER}, the stage that follows the button on the page of every part`, printed(one, OTHER)) &&
        say('the proof page holds aa-button or zz-button, stages that neither are read nor follow a part read', !printed(one, 'aa-button') && !printed(one, 'zz-button')) &&
        say(`the job of aa-button and the button did not pass: ${two.logs.join(' | ')}`, two.ok) &&
        say('its page holds no ab-button, the stage that follows aa-button on the page of every part', printed(two, 'ab-button')) &&
        say(`its page holds no ${OTHER}, the stage that follows the button`, printed(two, OTHER)) &&
        say('its page holds zz-button, a stage that neither is read nor follows a part read', !printed(two, 'zz-button'))
      )
    },
  },
  {
    name: "a job prints each part's seconds against its limit, and names the parts over two thirds of it or that none is",
    only: ONLY,
    direct: async () => {
      const { ok, logs } = await job()
      // The button's own lines: those after its name, each set in by two spaces.
      const own = []
      for (const l of logs.slice(logs.indexOf('button') + 1)) {
        if (!l.startsWith('  ')) break
        own.push(l)
      }
      const line = new RegExp(`^  time: \\d+\\.\\d s of its ${PART_MS / 1000} s limit$`)
      return (
        say(`the job did not pass: ${logs.join(' | ')}`, ok) &&
        say(`the button's lines carry no one line of its seconds against its limit: ${own.join(' | ')}`, logs.includes('button') && own.filter((l) => line.test(l)).length === 1) &&
        say('expected one longest page-helper call for button', own.filter((l) => /^  longest page-helper call: .*button .*\.mjs:\d+:\d+ .*total=\d+ms .*→ finish=\d+ms, reply=\d+ms$/.test(l)).length === 1) &&
        say('no line names the parts over two thirds of the limit, or says none is', logs.includes(`time: no part used more than two thirds of the ${PART_MS / 1000} s limit`))
      )
    },
  },
  {
    name: "a job reads its parts with every part's sheet: a rule of a part outside the job that styles its stage is read",
    only: ['phone'],
    direct: async () => {
      // The rule is aa-button's, whose stage is hidden on the page read for button.
      const { ok, proof, logs } = await job((d) => appendFileSync(join(d, 'part.css'), '\n[data-slot="button"] { margin-inline-start: 600px; }\n'), ['phone'], ['aa-button'], 'aa-button')
      const phone = proof?.parts?.button?.lights?.phone
      return say(`the button's phone light did not read the other part's rule: ${phone?.detail ?? logs.join(' | ')}`, !ok && phone && !phone.pass && /wide in a 390px window/.test(phone.detail))
    },
  },
  {
    name: "a part is read with every other stage hidden but the one that follows it: another part's stage on the job's page draws nothing on its page",
    only: ['phone'],
    direct: async () => {
      // The job reads aa-button and the button; aa-button's stage runs past a 390px window. The page of aa-button
      // draws it; the button's page hides it.
      const wide = (d) => appendFileSync(join(d, 'example.html'), `\n<div data-demo-row><span data-demo-label>${'Wide'.repeat(60)}</span></div>\n`)
      const { ok, proof, logs } = await job(wide, ['phone'], ['aa-button'], 'aa-button', ['aa-button', 'button'])
      const phone = (n) => proof?.parts?.[n]?.lights?.phone
      return (
        say(`aa-button's phone light did not read its own stage: ${phone('aa-button')?.detail ?? logs.join(' | ')}`, !ok && phone('aa-button') && !phone('aa-button').pass && /page is \d+px wide in a 390px window/.test(phone('aa-button').detail)) &&
        say(`the button's phone light read another part's stage: ${phone('button')?.detail ?? logs.join(' | ')}`, phone('button')?.pass === true)
      )
    },
  },
  {
    name: 'paint from a stage turns an earlier part red and leaves its immediate predecessor green',
    only: ONLY,
    direct: readsOverlap,
  },
  {
    name: "another stage's paint, as faint as the design's faintest shadow, turns a part red",
    only: ONLY,
    direct: readsFaintOverlapOnTheShowroom,
  },
  {
    name: 'a stage with no visible clip in one view turns its part red',
    only: ONLY,
    direct: async () => {
      const css = `@media (max-width: 390px) {
        [data-color-scheme="dark"] [data-part="button"] { display: none; }
      }`
      const { ok, proof, logs } = await job(() => {}, ONLY, [FOREIGN], OTHER, ['button'], { plantCss: css, checkOverlap: true })
      const failed = proof?.parts?.button?.failed
      return say(`the check did not fail the view without a visible clip: ${failed ?? logs.join(' | ')}`,
        !ok && failed === "the overlap check compared no visible clips of button's stage at 390px in neutral dark")
    },
  },
  {
    name: 'a job still builds the page of every folder: a folder it does not read that does not build refuses the job',
    only: ONLY,
    direct: async () => {
      const { ok, proof, logs } = await job((d) => appendFileSync(join(d, 'part.css'), '\n#other-button-after { color: #ff0000; }\n'))
      return say(`the job was not refused by the folder it does not read: ${logs.join(' | ')}`, !ok && proof === null && logs.some((l) => l.includes(`parts/${OTHER}/part.css`)))
    },
  },
  {
    name: 'a cross-group demo makes the button step fail by name',
    only: PRESSED,
    rest: true,
    direct: () => crossGroupPress((d) => {
      writeFileSync(join(d, '..', FOREIGN, 'demo.mjs'), `export default function (root) {
      document.querySelector('#button-primary').disabled = true
    }
`)
    }),
  },
  {
    name: 'a cross-group UI SDK module makes the button step fail by name',
    only: PRESSED,
    rest: true,
    direct: () => crossGroupPress((d) => {
      // Register ui-button from the foreign part alone. On upgrade it disables its native child.
      for (const dir of [d, join(d, '..', OTHER)]) {
        edit(join(dir, 'part.json'), (t) => JSON.stringify({ ...JSON.parse(t), imports: [], react: false }))
      }
      edit(join(d, 'example.html'), (t) => t.replace('<ui-button><button id="button-primary"', '<ui-button disabled><button id="button-primary"'))
    }),
  },
  {
    name: 'a cross-group form name is refused by name',
    only: ONLY,
    rest: true,
    direct: async () => {
      const name = 'shipping-speed'
      const { ok, logs } = await crossGroupJob((d) => {
        for (const dir of [d, join(d, '..', FOREIGN)]) {
          appendFileSync(join(dir, 'example.html'), `
<label><input type="radio" name="${name}" checked> Standard</label>
`)
        }
      }, ONLY)
      return say(`the shared form name was not refused by name: ${logs.join(' | ')}`, !ok && logs.some((l) =>
        l.includes(`form name "${name}"`) && l.includes('parts/button') && l.includes(`parts/${FOREIGN}`)))
    },
  },
]
