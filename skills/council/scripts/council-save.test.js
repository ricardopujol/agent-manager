'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { DatabaseSync } = require('node:sqlite');
const s = require('./council-save.js');

const RUN_ID = '20261206-210509-ship-v2-a1f2';
const PROMPT = '# Ship v2?\nDetails.';

// The council-server ledger table (src/council_server/ledger.py _SCHEMA), built here for the fixtures.
const SCHEMA = `
CREATE TABLE calls (
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, run_id TEXT, label TEXT, model TEXT NOT NULL,
  prompt TEXT NOT NULL, system TEXT, answer TEXT, prompt_tokens INTEGER, completion_tokens INTEGER,
  reserved_micro INTEGER NOT NULL, cost_micro INTEGER, latency_ms INTEGER, error TEXT,
  status TEXT NOT NULL CHECK (status IN ('pending', 'ok', 'error')), settled_ts TEXT);`;

function row(over = {}) {
  return {
    ts: '2026-12-07T00:05:09.100000Z', run_id: RUN_ID, label: 'Ship v2?', model: 'openai/gpt-a', prompt: PROMPT,
    system: 'You are one seat.', answer: 'Ship it.\n## Why\nThe flag is off.', prompt_tokens: 120, completion_tokens: 300,
    reserved_micro: 330000, cost_micro: 40000, latency_ms: 4100, error: null, status: 'ok',
    settled_ts: '2026-12-07T00:05:13.200000Z', ...over,
  };
}

function makeLedger(dir, rows) {
  const file = path.join(dir, 'ledger.db');
  const db = new DatabaseSync(file);
  db.exec(SCHEMA);
  const cols = Object.keys(row());
  const insert = db.prepare(`INSERT INTO calls (${cols.join(', ')}) VALUES (${cols.map(() => '?').join(', ')})`);
  for (const r of rows) insert.run(...cols.map((c) => r[c]));
  db.close();
  return file;
}

const LEDGER_ROWS = [
  row(),
  row({ model: 'x-ai/grok-b', answer: null, prompt_tokens: null, completion_tokens: null, reserved_micro: 2100,
    cost_micro: 2100, latency_ms: 120000, error: 'timeout: no answer in 120 s', status: 'error' }),
  row({ run_id: 'another-run', model: 'openai/gpt-a', cost_micro: 999999 }),
];

function input(over = {}) {
  return {
    v: 1,
    run_id: RUN_ID,
    label: 'Ship v2?',
    system: 'You are one seat.',
    started_at: '2026-12-07T00:05:09.000Z',
    finished_at: '2026-12-07T00:06:10.000Z',
    cost_line: 'Worst case for this question: $0.38 (GPT A $0.33, Grok B $0.05); monthly cap $20.00.',
    verdict: 'GPT A says ship; Claude agrees, once the migration test passes.',
    synthesis: { agree: 'Only one seat answered.', differ: '—', strongest: 'GPT A: "the flag is off".', claude: 'Ship.' },
    seats: [
      { model: 'openai/gpt-a', label: 'GPT A', served_model: 'openai/gpt-a-2026-12-01', pick: 'ship it',
        gist: 'Ship behind the flag.', truncated: false },
      { model: 'x-ai/grok-b', label: 'Grok B', pick: null, gist: null },
      { model: 'google/gem-c', label: 'Gem C', pick: null, gist: null,
        error: { code: 'budget_exceeded', message: 'budget cap reached' } },
    ],
    ...over,
  };
}

const tmpDir = () => fs.mkdtempSync(path.join(os.tmpdir(), 'council-save-'));

