// @vitest-environment happy-dom
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { PortableDoc } from '../src'

afterEach(cleanup)

it('renders the README table with Item and Price above Apple and 4', () => {
  const readme = readFileSync(join(import.meta.dirname, '..', 'README.md'), 'utf8')
  const section = readme.split(/^## /m).find((part) => /^PortableDoc tables\r?\n/.test(part))
  const example = section?.match(/^```json\r?\n([\s\S]*?)^```/m)?.[1]
  if (!example) throw new Error('Missing JSON example under "PortableDoc tables" in README.md')

  const { container } = render(<PortableDoc value={JSON.parse(example)} />)
  const cells = (selector: string) =>
    Array.from(container.querySelectorAll(selector), (cell) => cell.textContent)

  expect(cells('thead th')).toEqual(['Item', 'Price'])
  expect(cells('tbody td')).toEqual(['Apple', '4'])
})
