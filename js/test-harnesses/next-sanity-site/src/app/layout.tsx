// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
import type { ReactNode } from 'react'

export const metadata = { title: 'next-sanity on Barkpark' }

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  )
}
