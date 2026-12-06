// BarkUI's parts as the showroom names them: each part.json's name, family, element, summary and
// "Not covered" notes, read from parts.json, which gen.mjs writes.
import data from './parts.json' with { type: 'json' }

export interface PartInfo {
  name: string
  family: string
  element: string
  summary: string
  notCovered: { name: string; why: string }[]
}

export const PARTS: PartInfo[] = data.parts
export const UI_SDK: string = data.uiSdk
