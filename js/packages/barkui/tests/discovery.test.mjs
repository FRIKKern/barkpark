import { cpSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, describe, expect, it } from 'vitest'
import { discoverParts, NOT_COVERED_WORDS, REQUIRED_FILES } from '../build/parts.mjs'

const realParts = join(import.meta.dirname, '..', 'parts')
let dirs = []
const scratch = () => {
  const d = mkdtempSync(join(tmpdir(), 'barkui-parts-'))
  dirs.push(d)
  return d
}
afterEach(() => {
  for (const d of dirs) rmSync(d, { recursive: true, force: true })
  dirs = []
})

// A folder that is a valid part, written from nothing but its own files.
function plantPart(root, name, skip = [], example) {
  const dir = join(root, name)
  cpSync(join(realParts, 'button'), dir, { recursive: true })
  // The button's ids, moved under this part's own prefix.
  const html = readFileSync(join(dir, 'example.html'), 'utf8').replaceAll('id="button-', `id="${name}-`)
  writeFileSync(join(dir, 'example.html'), example ?? html)
  writeFileSync(
    join(dir, 'part.json'),
    JSON.stringify({ name, family: 'test', element: 'ui-button', imports: ['button'], summary: 'A planted part.' }),
  )
  for (const f of skip) rmSync(join(dir, f))
  return dir
}

