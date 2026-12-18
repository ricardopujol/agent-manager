'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const fc = require('fast-check');
const p = require('./council-plan.js');

const SEATS = `
# comment line
[budget]
monthly_cap_usd = 20.0   # trailing comment

[limits]
max_tokens = 8_000
timeout_s = 120

[[seat]]
id = "openai/gpt-a"
provider = "OpenAI"
label = "GPT A # not a comment"
notes = 'literal \\n string'
prompt_usd_per_mtok = 8.0
completion_usd_per_mtok = 40.0

[[seat]]
id = "x-ai/grok-b"
provider = "xAI"
label = "Grok \\"B\\""
prompt_usd_per_mtok = 2
completion_usd_per_mtok = 6
max_tokens = 1000
`;

const tmpDir = () => fs.mkdtempSync(path.join(os.tmpdir(), 'council-plan-'));
const LONE_SURROGATE = /[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/;

test('parseSeats: budget, limits, seats, comments, escapes, literal strings, underscores', () => {
  const s = p.parseSeats(SEATS);
  assert.strictEqual(s.capUsd, 20);
  assert.strictEqual(s.maxTokens, 8000);
  assert.strictEqual(s.seats.length, 2);
  assert.deepStrictEqual(s.seats[0], {
    id: 'openai/gpt-a', provider: 'OpenAI', label: 'GPT A # not a comment', notes: 'literal \\n string',
    prompt_usd_per_mtok: 8, completion_usd_per_mtok: 40,
  });
  assert.strictEqual(s.seats[1].label, 'Grok "B"');
  assert.strictEqual(s.seats[1].max_tokens, 1000);
});

test('parseSeats: no seats, a bad line, a seat with no price are errors naming the line or seat', () => {
  assert.throws(() => p.parseSeats('[limits]\nmax_tokens = 10\n'), /no \[\[seat\]\]/);
  assert.throws(() => p.parseSeats('[[seat]]\nid = [1, 2]\n'), /line 2/);
  assert.throws(() => p.parseSeats('[[seat]]\nthis is not toml\n'), /line 2/);
  assert.throws(() => p.parseSeats('[[seat]]\nid = "a/b"\nprompt_usd_per_mtok = 1\n'), /a\/b.*completion_usd_per_mtok/);
  assert.throws(() => p.parseSeats(undefined), /no \[\[seat\]\]/);
});

test('parseSeats: max_tokens defaults to 8000 like the server', () => {
  const s = p.parseSeats('[[seat]]\nid = "a/b"\nprompt_usd_per_mtok = 1\ncompletion_usd_per_mtok = 1\n');
  assert.strictEqual(s.maxTokens, 8000);
  assert.strictEqual(s.capUsd, null);
});

test('worstCaseMicro: the server rule, UTF-8 bytes + 64 in, max_tokens out, rounded up', () => {
  const seat = { prompt_usd_per_mtok: 8, completion_usd_per_mtok: 40 };
  // council-server test_estimate_bounds_input_by_utf8_bytes_and_output_by_max_tokens
  assert.strictEqual(p.worstCaseMicro(seat, 'héllo', 'sys', 2000), 73 * 8 + 2000 * 40);
  // council-server test_estimate_rounds_fractional_micro_dollars_up: (64 + 1) * 0.1 = 6.5 -> 7
  assert.strictEqual(p.worstCaseMicro({ prompt_usd_per_mtok: 0.1, completion_usd_per_mtok: 0.1 }, '', null, 1), 7);
  // an exact product stays exact (no float creep to the next micro-dollar)
  assert.strictEqual(p.worstCaseMicro({ prompt_usd_per_mtok: 0.3, completion_usd_per_mtok: 0 }, 'x'.repeat(36), null, 1), 30);
});

test('worstCaseMicro: e-notation prices are exact, like the server Decimal(str(price)) (Dexter F6)', () => {
  // String(1.5e-13) is "1.5e-13": 64 tokens x 1.5e-13 is above 0, so the ceiling is 1 micro-dollar.
  assert.strictEqual(p.worstCaseMicro({ prompt_usd_per_mtok: 1.5e-13, completion_usd_per_mtok: 0 }, '', null, 1), 1);
  // 1.0000000000004e-7 x 10,000,000 tokens = 1.0000000000004 -> 2 (toFixed(12) would round it to exactly 1)
  const prompt = 'x'.repeat(10_000_000 - 64);
  assert.strictEqual(p.worstCaseMicro({ prompt_usd_per_mtok: 1.0000000000004e-7, completion_usd_per_mtok: 0 }, prompt, null, 1), 2);
  // a large price in e-notation: String(1e21) is "1e+21"
  assert.strictEqual(p.worstCaseMicro({ prompt_usd_per_mtok: 0, completion_usd_per_mtok: 1e21 }, '', null, 1), 1e21);
});

/** Reference: the exact decimal value of String(n), by string padding (not the code's BigInt exponent path). */
function exactDecimalString(n) {
  const m = /^(\d+)(?:\.(\d+))?(?:e([+-]\d+))?$/.exec(String(n));
  let digits = m[1] + (m[2] || '');
  let point = m[1].length + Number(m[3] || 0);
  if (point <= 0) { digits = '0'.repeat(1 - point) + digits; point = 1; }
  if (point > digits.length) digits += '0'.repeat(point - digits.length);
  return { int: digits.slice(0, point), frac: digits.slice(point) };
}

test('worstCaseMicro: never below the exact value, never a whole micro-dollar above it, any double price (property)', () => {
  fc.assert(fc.property(
    fc.string({ maxLength: 50 }), fc.integer({ min: 1, max: 32000 }),
    fc.double({ min: 0, max: 1000, noNaN: true, noDefaultInfinity: true }),
    fc.double({ min: 0, max: 1000, noNaN: true, noDefaultInfinity: true }),
    (prompt, maxTokens, pin, pout) => {
      if (Object.is(pin, -0) || Object.is(pout, -0)) return true;
      const seat = { prompt_usd_per_mtok: pin, completion_usd_per_mtok: pout };
      const inTokens = BigInt(Buffer.byteLength(prompt, 'utf8') + 64);
      const a = exactDecimalString(pin);
      const b = exactDecimalString(pout);
      const d = Math.max(a.frac.length, b.frac.length);
      const scaled = (x) => BigInt(x.int + x.frac.padEnd(d, '0'));
      const num = inTokens * scaled(a) + BigInt(maxTokens) * scaled(b);
      const den = 10n ** BigInt(d);
      const got = BigInt(p.worstCaseMicro(seat, prompt, null, maxTokens));
      return got * den >= num && (got - 1n) * den < num;
    }), { numRuns: 300 });
});

test('usd: rounds up to the cent', () => {
  assert.strictEqual(p.usd(530000), '$0.53');
  assert.strictEqual(p.usd(530001), '$0.54');
  assert.strictEqual(p.usd(0), '$0.00');
  assert.strictEqual(p.usd(20000000), '$20.00');
});

test('labelOf: first text line, heading marks dropped, spaces folded, cut at 80', () => {
  assert.strictEqual(p.labelOf('\n\n#  Should we   ship v2?\nbody'), 'Should we ship v2?');
  assert.strictEqual(p.labelOf('x'.repeat(100)), 'x'.repeat(79) + '…');
  assert.strictEqual(p.labelOf('   \n  '), 'Council question');
});

test('labelOf: cuts on code points, never half a surrogate pair (Dexter F5)', () => {
  const label = p.labelOf('a'.repeat(78) + '😀' + 'b'.repeat(10));
  assert.strictEqual(label, 'a'.repeat(78) + '😀' + '…');
  assert.doesNotMatch(label, LONE_SURROGATE);
  fc.assert(fc.property(fc.string({ unit: 'grapheme', maxLength: 200 }), (s) => {
    const out = p.labelOf(s);
    return !LONE_SURROGATE.test(out) && Array.from(out).length <= 80;
  }));
});

test('slug: ASCII words, accents folded, at most 6 words and 40 chars, never empty', () => {
  assert.strictEqual(p.slug('Should we use SQLite or Postgres for the ledger?'), 'should-we-use-sqlite-or-postgres');
  assert.strictEqual(p.slug('¿Qué opinas del diseño?'), 'que-opinas-del-diseno');
  assert.strictEqual(p.slug('a'.repeat(60)), 'a'.repeat(40));
  assert.strictEqual(p.slug('!!! ???'), 'question');
  assert.strictEqual(p.slug('C:\\Users\\x\\plan.md'), 'c-users-x-plan-md');
});

test('slug: always a safe file-name part (property)', () => {
  fc.assert(fc.property(fc.string({ maxLength: 300 }), (s) => {
    const out = p.slug(s);
    return /^[a-z0-9]+(-[a-z0-9]+)*$/.test(out) && out.length <= 40;
  }));
});

test('runId: local yyyyMMdd-HHmmss-slug-hex4 (Dexter F1, Miguel F3)', () => {
  const now = new Date(2026, 11, 6, 21, 5, 9);
  assert.strictEqual(p.runId(now, 'Ship v2?', () => 'a1f2'), '20261206-210509-ship-v2-a1f2');
  assert.match(p.runId(now, 'Ship v2?'), /^20261206-210509-ship-v2-[0-9a-f]{4}$/);
});

test('reserveRunId: exclusive-creates <run_id>.reserved; a taken id gets a new suffix', () => {
  const dir = tmpDir();
  try {
    const runsDir = path.join(dir, 'runs');
    const now = new Date(2026, 11, 6, 21, 5, 9);
    const hex = ['aaaa', 'aaaa', 'bbbb'];
    const first = p.reserveRunId(runsDir, now, 'Ship v2?', () => 'aaaa');
    assert.strictEqual(first, '20261206-210509-ship-v2-aaaa');
    assert.ok(fs.existsSync(path.join(runsDir, `${first}.reserved`)));
    const second = p.reserveRunId(runsDir, now, 'Ship v2?', () => hex.shift());
    assert.strictEqual(second, '20261206-210509-ship-v2-bbbb');
    // a finished run's sidecar also blocks the id
    fs.writeFileSync(path.join(runsDir, '20261206-210509-ship-v2-cccc.json'), '{}');
    const hex2 = ['cccc', 'dddd'];
    assert.strictEqual(p.reserveRunId(runsDir, now, 'Ship v2?', () => hex2.shift()), '20261206-210509-ship-v2-dddd');
    assert.throws(() => p.reserveRunId(runsDir, now, 'Ship v2?', () => 'aaaa'), /could not reserve/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('reserveRunId: two plans in the same second never share an id (real random suffix)', () => {
  const dir = tmpDir();
  try {
    const now = new Date(2026, 11, 6, 21, 5, 9);
    const ids = new Set(Array.from({ length: 50 }, () => p.reserveRunId(dir, now, 'Ship v2?')));
    assert.strictEqual(ids.size, 50);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('plan: one entry per seat, parts add up to the total, the default system role (Miguel F9)', () => {
  const now = new Date(2026, 11, 6, 21, 5);
  const out = p.plan({ prompt: 'Ship v2?', seatsText: SEATS, now, runId: 'r1' });
  assert.strictEqual(out.run_id, 'r1');
  assert.strictEqual(out.started_at, now.toISOString());
  assert.strictEqual(out.label, 'Ship v2?');
  assert.strictEqual(out.system, p.DEFAULT_SYSTEM);
  const sys = Buffer.byteLength(p.DEFAULT_SYSTEM, 'utf8');
  const a = (8 + sys + 64) * 8 + 8000 * 40;
  const b = (8 + sys + 64) * 2 + 1000 * 6;
  assert.deepStrictEqual(out.seats.map((s) => [s.id, s.max_tokens, s.worst_micro]), [
    ['openai/gpt-a', 8000, a], ['x-ai/grok-b', 1000, b]]);
  assert.strictEqual(out.total_worst_micro, a + b);
  assert.strictEqual(out.cap_usd, 20);
  const cents = (m) => Math.ceil(m / 10000);
  assert.strictEqual(out.total_shown_cents, cents(a) + cents(b));
  assert.strictEqual(out.cost_line,
    `Worst case for this question: $${((cents(a) + cents(b)) / 100).toFixed(2)} (GPT A # not a comment ${p.usd(a)}, Grok "B" ${p.usd(b)}); monthly cap $20.00.`);
});

test('plan: the shown total is the sum of the shown parts and never below the true total (property)', () => {
  fc.assert(fc.property(fc.array(fc.integer({ min: 0, max: 5_000_000 }), { minLength: 1, maxLength: 6 }), (micros) => {
    const shown = p.shownTotalCents(micros);
    return shown === micros.reduce((s, m) => s + Math.ceil(m / 10000), 0) && shown * 10000 >= micros.reduce((s, m) => s + m, 0);
  }));
});

test('plan: an empty prompt is refused (the server would refuse it too)', () => {
  assert.throws(() => p.plan({ prompt: '  \n', seatsText: SEATS, now: new Date(), runId: 'r' }), /empty/);
});

test('seatsPath: like the server, COUNCIL_CONFIG first, then the registered council server, then the default (Dexter F7)', () => {
  const dir = tmpDir();
  try {
    const home = path.join(dir, 'home');
    const claudeJson = path.join(dir, 'claude.json');
    const repo = path.join(dir, 'council-server');
    const py = path.join(repo, '.venv', 'Scripts', 'python.exe');
    const fallback = path.join(home, 'VibeCode', 'council-server', 'config', 'seats.toml');

    assert.deepStrictEqual(p.seatsPath({ env: { COUNCIL_CONFIG: 'X.toml' }, claudeJson, home }), { file: 'X.toml', source: 'COUNCIL_CONFIG' });
    assert.deepStrictEqual(p.seatsPath({ env: {}, claudeJson, home }), { file: fallback, source: 'default' });

    fs.writeFileSync(claudeJson, JSON.stringify({ mcpServers: { council: { command: py, args: ['-m', 'council_server.server'] } } }));
    assert.deepStrictEqual(p.seatsPath({ env: {}, claudeJson, home }),
      { file: path.join(repo, 'config', 'seats.toml'), source: 'council server command' });

    fs.writeFileSync(claudeJson, JSON.stringify({ mcpServers: { council: { command: py, env: { COUNCIL_CONFIG: 'C:/cfg/s.toml' } } } }));
    assert.deepStrictEqual(p.seatsPath({ env: {}, claudeJson, home }), { file: 'C:/cfg/s.toml', source: 'council server env' });

    fs.writeFileSync(claudeJson, '{not json');
    assert.deepStrictEqual(p.seatsPath({ env: {}, claudeJson, home }), { file: fallback, source: 'default' });
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('CLI: prints the plan as JSON with a reserved id, exits 1 with a message on error', () => {
  const dir = tmpDir();
  try {
    const promptFile = path.join(dir, 'q.md');
    const seatsFile = path.join(dir, 'seats.toml');
    const runsDir = path.join(dir, 'runs');
    fs.writeFileSync(promptFile, '# Ship v2?\nDetails.', 'utf8');
    fs.writeFileSync(seatsFile, SEATS, 'utf8');
    const script = path.join(__dirname, 'council-plan.js');
    const run = (...args) => spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });

    const ok = run(promptFile, '--seats', seatsFile, '--runs-dir', runsDir, '--now', '2026-12-06T21:05:09');
    assert.strictEqual(ok.status, 0, ok.stderr);
    const out = JSON.parse(ok.stdout);
    assert.match(out.run_id, /^20261206-210509-ship-v2-[0-9a-f]{4}$/);
    assert.strictEqual(out.prompt_file, promptFile);
    assert.strictEqual(out.seats_file, seatsFile);
    assert.ok(fs.existsSync(path.join(runsDir, `${out.run_id}.reserved`)));

    const missing = run(path.join(dir, 'nope.md'), '--seats', seatsFile, '--runs-dir', runsDir);
    assert.strictEqual(missing.status, 1);
    assert.match(missing.stderr, /nope\.md/);

    const usage = run();
    assert.strictEqual(usage.status, 1);
    assert.match(usage.stderr, /usage/i);

    // Miguel F11: a flag with no value is a clear usage error, not a raw Node error
    const noValue = run(promptFile, '--runs-dir');
    assert.strictEqual(noValue.status, 1);
    assert.match(noValue.stderr, /--runs-dir needs a value/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
