// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Barkpark contributors
import { createClient } from 'next-sanity'

import { apiHost, apiVersion, dataset, projectId, token } from './env'

export const client = createClient({
  projectId,
  dataset,
  apiVersion,
  // Barkpark: the API host and no per-project subdomain. Everything else is
  // the template's own client.
  apiHost,
  useProjectHostname: false,
  token,
  useCdn: false,
  perspective: 'published',
})
