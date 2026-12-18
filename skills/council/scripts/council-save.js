#!/usr/bin/env node
'use strict';
/**
 * /council step 5: save one run as <run_id>.md (the note) and <run_id>.json (the v1 sidecar).
 *
 *   node council-save.js <run file> [--runs-dir <dir>] [--ledger <ledger.db>]
 *
 * <run file> is the small JSON Claude writes after the synthesis: labels, verdict, synthesis,
 * and per seat pick, gist, served_model and truncated (shape: SKILL.md, "The run file").
 * Each seat's answer, status, error, cost, tokens and latency come from the council-server ledger,
 * read-only, by run_id, so the answers are verbatim by construction. A seat with no ledger row
 * was refused before the call: its error comes from the run file and its cost is 0.
 *
 * Writes: the note through a temp file and a rename, then the sidecar through a temp file and
 * a hard link (never over an existing file), then removes <run_id>.reserved. A run whose
 * <run_id>.json exists is already saved and is refused. A run file that fails validation, or a
 * ledger that cannot be read, writes nothing. Prints {"note", "json"}; exit 1 on error.
 *
 * Ledger path, as the server finds it: --ledger, else $COUNCIL_LEDGER, else the env of the
 * `council` server in ~/.claude.json, else %LOCALAPPDATA%\council-server\ledger.db, else
 * ~/.local/share/council-server/ledger.db. Default runs-dir: ~\.claude\council\runs. No network.
 *
 * The sidecar is a contract with claude-custom (Jiandu's Models tab reads it without SQLite):
 * {v:1, run_id, label, prompt, started_at, finished_at, total_cost_usd (number | null; null
 * when any seat's cost is unknown, never 0 for unknown), verdict, seats: [{model, label, pick,
 * gist, answer, status: "ok" | "error", error: {code, message} | null, cost_usd, prompt_tokens,
 * completion_tokens, truncated}]}. Change the shape only with a new v.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const RUN_ID = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const MICRO = 1_000_000;

const isText = (x) => typeof x === 'string' && x.trim() !== '';
const isIso = (x) => typeof x === 'string' && /^\d{4}-\d{2}-\d{2}T/.test(x) && !Number.isNaN(Date.parse(x));
const isCost = (x) => x === null || (typeof x === 'number' && Number.isFinite(x) && x >= 0);
const isCount = (x) => x === null || (Number.isInteger(x) && x >= 0);
const isError = (e) => !!e && typeof e === 'object' && isText(e.code) && typeof e.message === 'string';

function check(ok, field, rule) {
  if (!ok) throw new Error(`${field} ${rule}`);
}

// --- the ledger ------------------------------------------------------------------------------

function ledgerPath({ env = process.env, claudeJson = path.join(os.homedir(), '.claude.json'), home = os.homedir() } = {}) {
  if (env.COUNCIL_LEDGER) return env.COUNCIL_LEDGER;
  try {
    const serverEnv = JSON.parse(fs.readFileSync(claudeJson, 'utf8'))?.mcpServers?.council?.env;
    if (serverEnv?.COUNCIL_LEDGER) return serverEnv.COUNCIL_LEDGER;
  } catch {
    // no readable ~/.claude.json: use the server's own defaults
  }
  if (env.LOCALAPPDATA) return path.join(env.LOCALAPPDATA, 'council-server', 'ledger.db');
  return path.join(home, '.local', 'share', 'council-server', 'ledger.db');
}

/** The ledger rows of one run, oldest first. Read-only; a clear error when it cannot be read. */
function readLedger(file, runId) {
  if (!fs.existsSync(file)) throw new Error(`no council ledger at ${file}`);
  let db;
  try {
    const { DatabaseSync } = require('node:sqlite');
    db = new DatabaseSync(file, { readOnly: true });
    return db.prepare('SELECT * FROM calls WHERE run_id = ? ORDER BY ts, id').all(runId).map((r) => ({ ...r }));
  } catch (e) {
    throw new Error(`cannot read the council ledger at ${file}: ${e.message}`);
  } finally {
    db?.close();
  }
}

function ledgerError(text) {
  const s = String(text ?? '');
  const at = s.indexOf(': ');
  return at > 0 ? { code: s.slice(0, at), message: s.slice(at + 2) } : { code: s || 'error', message: '' };
}

// --- the run file and the merged run ------------------------------------------------------------

