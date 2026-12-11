// Pair this phone with a code approved in Studio (src/pairing). Honest states
// all the way, the LoginScreen way: starting → code shown (with its expiry,
// the instruction, live polling, Cancel) → paired / an ending with "Start
// again". A pairing kept from before an app restart is picked up, not
// restarted. The token goes straight to onPaired, which stores it through
// appConfig (Keychain / Keystore); this screen never keeps or shows it.
import { useCallback, useEffect, useRef, useState } from 'react'
import { ActivityIndicator, Platform, Pressable, StyleSheet, Text, View } from 'react-native'

import { createPairingClient, PairingApiError, type PairingClient } from '../api/pairing'
import {
  clearPendingPairing,
  loadPendingPairing,
  resumePairing,
  startPairing,
  type FlowDeps,
  type PairingHandle,
  type PairingOutcome,
  type PairingProgress,
} from '../pairing/pairingFlow'
import { NoSecureRandomError, type RandomBytes } from '../pairing/secret'
import { useTheme } from '../ui/theme'
import { roles, scale } from '../ui/typography'

export const PAIR_INSTRUCTION = 'Open Studio → Pair a device, enter this code'

type PairState =
  | { phase: 'starting' }
  | { phase: 'code'; code: string; deadline: number; progress: PairingProgress }
  | { phase: 'ended'; message: string }

export function deviceName(): string {
  const os = Platform.OS === 'ios' ? 'iPhone' : Platform.OS === 'android' ? 'Android' : Platform.OS
  return `Barkpark app (${os})`
}

