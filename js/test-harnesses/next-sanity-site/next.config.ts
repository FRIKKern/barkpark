import { fileURLToPath } from 'node:url'
import type { NextConfig } from 'next'

// The `js/` workspace root, two levels up. pnpm hoists `next` into
// `js/node_modules/.pnpm/**`, outside this package, so Turbopack and output
// tracing must be rooted at the workspace (same reason as next-parity).
const ROOT = fileURLToPath(new URL('../../', import.meta.url))

// A stock next-sanity site config: nothing here knows about Barkpark.
const nextConfig: NextConfig = {
  turbopack: { root: ROOT },
  outputFileTracingRoot: ROOT,
}

export default nextConfig