function validateInput(inp) {
  check(inp && typeof inp === 'object', 'the run file', 'must be a JSON object');
  check(inp.v === 1, 'v', 'must be 1');
  check(typeof inp.run_id === 'string' && RUN_ID.test(inp.run_id), 'run_id', 'must be letters, digits, ".", "_" or "-"');
  for (const k of ['label', 'verdict', 'cost_line']) check(isText(inp[k]), k, 'must be a non-empty string');
  check(typeof inp.system === 'string', 'system', 'must be a string');
  check(isIso(inp.started_at), 'started_at', 'must be an ISO date-time');
  check(inp.finished_at === undefined || isIso(inp.finished_at), 'finished_at', 'must be an ISO date-time');
  const syn = inp.synthesis;
  check(syn && typeof syn === 'object', 'synthesis', 'must be an object');
  for (const k of ['agree', 'differ', 'strongest']) check(typeof syn[k] === 'string', `synthesis.${k}`, 'must be a string');
  check(isText(syn.claude), 'synthesis.claude', 'must be a non-empty string');
  check(Array.isArray(inp.seats) && inp.seats.length > 0, 'seats', 'must be a non-empty array');
  inp.seats.forEach((seat, i) => {
    const f = (k) => `seats[${i}].${k}`;
    check(seat && typeof seat === 'object', `seats[${i}]`, 'must be an object');
    check(isText(seat.model), f('model'), 'must be a non-empty string');
    check(isText(seat.label), f('label'), 'must be a non-empty string');
    const words = typeof seat.pick === 'string' ? seat.pick.trim().split(/\s+/).filter(Boolean).length : 0;
    check(seat.pick === null || (words >= 1 && words <= 3), f('pick'), 'must be 1 to 3 words, or null');
    check(seat.gist === null || typeof seat.gist === 'string', f('gist'), 'must be a string or null');
    check(seat.error === undefined || seat.error === null || isError(seat.error), f('error'), 'must be {code, message}');
  });
  return inp;
}

/** Merge the run file with the ledger rows into the full run. */
function build(inp, rows) {
  validateInput(inp);
  const byModel = new Map();
  for (const r of rows) byModel.set(r.model, [...(byModel.get(r.model) ?? []), r]);
  for (const [model, list] of byModel) {
    check(list.length === 1, `run ${inp.run_id}`, `has ${list.length} ledger rows for ${model}; run ids must be unique`);
    check(inp.seats.some((s) => s.model === model), `ledger seat ${model}`, 'is not in the run file; list every seat asked');
  }
  const seats = inp.seats.map((seat, i) => {
    const r = byModel.get(seat.model)?.[0];
    const base = { model: seat.model, label: seat.label, pick: seat.pick, gist: seat.gist, served_model: seat.served_model ?? null };
    if (!r) {
      check(isError(seat.error), `seat ${seat.model}`, 'has no ledger row, so it needs the error {code, message} from ask_model');
      return { ...base, status: 'error', answer: null, error: { code: seat.error.code, message: seat.error.message },
        cost_usd: 0, refused: true, prompt_tokens: null, completion_tokens: null, latency_ms: null, truncated: false };
    }
    const micro = r.status === 'pending' ? r.reserved_micro : r.cost_micro;
    const ok = r.status === 'ok';
    if (ok) check(typeof seat.truncated === 'boolean', `seats[${i}].truncated`, 'must be true or false (from ask_model)');
    return {
      ...base,
      status: ok ? 'ok' : 'error',
      answer: ok ? r.answer ?? '' : null,
      error: ok ? null : r.status === 'pending'
        ? { code: 'pending', message: 'the call never settled; the ledger keeps its reservation' }
        : ledgerError(r.error),
      cost_usd: micro === null || micro === undefined ? null : Number(micro) / MICRO,
      refused: false,
      prompt_tokens: r.prompt_tokens ?? null,
      completion_tokens: r.completion_tokens ?? null,
      latency_ms: r.latency_ms ?? null,
      truncated: ok ? seat.truncated : false,
    };
  });
  const prompt = rows.length ? rows[0].prompt : inp.prompt;
  check(isText(prompt), 'prompt', 'is needed in the run file when the ledger has no row for this run');
  const micros = seats.map((s) => (s.cost_usd === null ? null : Math.round(s.cost_usd * MICRO)));
  const total = micros.includes(null) ? null : micros.reduce((a, b) => a + b, 0) / MICRO;
  return validateRun({
    v: 1, run_id: inp.run_id, label: inp.label, prompt, system: inp.system, started_at: inp.started_at,
    finished_at: inp.finished_at ?? new Date().toISOString(), total_cost_usd: total, cost_line: inp.cost_line,
    verdict: inp.verdict, synthesis: inp.synthesis, seats,
  });
}

