#!/usr/bin/env node
'use strict';
/**
 * /council step 2: the plan for one council question, as JSON on stdout.
 *
 *   node council-plan.js <prompt file> [--seats <seats.toml>] [--runs-dir <dir>] [--now <ISO local time>]
 *
 * Reads the final prompt file and council-server's seats file, reserves a run id, and prints:
 *   run_id      <yyyyMMdd-HHmmss>-<slug>-<4 random hex>, local time. Reserved by creating
 *               <runs-dir>\<run_id>.reserved exclusively; a taken id (a .reserved, .md or
 *               .json of that name) gets a new suffix. So a run id is unique for the run's
 *               whole life, also across sessions, and the ledger never merges two runs.
 *   started_at  now, ISO (UTC)
 *   label       the prompt's first text line, at most 80 code points
 *   system      the default system role for every seat
 *   seats       [{id, label, max_tokens, worst_micro}]: the server's own worst-case rule
 *               (UTF-8 bytes of prompt + system + 64 tokens in, max_tokens out, exact, rounded up)
 *   total_worst_micro, total_shown_cents (the sum of the parts as shown), cap_usd, cost_line
 *
 * The seats file is found as the server finds it: --seats, else $COUNCIL_CONFIG, else the
 * `council` server registered in ~/.claude.json (its env COUNCIL_CONFIG, else <repo>\config\
 * seats.toml next to its .venv), else ~\VibeCode\council-server\config\seats.toml.
 * Writes only the .reserved file; calls nothing. Exit 1 with a message on stderr on error.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const DEFAULT_SYSTEM =
  'You are one seat on an advisory council. Answer independently and concretely; say what you are unsure of.';
const OVERHEAD_TOKENS = 64; // council-server server._MESSAGE_OVERHEAD_TOKENS
const DEFAULT_MAX_TOKENS = 8000; // council-server config.Settings.max_tokens
const LABEL_MAX = 80;
const SLUG_WORDS = 6;
const SLUG_MAX = 40;
const RESERVE_TRIES = 20;

// --- a small TOML reader: tables, arrays of tables, key = string | number | bool ---------

function parseValue(raw, lineNo) {
  const v = raw.trim();
  let m;
  if ((m = /^"((?:[^"\\]|\\.)*)"\s*(?:#.*)?$/.exec(v))) {
    return m[1].replace(/\\(["\\nt])/g, (_, c) => ({ '"': '"', '\\': '\\', n: '\n', t: '\t' })[c]);
  }
  if ((m = /^'([^']*)'\s*(?:#.*)?$/.exec(v))) return m[1];
  if ((m = /^(true|false)\s*(?:#.*)?$/.exec(v))) return m[1] === 'true';
  if ((m = /^([+-]?\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\s*(?:#.*)?$/.exec(v))) return Number(m[1].replace(/_/g, ''));
  throw new Error(`seats file line ${lineNo}: unsupported value: ${v}`);
}

function parseSeats(text) {
  const tables = { budget: {}, limits: {} };
  const seats = [];
  let current = null;
  String(text ?? '').split(/\r?\n/).forEach((line, i) => {
    const t = line.trim();
    if (!t || t.startsWith('#')) return;
    let m;
    if ((m = /^\[\[\s*([\w.-]+)\s*\]\]\s*(?:#.*)?$/.exec(t))) {
      current = m[1] === 'seat' ? (seats.push({}), seats[seats.length - 1]) : {};
      return;
    }
    if ((m = /^\[\s*([\w.-]+)\s*\]\s*(?:#.*)?$/.exec(t))) {
      current = tables[m[1]] ?? (tables[m[1]] = {});
      return;
    }
    if ((m = /^([\w-]+)\s*=(.*)$/.exec(t)) && current) {
      current[m[1]] = parseValue(m[2], i + 1);
      return;
    }
    throw new Error(`seats file line ${i + 1}: cannot read: ${t}`);
  });
  if (!seats.length) throw new Error('seats file has no [[seat]] entries');
  for (const s of seats) {
    for (const k of ['prompt_usd_per_mtok', 'completion_usd_per_mtok']) {
      if (typeof s[k] !== 'number' || !(s[k] >= 0)) throw new Error(`seat ${s.id ?? '?'}: ${k} is missing or not a number >= 0`);
    }
    if (typeof s.id !== 'string' || !s.id) throw new Error('a [[seat]] has no id');
  }
  const cap = tables.budget.monthly_cap_usd;
  const maxTokens = tables.limits.max_tokens;
  return {
    capUsd: typeof cap === 'number' ? cap : null,
    maxTokens: typeof maxTokens === 'number' ? maxTokens : DEFAULT_MAX_TOKENS,
    seats,
  };
}

// --- money: exact decimal arithmetic in BigInt -------------------------------------------

/**
 * A price as [numerator, decimals] for the exact decimal value of String(n), the same digits
 * as the server's Decimal(str(price)): 0.15 -> [15n, 2]; 1.5e-13 -> [15n, 14]; 1e21 -> [10n**21n, 0].
 */
