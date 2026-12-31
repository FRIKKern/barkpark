// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors

/**
 * @packageDocumentation
 * @deferred 1.1 — `@barkpark/nextjs-query` is not implemented in 1.0.
 * Importing this module at runtime throws eagerly so projects cannot ship
 * against an empty surface. React Query / Server Components interop is
 * tracked for 1.1; follow progress at https://barkpark.dev/roadmap.
 *
 * For 1.0 optimistic updates, use `useOptimisticDocument()` from
 * `@barkpark/nextjs/actions`.
 */

throw new Error(
  '@barkpark/nextjs-query is not implemented in 1.0. Deferred to 1.1 — see https://barkpark.dev/roadmap. For optimistic updates, import useOptimisticDocument from @barkpark/nextjs/actions.',
)
export {}
