import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { LAWS, checkMutations, contrastRatio, judge, loadSnapshot } from './judge.mjs';

const here = import.meta.dirname;
const schema = JSON.parse(readFileSync(join(here, 'proof-bundle.schema.json'), 'utf8'));
const load = (name) => loadSnapshot(join(here, 'mutations', name, 'snapshot.json'));

// A small shape check for the part of JSON Schema the bundle schema uses:
// type, enum, required, properties, additionalProperties, items.
function shapeErrors(value, s, path = '$') {
  if (s.enum && !s.enum.includes(value)) return [`${path}: ${JSON.stringify(value)} is not one of ${s.enum.join('|')}`];
  const kind = Array.isArray(value) ? 'array' : value === null ? 'null' : Number.isInteger(value) ? 'integer' : typeof value;
  const types = [s.type].flat().filter(Boolean);
  if (types.length && !types.some((t) => t === kind || (t === 'number' && kind === 'integer'))) {
    return [`${path}: ${kind}, want ${types.join('|')}`];
  }
  const errors = [];
  if (kind === 'array' && s.items) value.forEach((v, i) => errors.push(...shapeErrors(v, s.items, `${path}[${i}]`)));
  if (kind === 'object') {
    for (const key of s.required ?? []) if (!(key in value)) errors.push(`${path}: missing ${key}`);
    for (const [key, v] of Object.entries(value)) {
      const sub = s.properties?.[key] ?? s.additionalProperties;
      if (sub === false) errors.push(`${path}: unexpected ${key}`);
      else if (sub && sub !== true) errors.push(...shapeErrors(v, sub, `${path}.${key}`));
    }
  }
  return errors;
}

test('clean passes with a bundle that matches the schema', () => {
  const bundle = judge(load('clean'));
  assert.deepEqual(shapeErrors(bundle, schema), []);
  assert.equal(bundle.status, 'pass');
  assert.deepEqual(bundle.laws.map((l) => l.id), LAWS);
  assert.deepEqual(bundle.outline, [{ level: 1, text: 'Spring list' }, { level: 2, text: 'Read more' }]);
  assert.deepEqual(Object.keys(bundle.boxes.phone['320'][0]), ['block', 'x', 'y', 'w', 'h']);
});

test('the shape check refuses a bundle that breaks the schema', () => {
  const bundle = { ...judge(load('clean')), status: 'maybe', extra: 1 };
  delete bundle.outline;
  assert.deepEqual(shapeErrors(bundle, schema).sort(), [
    '$.status: "maybe" is not one of pass|fail',
    '$: missing outline',
    '$: unexpected extra',
  ]);
});

test('contrast is the WCAG ratio', () => {
  assert.equal(Math.round(contrastRatio('#000000', '#ffffff') * 100) / 100, 21);
  assert.equal(contrastRatio('#777777', '#777777'), 1);
});

for (const law of LAWS) {
  test(`mutation ${law} fails naming ${law} and nothing else`, () => {
    const bundle = judge(load(law));
    assert.equal(bundle.status, 'fail');
    assert.deepEqual(bundle.laws.filter((l) => l.status === 'fail').map((l) => l.id), [law]);
    assert.deepEqual(shapeErrors(bundle, schema), []);
  });
}

test('the mutations folder holds clean plus one snapshot per law, and every one holds', () => {
  const { names, problems } = checkMutations(join(here, 'mutations'));
  assert.deepEqual(names, ['clean', ...LAWS].sort());
  assert.deepEqual(problems, []);
});

test('an empty mutations folder exits 1', () => {
  const empty = mkdtempSync(join(tmpdir(), 'page-judge-'));
  const run = spawnSync(process.execPath, [join(here, 'judge.mjs'), empty], { encoding: 'utf8' });
  rmSync(empty, { recursive: true });
  assert.equal(run.status, 1);
  assert.match(run.stderr, /no mutations/);
});
