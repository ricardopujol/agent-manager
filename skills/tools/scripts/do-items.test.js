'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const d = require('./do-items.js');
const w = require('./tools-waiting.js');

const FX = path.join(__dirname, 'fixtures');
const projectMap = d.parseProjectMap(fs.readFileSync(path.join(FX, 'project-map.md'), 'utf8'));
const folders = JSON.parse(fs.readFileSync(path.join(FX, 'project-folders.json'), 'utf8'));
const VC = 'C:\\Users\\you\\VibeCode\\';

test('parseProjectMap: names, wikilinks, parenthesised links and aliases map to the Catalog tag; no tag is skipped', () => {
  assert.strictEqual(projectMap.get('alpha project'), 'alpha');
  assert.strictEqual(projectMap.get('beta-thing'), 'beta');
  assert.strictEqual(projectMap.get('beta readme'), 'beta');
  assert.strictEqual(projectMap.get('gamma one'), 'gamma-proj');
  assert.strictEqual(projectMap.get('gamma two'), 'gamma-proj');
  assert.strictEqual(projectMap.get('music pipeline'), 'songs');
  assert.strictEqual(projectMap.get('songs'), 'songs');
  assert.ok(!projectMap.has('nothing'));
});

test('mapProjects: names become tags once, tags pass through, unknown names are reported', () => {
  const r = d.mapProjects(['Music Pipeline', 'songs', 'Alpha Project', 'Nowhere'], projectMap);
  assert.deepStrictEqual(r, { tags: ['songs', 'alpha'], unmapped: ['Nowhere'] });
  assert.deepStrictEqual(d.mapProjects(undefined, projectMap), { tags: [], unmapped: [] });
});

test('pick-up to hook: a Project Map name written by the pick-up reaches the right session', () => {
  const merged = d.mergeDoItems([], [{ code: 'DQ1', title: 'Fold the split', projects: ['Alpha Project', 'Gamma One'], status: 'todo', note: '' }], projectMap);
  assert.deepStrictEqual(merged[0].projects, ['alpha', 'gamma-proj']);
  const out = w.build({ cwd: VC + 'alpha-project\\dev', catalogText: null, map: folders, doItems: merged });
  assert.strictEqual(out, 'Open Reel Inbox items for alpha:\n- do: Fold the split (todo)');
  const g = w.build({ cwd: VC + 'gamma-project', catalogText: null, map: folders, doItems: merged });
  assert.match(g, /do: Fold the split/);
});

test('mergeDoItems: an earlier open item stays when a later pick-up handles another one', () => {
  const r1 = d.mergeDoItems([], [{ code: 'R1', title: 'one', projects: ['alpha'], status: 'todo' }], projectMap);
  const r2 = d.mergeDoItems(r1, [{ code: 'R7', title: 'seven', projects: ['alpha'], status: 'wait' }], projectMap);
  assert.deepStrictEqual(r2.map((i) => [i.code, i.status]), [['R1', 'todo'], ['R7', 'wait']]);
});

test('mergeDoItems: keyed by code, the incoming item replaces the stored one', () => {
  const r1 = d.mergeDoItems([], [{ code: 'R1', title: 'one', projects: ['alpha'], status: 'todo' }], projectMap);
  const r2 = d.mergeDoItems(r1, [{ code: 'R1', title: 'one (renamed)', projects: ['beta'], status: 'queue', note: 'n' }], projectMap);
  assert.deepStrictEqual(r2, [{ code: 'R1', title: 'one (renamed)', projects: ['beta'], status: 'queue', note: 'n' }]);
});

test('mergeDoItems: an item leaves only when its status is done', () => {
  const r1 = d.mergeDoItems([], [
    { code: 'R1', title: 'one', projects: ['alpha'], status: 'todo' },
    { code: 'R2', title: 'two', projects: ['alpha'], status: 'wait' },
  ], projectMap);
  const r2 = d.mergeDoItems(r1, [{ code: 'R1', title: 'one', projects: ['alpha'], status: 'done' }], projectMap);
  assert.deepStrictEqual(r2.map((i) => i.code), ['R2']);
});

test('mergeDoItems: a missing or odd status becomes todo, odd entries are skipped', () => {
  const r = d.mergeDoItems([], [
    { code: 'A', title: 'a', projects: ['alpha'] },
    { code: 'B', title: 'b', projects: ['alpha'], status: 'bogus' },
    { title: 'no code' }, null, 5, { code: 'C' },
  ], projectMap);
  assert.deepStrictEqual(r.map((i) => [i.code, i.status]), [['A', 'todo'], ['B', 'todo']]);
});

