import 'server-only'
import { barkparkClient } from '../../barkpark.config'

// A token's permissions cannot tell us whether this project has a private
// contact schema. The site owner enables the form after setting that up.
export function contactToken() {
  if (process.env.BARKPARK_CONTACT_FORM !== '1') return undefined
  return process.env.BARKPARK_SERVER_TOKEN?.trim() || undefined
}

export async function canShowContactForm(): Promise<boolean> {
  const token = contactToken()
  if (!token) return false

  // Cloud supplies a read token. Check the actual permissions, never the
  // token's spelling or the presence of a server environment variable.
  const base = barkparkClient.config.projectUrl.replace(/\/+$/, '')
  try {
    const response = await fetch(`${base}/v1/tokens/current`, {
      headers: { Authorization: `Bearer ${token}` },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(3000),
    })
    if (!response.ok) return false
    const identity = await response.json()
    const permissions = identity?.token?.permissions
    return (
      Array.isArray(permissions) && (permissions.includes('write') || permissions.includes('admin'))
    )
  } catch {
    return false
  }
}
