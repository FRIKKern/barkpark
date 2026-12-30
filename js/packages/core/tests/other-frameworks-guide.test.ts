import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { expect, it } from 'vitest'
import { createClient } from '../src/index'

it('the Other frameworks loader finds a post even when its slug is another post’s ID', async () => {
  const guide = new URL(
    '../../../docs/content/docs/framework-guides/other-frameworks.mdx',
    import.meta.url,
  )
  const example = readFileSync(guide, 'utf8').match(/^const post = [\s\S]*?(?=^```)/m)?.[0]
  if (!example) throw new Error('Missing post lookup in the Other frameworks guide')

  const slug = 'hello'
  const other = { _id: 'hello', slug: { current: 'another-post' } }
  const wanted = { _id: 'p1', slug: { current: slug }, author: { name: 'Ada' } }
  const requests: URL[] = []
  const bp = createClient({
    projectUrl: 'https://api.example.com',
    dataset: 'production',
    apiVersion: '2026-04-01',
    fetch: async (input) => {
      const url = new URL(String(input))
      requests.push(url)
      if (url.pathname === '/v1/data/doc/production/post/hello') {
        return Response.json({ result: other })
      }
      const filter = url.searchParams.get('filter[slug.current][eq]')
      const documents = [other, wanted].filter((post) => post.slug.current === filter)
      return Response.json({ result: { documents } })
    },
  })

  const post = await runInNewContext(`(async () => {\n${example}\nreturn post\n})()`, { bp, slug })
  expect(post).toEqual(wanted)
  expect(requests).toHaveLength(1)
  expect(requests[0]!.pathname).toBe('/v1/data/query/production/post')
  expect(requests[0]!.searchParams.get('expand')).toBe('author')
  expect(requests[0]!.searchParams.get('limit')).toBe('1')
})