describe('discoverParts', () => {
  it('finds every part folder in the real tree, button among them', () => {
    const names = discoverParts(realParts).map((p) => p.name)
    expect(names).toContain('button')
    expect(names).toEqual(readdirSync(realParts, { withFileTypes: true }).filter((e) => e.isDirectory()).map((e) => e.name).sort())
  })

  it('finds a new folder with no edit anywhere else', () => {
    const root = scratch()
    cpSync(realParts, root, { recursive: true })
    const before = discoverParts(root).map((p) => p.name)
    plantPart(root, 'zz-planted')
    const after = discoverParts(root).map((p) => p.name)
    // Whatever the real parts are called: the planted one is added, and nothing else changes.
    expect([...after].sort()).toEqual([...before, 'zz-planted'].sort())
    const planted = discoverParts(root).find((p) => p.name === 'zz-planted')
    expect(planted.example).toContain('ui-button')
    expect(planted.json.summary).toBe('A planted part.')
  })

  for (const missing of REQUIRED_FILES) {
    it(`refuses a folder with no ${missing}, naming the folder and the file`, () => {
      const root = scratch()
      plantPart(root, 'half-done', [missing])
      expect(() => discoverParts(root)).toThrow(new RegExp(`half-done.*${missing.replace('.', '\\.')}`))
    })
  }

  it('refuses a part.json whose name is not its folder', () => {
    const root = scratch()
    const dir = plantPart(root, 'one')
    writeFileSync(join(dir, 'part.json'), JSON.stringify({ name: 'two', family: 'x', element: 'ui-button', imports: [], summary: 's' }))
    expect(() => discoverParts(root)).toThrow(/one.*part\.json.*"two"/)
  })

  it('refuses an import that names no BarkUI behavior', () => {
    const root = scratch()
    const dir = plantPart(root, 'one')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, imports: ['missing-control'] }))
    expect(() => discoverParts(root)).toThrow(/parts\/one: part\.json imports unknown BarkUI behavior "missing-control"/)
  })

  it('gives each part a content hash that moves when any of its files moves', () => {
    const root = scratch()
    const dir = plantPart(root, 'hashed')
    const a = discoverParts(root)[0].hash
    writeFileSync(join(dir, 'example.html'), '<p>changed</p>')
    expect(discoverParts(root)[0].hash).not.toBe(a)
  })

  it('refuses an example id outside the part\'s own prefix', () => {
    const root = scratch()
    plantPart(root, 'aa', [], '<ui-button><button id="save" data-slot="button">Save</button></ui-button>')
    expect(() => discoverParts(root)).toThrow(/parts\/aa: example\.html id "save" must start with "aa-"/)
  })

  it('refuses two parts that print the same id', () => {
    const root = scratch()
    plantPart(root, 'aa', [], '<ui-button><button id="aa-x-1" data-slot="button">One</button></ui-button>')
    plantPart(root, 'aa-x', [], '<ui-button><button id="aa-x-1" data-slot="button">Two</button></ui-button>')
    expect(() => discoverParts(root)).toThrow(/id "aa-x-1" is printed by both parts\/aa and parts\/aa-x/)
  })

  it('refuses a demo.mjs that is not one function of its part\'s root', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    writeFileSync(join(dir, 'demo.mjs'), "for (const el of document.querySelectorAll('ui-button')) el.remove()\n")
    expect(() => discoverParts(root)).toThrow(/parts\/aa: demo\.mjs must `export default function \(root\)`/)
  })

  for (const [what, line] of [
    ['a <style> element', '<style>button { background-image: linear-gradient(red, red) }</style>'],
    ['a style= attribute', '<ui-button><button id="aa-x" data-slot="button" style="background: #fff">X</button></ui-button>'],
    ['an on*= handler', '<ui-button><button id="aa-x" data-slot="button" onclick="go()">X</button></ui-button>'],
    ['a <script> element', '<script>document.body.remove()</script>'],
    ['a <font> element', '<font color="red">X</font>'],
    ['a bgcolor= attribute', '<table bgcolor="#ff0000"><tr><td>X</td></tr></table>'],
    ['a declared shadow root', '<div><template shadowrootmode="open"><b>Ghost</b></template></div>'],
    // The tokenizer reads a slash, or a quoted value's closing quote, as the end of the attribute before it.
    ['a declared shadow root after a slash', '<div><template/shadowrootmode="open"><b>Ghost</b></template></div>'],
    ['a declared shadow root right after a quoted value', '<div><template id="aa-t"shadowrootmode="open"><b>Ghost</b></template></div>'],
    ['a declared shadow root in capitals after a tab', '<div><TEMPLATE\tSHADOWROOTMODE=open><b>Ghost</b></TEMPLATE></div>'],
    ['a <canvas> element', '<canvas width="40" height="10"></canvas>'],
    ['an <iframe> element', '<iframe src="data:text/html,x"></iframe>'],
    ['a <video> element', '<video></video>'],
  ]) {
    it(`refuses an example.html with ${what}, naming the file and line`, () => {
      const root = scratch()
      plantPart(root, 'aa', [], `<p>fine</p>\n${line}\n`)
      expect(() => discoverParts(root)).toThrow(/parts\/aa\/example\.html line 2: /)
    })
  }

  // The word ban reports the first line that names shadowroot, wherever the parser would put the tag.
  describe('declared shadow roots in example.html', () => {
    it.each([
      ['an open root', '<div><template shadowrootmode="open"><b>Ghost</b></template></div>'],
      ['mixed case and single quotes', "<div><TeMpLaTe ShAdOwRoOtMoDe='ClOsEd'></TeMpLaTe></div>"],
      ['an unquoted value between other attributes', '<div><template data-first shadowrootmode=OPEN data-last></template></div>'],
      ['numeric references in a value', '<div><template shadowrootmode=&#x6f;p&#101;n></template></div>'],
      ['the first of two attributes is valid', '<div><template SHADOWROOTMODE=closed shadowrootmode=invalid></template></div>'],
      ['a greater-than sign inside a quoted attribute', '<div><template data-first=">" shadowrootmode=open></template></div>'],
      ['a template in ordinary template content', '<template><div><template shadowrootmode=open></template></div></template>'],
      ['an empty template directly inside a template', '<template><template shadowrootmode=closed></template></template>'],
      ['a template at the top of the stage', '<template shadowrootmode=open></template>'],
      ['a root inside a div in noscript', '<noscript><div><template shadowrootmode=open></template></div></noscript>'],
      ['a root parsed only with scripting enabled', '<noscript><textarea></noscript><div><template shadowrootmode=open></template></div>'],
      ['an HTML template inside SVG foreignObject', '<svg><foreignObject><div><template shadowrootmode=open></template></div></foreignObject></svg>'],
      ['an HTML template inside MathML annotation-xml', '<math><annotation-xml encoding=text/html><div><template shadowrootmode=open></template></div></annotation-xml></math>'],
    ])('refuses %s by name on its line', (_what, example) => {
      const root = scratch()
      plantPart(root, 'aa', [], `<p>fine</p>\n${example}\n`)
      expect(() => discoverParts(root)).toThrow(/parts\/aa\/example\.html line 2: a declared shadow root/)
    })

    it('reports the line that names the attribute when the start tag runs over several lines', () => {
      const root = scratch()
      plantPart(root, 'aa', [], '<p>fine</p>\n<div><template\n\tdata-first\r\n\tshadowrootmode\n\t=\t"closed"\n\tdata-last></template></div>\n')
      expect(() => discoverParts(root)).toThrow(/parts\/aa\/example\.html line 4: a declared shadow root/)
    })

    it('reports the first line that names it, with HTML line endings', () => {
      const root = scratch()
      plantPart(root, 'aa', [], '<p>fine</p>\r<noscript><div><template shadowrootmode=open></template></div></noscript>\r\n<div><template shadowrootmode=closed></template></div>')
      expect(() => discoverParts(root)).toThrow(/parts\/aa\/example\.html line 2: a declared shadow root/)
    })

    it.each([
      ['an HTML comment', '<!-- <template shadowrootmode=open></template> -->'],
      ['escaped markup', '&lt;template shadowrootmode=open&gt;'],
      ['markup in another attribute', '<div data-text="<template shadowrootmode=open>"></div>'],
      ...['textarea', 'title', 'xmp'].map((tag) => [tag, `<${tag}><template shadowrootmode=open></template></${tag}>`]),
      ['a template directly inside noscript', '<noscript><template shadowrootmode=open></template></noscript>'],
      ['plaintext', '<plaintext><template shadowrootmode=open></template>'],
      ['an SVG template', '<svg><template shadowrootmode=open></template></svg>'],
      ['a MathML template', '<math><template shadowrootmode=open></template></math>'],
      ['a different HTML element', '<div shadowrootmode=open></div>'],
      ['the obsolete shadowroot attribute', '<template shadowroot=open></template>'],
      ['an invalid value', '<template shadowrootmode=foo></template>'],
      ['a value with trailing whitespace', '<template shadowrootmode="open "></template>'],
      ['an empty value', '<template shadowrootmode=""></template>'],
      ['a missing value', '<template shadowrootmode></template>'],
      ['the first of two attributes is invalid', '<template shadowrootmode=foo SHADOWROOTMODE=open></template>'],
      ['a slash in an unquoted value', '<template shadowrootmode=closed/>'],
      ['an unfinished start tag', '<template shadowrootmode=open'],
    ])('refuses %s, where the parser would make no root, by the word alone', (_what, example) => {
      const root = scratch()
      plantPart(root, 'aa', [], example)
      expect(() => discoverParts(root)).toThrow(/parts\/aa\/example\.html line 1: a declared shadow root/)
    })

    it.each(['script', 'style'])('refuses %s for its own rule when it contains template text', (tag) => {
      const root = scratch()
      plantPart(root, 'aa', [], `<${tag}><template shadowrootmode=open></template></${tag}>`)
      expect(() => discoverParts(root)).toThrow(`parts/aa/example.html line 1: a <${tag}> element`)
    })
  })

  const withDemo = (line, css = '') => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    writeFileSync(join(dir, 'demo.mjs'), `export default function demo(root) {\n  ${line}\n}\n`)
    if (css) writeFileSync(join(dir, 'part.css'), readFileSync(join(dir, 'part.css'), 'utf8') + css)
    return root
  }
  for (const [what, line] of [
    ['an inline style', "root.querySelector('button').style.color = '#ff0000'"],
    ['a style attribute', "root.querySelector('button').setAttribute('style', 'color: red')"],
    ['cssText', "root.firstElementChild.cssText"],
    ['a typed inline style', "root.querySelector('button').attributeStyleMap.set('color', 'red')"],
    ['a new <style>', "document.head.append(document.createElement('style'))"],
    ['a new <link>', 'document.head.append(document.createElement("link"))'],
    ['markup with a style', "root.insertAdjacentHTML('beforeend', '<b style=\"color:red\">x</b>')"],
    ['insertRule', 'document.styleSheets[0].insertRule("b{}")'],
    ['an adopted sheet', 'document.adoptedStyleSheets = []'],
    ['a constructed sheet', 'new CSSStyleSheet()'],
    ['a script animation', "root.querySelector('button').animate([{ opacity: 0 }], 9)"],
    ['a class part.css never declares', "root.querySelector('button').classList.add('loud')"],
    ['a class set by name', "root.querySelector('button').className = 'aa-x'"],
    ['a class set as an attribute', "root.querySelector('button').setAttribute('class', 'aa-x')"],
    ['a class from a variable', "root.querySelector('button').classList.toggle(name)"],
  ]) {
    it(`refuses a demo.mjs with ${what}, naming the file and line`, () => {
      expect(() => discoverParts(withDemo(line))).toThrow(/parts\/aa\/demo\.mjs line 2: /)
    })
  }

  it('lets a demo add a class that part.css declares', () => {
    expect(() => discoverParts(withDemo("root.querySelector('button').classList.add('aa-open')", '\n.aa-open { gap: 4px; }\n'))).not.toThrow()
  })

  it('refuses a part.json whose textOnly is not a list of selectors', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, textOnly: '[data-variant="ghost"]' }))
    expect(() => discoverParts(root)).toThrow(/parts\/aa: part\.json "textOnly" must be a list of selectors/)
  })

  it('takes a notCovered list of { name, why } (or case: true), and refuses any other shape, null, or a name given twice in any case', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    const withList = (notCovered) => {
      writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, notCovered }))
      return () => discoverParts(root)
    }
    expect(withList([{ name: 'pending-announcement', why: 'Not on the stage.' }])).not.toThrow()
    expect(withList([{ name: 'disabled, focusable-when-disabled', why: 'Not on the stage.' }])).not.toThrow()
    expect(withList([{ name: 'data-pending', why: 'Not on the stage.' }])).not.toThrow()
    expect(withList([{ name: 'a value longer than its box', case: true, why: 'Every value fits.' }])).not.toThrow()
    for (const bad of [null, 'ui-button', [{ name: 'ui-button' }], [{ name: 'ui-button', why: 'x', more: 1 }], [{ name: 'ui-button', why: 'x', case: false }], [{ name: 'ui-button', why: 'x', case: 'yes' }], [{ name: ' ', why: 'x' }], [{ name: 'ui-button', why: '' }]])
      expect(withList(bad), JSON.stringify(bad)).toThrow(/parts\/aa: part\.json "notCovered" must be a list of \{ name, why \}/)
    expect(withList([{ name: 'disabled, ', why: 'x' }])).toThrow(/part\.json "notCovered" row "disabled, " has an empty name/)
    expect(withList([{ name: 'a', case: true, why: 'x' }, { name: 'a', case: true, why: 'y' }])).toThrow(/part\.json "notCovered" names "a" twice/)
    expect(withList([{ name: 'pending-announcement', why: 'x' }, { name: 'PENDING-ANNOUNCEMENT', why: 'y' }])).toThrow(/part\.json "notCovered" names "PENDING-ANNOUNCEMENT" twice/)
    expect(withList([{ name: 'disabled', why: 'x' }, { name: 'disabled, focusable-when-disabled', why: 'y' }])).toThrow(/part\.json "notCovered" names "disabled" twice/)
  })

  it('refuses a notCovered row that neither names something the part’s element has nor marks a case, naming the row', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    const withList = (notCovered) => {
      writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, notCovered }))
      return () => discoverParts(root)
    }
    expect(withList([{ name: 'ui-zzz-nothing', why: 'x' }])).toThrow(/parts\/aa: part\.json "notCovered" row "ui-zzz-nothing" is not something <ui-button> has/)
    expect(withList([{ name: 'ui-tabs-indicator', why: 'x' }])).toThrow(/parts\/aa: part\.json "notCovered" row "ui-tabs-indicator" is not something <ui-button> has/)
    expect(withList([{ name: 'disabled, ui-zzz-nothing', why: 'x' }])).toThrow(/parts\/aa: part\.json "notCovered" row "disabled, ui-zzz-nothing" names "ui-zzz-nothing", which <ui-button> does not have/)
    expect(withList([{ name: 'a value longer than its box', why: 'x' }])).toThrow(/parts\/aa: part\.json "notCovered" row "a value longer than its box" is not something <ui-button> has/)
  })

  it('names the selection highlight in notCovered for every part that takes typed text', () => {
    const nonTextType = /\stype\s*=\s*["']?(?:button|checkbox|color|file|hidden|image|radio|range|reset|submit)(?=[\s"'/>])/i
    const missing = discoverParts(realParts)
      .filter(({ example }) => {
        const html = example.replace(/<!--[\s\S]*?-->/g, '')
        const inputs = html.match(/<input(?=[\s/>])[^>]*>/gi) ?? []
        return /<textarea(?=[\s/>])/i.test(html) || inputs.some((tag) => !nonTextType.test(tag))
      })
      .filter(({ json }) => !json.notCovered?.some(({ name }) => name === 'the selection highlight'))
      .map(({ name }) => name)
    expect(missing).toEqual([])
  })

  it('excuses a sentence by a row only where the row’s name stands in it as whole words, in any case and across a line break', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    const css = readFileSync(join(dir, 'part.css'), 'utf8')
    const read = (row, note) => {
      writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, notCovered: [{ ...row, why: 'x' }] }))
      writeFileSync(join(dir, 'part.css'), `${css}\n/* ${note} */\n`)
      return () => discoverParts(root)
    }
    expect(read({ name: 'ui-button' }, 'The ui-button-group is not styled.')).toThrow(/part\.css's notes says something is not covered/)
    expect(read({ name: 'rip', case: true }, 'The ripple is not styled.')).toThrow(/part\.css's notes says something is not covered/)
    expect(read({ name: 'pending-announcement' }, 'The pending-announcement is not styled.')).not.toThrow()
    expect(read({ name: 'disabled, focusable-when-disabled' }, 'The focusable-when-disabled is not styled.')).not.toThrow()
    expect(read({ name: 'tabs indicator', case: true }, 'The Tabs\n   Indicator is not styled.')).not.toThrow()
    // The row's second limit (docs/PARTS.md): the name stands in the sentence; the row does not read what it is about.
    expect(read({ name: 'the', case: true }, 'The ripple is not styled.')).not.toThrow()
  })

  it('reads exactly the words of NOT_COVERED_WORDS in the notes, in any case and across a line break, and not a sentence in other words', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const css = readFileSync(join(dir, 'part.css'), 'utf8')
    const notes = (n) => {
      writeFileSync(join(dir, 'part.css'), `${css}\n/* ${n} */\n`)
      return () => discoverParts(root)
    }
    for (const w of NOT_COVERED_WORDS) expect(notes(`The ripple is ${w}.`), w).toThrow(/part\.css's notes says something is not covered/)
    expect(notes('The ripple is NOT\n   STYLED.')).toThrow(/\("The ripple is NOT STYLED\."\)/)
    // The row's first limit (docs/PARTS.md): other words are not read.
    expect(notes('The ripple is left as UI SDK draws it.')).not.toThrow()
  })

  it('takes a part.json layer with its box and real input, and refuses one without them', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    const good = { box: '#aa-pop', open: { click: '#aa-open' }, close: { keys: ['Escape'] } }
    writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, layers: [good] }))
    expect(() => discoverParts(root)).not.toThrow()
    writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, layers: [{ box: '#aa-tip', open: { hover: '#aa-open' }, close: { leave: true } }] }))
    expect(() => discoverParts(root)).not.toThrow()
    for (const layers of [good, [{ ...good, close: { leave: 'yes' } }], [{ ...good, open: { hover: '' } }], [{ ...good, box: '' }], [{ box: '#aa-pop', open: { click: '#aa-open' } }], [{ ...good, open: {} }], [{ ...good, close: { keys: 'Escape' } }], [{ ...good, open: { script: 'x' } }], [{ ...good, pin: 'open' }]]) {
      writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, layers }))
      expect(() => discoverParts(root)).toThrow(/parts\/aa: part\.json "layers" must be a list of \{ box, open, close \}/)
    }
  })

  it('refuses a part.json that tries to excuse a property (allow is gone)', () => {
    const root = scratch()
    const dir = plantPart(root, 'aa')
    const json = JSON.parse(readFileSync(join(dir, 'part.json'), 'utf8'))
    for (const allow of [{ filter: 'a reason' }, {}]) {
      writeFileSync(join(dir, 'part.json'), JSON.stringify({ ...json, allow }))
      expect(() => discoverParts(root)).toThrow(/parts\/aa: part\.json "allow" is gone: a part cannot excuse itself/)
    }
  })
})
