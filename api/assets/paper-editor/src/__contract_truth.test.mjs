// __contract_truth.test.mjs — the package's declared surface is the real one.
//
// This suite owns the package contract, types, source API, events, attributes,
// classes and package stylesheet reads. Barkpark's reader, canonical surface
// styles and committed bundle are checked by paper-editor-host-tests.
//
// Run: node src/__contract_truth.test.mjs   (or: npm test)

import assert from "node:assert/strict";
import {
  ancestorReadNames,
  ownOrParentReads,
  appears,
  contract,
  dispatched,
  globalAttribute,
  instances,
  isDomEvent,
  js,
  known,
  listened,
  md,
  missing,
  names,
  packageCss,
  packageSource,
  pkg,
  publicMembers,
  publicStatics,
  read,
  sourceWrites,
  types,
  window,
} from "./__contract_truth_support.mjs";
import { stylesheetClasses } from "../scripts/surface-package.mjs";

// The support scan, widened. A CSS namespace prefix ([|a], [ns|a], [*|a]) is dropped so
// the attribute is read by name; [a|=v] is the dash-match operator and stays. A
// closest(…) result is an ancestor and a querySelector(…) or querySelectorAll(…)[i]
// result a descendant (or, off document, the document): a read chained onto one is
// scanned like a parent read. Not seen: a result stored first (const form =
// this.closest("form"); form.dataset.x).
const unNamespace = (text) => text.replace(/\[(\s*)(?:[\w-]*|\*)\|(?!=)/g, "[$1");
const chained = (text) => unNamespace(text.replace(/\?\.(?=[(\[])/g, "").replace(/\?\.(?!\d)/g, ".").replace(/\n\s*(?=\.(?!\.))/g, ""));
const asParent = (text, call) => text.replace(new RegExp(String.raw`\.${call}\((?:[^()]|\([^()]*\))*\)(?:\s*\[\s*\d+\s*\])?`, "g"), ".parentElement");
const ancestorReads = (sourceText, cssText) => {
  const text = chained(sourceText);
  const selectors = [...text.matchAll(/(?:\.closest|(?:\bdocument|\.ownerDocument)\.querySelector(?:All)?)\(\s*(?:"([^"]*)"|'([^']*)'|`([^`]*)`)/g)].map((match) => match[1] ?? match[2] ?? match[3]);
  return new Set([
    ...ancestorReadNames(unNamespace(cssText)),
    ...selectors.flatMap((selector) => [...selector.matchAll(/\[\s*(data-[\w-]+)|\.(bp-[\w-]+)/g)].map((match) => match[1] ?? match[2])),
    ...ownOrParentReads(text).parents,
    ...ownOrParentReads(asParent(text, "closest")).parents,
  ]);
};
const descendantReads = (sourceText) => {
  const text = chained(sourceText);
  const results = asParent(text, "querySelector(?:All)?");
  const reads = ownOrParentReads(results).parents;
  // The shared matches/closest scan collects attributes only. Include package
  // classes in the query itself and in selectors tested against its result.
  // Consume an escape as a pair, or one non-backslash character other than
  // the opening quote. The alternatives never compete, even across lines.
  const literal = /\(\s*(["'`])((?:\\.|(?!\1)[^\\])*)\1/.source;
  const selectors = [
    ...text.matchAll(new RegExp(/\.querySelector(?:All)?/.source + literal, "gs")),
    ...results.matchAll(new RegExp(/\.parentElement\.(?:matches|closest)/.source + literal, "gs")),
  ];
  for (const [, , selector] of selectors) {
    const outsideAttributes = selector.replace(/\[[^\]]*(?:\]|$)/g, " ");
    for (const [, name] of outsideAttributes.matchAll(/\.(bp-[\w-]+)/g)) {
      if (!/[-_]$/.test(name)) reads.add(name);
    }
  }
  return reads;
};

// A class literal in a selector or contains() is evidence of a read. Only
// collect literal class values from DOM writes and HTML start tags.
const writtenClasses = (sourceText) => {
  const text = chained(sourceText);
  const values = [
    ...text.matchAll(/\.className\s*\+?=\s*(["'`])([^"'`]*)\1/g),
    ...text.matchAll(/\.setAttribute\(\s*["'`]class["'`]\s*,\s*(["'`])([^"'`]*)\1/g),
    ...text.matchAll(/\.classList\.toggle\(\s*(["'`])([\w-]+)\1/g),
    ...text.matchAll(/<[a-z][^<>]*?\sclass\s*=\s*(["'])([^"']*)\1/gi),
  ];
  for (const [, args] of text.matchAll(/\.classList\.add\(([^()]*)\)/g)) {
    values.push(...args.matchAll(/(?:^|,)\s*(["'`])([\w-]+)\1\s*(?=,|$)/g));
  }
  return values.flatMap(([, , value]) => value.split(/\s+/)).filter(Boolean);
};
const surface = JSON.parse(read("host-profile/surface.json"));
const undeclaredReads = (sourceText, reads = descendantReads(sourceText)) => {
  const rendered = new Set([
    ...sourceWrites, ...writtenClasses(sourceText), ...stylesheetClasses(packageCss),
    ...surface.reader.attributes, ...surface.reader.classes,
  ]);
  return [...reads].filter((name) => !known(name) && !rendered.has(name) && !globalAttribute(name)).sort();
};

let failures = 0;
let checks = 0;
const check = (name, fn) => {
  checks++;
  try {
    fn();
    console.log(`PASS  ${name}`);
  } catch (error) {
    failures++;
    console.log(`FAIL  ${name}\n      ${error.message.split("\n").join("\n      ")}`);
  }
};

check("index.d.ts declares every name EMBED-CONTRACT.md indexes", () => {
  assert.deepEqual(missing(contract, types), []);
});

check("EMBED-CONTRACT.md indexes every name index.d.ts declares", () => {
  assert.deepEqual(missing(types, contract), []);
});

check("EMBED-CONTRACT.md describes every indexed name outside the index", () => {
  const body = md.slice(0, md.indexOf("## Surface index")) + md.slice(md.indexOf("## Known reach-ins"));
  const undescribed = [...contract].map((key) => key.split("|")[2]).filter((name) => !new RegExp("`(window\\.|\\[|\\.|<)?" + name.replace(/[$]/g, "\\$") + "[`( =\\]>.]").test(body));
  assert.deepEqual([...new Set(undescribed)].sort(), []);
});

for (const [tag, element] of [["bp-paper-canvas", "canvas"], ["bp-paper-editor", "editor"]]) {
  const cls = window.customElements.get(tag);
  const declared = new Set(names("member", element));
  check(`every public member of <${tag}> is declared`, () => {
    assert.deepEqual(publicMembers(cls).filter((name) => !declared.has(name)).sort(), []);
  });
  check(`every public own property of a newly created and of a connected <${tag}> is declared`, () => {
    assert.ok(instances[tag].mounted, "the connected element did not mount");
    assert.deepEqual([...new Set([...instances[tag].created, ...instances[tag].connected])].filter((name) => !declared.has(name)).sort(), []);
  });
  check(`<${tag}> has every member declared for it`, () => {
    assert.deepEqual([...declared].filter((name) => !(name in cls.prototype)).sort(), []);
  });
  check(`<${tag}>'s public statics are the declared ones, with this source's versions`, () => {
    assert.deepEqual(publicStatics(cls).sort(), names("static", "both").sort());
    assert.equal(cls.CONTRACT_VERSION, pkg.barkpark.contractVersion);
    assert.equal(cls.EDITOR_VERSION, pkg.version);
    assert.equal(cls.BUILD_SHA, null, "unbuilt source has no BUILD_SHA");
  });
}

check("EMBED-CONTRACT.md's title and opening name this CONTRACT_VERSION", () => {
  const version = pkg.barkpark.contractVersion;
  assert.ok(md.startsWith(`# \`<bp-paper-editor>\` and \`<bp-paper-canvas>\` — Embed Contract (v${version})`), "title");
  assert.ok(md.includes(`\`BpPaperEditor.CONTRACT_VERSION === "${version}"\``), "opening line");
  assert.ok(read("index.d.ts").includes(`EMBED-CONTRACT.md\n// (v${version})`), "index.d.ts header");
});

check("every declared outbound event is dispatched by the source", () => {
  const silent = [...names("event", "canvas"), ...names("event", "editor")].filter((event) => !dispatched(event));
  assert.deepEqual([...new Set(silent)].sort(), []);
});

check("every declared inbound event is listened for by the source", () => {
  assert.deepEqual(names("inbound event", "canvas").filter((event) => !listened(event)).sort(), []);
});

check("every declared package attribute and class appears in the package source", () => {
  const all = ["attribute|canvas", "attribute|editor", "ancestor attribute|canvas", "DOM attribute|canvas", "class|canvas"]
    .flatMap((group) => names(...group.split("|")));
  assert.deepEqual(all.filter((name) => !appears(name, packageSource)).sort(), []);
});

check("every declared DOM attribute is written by the source", () => {
  assert.deepEqual(names("DOM attribute", "canvas").filter((name) => !sourceWrites.has(name)).sort(), []);
});

check("every declared host class appears in the source", () => {
  assert.deepEqual(names("host class", "canvas").filter((name) => !appears(name, packageSource)).sort(), []);
});

check("every declared global is read by the source", () => {
  assert.deepEqual(names("global", "window").filter((global) => !appears(`window.${global}`, js)).sort(), []);
});

check("every name a host supplies (picker, mermaid) is used by the source", () => {
  const unused = [
    ...names("tag", "picker").filter((tag) => !new RegExp(`createElement\\(\\s*["'\`]${tag}["'\`]`).test(js)),
    ...[...names("member", "picker"), ...names("member", "mermaid")].filter((member) => !new RegExp(`\\.${member}\\b`).test(js)),
    ...names("attribute", "picker").filter((attribute) => !sourceWrites.has(attribute)),
  ];
  assert.deepEqual(unused.sort(), []);
});

check("every event the source dispatches is declared, editor-internal or a reach-in", () => {
  const literal = [...js.matchAll(/new\s+CustomEvent\(\s*(["'`])([\w-]+)\1/g)].map((match) => match[2]);
  assert.ok(literal.length > 0, "found no dispatched events");
  assert.equal(literal.length, [...js.matchAll(/new\s+CustomEvent\(/g)].length, "a CustomEvent whose name is not a plain literal");
  assert.deepEqual([...new Set(literal)].filter((event) => !known(event)).sort(), []);
});

check("every event the source listens for by a literal name is a DOM event, declared, editor-internal or a reach-in", () => {
  const heard = new Set([...js.matchAll(/addEventListener\(\s*(["'`])([^"'`$]+)\1/g)].map((match) => match[2]));
  assert.ok(heard.has("bp-fleet-paint") && heard.has("keydown"), "found no listeners");
  assert.deepEqual([...heard].filter((event) => !isDomEvent(event) && !known(event)).sort(), []);
});

check("every package attribute and class the source reads off an ancestor or the document is declared, editor-internal or a reach-in", () => {
  // Selectors, plus direct reads off a parent, the document or a closest(…) result: document.documentElement.getAttribute(...) and the like.
  const reads = ancestorReads(js, packageCss);
  const probe = ancestorReads('document.documentElement.getAttribute("data-a"); document.body.dataset.bB; x.ownerDocument.documentElement.classList.contains("bp-c")', "");
  assert.ok(reads.has("data-paper-palette") && reads.has("data-theme") && ["data-a", "data-b-b", "bp-c"].every((name) => probe.has(name)), "the selector or document read scan found nothing");
  const results = ancestorReads('this.closest("form").dataset.hostQ4; this.closest(".bp-paper-surface")?.getAttribute("data-host-q3"); el?.closest("p")\n  ?.hasAttribute("data-host-q5")', "");
  const spaced = ancestorReads('el.closest("[|data-ns-a]"); document.querySelector("[*|data-ns-b]"); this.parentElement.matches("[svg|data-ns-c]")', '[ns|data-ns-d] .bp-x { color: red; } [lang|="en"] { color: red; }');
  assert.ok(["data-host-q4", "data-host-q3", "data-host-q5"].every((name) => results.has(name)), "a read off a closest(…) result was not caught by name");
  assert.ok(["data-ns-a", "data-ns-b", "data-ns-c", "data-ns-d"].every((name) => spaced.has(name)) && unNamespace('[lang|="en"]') === '[lang|="en"]', "a [|attr] namespace selector was not caught by name");
  assert.deepEqual([...reads].filter((name) => !known(name)).sort(), []);
});

check("every package attribute and class the source reads off a querySelector(…) result is declared, written by the build or the reader, global, editor-internal or a reach-in", () => {
  const reads = descendantReads(js);
  const probe = descendantReads('this.querySelector(".x")?.hasAttribute("data-host-q6"); el.querySelectorAll("li")[0].dataset.hostQ7; root.querySelector(".y")?.matches("[*|data-ns-f]")');
  assert.ok(reads.has("text-dim") && ["data-host-q6", "data-host-q7", "data-ns-f"].every((name) => probe.has(name)), "the querySelector(…) result read scan found nothing");
  const classProbe = [
    'this.querySelector(".x")?.classList.contains("bp-undeclared-host");',
    'root.querySelectorAll("li")[0]?.matches(".bp-undeclared-match[title=\'a.bp-value\']");',
    'el.querySelector(".bp-undeclared-selector");',
    'el.querySelectorAll(`ul >',
    '  li.bp-undeclared-multiline`);',
    String.raw`el.querySelector("li[title=\"a.bp-value\"].bp-undeclared-escaped");`,
    'el.querySelector("li")?.closest(`section >',
    '  div.bp-undeclared-closest`);',
    String.raw`el.querySelector("li")?.matches('[title=\'a.bp-value\'].bp-undeclared-quoted');`,
    'el.querySelector(`.bp-foo-${kind}, .bp-bar_${kind}`);',
  ].join("\n");
  assert.deepEqual(undeclaredReads(classProbe), [
    "bp-undeclared-closest", "bp-undeclared-escaped", "bp-undeclared-host", "bp-undeclared-match",
    "bp-undeclared-multiline", "bp-undeclared-quoted", "bp-undeclared-selector",
  ]);

  const writes = `
    el.className = "bp-w1";
    el.className += " bp-w2";
    el.classList.add("a", "bp-w3");
    el.classList.toggle("bp-w4", true);
    el.setAttribute("class", "bp-w5");
    <div class="bp-w6">
  `;
  const classes = ["bp-w1", "bp-w2", "bp-w3", "bp-w4", "bp-w5", "bp-w6"];
  assert.deepEqual(writtenClasses(writes).sort(), ["a", ...classes]);
  assert.deepEqual(writtenClasses(`
    el?.className = "bp-opt-name";
    el?.classList.add("a", "bp-opt-add");
    el?.classList?.toggle("bp-opt-toggle", true);
    el?.setAttribute("class", "bp-opt-attr");
  `).sort(), ["a", "bp-opt-add", "bp-opt-attr", "bp-opt-name", "bp-opt-toggle"]);
  const selectors = `el.querySelector(".${classes.join(".")}");`;
  assert.deepEqual(undeclaredReads(selectors), classes);
  assert.deepEqual(undeclaredReads(selectors + writes), []);
  assert.deepEqual(undeclaredReads(js, reads), []);
});

if (failures) {
  console.log(`\n${failures} package contract truth check(s) FAILED`);
  process.exit(1);
}
if (checks !== 23) throw new Error(`expected 23 package checks, ran ${checks}`);
console.log("\nall 23 package contract truth checks (45 assertions) PASS");
