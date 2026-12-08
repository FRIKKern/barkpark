import { describe, expect, it } from 'vitest'
import { placementSource } from '../check/placement.mjs'

function sliderPlacement(slot, orientation, style, { attached = true, connected = true } = {}) {
  // Use the same checker the browser runs, with just the DOM calls these rows need.
  let records = []
  let deliver
  const styled = (selector) => selector === '[style]' && attached && style !== null ? [piece] : []
  const document = {
    createElement() {
      let declarations
      return {
        setAttribute(_name, text) {
          declarations = new Map(text.split(';').filter(Boolean).map((decl) => decl.split(':').map((s) => s.trim())))
        },
        style: {
          get length() { return declarations.size },
          item: (i) => [...declarations.keys()][i],
          getPropertyValue: (name) => (declarations.get(name) ?? '').replace(/\s*!important$/, ''),
          getPropertyPriority: (name) => declarations.get(name)?.endsWith('!important') ? 'important' : '',
        },
      }
    },
    get children() { return connected ? [slider] : [] },
    querySelectorAll: (selector) => connected ? styled(selector) : [],
  }
  const slider = {
    localName: 'ui-slider',
    nodeType: 1,
    get parentNode() { return connected ? document : null },
    get children() { return attached ? [piece] : [] },
    closest: (selector) => selector === 'ui-slider' ? slider : null,
    matches: () => false,
    getAttribute: (name) => name === 'data-orientation' ? orientation : null,
    querySelectorAll: styled,
  }
  const piece = {
    localName: slot,
    nodeType: 1,
    children: [],
    get parentNode() { return attached ? slider : null },
    matches: (selector) => selector === 'ui-slider ' + slot,
    closest: (selector) => selector === 'ui-slider' && attached ? slider : null,
    getAttribute: (name) => name === 'style' ? style : null,
  }
  const takeRecords = () => {
    const batch = records
    records = []
    return batch
  }
  class MutationObserver {
    constructor(take) { deliver = () => take(takeRecords()) }
    takeRecords() { return takeRecords() }
  }
  const setup = new Function('document', 'MutationObserver', 'ShadowRoot', 'return ' + placementSource(String))
  const checker = setup(document, MutationObserver, class {})(true, () => 'slider', () => [], () => slot)
  return {
    connect() {
      connected = true
      records.push({ type: 'childList', target: document, addedNodes: [slider], removedNodes: [] })
    },
    insert() {
      attached = true
      records.push({ type: 'childList', target: slider, addedNodes: [piece], removedNodes: [] })
    },
    turn(next) {
      records.push({ type: 'attributes', attributeName: 'data-orientation', oldValue: orientation, target: slider })
      orientation = next
    },
    write(next) {
      records.push({ type: 'attributes', attributeName: 'style', oldValue: style, target: piece })
      style = next
    },
    deliver,
    look: () => checker.look('slider'),
  }
}

const look = (slot, orientation, style) => sliderPlacement(slot, orientation, style).look()

describe('slider placement', () => {
  it.each([
    ['ui-slider-thumb', 'horizontal', 'bottom: 30%', 'vertical'],
    ['ui-slider-thumb', 'vertical', 'top: 50%', 'horizontal'],
    ['ui-slider-thumb', 'horizontal', 'translate: -50% 50%', 'vertical'],
    ['ui-slider-thumb', 'vertical', 'translate: 0 -50%', 'horizontal'],
    ['ui-slider-indicator', 'horizontal', 'height: 30%', 'vertical'],
    ['ui-slider-indicator', 'vertical', 'width: 30%', 'horizontal'],
    ['ui-slider-indicator', 'horizontal', 'bottom: 30%', 'vertical'],
    ['ui-slider-indicator', 'vertical', 'bottom: 0', 'horizontal'],
  ])('checks %s when its slider is %s and the style is %s', (slot, orientation, style, writtenFor) => {
    const fails = look(slot, orientation, style)
    expect(fails).toEqual([expect.stringContaining(`${slot} was given ${style} in a style attribute`)])
    expect(fails[0]).toContain(`data-orientation="${writtenFor}"`)
    expect(look(slot, writtenFor, style)).toEqual([])
  })

  it.each([
    ['horizontal', 'vertical', 'justify-self: center; top: 50%', 'top: 50%', 'bottom: 30%'],
    ['vertical', 'horizontal', 'left: 50%; bottom: 30%', 'bottom: 30%', 'top: 50%'],
  ])('accepts successive removals when UI SDK turns a thumb from %s to %s', (from, to, before, remaining, after) => {
    const slider = sliderPlacement('ui-slider-thumb', from, before)
    slider.turn(to)
    slider.write(remaining)
    slider.write('')
    slider.write(after)
    expect(slider.look()).toEqual([])
  })

  it('names a write made before the slider turns when it only fits after the turn', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null)
    slider.write('bottom: 30%')
    slider.turn('vertical')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
  })

  it('names a wrong-axis write even if it is removed before the turn is delivered', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'top: 50%')
    slider.turn('vertical')
    slider.write('top: 50%; justify-self: center')
    slider.write('bottom: 30%')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given justify-self: center in a style attribute')])
  })

  it('names a declaration left on the wrong axis when the turn is delivered', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'top: 50%')
    slider.turn('vertical')
    slider.deliver()
    slider.turn('horizontal')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given top: 50% in a style attribute')])
  })

  it('names a wrong-axis declaration rewritten with a different priority', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'top: 50%')
    slider.turn('vertical')
    slider.write('top: 50% !important')
    slider.write('bottom: 30%')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given top: 50% in a style attribute')])
  })

  it('judges an inserted thumb in the orientation before the slider turns', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'bottom: 30%', { attached: false })
    slider.insert()
    slider.turn('vertical')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
  })

  it('accepts a thumb inserted after the turn and styled for the new axis', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'bottom: 30%', { attached: false })
    slider.turn('vertical')
    slider.insert()
    slider.write('bottom: 40%')
    expect(slider.look()).toEqual([])
  })

  it('checks a thumb when it arrives, even if its slider arrived earlier in the same delivery', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'bottom: 30%', { attached: false, connected: false })
    slider.connect()
    slider.turn('vertical')
    slider.insert()
    expect(slider.look()).toEqual([])
  })

  it('judges the style held at insertion even if it has since been replaced', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', 'top: 50%', { attached: false })
    slider.insert()
    slider.turn('vertical')
    slider.write('bottom: 30%')
    expect(slider.look()).toEqual([])
  })

  it.each(['bottom: 150%', 'bottom: -1%'])('reports %s as a value UI SDK does not write', (style) => {
    const fails = look('ui-slider-thumb', 'horizontal', style)
    expect(fails).toEqual([expect.stringContaining(`ui-slider-thumb was given ${style} in a style attribute`)])
    expect(fails[0]).toContain('a number from 0 to 100')
    expect(fails[0]).not.toContain('data-orientation')
  })
})
