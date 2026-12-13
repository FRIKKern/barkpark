import { playwright } from '@vitest/browser-playwright'
import { defineConfig } from 'vitest/config'
import { guardBrowserProvider } from '../../tooling/vitest-browser.mjs'

export default defineConfig({
  test: {
    name: 'browser',
    include: ['tests/runtime.browser.test.ts'],
    browser: {
      enabled: true,
      // vitest 4: `browser.provider` is now a factory from
      // `@vitest/browser-playwright`, and `browser.name` is replaced by
      // `browser.instances`.
      // Refuses on a no-browser machine before Chromium starts: tooling/vitest-browser.mjs
      provider: guardBrowserProvider(playwright()),
      instances: [{ browser: 'chromium' }],
      headless: true,
    },
  },
})
