import { describe, expect, it } from 'vitest'
import { placementSource } from '../check/placement.mjs'

function sliderPlacement(slot, orientation, style, { attached = true, connected = true, otherOrientation, otherPart = 'slider' } = {}) {
  // Use the same checker the browser runs, with just the DOM calls these rows need.
  let records = []
  let deliver
  const styled = (selector) => selector === '[style]' && style !== null ? [piece] : []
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
    get children() { return [...new Set([stage, otherStage, outside])] },
    querySelectorAll: (selector) => piece.getRootNode() === document ? styled(selector) : [],
  }
  const makeStage = (part) => ({
    nodeType: 1,
    dataset: { part },
    parentNode: document,
    getAttribute: (name) => name === 'data-part' ? part : null,
    get children() { return [slider, other, piece].filter((el) => el?.parentNode === this) },
  })
  const stage = makeStage('slider')
  const otherStage = otherPart === 'slider' ? stage : makeStage(otherPart)
  const outside = {
    nodeType: 1,
    parentNode: document,
    get children() { return parent === this ? [piece] : [] },
    querySelector: () => null,
  }
  const sliderElement = (orientation, isConnected, stage) => ({
    localName: 'ui-slider',
    nodeType: 1,
    orientation,
    isConnected,
    get parentNode() { return this.isConnected ? stage : null },
    get children() { return parent === this ? [piece] : [] },
    closest(selector) { return selector === 'ui-slider' ? this : null },
    matches: () => false,
    getAttribute(name) { return name === 'data-orientation' ? this.orientation : null },
    querySelectorAll(selector) { return parent === this ? styled(selector) : [] },
  })
  const slider = sliderElement(orientation, connected, stage)
  const other = otherOrientation === undefined ? null : sliderElement(otherOrientation, true, otherStage)
  let parent = attached ? slider : null
  const piece = {
    localName: slot,
    nodeType: 1,
    children: [],
    get parentNode() { return parent },
    getRootNode() {
      let root = this
      while (root.parentNode) root = root.parentNode
      return root
    },
    querySelector: () => null,
    querySelectorAll: () => [],
    matches: (selector) => selector === 'ui-slider ' + slot && parent?.localName === 'ui-slider',
    closest: (selector) => parent?.closest?.(selector) ?? null,
    getAttribute: (name) => name === 'style' ? style : null,
  }
  const takeRecords = () => {
    const batch = records
    records = []
    return batch
  }
  class MutationObserver {
    constructor(take) { deliver = () => take(takeRecords()) }
    observe() {}
    takeRecords() { return takeRecords() }
  }
  class DocumentFragment {}
  class ShadowRoot extends DocumentFragment {}
  const setup = new Function('document', 'MutationObserver', 'DocumentFragment', 'ShadowRoot', 'return ' + placementSource(String))
  const checker = setup(document, MutationObserver, DocumentFragment, ShadowRoot)(true, () => [], () => slot)
  const move = (target) => {
    if (parent) records.push({ type: 'childList', target: parent, addedNodes: [], removedNodes: [piece] })
    parent = target
    if (target) records.push({ type: 'childList', target, addedNodes: [piece], removedNodes: [] })
  }
  return {
    connect() {
      slider.isConnected = true
      records.push({ type: 'childList', target: stage, addedNodes: [slider], removedNodes: [] })
    },
    insert: () => move(slider),
    detach: () => move(null),
    moveToOtherSlider: () => move(other),
    moveOutsideSlider: () => move(stage),
    moveOutsideStage: () => move(outside),
    turn(next) {
      records.push({ type: 'attributes', attributeName: 'data-orientation', oldValue: slider.orientation, target: slider })
      slider.orientation = next
    },
    write(next) {
      records.push({ type: 'attributes', attributeName: 'style', oldValue: style, target: piece })
      style = next
    },
    deliver,
    look: (part = 'slider') => checker.look(part),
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

  it.each([
    ['ui-slider-thumb', 'top: 50%', 'bottom: 30%'],
    ['ui-slider-indicator', 'width: 50%', 'height: 30%'],
  ])('uses the original slider for transient writes to a moved %s', (slot, valid, invalid) => {
    const slider = sliderPlacement(slot, 'horizontal', null, { otherOrientation: 'vertical' })
    slider.write(valid)
    slider.write(null)
    slider.write(invalid)
    slider.write(null)
    slider.moveToOtherSlider()
    expect(slider.look()).toEqual([expect.stringContaining(`${slot} was given ${invalid} in a style attribute`)])
  })

  it('reports styles on a detached thumb against its former stage until it moves to another stage', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null, { otherOrientation: 'vertical', otherPart: 'other' })
    slider.detach()
    slider.write('--slider-thumb-position: 30%')
    slider.write(null)
    slider.moveToOtherSlider()
    expect(slider.look('other')).toEqual([])
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given --slider-thumb-position in a style attribute')])
  })

  it('reports a transient violation in the stage the thumb was in when it was written', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null, { otherOrientation: 'vertical', otherPart: 'other' })
    slider.write('bottom: 30%')
    slider.write(null)
    slider.moveToOtherSlider()
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
    expect(slider.look('other')).toEqual([])
  })

  it.each(['outside every stage', 'detached'])('reports a transient violation when the thumb ends the delivery %s', (destination) => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null)
    slider.write('bottom: 30%')
    slider.write(null)
    slider.moveOutsideStage()
    if (destination === 'detached') slider.detach()
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
  })

  it('reports the same violation in both stages when written in each', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null, { otherOrientation: 'horizontal', otherPart: 'other' })
    slider.write('bottom: 30%')
    slider.write(null)
    slider.moveToOtherSlider()
    slider.write('bottom: 30%')
    slider.write(null)
    const failure = expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')
    expect(slider.look()).toEqual([failure])
    expect(slider.look('other')).toEqual([failure])
  })

  it('uses the orientation at the write when a thumb stays in its slider through a turn', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null)
    slider.write('top: 50%')
    slider.write(null)
    slider.write('bottom: 30%')
    slider.write(null)
    slider.turn('vertical')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
  })

  it('uses the orientation between two turns when a thumb also changes sliders', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'vertical', null, { otherOrientation: 'vertical' })
    slider.turn('horizontal')
    slider.write('top: 50%')
    slider.write(null)
    slider.write('bottom: 30%')
    slider.write(null)
    slider.moveToOtherSlider()
    slider.turn('vertical')
    expect(slider.look()).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
  })

  it('accepts a horizontal write cleared before the thumb leaves its slider', () => {
    const slider = sliderPlacement('ui-slider-thumb', 'horizontal', null)
    slider.write('top: 50%')
    slider.write(null)
    slider.moveOutsideSlider()
    expect(slider.look()).toEqual([])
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