/** The full run: field rules, and the cross rule that an unknown seat cost makes the total null. */
function validateRun(run) {
  check(isIso(run.finished_at), 'finished_at', 'must be an ISO date-time');
  check(isCost(run.total_cost_usd), 'total_cost_usd', 'must be a number >= 0, or null when unknown');
  run.seats.forEach((seat, i) => {
    const f = (k) => `seats[${i}].${k}`;
    check(seat.status === 'ok' || seat.status === 'error', f('status'), 'must be "ok" or "error"');
    check(seat.status === 'ok' ? typeof seat.answer === 'string' && seat.error === null : isError(seat.error),
      f('error'), 'must be null with an answer when ok, {code, message} when error');
    check(isCost(seat.cost_usd), f('cost_usd'), 'must be a number >= 0, or null');
    check(isCount(seat.prompt_tokens), f('prompt_tokens'), 'must be an integer >= 0, or null');
    check(isCount(seat.completion_tokens), f('completion_tokens'), 'must be an integer >= 0, or null');
    check(typeof seat.truncated === 'boolean', f('truncated'), 'must be true or false');
  });
  if (run.seats.some((x) => x.cost_usd === null)) {
    check(run.total_cost_usd === null, 'total_cost_usd', 'must be null when any seat cost is unknown (never 0 for unknown)');
  }
  return run;
}

function sidecar(run) {
  return {
    v: 1,
    run_id: run.run_id,
    label: run.label,
    prompt: run.prompt,
    started_at: run.started_at,
    finished_at: run.finished_at,
    total_cost_usd: run.total_cost_usd,
    verdict: run.verdict,
    seats: run.seats.map((x) => ({
      model: x.model,
      label: x.label,
      pick: x.pick,
      gist: x.gist,
      answer: x.answer,
      status: x.status,
      error: x.error === null ? null : { code: x.error.code, message: x.error.message },
      cost_usd: x.cost_usd,
      prompt_tokens: x.prompt_tokens,
      completion_tokens: x.completion_tokens,
      truncated: x.truncated,
    })),
  };
}

// --- the note ---------------------------------------------------------------------------------

