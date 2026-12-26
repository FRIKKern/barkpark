// The writer's own line break on mobile: a text leaf that is exactly "\n" and
// carries the object mark `br`. React Native breaks the line at any "\n", so what
// is held here is that the marked one is drawn once, bare, and that the plain one
// is drawn as before. Rows shared with js/packages/react/tests/own-line-break.test.ts.
import { renderInlineNodes } from '../src/papers/portabledoc/inlines'
import { isBlankParagraphBlock } from '../src/papers/portabledoc/model'
import { light } from '../src/ui/theme'

const BR = { type: 'br' }
const text = (value: string, ...marks: unknown[]) =>
  marks.length ? { type: 'text', value, marks } : { type: 'text', value }
const draw = (...nodes: unknown[]) => renderInlineNodes(nodes, { theme: light })
const p = (...content: unknown[]) => ({ type: 'paragraph', content })

describe("the writer's own line break", () => {
  it('is one bare newline, whatever other mark sits on it', () => {
    const link = { type: 'link', attrs: { href: 'https://example.com' } }
    for (const marks of [[BR], [{ type: 'strong' }, BR], [link, BR], ['code', BR]])
      expect(draw(text('one'), text('\n', ...marks), text('two'))).toEqual(['one', '\n', 'two'])
  })

  it('leaves a newline without the mark, and br on other text, as they were', () => {
    expect(draw(text('one\ntwo'), text('\n'), text('three', BR))).toEqual(['one\ntwo', '\n', 'three'])
    const bold = draw(text('\n', { type: 'strong' })) as unknown as { props: { children: unknown } }[]
    expect(bold[0]?.props.children).toBe('\n')
  })

  it('makes no paragraph of breaks alone', () => {
    expect(isBlankParagraphBlock(p(text(' '), text('\n', BR)))).toBe(true)
    expect(isBlankParagraphBlock(p(text('one'), text('\n', BR)))).toBe(false)
  })
})