function withDir(fn) {
  const dir = tmpDir();
  try {
    return fn(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function stub(obj, name, fake) {
  const real = obj[name];
  obj[name] = (...args) => fake(real, ...args);
  return () => { obj[name] = real; };
}

test('readLedger: only this run_id, read-only, a clear error when the ledger is missing or not a ledger', () => withDir((dir) => {
  const file = makeLedger(dir, LEDGER_ROWS);
  const rows = s.readLedger(file, RUN_ID);
  assert.deepStrictEqual(rows.map((r) => r.model), ['openai/gpt-a', 'x-ai/grok-b']);
  assert.throws(() => s.readLedger(path.join(dir, 'none.db'), RUN_ID), /no council ledger at .*none\.db/);
  fs.writeFileSync(path.join(dir, 'bad.db'), 'not sqlite');
  assert.throws(() => s.readLedger(path.join(dir, 'bad.db'), RUN_ID), /cannot read the council ledger/);
}));

test('ledgerPath: like the server, COUNCIL_LEDGER, the registered server env, LOCALAPPDATA, then ~/.local/share', () => withDir((dir) => {
  const claudeJson = path.join(dir, 'claude.json');
  assert.deepStrictEqual(s.ledgerPath({ env: { COUNCIL_LEDGER: 'L.db', LOCALAPPDATA: 'C:/A' }, claudeJson, home: 'H' }), 'L.db');
  assert.strictEqual(s.ledgerPath({ env: { LOCALAPPDATA: 'C:/A' }, claudeJson, home: 'H' }), path.join('C:/A', 'council-server', 'ledger.db'));
  assert.strictEqual(s.ledgerPath({ env: {}, claudeJson, home: 'H' }), path.join('H', '.local', 'share', 'council-server', 'ledger.db'));
  fs.writeFileSync(claudeJson, JSON.stringify({ mcpServers: { council: { command: 'x', env: { COUNCIL_LEDGER: 'S.db' } } } }));
  assert.strictEqual(s.ledgerPath({ env: { LOCALAPPDATA: 'C:/A' }, claudeJson, home: 'H' }), 'S.db');
}));

test('build: answers, costs, tokens and status come from the ledger; Claude gives only labels, picks, gists', () => withDir((dir) => {
  const run = s.build(input(), s.readLedger(makeLedger(dir, LEDGER_ROWS), RUN_ID));
  assert.strictEqual(run.prompt, PROMPT);
  const [a, b, c] = run.seats;
  assert.deepStrictEqual(
    [a.status, a.answer, a.cost_usd, a.prompt_tokens, a.completion_tokens, a.latency_ms, a.error, a.truncated],
    ['ok', 'Ship it.\n## Why\nThe flag is off.', 0.04, 120, 300, 4100, null, false]);
  // a billed timeout carries the cost the server charged
  assert.deepStrictEqual([b.status, b.answer, b.cost_usd, b.error], ['error', null, 0.0021, { code: 'timeout', message: 'no answer in 120 s' }]);
  // refused before the call: no ledger row, cost 0, status error, the error Claude copied
  assert.deepStrictEqual([c.status, c.cost_usd, c.prompt_tokens, c.error], ['error', 0, null, { code: 'budget_exceeded', message: 'budget cap reached' }]);
  assert.strictEqual(run.total_cost_usd, 0.0421);
}));

test('build: a pending row costs its reservation; a row with no cost makes the total null', () => withDir((dir) => {
  const pending = s.build(input({ seats: input().seats.slice(0, 1) }),
    s.readLedger(makeLedger(dir, [row({ status: 'pending', cost_micro: null, answer: null })]), RUN_ID));
  assert.deepStrictEqual([pending.seats[0].status, pending.seats[0].cost_usd, pending.seats[0].error.code], ['error', 0.33, 'pending']);
  assert.strictEqual(pending.total_cost_usd, 0.33);

  const dir2 = path.join(dir, 'b');
  fs.mkdirSync(dir2);
  const noCost = s.build(input({ seats: input().seats.slice(0, 1) }),
    s.readLedger(makeLedger(dir2, [row({ status: 'error', cost_micro: null, answer: null, error: 'x: y' })]), RUN_ID));
  assert.strictEqual(noCost.seats[0].cost_usd, null);
  assert.strictEqual(noCost.total_cost_usd, null);
}));

test('build: refuses a seat with no ledger row and no error, a ledger seat the run file lacks, two rows for one seat', () => withDir((dir) => {
  const rows = s.readLedger(makeLedger(dir, LEDGER_ROWS), RUN_ID);
  const noError = input();
  delete noError.seats[2].error;
  assert.throws(() => s.build(noError, rows), /google\/gem-c.*no ledger row/);
  assert.throws(() => s.build(input({ seats: input().seats.slice(0, 1) }), rows), /x-ai\/grok-b.*not in the run file/);
  assert.throws(() => s.build(input(), [...rows, rows[0]]), /2 ledger rows for openai\/gpt-a/);
  const noTrunc = input();
  delete noTrunc.seats[0].truncated;
  assert.throws(() => s.build(noTrunc, rows), /seats\[0\]\.truncated/);
}));

test('build: with no ledger rows the prompt comes from the run file, and is then required', () => {
  const only = input({ seats: [input().seats[2]] });
  assert.throws(() => s.build(only, []), /prompt/);
  assert.strictEqual(s.build({ ...only, prompt: PROMPT }, []).prompt, PROMPT);
});

test('validateRun: a number for total_cost_usd when a seat cost is unknown is refused (Dexter F2)', () => withDir((dir) => {
  const run = s.build(input(), s.readLedger(makeLedger(dir, LEDGER_ROWS), RUN_ID));
  assert.doesNotThrow(() => s.validateRun(run));
  run.seats[1].cost_usd = null;
  for (const total of [0, 0.04]) assert.throws(() => s.validateRun({ ...run, total_cost_usd: total }), /total_cost_usd/);
  assert.doesNotThrow(() => s.validateRun({ ...run, total_cost_usd: null }));
}));

test('validateInput: refuses each broken field with a message naming it', () => {
  const bad = [
    [{ v: 2 }, /v must be 1/],
    [{ run_id: '../evil' }, /run_id/],
    [{ label: '' }, /label/],
    [{ verdict: '' }, /verdict/],
    [{ started_at: 'yesterday' }, /started_at/],
    [{ finished_at: 'later' }, /finished_at/],
    [{ seats: [] }, /seats/],
    [{ synthesis: { agree: '', differ: '', strongest: '' } }, /synthesis\.claude/],
  ];
  for (const [over, re] of bad) assert.throws(() => s.validateInput(input(over)), re, JSON.stringify(over));
  const seat = (over) => input({ seats: [{ ...input().seats[0], ...over }] });
  for (const [over, re] of [
    [{ model: '' }, /seats\[0\]\.model/],
    [{ pick: 'one two three four' }, /seats\[0\]\.pick/],
    [{ pick: '  ' }, /seats\[0\]\.pick/],
    [{ gist: 5 }, /seats\[0\]\.gist/],
    [{ error: { code: '', message: 'x' } }, /seats\[0\]\.error/],
  ]) assert.throws(() => s.validateInput(seat(over)), re, JSON.stringify(over));
});

test('sidecar: exactly the v1 contract fields', () => withDir((dir) => {
  const j = s.sidecar(s.build(input(), s.readLedger(makeLedger(dir, LEDGER_ROWS), RUN_ID)));
  assert.deepStrictEqual(Object.keys(j), ['v', 'run_id', 'label', 'prompt', 'started_at', 'finished_at', 'total_cost_usd', 'verdict', 'seats']);
  assert.deepStrictEqual(Object.keys(j.seats[0]), ['model', 'label', 'pick', 'gist', 'answer', 'status', 'error', 'cost_usd',
    'prompt_tokens', 'completion_tokens', 'truncated']);
  assert.strictEqual(j.seats.length, 3);
}));

test('escapeHeadings: headings and setext underlines become text, code fences stay untouched (Miguel F10)', () => {
  const text = '# Title\n  ## Sub\nPara\n---\n```py\n# a comment\n```\n#hashtag\n~~~\n## in tilde fence\n~~~\n### End';
  assert.strictEqual(s.escapeHeadings(text),
    '\\# Title\n  \\## Sub\nPara\n\\---\n```py\n# a comment\n```\n#hashtag\n~~~\n## in tilde fence\n~~~\n\\### End');
});

test('renderNote: quoted ids, escaped answer headings, verdict, picks, answers, refused seat, cost', () => withDir((dir) => {
  const md = s.renderNote(s.build(input(), s.readLedger(makeLedger(dir, LEDGER_ROWS), RUN_ID)));
  assert.match(md, /^---\nrun_id: 20261206-210509-ship-v2-a1f2\nlabel: "Ship v2\?"\n/);
  assert.match(md, /seats: \["openai\/gpt-a", "x-ai\/grok-b", "google\/gem-c"\]\ntotal_cost_usd: 0\.0421\n---\n/);
  assert.match(md, /## Question\n\n\\# Ship v2\?\nDetails\.\n\nSystem role: "You are one seat\."/);
  assert.match(md, /### Verdict\n\nGPT A says ship/);
  assert.match(md, /- \*\*GPT A\*\*: ship it\. Ship behind the flag\.\n- \*\*Grok B\*\*: failed \(`timeout`\)\n- \*\*Gem C\*\*: failed \(`budget_exceeded`\)/);
  assert.match(md, /### GPT A \(`openai\/gpt-a`, served by `openai\/gpt-a-2026-12-01`\)\n\$0\.04 · 120 in, 300 out · 4100 ms · cut at max_tokens: no\n\nShip it\.\n\\## Why\nThe flag is off\.\n/);
  assert.match(md, /### Grok B \(`x-ai\/grok-b`\): failed\nError `timeout`: no answer in 120 s · \$0\.0021/);
  assert.match(md, /### Gem C \(`google\/gem-c`\): failed\nError `budget_exceeded`: budget cap reached · \$0 \(refused before the call\)/);
  assert.match(md, /## Cost\n\nWorst case for this question: \$0\.38 .*\nReal total from the ledger: \$0\.0421\./);
}));

test('renderNote: an unknown cost says unknown, never $0', () => withDir((dir) => {
  const run = s.build(input({ seats: input().seats.slice(0, 1) }),
    s.readLedger(makeLedger(dir, [row({ status: 'error', cost_micro: null, answer: null, error: 'x: y' })]), RUN_ID));
  const md = s.renderNote(run);
  assert.match(md, /total_cost_usd: null/);
  assert.match(md, /Real total from the ledger: unknown\./);
}));

function saveIn(dir, inp = input(), rows = LEDGER_ROWS) {
  const runsDir = path.join(dir, 'runs');
  fs.mkdirSync(runsDir, { recursive: true });
  return { runsDir, out: s.save(inp, { runsDir, ledger: makeLedger(dir, rows) }) };
}

test('save: writes the note and the sidecar, removes the reservation, leaves no temp file', () => withDir((dir) => {
  const runsDir = path.join(dir, 'runs');
  fs.mkdirSync(runsDir);
  fs.writeFileSync(path.join(runsDir, `${RUN_ID}.reserved`), 'x');
  const out = s.save(input(), { runsDir, ledger: makeLedger(dir, LEDGER_ROWS) });
  assert.deepStrictEqual(out, { note: path.join(runsDir, `${RUN_ID}.md`), json: path.join(runsDir, `${RUN_ID}.json`) });
  assert.strictEqual(JSON.parse(fs.readFileSync(out.json, 'utf8')).total_cost_usd, 0.0421);
  assert.deepStrictEqual(fs.readdirSync(runsDir).sort(), [`${RUN_ID}.json`, `${RUN_ID}.md`]);
}));

test('save: never overwrites a saved run; both files stay byte-identical (Dexter F1)', () => withDir((dir) => {
  const { runsDir, out } = saveIn(dir);
  const before = [fs.readFileSync(out.note), fs.readFileSync(out.json)];
  assert.throws(() => s.save(input({ verdict: 'Other run.' }), { runsDir, ledger: path.join(dir, 'ledger.db') }), /already saved/);
  assert.deepStrictEqual([fs.readFileSync(out.note), fs.readFileSync(out.json)], before);
}));

test('save: a sidecar that appears during the save (EEXIST on link) is not replaced', () => withDir((dir) => {
  const restore = stub(fs, 'linkSync', (real, src, dst) => {
    fs.writeFileSync(dst, 'OTHER');
    const e = new Error('exists'); e.code = 'EEXIST'; throw e;
  });
  try {
    assert.throws(() => saveIn(dir), /already saved/);
  } finally { restore(); }
  assert.strictEqual(fs.readFileSync(path.join(dir, 'runs', `${RUN_ID}.json`), 'utf8'), 'OTHER');
  assert.deepStrictEqual(fs.readdirSync(path.join(dir, 'runs')).filter((f) => f.endsWith('.tmp')), []);
}));

test('save: the note is written before the sidecar (a failed sidecar leaves the note and no sidecar) (Dexter F8)', () => withDir((dir) => {
  const restore = stub(fs, 'writeFileSync', (real, file, ...rest) => {
    if (String(file).includes('.json.')) throw new Error('disk full');
    return real(file, ...rest);
  });
  try {
    assert.throws(() => saveIn(dir), /disk full/);
  } finally { restore(); }
  const files = fs.readdirSync(path.join(dir, 'runs'));
  assert.deepStrictEqual(files, [`${RUN_ID}.md`]);
}));

test('save: the note goes through a temp file and a rename; a failed rename keeps the old half-saved note (Dexter F8)', () => withDir((dir) => {
  const runsDir = path.join(dir, 'runs');
  fs.mkdirSync(runsDir);
  fs.writeFileSync(path.join(runsDir, `${RUN_ID}.md`), 'OLD NOTE');
  const restore = stub(fs, 'renameSync', (real, from, to) => {
    if (String(to).endsWith('.md')) throw new Error('rename failed');
    return real(from, to);
  });
  try {
    assert.throws(() => s.save(input(), { runsDir, ledger: makeLedger(dir, LEDGER_ROWS) }), /rename failed/);
  } finally { restore(); }
  assert.strictEqual(fs.readFileSync(path.join(runsDir, `${RUN_ID}.md`), 'utf8'), 'OLD NOTE');
  assert.deepStrictEqual(fs.readdirSync(runsDir), [`${RUN_ID}.md`]);
}));

test('save: a refused run or an unreadable ledger writes nothing', () => withDir((dir) => {
  const runsDir = path.join(dir, 'runs');
  fs.mkdirSync(runsDir);
  assert.throws(() => s.save(input({ v: 2 }), { runsDir, ledger: makeLedger(dir, LEDGER_ROWS) }), /v must be 1/);
  assert.throws(() => s.save(input(), { runsDir, ledger: path.join(dir, 'none.db') }), /no council ledger/);
  assert.deepStrictEqual(fs.readdirSync(runsDir), []);
}));

test('save: finished_at defaults to now when it is missing', () => withDir((dir) => {
  const inp = input();
  delete inp.finished_at;
  const before = Date.now();
  const { out } = saveIn(dir, inp);
  const t = Date.parse(JSON.parse(fs.readFileSync(out.json, 'utf8')).finished_at);
  assert.ok(t >= before - 1000 && t <= Date.now() + 1000);
}));

test('CLI: reads the run file (BOM allowed), prints both paths, exits 1 with a message on error', () => withDir((dir) => {
  const file = path.join(dir, 'run.json');
  const runsDir = path.join(dir, 'runs');
  const ledger = makeLedger(dir, LEDGER_ROWS);
  fs.writeFileSync(file, '\uFEFF' + JSON.stringify(input()), 'utf8');
  const script = path.join(__dirname, 'council-save.js');
  const cli = (...args) => spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });
  const ok = cli(file, '--runs-dir', runsDir, '--ledger', ledger);
  assert.strictEqual(ok.status, 0, ok.stderr);
  assert.deepStrictEqual(JSON.parse(ok.stdout), { note: path.join(runsDir, `${RUN_ID}.md`), json: path.join(runsDir, `${RUN_ID}.json`) });

  fs.writeFileSync(file, '{not json', 'utf8');
  const bad = cli(file, '--runs-dir', runsDir, '--ledger', ledger);
  assert.strictEqual(bad.status, 1);
  assert.match(bad.stderr, /run\.json/);
  assert.strictEqual(cli().status, 1);
  const noValue = cli(file, '--ledger');
  assert.strictEqual(noValue.status, 1);
  assert.match(noValue.stderr, /--ledger needs a value/);
}));