/** Make Markdown headings in quoted text plain text, so they cannot break the note's outline. Code fences stay as they are. */
function escapeHeadings(text) {
  let fence = null;
  let prev = '';
  return String(text).split('\n').map((line) => {
    const open = /^ {0,3}(`{3,}|~{3,})/.exec(line);
    let out = line;
    if (fence) {
      if (open && open[1][0] === fence[0] && open[1].length >= fence.length && !/\S/.test(line.slice(open[0].length))) fence = null;
    } else if (open) {
      fence = open[1];
    } else if (/^ {0,3}#{1,6}(\s|$)/.test(line)) {
      out = line.replace(/^( {0,3})#/, '$1\\#');
    } else if (/^ {0,3}(=+|-+)\s*$/.test(line) && prev.trim() !== '') {
      out = line.replace(/^( {0,3})/, '$1\\');
    }
    prev = line;
    return out;
  }).join('\n');
}

const money = (x) => (x === null || x === undefined ? 'unknown' : `$${x}`);
const n = (x) => (x === null || x === undefined ? '?' : String(x));

function renderNote(run) {
  const date = new Date(run.started_at);
  const two = (v) => String(v).padStart(2, '0');
  const local = `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} ${two(date.getHours())}:${two(date.getMinutes())}`;
  const picks = run.seats.map((x) => {
    if (x.status === 'error') return `- **${x.label}**: failed (\`${x.error.code}\`)`;
    const text = [x.pick && `${x.pick}.`, x.gist].filter(Boolean).join(' ');
    return `- **${x.label}**: ${text || '—'}`;
  });
  const answers = run.seats.map((x) => {
    if (x.status === 'error') {
      const cost = x.refused ? '$0 (refused before the call)' : money(x.cost_usd);
      return `### ${x.label} (\`${x.model}\`): failed\nError \`${x.error.code}\`: ${x.error.message} · ${cost}\n`;
    }
    const served = x.served_model ? `, served by \`${x.served_model}\`` : '';
    return `### ${x.label} (\`${x.model}\`${served})\n`
      + `${money(x.cost_usd)} · ${n(x.prompt_tokens)} in, ${n(x.completion_tokens)} out · ${n(x.latency_ms)} ms`
      + ` · cut at max_tokens: ${x.truncated ? 'yes' : 'no'}\n\n${escapeHeadings(x.answer)}\n`;
  });
  const syn = run.synthesis;
  const part = (t) => escapeHeadings(t || '—');
  return [
    '---',
    `run_id: ${run.run_id}`,
    `label: ${JSON.stringify(run.label)}`,
    `date: ${local}`,
    `seats: [${run.seats.map((x) => JSON.stringify(x.model)).join(', ')}]`,
    `total_cost_usd: ${run.total_cost_usd === null ? 'null' : run.total_cost_usd}`,
    '---',
    '',
    `# ${run.label}`,
    '',
    '## Question',
    '',
    escapeHeadings(run.prompt),
    '',
    `System role: ${JSON.stringify(run.system)}`,
    '',
    '## Synthesis',
    '',
    '### Verdict',
    '',
    part(run.verdict),
    '',
    '### Picks',
    '',
    ...picks,
    '',
    '### Where they agree',
    '',
    part(syn.agree),
    '',
    '### Where they differ, and why',
    '',
    part(syn.differ),
    '',
    '### The strongest argument',
    '',
    part(syn.strongest),
    '',
    "### Claude's view, not a seat's",
    '',
    part(syn.claude),
    '',
    '## Answers',
    '',
    answers.join('\n'),
    '## Cost',
    '',
    run.cost_line,
    `Real total from the ledger: ${money(run.total_cost_usd)}.`,
    '',
  ].join('\n');
}

// --- writing ----------------------------------------------------------------------------------

const tempName = (file) => path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`);

/** Write through a temp file and rename over the target. */
function writeReplace(file, text) {
  const tmp = tempName(file);
  try {
    fs.writeFileSync(tmp, text, 'utf8');
    fs.renameSync(tmp, file);
  } catch (e) {
    fs.rmSync(tmp, { force: true });
    throw e;
  }
}

/** Write through a temp file and a hard link: never replaces an existing file. */
function writeNew(file, text) {
  const tmp = tempName(file);
  try {
    fs.writeFileSync(tmp, text, 'utf8');
    try {
      fs.linkSync(tmp, file);
    } catch (e) {
      if (e.code === 'EEXIST') throw Object.assign(new Error(`run ${path.basename(file, '.json')} is already saved: ${file}`), { code: 'EEXIST' });
      if (fs.existsSync(file)) throw e;
      fs.renameSync(tmp, file); // no hard links on this file system
    }
  } finally {
    fs.rmSync(tmp, { force: true });
  }
}

function save(inp, { runsDir, ledger = ledgerPath() }) {
  validateInput(inp);
  const note = path.join(runsDir, `${inp.run_id}.md`);
  const json = path.join(runsDir, `${inp.run_id}.json`);
  if (fs.existsSync(json)) throw new Error(`run ${inp.run_id} is already saved: ${json}`);
  const run = build(inp, readLedger(ledger, inp.run_id));
  fs.mkdirSync(runsDir, { recursive: true });
  writeReplace(note, renderNote(run)); // a note with no sidecar can only be a half save of this same reserved id
  writeNew(json, JSON.stringify(sidecar(run), null, 2) + '\n');
  fs.rmSync(path.join(runsDir, `${inp.run_id}.reserved`), { force: true });
  return { note, json };
}

// --- CLI -------------------------------------------------------------------------------------

function main(argv) {
  const flags = {};
  const rest = [];
  for (let i = 0; i < argv.length; i += 1) {
    const m = /^--(runs-dir|ledger)$/.exec(argv[i]);
    if (m) {
      if (i + 1 >= argv.length || argv[i + 1].startsWith('--')) throw new Error(`--${m[1]} needs a value`);
      flags[m[1]] = argv[(i += 1)];
    } else {
      rest.push(argv[i]);
    }
  }
  if (rest.length !== 1) throw new Error('usage: node council-save.js <run file> [--runs-dir <dir>] [--ledger <ledger.db>]');
  let inp;
  try {
    inp = JSON.parse(fs.readFileSync(rest[0], 'utf8').replace(/^﻿/, ''));
  } catch (e) {
    throw new Error(`cannot read ${rest[0]}: ${e.code || e.message}`);
  }
  return save(inp, {
    runsDir: flags['runs-dir'] || path.join(os.homedir(), '.claude', 'council', 'runs'),
    ledger: flags.ledger || ledgerPath(),
  });
}

if (require.main === module) {
  try {
    process.stdout.write(JSON.stringify(main(process.argv.slice(2))) + '\n');
  } catch (e) {
    process.stderr.write(`council-save: ${e.message}\n`);
    process.exitCode = 1;
  }
}

module.exports = {
  ledgerPath, readLedger, validateInput, build, validateRun, sidecar, escapeHeadings, renderNote, save, main,
};