function hostOf(server: string): string {
  return server.replace(/^https?:\/\//i, '').replace(/\/.*$/, '')
}

/** "9:41" — minutes and seconds left, never negative. */
export function formatLeft(ms: number): string {
  const s = Math.max(0, Math.ceil(ms / 1000))
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`
}

function clockTime(epochMs: number): string {
  const d = new Date(epochMs)
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
}

function minutes(seconds: number): string {
  const m = Math.max(1, Math.ceil(seconds / 60))
  return m === 1 ? '1 minute' : `${m} minutes`
}

export function endingMessage(outcome: Exclude<PairingOutcome, { kind: 'paired' | 'cancelled' }>): string {
  switch (outcome.kind) {
    case 'expired':
      return 'The code expired before it was approved. Start again for a new code.'
    case 'gone':
      return 'This code has already been used, or it was locked. Start again for a new code.'
    case 'unknown':
      return 'The server no longer knows this pairing. Start again for a new code.'
    case 'failed':
      return outcome.status > 0
        ? `Pairing stopped: the server gave an unexpected answer (HTTP ${outcome.status}). Start again.`
        : 'Pairing stopped unexpectedly. Start again.'
  }
}

export function PairScreen({
  server,
  name,
  onPaired,
  onCancel,
  client: clientOverride,
  deps,
}: {
  server: string
  name: string
  onPaired: (token: string) => void
  onCancel: () => void
  /** Test seams: a mocked server, a fast clock, a fixed random source. */
  client?: PairingClient
  deps?: FlowDeps & { random?: RandomBytes }
}) {
  const theme = useTheme()
  const [state, setState] = useState<PairState>({ phase: 'starting' })
  const [attempt, setAttempt] = useState(0)
  const [nowMs, setNowMs] = useState(() => (deps?.now ?? Date.now)())
  const handleRef = useRef<PairingHandle | undefined>(undefined)
  const host = hostOf(server)

  // The effect below reads its callbacks and seams through refs, so a parent
  // re-render never restarts a live pairing. Only `attempt` (Start again) and
  // `server` do. The test seams are fixed at mount.
  const onPairedRef = useRef(onPaired)
  useEffect(() => {
    onPairedRef.current = onPaired
  }, [onPaired])
  const depsRef = useRef(deps)
  const clientRef = useRef(clientOverride)

  useEffect(() => {
    let alive = true
    const d = depsRef.current
    const client = clientRef.current ?? createPairingClient({ server, now: d?.now })
    const onProgress = (progress: PairingProgress) => {
      if (!alive) return
      setState((s) => (s.phase === 'code' ? { ...s, progress } : s))
    }
    const flowDeps: FlowDeps = { sleep: d?.sleep, now: d?.now, onProgress }

    const follow = async (handle: PairingHandle) => {
      handleRef.current = handle
      setState({ phase: 'code', code: handle.view.code, deadline: handle.view.deadline, progress: { kind: 'waiting' } })
      const outcome = await handle.outcome
      if (!alive) return
      if (outcome.kind === 'paired') {
        onPairedRef.current(outcome.token)
        return
      }
      if (outcome.kind === 'cancelled') return
      setState({ phase: 'ended', message: endingMessage(outcome) })
    }

    ;(async () => {
      setState({ phase: 'starting' })
      const kept = loadPendingPairing(server, d?.now)
      if (kept !== undefined) {
        await follow(resumePairing({ client, pending: kept, ...flowDeps }))
        return
      }
      let started
      try {
        started = await startPairing({ client, server, deviceName: deviceName(), random: d?.random, ...flowDeps })
      } catch (err) {
        if (!alive) return
        let message = `Could not reach ${host}. Check your connection and try again.`
        if (err instanceof NoSecureRandomError) {
          message = 'This version of the app cannot create a pairing code. Update the app and try again.'
        } else if (err instanceof PairingApiError && err.status === 404) {
          message = `${host} does not offer pairing with a code yet.`
        } else if (err instanceof PairingApiError) {
          message = `Could not start pairing (HTTP ${err.status}). Try again.`
        }
        setState({ phase: 'ended', message })
        return
      }
      if (!alive) {
        if (started.kind === 'started') started.handle.cancel()
        return
      }
      if (started.kind === 'rate_limited') {
        setState({
          phase: 'ended',
          message: `Too many pairing attempts from this network. Try again in ${minutes(started.retryAfterSeconds)}.`,
        })
        return
      }
      await follow(started.handle)
    })()

    return () => {
      alive = false
      // Leaving the screen without Cancel (the activity destroyed while the
      // JS runtime lives on, parent re-keyed) keeps the pairing for a resume,
      // but stops this loop: the next mount resumes it, and two loops on one
      // pairing could hand the token to the one nobody sees.
      handleRef.current?.detach()
      handleRef.current = undefined
    }
  }, [server, host, attempt])

  // The countdown: one tick a second while a code is on screen.
  const showingCode = state.phase === 'code'
  useEffect(() => {
    if (!showingCode) return
    const now = depsRef.current?.now ?? Date.now
    const id = setInterval(() => setNowMs(now()), 1000)
    return () => clearInterval(id)
  }, [showingCode])

  const cancel = useCallback(() => {
    const handle = handleRef.current
    handleRef.current = undefined
    if (handle !== undefined) handle.cancel()
    else clearPendingPairing()
    onCancel()
  }, [onCancel])

  const startAgain = useCallback(() => setAttempt((a) => a + 1), [])

  return (
    <View style={[styles.root, { backgroundColor: theme.bg }]}>
      <Text style={[styles.heading, { color: theme.text }]}>Pair this phone</Text>
      <Text style={[styles.muted, { color: theme.textMuted }]}>with “{name}” · {host}</Text>

      {state.phase === 'starting' && (
        <View style={styles.centerBlock}>
          <ActivityIndicator color={theme.accent} />
          <Text style={[styles.muted, { color: theme.textMuted }]}>Getting a code…</Text>
        </View>
      )}

      {state.phase === 'code' && (
        <View style={styles.centerBlock}>
          <Text style={[styles.body, { color: theme.text }]}>{PAIR_INSTRUCTION}</Text>
          <Text
            accessibilityLabel={`Pairing code ${state.code}`}
            selectable
            style={[styles.code, { color: theme.text, borderColor: theme.border, backgroundColor: theme.surface }]}
          >
            {state.code}
          </Text>
          <Text style={[styles.muted, { color: theme.textMuted }]}>
            {state.deadline - nowMs > 0
              ? `Expires in ${formatLeft(state.deadline - nowMs)} (at ${clockTime(state.deadline)}). The code works once.`
              : 'The code has expired.'}
          </Text>
          <View style={styles.statusRow}>
            {state.progress.kind === 'waiting' && <ActivityIndicator color={theme.accent} />}
            <Text style={[styles.muted, { color: theme.textMuted }]}>
              {state.progress.kind === 'waiting'
                ? 'Waiting for approval…'
                : state.progress.reason === 'network'
                  ? `Can't reach ${host} right now. Still trying.`
                  : `The server asked for a pause. Checking again in ${Math.ceil(state.progress.waitMs / 1000)} s.`}
            </Text>
          </View>
        </View>
      )}

      {state.phase === 'ended' && (
        <View style={styles.centerBlock}>
          <Text style={[styles.body, { color: theme.danger }]}>{state.message}</Text>
          <Pressable
            accessibilityRole="button"
            onPress={startAgain}
            style={({ pressed }) => [styles.primaryButton, { backgroundColor: theme.accent, opacity: pressed ? 0.85 : 1 }]}
          >
            <Text style={[styles.primaryButtonText, { color: theme.accentText }]}>Start again</Text>
          </Pressable>
        </View>
      )}

      <Pressable accessibilityRole="button" onPress={cancel} style={styles.cancel}>
        <Text style={[styles.link, { color: theme.textMuted }]}>{state.phase === 'ended' ? 'Back' : 'Cancel'}</Text>
      </Pressable>
    </View>
  )
}

const styles = StyleSheet.create({
  root: { flex: 1, padding: 24, paddingTop: 72 },
  heading: { ...scale.display, fontWeight: '700', marginBottom: 4 },
  centerBlock: { alignItems: 'center', gap: 14, marginTop: 32, paddingHorizontal: 8 },
  statusRow: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  body: { ...scale.md, textAlign: 'center' },
  muted: { ...scale.sm, textAlign: 'center' },
  code: {
    ...roles.deviceCode,
    fontWeight: '700',
    letterSpacing: 3,
    paddingHorizontal: 18,
    paddingVertical: 10,
    borderRadius: 10,
    borderWidth: 1,
    overflow: 'hidden',
  },
  link: { ...scale.base, textDecorationLine: 'underline' },
  primaryButton: { paddingHorizontal: 22, paddingVertical: 12, borderRadius: 10 },
  primaryButtonText: { ...scale.md, fontWeight: '600' },
  cancel: { alignItems: 'center', paddingVertical: 16, marginTop: 'auto' },
})
