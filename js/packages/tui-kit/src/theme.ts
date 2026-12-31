// The skins in cells: every colour comes from data/tokens.ts, which gen.mjs reads out of BarkUI's own
// tokens sheet. A palette is one skin, one scheme and one surface, resolved to #rrggbb, the way the
// sheet's light-dark() pairs and data-surface resolve in the browser.
import { type Pair, SKIN_NAMES, SKINS } from './data/tokens.ts'

/** A colour as tui takes it: `#rrggbb`. */
export type Hex = `#${string}`

export type Scheme = 'light' | 'dark'
export type Corner = 'soft' | 'stitch' | 'round' | 'square'
export const SURFACES = ['base', 'raised', 'sunken', 'inverse'] as const
export const CORNERS: Corner[] = ['soft', 'stitch', 'round', 'square']
export const SKINS_LIST = [...SKIN_NAMES] as string[]
export type Surface = (typeof SURFACES)[number]

export interface Palette {
  skin: string
  scheme: Scheme
  surface: Surface
  background: Hex
  foreground: Hex
  muted: Hex
  mutedForeground: Hex
  border: Hex
  input: Hex
  primary: Hex
  primaryForeground: Hex
  primaryHover: Hex
  primaryPressed: Hex
  mutedHover: Hex
  mutedPressed: Hex
  /** The pale halo, --ui-ring at its alpha, laid over the ground: a terminal cell has no alpha. */
  ring: Hex
  ringBorder: Hex
  /** The ring's edge on a primary fill (--bark-primary-ring): off every ground at 3:1, and off the fill. */
  primaryRing: Hex
  selected: Hex
  highlight: Hex
  danger: Hex
  dangerForeground: Hex
  dangerText: Hex
  dangerSoft: Hex
  dangerSoftHover: Hex
  dangerSoftPressed: Hex
  destructive: Hex
  successText: Hex
  infoText: Hex
  warningText: Hex
  /** The tones' pale fills, where their -text words read at 4.5:1 (status badge, message box). */
  successSoft: Hex
  infoSoft: Hex
  warningSoft: Hex
  depth1: Hex
  depth2: Hex
  depthM1: Hex
}

function hexToRgb(hex: string): [number, number, number] {
  const n = Number.parseInt(hex.slice(1), 16)
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255]
}

function rgbToHex(r: number, g: number, b: number): Hex {
  const c = (v: number) =>
    Math.round(Math.max(0, Math.min(255, v)))
      .toString(16)
      .padStart(2, '0')
  return `#${c(r)}${c(g)}${c(b)}`
}

/** `over` at `alpha` laid on `under`. */
export function blend(over: string, under: string, alpha: number): Hex {
  const a = hexToRgb(over)
  const b = hexToRgb(under)
  return rgbToHex(
    a[0] * alpha + b[0] * (1 - alpha),
    a[1] * alpha + b[1] * (1 - alpha),
    a[2] * alpha + b[2] * (1 - alpha),
  )
}

/** WCAG relative luminance and contrast, the measure BarkUI's check holds every ring and label to. */
export function luminance(hex: string) {
  const [r, g, b] = hexToRgb(hex).map((v) => {
    const s = v / 255
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

export function contrast(a: string, b: string) {
  const x = luminance(a)
  const y = luminance(b)
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
}

const cache = new Map<string, Palette>()

export function palette(skin: string, scheme: Scheme, surface: Surface): Palette {
  const key = `${skin}/${scheme}/${surface}`
  const hit = cache.get(key)
  if (hit) return hit
  const sheet = SKINS[skin]?.[surface] ?? SKINS.neutral.base
  const at = scheme === 'light' ? 0 : 1
  const read = (name: string) => {
    const pair = sheet[name] as Pair | undefined
    if (!pair) throw new Error(`the sheet has no --bark-${surface}-${name} in ${skin}`)
    return pair[at] as Hex
  }
  const background = read('background')
  const ringPair = sheet.ring as Pair
  const p: Palette = {
    skin,
    scheme,
    surface,
    background,
    foreground: read('foreground'),
    muted: read('muted'),
    mutedForeground: read('muted-foreground'),
    border: read('border'),
    input: read('input'),
    primary: read('primary'),
    primaryForeground: read('primary-foreground'),
    primaryHover: read('primary-hover'),
    primaryPressed: read('primary-pressed'),
    mutedHover: read('muted-hover'),
    mutedPressed: read('muted-pressed'),
    ring: blend(ringPair[at], background, ringPair[2] ?? 0.15),
    ringBorder: read('ring-border'),
    primaryRing: read('primary-ring'),
    selected: read('selected'),
    highlight: read('highlight'),
    danger: read('danger'),
    dangerForeground: read('danger-foreground'),
    dangerText: read('danger-text'),
    dangerSoft: read('danger-soft'),
    dangerSoftHover: read('danger-soft-hover'),
    dangerSoftPressed: read('danger-soft-pressed'),
    destructive: read('destructive'),
    successText: read('success-text'),
    infoText: read('info-text'),
    warningText: read('warning-text'),
    successSoft: read('success-soft'),
    infoSoft: read('info-soft'),
    warningSoft: read('warning-soft'),
    depth1: read('depth-1'),
    depth2: read('depth-2'),
    depthM1: read('depth-m1'),
  }
  cache.set(key, p)
  return p
}

/** The showroom page's own quiet colours (build/showroom.css), outside any stage. */
export function pageColours(scheme: Scheme): {
  ground: Hex
  ink: Hex
  quiet: Hex
  line: Hex
  on: Hex
} {
  return scheme === 'light'
    ? { ground: '#ffffff', ink: '#111111', quiet: '#5f5f5f', line: '#ebebeb', on: '#111111' }
    : { ground: '#000000', ink: '#ededed', quiet: '#9a9a9a', line: '#1f1f1f', on: '#ededed' }
}
