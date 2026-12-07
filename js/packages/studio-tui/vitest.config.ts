import { defineConfig } from 'vitest/config'

export default defineConfig({
  test: {
    name: 'studio-tui',
    include: ['test/**/*.test.ts'],
    environment: 'node',
  },
})