function decimal(n) {
  const m = /^(\d+)(?:\.(\d+))?(?:e([+-]\d+))?$/.exec(String(n));
  if (!m) throw new Error(`price is not a plain number >= 0: ${n}`);
  const frac = m[2] || '';
  const digits = BigInt(m[1] + frac);
  const exp = Number(m[3] || 0) - frac.length; // value = digits x 10^exp
  return exp >= 0 ? [digits * 10n ** BigInt(exp), 0] : [digits, -exp];
}

/** Worst-case micro-dollars of one call, the council-server server's rule (estimate_micro). */
function worstCaseMicro(seat, prompt, system, maxTokens) {
  const inTokens = BigInt(Buffer.byteLength(prompt ?? '', 'utf8') + Buffer.byteLength(system ?? '', 'utf8') + OVERHEAD_TOKENS);
  const [pin, din] = decimal(seat.prompt_usd_per_mtok);
  const [pout, dout] = decimal(seat.completion_usd_per_mtok);
  const d = Math.max(din, dout);
  const scale = (x, from) => x * 10n ** BigInt(d - from);
  const num = inTokens * scale(pin, din) + BigInt(maxTokens) * scale(pout, dout);
  const den = 10n ** BigInt(d);
  return Number((num + den - 1n) / den); // USD per Mtok == micro-dollars per token
}

const centsUp = (micro) => Math.ceil(micro / 10000);

/** Micro-dollars as dollars, rounded up to the cent. */
function usd(micro) {
  return `$${(centsUp(micro) / 100).toFixed(2)}`;
}

/** The total as shown: the sum of the parts each rounded up to the cent (never below the true total). */
function shownTotalCents(micros) {
  return micros.reduce((sum, m) => sum + centsUp(m), 0);
}

// --- names ---------------------------------------------------------------------------------

