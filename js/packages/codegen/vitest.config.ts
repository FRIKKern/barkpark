import { defineConfig } from 'vitest/config'

export default defineConfig({
  test: {
    environment: 'node',
    coverage: {
      provider: 'v8',
      reporter: ['text', 'lcov', 'json'],
      include: ['src/**'],
    },
    // No shared msw setup: tests that fetch pass in their own fetch, and msw took longer to load than the test files.
  },
})