test('mergeDoItems: an unmapped name is kept as written and warned about', () => {
  const warned = [];
  const r = d.mergeDoItems([], [{ code: 'A', title: 'a', projects: ['Nowhere', 'alpha'], status: 'todo' }], projectMap, (m) => warned.push(m));
  assert.deepStrictEqual(r[0].projects, ['alpha', 'Nowhere']);
  assert.strictEqual(warned.length, 1);
  assert.match(warned[0], /Nowhere/);
});

const sandbox = fs.mkdtempSync(path.join(os.tmpdir(), 'do-items-'));
test.after(() => fs.rmSync(sandbox, { recursive: true, force: true }));

function cli(incoming, existingText, extra = []) {
  const dir = fs.mkdtempSync(path.join(sandbox, 'run-'));
  const inc = path.join(dir, 'incoming.json');
  const file = path.join(dir, 'reels', 'do-items.json');
  fs.writeFileSync(inc, JSON.stringify(incoming), 'utf8');
  if (existingText !== undefined) { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, existingText, 'utf8'); }
  const r = spawnSync(process.execPath, [path.join(__dirname, 'do-items.js'), inc, ...extra], {
    encoding: 'utf8',
    env: { ...process.env, REELS_DO_ITEMS: file, PROJECT_MAP_NOTE: path.join(FX, 'project-map.md') },
  });
  return { r, file, dir };
}

test('cli: creates the folder, maps names, writes valid JSON atomically (no temp file left)', () => {
  const { r, file } = cli([{ code: 'R1', title: 'one', projects: ['Music Pipeline'], status: 'todo', note: 'x' }]);
  assert.strictEqual(r.status, 0);
  assert.match(r.stdout, /1 open/);
  assert.deepStrictEqual(JSON.parse(fs.readFileSync(file, 'utf8')).map((i) => i.projects), [['songs']]);
  assert.deepStrictEqual(fs.readdirSync(path.dirname(file)), ['do-items.json']);
});

test('cli: merges with the stored file, even one saved with a BOM', () => {
  const stored = '\uFEFF' + JSON.stringify([{ code: 'OLD', title: 'old', projects: ['alpha'], status: 'wait', note: '' }]);
  const { r, file } = cli([{ code: 'NEW', title: 'new', projects: ['beta-thing'], status: 'todo' }], stored);
  assert.strictEqual(r.status, 0);
  assert.deepStrictEqual(JSON.parse(fs.readFileSync(file, 'utf8')).map((i) => [i.code, i.projects]), [['OLD', ['alpha']], ['NEW', ['beta']]]);
});

test('cli: R1 picked up as do, then re-reviewed as skip: --retire removes it, the rest stays', () => {
  const stored = JSON.stringify([
    { code: 'R1', title: 'one', projects: ['alpha'], status: 'todo', note: '' },
    { code: 'R2', title: 'two', projects: ['alpha'], status: 'wait', note: '' },
  ]);
  const { r, file } = cli([], stored, ['--retire', 'R1']);
  assert.strictEqual(r.status, 0);
  assert.deepStrictEqual(JSON.parse(fs.readFileSync(file, 'utf8')).map((i) => i.code), ['R2']);
});

test('cli: --retire works alongside an incoming file, and an unknown code is harmless', () => {
  const stored = JSON.stringify([{ code: 'R1', title: 'one', projects: ['alpha'], status: 'todo' }]);
  const { r, file } = cli([{ code: 'R9', title: 'nine', projects: ['alpha'], status: 'todo' }], stored, ['--retire', 'R1', 'NOPE']);
  assert.strictEqual(r.status, 0);
  assert.deepStrictEqual(JSON.parse(fs.readFileSync(file, 'utf8')).map((i) => i.code), ['R9']);
});

test('retireEntries: only non-empty string codes become done entries', () => {
  assert.deepStrictEqual(d.retireEntries(['R1', '', null, 5]).map((e) => [e.code, e.status]), [['R1', 'done']]);
});

test('cli: a corrupt stored file is replaced, not fatal; a bad incoming file exits 2 and writes nothing', () => {
  const ok = cli([{ code: 'A', title: 'a', projects: ['alpha'], status: 'todo' }], '{nope');
  assert.strictEqual(ok.r.status, 0);
  assert.strictEqual(JSON.parse(fs.readFileSync(ok.file, 'utf8')).length, 1);
  const bad = cli({ not: 'an array' }, '[]');
  assert.strictEqual(bad.r.status, 2);
  assert.strictEqual(fs.readFileSync(bad.file, 'utf8'), '[]');
});
