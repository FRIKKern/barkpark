// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

import * as p from '@clack/prompts'
import { afterEach, expect, it, vi } from 'vitest'
import { runPrompts } from '../src/prompts.js'

const cancelled = Symbol('cancel')
vi.mock('@clack/prompts', () => ({
  intro: vi.fn(),
  text: vi.fn(),
  select: vi.fn(),
  confirm: vi.fn(),
  isCancel: (value: unknown) => value === cancelled,
  cancel: vi.fn(),
}))

afterEach(() => {
  vi.restoreAllMocks()
  vi.resetAllMocks()
})

it.each(['name', 'template', 'install', 'git'])('exits 130 on cancel at %s', async (step) => {
  vi.mocked(p.text).mockResolvedValueOnce(step === 'name' ? cancelled : 'my-site')
  vi.mocked(p.select).mockResolvedValueOnce(step === 'template' ? cancelled : 'website-starter')
  vi.mocked(p.confirm)
    .mockResolvedValueOnce(step === 'install' ? cancelled : false)
    .mockResolvedValueOnce(step === 'git' ? cancelled : false)
  const exit = vi.spyOn(process, 'exit').mockImplementation(() => {
    throw new Error('process.exit')
  })

  await expect(
    runPrompts({
      targetArg: undefined,
      templateArg: undefined,
      hostedDemoFlag: false,
      yesFlag: false,
      skipInstall: false,
      skipGit: false,
    }),
  ).rejects.toThrow('process.exit')
  expect(p.cancel).toHaveBeenCalledWith('Scaffold aborted.')
  expect(exit).toHaveBeenCalledWith(130)
})
