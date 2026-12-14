const PIN_LABEL_MAX_GRAPHEMES = 64;
const PIN_LABEL_SLICE = PIN_LABEL_MAX_GRAPHEMES * 16;
const PIN_MIN_RADIUS = 1;
const PIN_MAX_RADIUS = 8;

const segmenter = typeof Intl.Segmenter === "function"
  ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
  : undefined;

function* graphemesOf(text: string): Generator<string> {
  if (!segmenter) {
    yield* text;
    return;
  }
  for (const { segment } of segmenter.segment(text)) yield segment;
}

export function pinLabelText(title: string): string {
  if (typeof title !== "string") return "";
  if (title.length <= PIN_LABEL_MAX_GRAPHEMES) return title;

  const head = title.slice(0, PIN_LABEL_SLICE);
  const units: string[] = [];
  for (const grapheme of graphemesOf(head)) {
    if (units.length === PIN_LABEL_MAX_GRAPHEMES) return `${units.join("")}…`;
    units.push(grapheme);
  }
  return head.length === title.length ? title : `${head}…`;
}

export function pinRadius(radius: number): number {
  if (!Number.isFinite(radius)) return PIN_MIN_RADIUS;
  return Math.max(PIN_MIN_RADIUS, Math.min(PIN_MAX_RADIUS, radius));
}
