// The skins: every colour of BarkUI's tokens sheet, read from tokens.json, which gen.mjs writes from
// api/priv/barkui/tokens.css. skin -> surface -> token -> [light, dark] (and the alpha, for the halo).
import data from './tokens.json' with { type: 'json' }

export type Pair = readonly [string, string] | readonly [string, string, number]

export const SKINS = data.skins as unknown as Record<string, Record<string, Record<string, Pair>>>
export const SKIN_NAMES: readonly string[] = data.names
