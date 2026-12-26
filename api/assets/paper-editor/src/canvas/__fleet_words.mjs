// __fleet_words.mjs — the blocks the server paints, and the English each of them draws, letter for letter.
const TASKS = "Edit query — filter label + task id";
const ITEMS = "Edit items as JSON — add / remove / reorder rows";
const keys = (list) => `Edit config as JSON — keys: ${list}`;
const STAT = keys("value, label, max, denom, spark, unit, body, source");
const grid = (noun, labels) => [
  `Edit each ${noun} — type in the empty ${noun} to add one, clear every field to remove it, pick a position to reorder. Kilde overrides the block's default source for that ${noun}.`,
  ...[1, 2].flatMap((n) => [`position of ${noun} ${n} of 2`, ...labels.flatMap((label) => [label, `${label} of ${noun} ${n}`])]),
  ...labels.flatMap((label) => [label, `${label} of a new ${noun}`]),
];

// type: its name, then what an editable one has: the button, and the words over its text field.
export const FLEET_ENGLISH = {
  arrayOf: ["↪ arrayOf"], codelist: ["↪ codelist"], composite: ["↪ composite"], localizedText: ["↪ localizedText"],
  "paper-links": ["↪ paper-links"], "pre-gate-badge": ["↪ pre-gate-badge"],
  "api-endpoint": ["API endpoint"], "bar-chart": ["Bar chart"], "code-tabs": ["Code tabs"],
  "criteria-progress": ["Criteria progress"], "gauge-list": ["Gauge list"], route: ["Route"],
  "status-legend": ["Status legend"], asciicast: ["Terminal cast"], form: ["Form"], questionnaire: ["Questionnaire"],
  tasks: ["Task list", "Configure Task list", TASKS], "task-list": ["Task list", "Configure Task list", TASKS],
  "task-detail": ["Task detail", "Configure Task detail", TASKS], "task-board": ["Task board", "Configure Task board", TASKS],
  roadmap: ["Roadmap", "Configure Roadmap", TASKS],
  notes: ["Notes", "Configure Notes", ITEMS], cards: ["Cards", "Configure Cards", ITEMS], pipeline: ["Pipeline", "Configure Pipeline", ITEMS],
  stats: ["Stats", "Configure Stats", ITEMS], "stat-grid": ["Stat grid", "Configure Stats", ITEMS], stat: ["Stat", "Configure Stats", STAT],
  heatmap: ["Heatmap", "Configure Heatmap", keys("cells, rowLabels, colLabels, mode, marginals, values")],
  chart: ["Chart", "Configure Chart", keys("series, axes")],
  duel: ["Duel", "Configure Duel", ...grid("row", ["Label", "Value A", "Value B", "Delta", "Unit", "Kilde"]), keys("legendA, legendB, sourceDefault")],
  lineage: ["Lineage", "Configure Lineage", ...grid("stop", ["Overline", "Title", "Value", "Unit", "Body", "Kilde"]), keys("sourceDefault")],
  // A block the editor has no name for.
  "chat-todo": ["Block · chat-todo"],
};
export const fleetEnglish = (type, locked = false) => {
  const [name, ...rest] = FLEET_ENGLISH[type];
  if (locked) return [`${name} — locked, part of the document template`, name];
  return [name, name, ...rest, ...(rest.length ? [`edit ${type} content`] : [])];
};
// The author's own words are numbers, so whatever has a letter is the editor's.
export const fleetBlock = (type, locked = false) => ({
  id: `f-${type}`, type, ...(locked && { locked }),
  ...(type === "duel" && { rows: [{ label: "1" }, { label: "2" }] }),
  ...(type === "lineage" && { nodes: [{ title: "1" }, { title: "2" }] }),
});
