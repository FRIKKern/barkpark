// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
//
// The writer's own line break: a text leaf that is exactly "\n" and carries the
// object mark `br` draws as <br>. A "\n" without the mark gives the bytes it
// always gave. The shared case is the golden limits/own-line-break
// (limits.test.tsx); api/test/barkpark/portable_doc/own_line_break_test.exs holds
// the same rows for the Elixir reader.
import { describe, expect, it } from 'vitest'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { PortableDoc } from '../src/index'
import { renderCell } from '../src/inline'
import { toPlainText } from '../src/toPlainText'

const BR = { type: 'br' }
const text = (value: string, ...marks: unknown[]) =>
  marks.length ? { type: 'text', value, marks } : { type: 'text', value }
const LINE = [text('one'), text('\n', BR), text('two')]

const html = (block: unknown) =>
  renderToStaticMarkup(createElement(PortableDoc, { value: [block] } as never))
const p = (...content: unknown[]) => html({ type: 'paragraph', content })

describe("the writer's own line break", () => {
  it('is a <br> in a paragraph, a list item, a link and a table cell', () => {
    expect(p(...LINE)).toContain('<p>one<br>two</p>')
    expect(html({ type: 'list', items: [LINE] })).toContain('<li><span>one<br>two</span></li>')
    expect(p({ type: 'link', href: 'https://example.com', children: LINE })).toContain(
      '<a href="https://example.com">one<br>two</a>',
    )
    expect(renderCell(LINE)).toBe('<span>one</span><br><span>two</span>')
  })

  it('opens no element for another mark on it', () => {
    const link = { type: 'link', attrs: { href: 'https://example.com' } }
    expect(p(text('one'), text('\n', { type: 'strong' }, BR), text('two'))).toContain(
      '<p>one<br>two</p>',
    )
    expect(p(text('one'), text('\n', link, BR), text('two'))).toContain('<p>one<br>two</p>')
  })

  it('ignores br on any other text, and beside a mark with words of its own', () => {
    expect(p(text('one', BR), text(' two'))).toContain('<p>one two</p>')
    expect(p(text('a\nb', BR))).toContain('<p>a\nb</p>')
    const tagged = p(text('\n', { type: 'tag', attrs: { name: 'x' } }, BR))
    expect(tagged).toContain('#x')
    expect(tagged).not.toContain('<br>')
  })

  it('leaves a newline without the mark as it was', () => {
    expect(p(text('one\ntwo'))).toContain('<p>one\ntwo</p>')
    expect(p(text('one'), text('\n'), text('two'))).toContain('<p>one\ntwo</p>')
    expect(p(text('one'), text('\n', 'br'), text('two'))).toContain('<p>one\ntwo</p>')
    expect(renderCell([text('\n')])).toBe('<span>\n</span>')
  })

  it('makes no paragraph of breaks alone', () => {
    expect(p(text(' '), text('\n', BR))).not.toContain('<p>')
  })

  it('is a newline in plain text', () => {
    expect(toPlainText([{ type: 'paragraph', content: LINE }] as never)).toBe('one\ntwo')
  })
})
