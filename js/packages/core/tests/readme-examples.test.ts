import { readFileSync } from 'node:fs'
import ts from 'typescript'
import { expect, it } from 'vitest'

it('each TypeScript example in the README declares its variables only once', () => {
  const readme = readFileSync(new URL('../README.md', import.meta.url), 'utf8')
  const examples = [...readme.matchAll(/^```ts\r?\n([\s\S]*?)^```/gm)]
  expect(examples.some(([, code]) => code?.includes('bp.getBacklinks('))).toBe(true)

  // Separate modules let independent examples reuse names like "post".
  const files = new Map<string, ts.SourceFile>()
  for (const [i, [, code]] of examples.entries()) {
    const name = `example-${i + 1}.ts`
    files.set(name, ts.createSourceFile(name, `${code}\nexport {}`, ts.ScriptTarget.ESNext))
  }
  const options = { noLib: true, noResolve: true, types: [], target: ts.ScriptTarget.ESNext }
  const host = ts.createCompilerHost(options)
  host.getSourceFile = (name) => files.get(name)
  const program = ts.createProgram([...files.keys()], options, host)
  expect(program.getSourceFiles()).toHaveLength(examples.length)

  // Some snippets assume surrounding app code or deliberately show a type error.
  const duplicates = program
    .getSemanticDiagnostics()
    .filter(({ code }) => code === 2451 || code === 2300)
    .map((d) => `${d.file?.fileName}: ${ts.flattenDiagnosticMessageText(d.messageText, ' ')}`)
  expect(duplicates).toEqual([])
})
