import { describe, expect, it } from 'vitest'
import { placementSource } from '../check/placement.mjs'

function look(slot, orientation, style, changes = []) {
  // Use the same checker the browser runs, with just the DOM calls these rows need.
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
          getPropertyValue: (name) => declarations.get(name) ?? '',
        },
      }
    },
    querySelectorAll: (selector) => selector === '[style]' ? [piece] : [],
  }
  const slider = {
    localName: 'ui-slider',
    parentNode: document,
    matches: () => false,
    getAttribute: (name) => name === 'data-orientation' ? orientation : null,
  }
  const piece = {
    localName: slot,
    parentNode: slider,
    matches: (selector) => selector === 'ui-slider ' + slot,
    closest: (selector) => selector === 'ui-slider' ? slider : null,
    getAttribute: (name) => name === 'style' ? style : null,
  }
  class MutationObserver {
    takeRecords() {
      return changes.map(([attributeName, oldValue]) => ({
        type: 'attributes',
        attributeName,
        oldValue,
        target: attributeName === 'style' ? piece : slider,
      }))
    }
  }
  const setup = new Function('document', 'MutationObserver', 'ShadowRoot', 'return ' + placementSource(String))
  return setup(document, MutationObserver, class {})(true, () => 'slider', () => [], () => slot).look('slider')
}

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

  it('accepts styles written before and after the slider turns', () => {
    expect(look('ui-slider-thumb', 'vertical', 'bottom: 30%', [
      ['data-orientation', 'horizontal'],
      ['style', 'top: 50%'],
    ])).toEqual([])
  })

  it('names a write made before the slider turns when it only fits after the turn', () => {
    const fails = look('ui-slider-thumb', 'vertical', 'bottom: 30%', [
      ['style', null],
      ['data-orientation', 'horizontal'],
    ])
    expect(fails).toEqual([expect.stringContaining('ui-slider-thumb was given bottom: 30% in a style attribute')])
  })
})
