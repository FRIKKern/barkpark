import { defineConfig } from 'vitest/config'

export default defineConfig({
  test: {
    name: 'tui-kit',
    include: ['test/**/*.test.ts'],
    environment: 'node',
  },
})
