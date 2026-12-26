// __painted_fields.mjs — the blocks whose words are edited where the server painted them, what it paints, and the
// English name each field has, letter for letter. The author's own words are numbers, so whatever has a letter is the
// editor's.
const cells = (cls, ...parts) => parts.map(([part, text]) => `<div class="${cls}__${part}">${text}</div>`).join("");
const questions = [{ prompt: "1", note: "2", type: "single", options: ["3"] }];
const form = '<section class="bp-form"><fieldset class="bp-form-question"><legend>1</legend><p class="bp-form-note">2</p><div class="bp-form-opts"><label class="bp-form-opt"><input type="radio"> <span>3</span></label></div></fieldset></section>';

export const PAINTED = [
  { block: { type: "cards", items: [{ title: "1", text: "2" }] },
    html: `<div class="bp-cards"><div class="bp-card">${cells("bp-card", ["t", 1], ["d", 2])}</div></div>`,
    names: ["Card title", "Card body"] },
  { block: { type: "notes", items: [{ label: "1", lead: "2", text: "3" }] },
    html: '<div class="bp-notes"><div class="bp-note"><span class="bp-note__k">1</span><div class="bp-note__d"><b>2</b> 3</div></div></div>',
    names: ["Note label", "Note body", "Note lead"] },
  { block: { type: "stats", items: [{ value: "1", label: "2" }] },
    html: `<div class="bp-stats"><div class="bp-stat">${cells("bp-stat", ["v", 1], ["l", 2])}</div></div>`,
    names: ["Stat value", "Stat label"] },
  { block: { type: "pipeline", nodes: [{ kind: "1", title: "2", detail: "3", source: "4" }] },
    html: `<div class="bp-pipe"><div class="bp-pnode">${cells("bp-pnode", ["k", 1], ["t", 2], ["d", 3], ["src", 4])}</div></div>`,
    names: ["Stage kind", "Stage title", "Stage detail", "Stage source"] },
  { block: { type: "lineage", nodes: [{ overline: "1", title: "2", value: "3", unit: "4", body: "5" }] },
    html: '<ol class="bp-lineage__nodes"><li class="bp-lineage__node"><div class="bp-lineage__overline">1</div><div class="bp-lineage__title">2</div><div class="bp-lineage__value">3<span class="bp-lineage__unit">4</span></div><div class="bp-lineage__body">5</div></li></ol>',
    names: ["Entry kicker", "Entry title", "Entry value", "Entry unit", "Entry body"] },
  { block: { type: "duel", legendA: "1", legendB: "2", rows: [{ label: "3", delta: "4", valueA: "5", valueB: "6" }] },
    html: '<table class="bp-duel__table"><thead><tr><th></th><th scope="col">1</th><th scope="col">2</th></tr></thead><tbody><tr class="bp-duel__row"><th class="bp-duel__label">3<span class="bp-duel__delta">4</span></th><td class="bp-duel__val">5</td><td class="bp-duel__val">6</td></tr></tbody></table>',
    names: ["Legend A", "Legend B", "Row label", "Row delta", "Value A", "Value B"] },
  { block: { type: "heatmap", cells: [[1]], colLabels: ["1"], rowLabels: ["2"] },
    html: '<div class="bp-heat__grid"><span class="bp-heat__rl"></span><span class="bp-heat__cl">1</span><span class="bp-heat__rl">2</span></div>',
    names: ["Column label", "Row label"] },
  { block: { type: "chart", caption: "1", series: [{ label: "2", points: [1] }] },
    html: '<div class="bp-chart"><div class="bp-chart__t">1</div><div class="bp-chart__legend"><span class="bp-chart__key"><i></i>2</span></div></div>',
    names: ["Chart caption", "Series label"] },
  { block: { type: "form", questions }, html: form, names: ["Question", "Question note", "Option"] },
  { block: { type: "questionnaire", questions }, html: form, names: ["Question", "Question note", "Option"] },
  { block: { type: "filetree", text: "1\n2", legend: "3" },
    html: '<div class="bp-filetree"><div>1</div><div>2</div><div class="bp-filetree-legend">3</div></div>',
    names: ["File tree line 1", "File tree line 2", "File tree legend"] },
  { block: { type: "diff", diff: "@@ 1 @@\n+2\n-3" },
    html: '<div class="bp-diff"><div class="text-dim">+1 −1</div><div>\u00a0\u00a0@@ 1 @@</div><div>+ 2</div><div>- 3</div></div>',
    names: ["Diff line 1", "Diff line 2", "Diff line 3"] },
].map((each) => ({ ...each, block: { id: `p-${each.block.type}`, ...each.block } }));

// What a test id is made of: the English name, whatever language the page has.
export const testIds = (names) => names.map((name) => `paper-inline-${name.toLowerCase().replaceAll(" ", "-")}`);