function labelOf(prompt) {
  const line = String(prompt ?? '').split(/\r?\n/).map((l) => l.replace(/^\s*#+\s*/, '').replace(/\s+/g, ' ').trim())
    .find((l) => l);
  if (!line) return 'Council question';
  const points = Array.from(line);
  return points.length > LABEL_MAX ? points.slice(0, LABEL_MAX - 1).join('') + '…' : line;
}

function slug(text) {
  const words = String(text ?? '').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase()
    .split(/[^a-z0-9]+/).filter(Boolean).slice(0, SLUG_WORDS);
  const out = words.join('-').slice(0, SLUG_MAX).replace(/-+$/, '');
  return out || 'question';
}

const randomHex = () => crypto.randomBytes(2).toString('hex');

function runId(now, label, hex = randomHex) {
  const two = (n) => String(n).padStart(2, '0');
  const stamp = `${now.getFullYear()}${two(now.getMonth() + 1)}${two(now.getDate())}-${two(now.getHours())}${two(now.getMinutes())}${two(now.getSeconds())}`;
  return `${stamp}-${slug(label)}-${hex()}`;
}

/** Reserve a run id: exclusive-create <runsDir>\<id>.reserved; skip any id with a .md or .json. */
function reserveRunId(runsDir, now, label, hex = randomHex) {
  fs.mkdirSync(runsDir, { recursive: true });
  for (let i = 0; i < RESERVE_TRIES; i += 1) {
    const id = runId(now, label, hex);
    if (fs.existsSync(path.join(runsDir, `${id}.md`)) || fs.existsSync(path.join(runsDir, `${id}.json`))) continue;
    try {
      fs.writeFileSync(path.join(runsDir, `${id}.reserved`), `${now.toISOString()}\n`, { flag: 'wx' });
      return id;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
    }
  }
  throw new Error(`could not reserve a run id in ${runsDir} after ${RESERVE_TRIES} tries`);
}

// --- where the server's seats file is -----------------------------------------------------------

function seatsPath({ env = process.env, claudeJson = path.join(os.homedir(), '.claude.json'), home = os.homedir() } = {}) {
  if (env.COUNCIL_CONFIG) return { file: env.COUNCIL_CONFIG, source: 'COUNCIL_CONFIG' };
  let server = null;
  try {
    server = JSON.parse(fs.readFileSync(claudeJson, 'utf8'))?.mcpServers?.council ?? null;
  } catch {
    server = null;
  }
  if (server?.env?.COUNCIL_CONFIG) return { file: server.env.COUNCIL_CONFIG, source: 'council server env' };
  if (typeof server?.command === 'string') {
    const parts = path.resolve(server.command).split(path.sep);
    const venv = parts.lastIndexOf('.venv');
    if (venv > 0) return { file: path.join(parts.slice(0, venv).join(path.sep), 'config', 'seats.toml'), source: 'council server command' };
  }
  return { file: path.join(home, 'VibeCode', 'council-server', 'config', 'seats.toml'), source: 'default' };
}

// --- the plan --------------------------------------------------------------------------------

function plan({ prompt, seatsText, now, runId: id, system = DEFAULT_SYSTEM }) {
  if (!String(prompt ?? '').trim()) throw new Error('the prompt is empty');
  const cfg = parseSeats(seatsText);
  const label = labelOf(prompt);
  const seats = cfg.seats.map((s) => {
    const maxTokens = typeof s.max_tokens === 'number' ? s.max_tokens : cfg.maxTokens;
    return { id: s.id, label: s.label ?? s.id, max_tokens: maxTokens, worst_micro: worstCaseMicro(s, prompt, system, maxTokens) };
  });
  const total = seats.reduce((sum, s) => sum + s.worst_micro, 0);
  const shown = shownTotalCents(seats.map((s) => s.worst_micro));
  const parts = seats.map((s) => `${s.label} ${usd(s.worst_micro)}`).join(', ');
  const cap = cfg.capUsd === null ? '' : `; monthly cap ${usd(Math.round(cfg.capUsd * 1e6))}`;
  return {
    run_id: id,
    started_at: now.toISOString(),
    label,
    system,
    seats,
    total_worst_micro: total,
    total_shown_cents: shown,
    cap_usd: cfg.capUsd,
    cost_line: `Worst case for this question: $${(shown / 100).toFixed(2)} (${parts})${cap}.`,
  };
}

// --- CLI -------------------------------------------------------------------------------------

/** Split argv into flags (each must have a value) and positional arguments. */
function parseArgs(argv, flags) {
  const out = {};
  const rest = [];
  for (let i = 0; i < argv.length; i += 1) {
    const name = argv[i].startsWith('--') ? argv[i].slice(2) : null;
    if (name !== null && flags.includes(name)) {
      if (i + 1 >= argv.length || argv[i + 1].startsWith('--')) throw new Error(`--${name} needs a value`);
      out[name] = argv[(i += 1)];
    } else {
      rest.push(argv[i]);
    }
  }
  return { flags: out, rest };
}

function readText(f) {
  try {
    return fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, '');
  } catch (e) {
    throw new Error(`cannot read ${f}: ${e.code || e.message}`);
  }
}

function main(argv) {
  const { flags, rest } = parseArgs(argv, ['seats', 'runs-dir', 'now']);
  if (rest.length !== 1) throw new Error('usage: node council-plan.js <prompt file> [--seats <toml>] [--runs-dir <dir>] [--now <ISO>]');
  const promptFile = path.resolve(rest[0]);
  const seats = flags.seats ? { file: flags.seats, source: '--seats' } : seatsPath();
  const runsDir = flags['runs-dir'] || path.join(os.homedir(), '.claude', 'council', 'runs');
  const now = flags.now ? new Date(flags.now) : new Date();
  if (Number.isNaN(now.getTime())) throw new Error(`--now is not a date: ${flags.now}`);
  const prompt = readText(promptFile);
  const seatsText = readText(seats.file);
  plan({ prompt, seatsText, now, runId: 'check' }); // refuse a bad prompt or seats file before reserving
  const id = reserveRunId(runsDir, now, labelOf(prompt));
  const out = plan({ prompt, seatsText, now, runId: id });
  return { ...out, prompt_file: promptFile, seats_file: seats.file, seats_source: seats.source, runs_dir: runsDir };
}

if (require.main === module) {
  try {
    process.stdout.write(JSON.stringify(main(process.argv.slice(2)), null, 2) + '\n');
  } catch (e) {
    process.stderr.write(`council-plan: ${e.message}\n`);
    process.exitCode = 1;
  }
}

module.exports = {
  DEFAULT_SYSTEM, parseSeats, worstCaseMicro, usd, shownTotalCents, labelOf, slug, runId, reserveRunId, seatsPath, plan,
  parseArgs, main,
};
