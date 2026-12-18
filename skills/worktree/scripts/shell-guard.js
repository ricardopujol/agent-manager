#!/usr/bin/env node
'use strict';
/**
 * PreToolUse guard (Bash / PowerShell): makes the destructive classes impossible
 * in every permission mode and for every subagent. Under
 * --dangerously-skip-permissions allow rules and the auto-mode classifier are
 * inert; a hook is the one programmable block left on native Windows.
 * Plan: claude-custom PLAN_SAFETY_NET.md, "Lane 1 (agent-creator)".
 *
 * decide({ tool, command, cwd }, opts) -> { decision: 'allow'|'ask'|'deny', reason }
 *
 * The command is lexed the way the shell would read it (quotes, escapes, $(),
 * backticks, here-docs, redirections), split into segments on && || ; | & and
 * newlines, wrappers are stripped (env assignments, timeout, nice, nohup,
 * xargs, sudo, npx ...), shell escapes are unwrapped and re-checked (powershell
 * -c, cmd /c, bash -c, eval, iex, node -e, python -c, ssh host cmd), and each
 * segment's argv is matched against deny classes a-h and the ask list.
 *
 * Asks only where the risk is real (2026-10-28, Ricardo: "asked only on truly
 * dangerous or destructive things"): ssh, a shell fed from a pipe or a
 * command's output, a command name or file name that is a variable, kills by a
 * computed PID, git stash drop, worktree remove --force, docker rm, winget
 * install, raw network tools.
 * Fails CLOSED: unreadable input, text that can't be lexed at all, one longer
 * than 1,000,000 characters, or an internal error returns `ask`.
 * Subagents get no exemption (`agent_id` is ignored).
 *
 * Known limits (not a sandbox): scripts run by name (`bash x.sh`, `node x.js`,
 * `powershell -File x.ps1` aren't traced), dynamically built commands inside
 * `node -e` / `python -c` (only their string literals are re-checked, and for
 * denies only), `grep -r` over a folder holding a
 * .env, and anything a program does internally.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');

const MAX_DEPTH = 6;
const MAX_SCAN = 1000000;   // beyond this the text isn't even scanned: ask
const MAX_REPAIRS = 8;
const MAX_SCANS = 400;      // nested pieces (substitutions, payloads) read per command
const SUB = '\u0001';     // stands in for a $(...) / `...` substitution inside a word
const REDIR = '\u0002';   // marks an unquoted redirection operator inside a word
const ALLOWED_DELETE_NAMES = ['node_modules', 'dist', 'build', '.venv', '__pycache__'];
const PROTECTED_BRANCHES = /^(refs\/heads\/)?(main|master|develop)$/;

class Deny extends Error {}
class Untraceable extends Error { constructor(msg, pos = -1) { super(msg); this.pos = pos; } }

const lower = (s) => s.toLowerCase();
// GNU-style long options may be abbreviated to any unambiguous prefix (`--recur`, `--forc`).
// Any prefix counts, even an ambiguous one: it is treated as the dangerous option.
const abbr = (a, full) => { const n = a.split('=')[0]; return n.length >= 3 && n.startsWith('--') && full.startsWith(n); };
const deny = (cls, what, instead, rule) => {
  throw new Deny(`shell-guard, class ${cls}: ${what}. ${instead} (${rule})`);
};
const R_DESTRUCTIVE = 'global CLAUDE.md: confirm destructive or outward-facing actions with Ricardo';
const R_KILL = 'global CLAUDE.md: never kill processes by name';

// ---- lexing ------------------------------------------------------------------------------

// Parses the delimiter after '<<'; `i` is the index just past the operator.
function heredocStart(src, i) {
  const strip = src[i] === '-';
  if (strip) i++;
  while (src[i] === ' ' || src[i] === '\t') i++;
  let delim = '', quoted = false;
  while (i < src.length && !/[\s;|&<>()]/.test(src[i])) {
    if (src[i] === "'" || src[i] === '"') { quoted = true; i++; continue; }
    if (src[i] === '\\') { quoted = true; i++; if (i >= src.length) break; }
    delim += src[i++];
  }
  return { delim, quoted, strip, next: i };
}

// Reads a here-doc body starting at line start `i`; returns { body, next }.
function heredocBody(src, i, h) {
  let body = '';
  while (i < src.length) {
    let e = src.indexOf('\n', i);
    if (e < 0) e = src.length;
    const line = src.slice(i, e);
    i = Math.min(e + 1, src.length);
    if ((h.strip ? line.replace(/^\t+/, '') : line).replace(/\r$/, '') === h.delim) break;
    body += line + '\n';
  }
  return { body, next: i };
}

// Index of the ')' closing the '(' whose content starts at `start`.
function closeParen(src, start) {
  let depth = 1;
  const pending = [];
  for (let i = start; i < src.length; i++) {
    const c = src[i];
    if (c === '<' && src[i + 1] === '<' && src[i + 2] !== '<') {
      const h = heredocStart(src, i + 2);
      pending.push(h);
      i = h.next - 1;
      continue;
    }
    if (c === '\n' && pending.length) {
      for (const h of pending.splice(0)) i = heredocBody(src, i + 1, h).next - 1;
      continue;
    }
    if (c === '\\') i++;
    else if (c === "'") { const j = src.indexOf("'", i + 1); if (j < 0) break; i = j; }
    else if (c === '"') {
      for (i++; i < src.length && src[i] !== '"'; i++) if (src[i] === '\\' || src[i] === '`') i++;
    } else if (c === '(') depth++;
    else if (c === ')' && --depth === 0) return i;
  }
  throw new Untraceable('unbalanced parenthesis', start - 1);
}

// The commands a block of text would run through $(...) or `...` when it is expanded.
function findSubs(text, flavor) {
  const subs = [];
  for (let i = 0; i < text.length; i++) {
    if (text[i] === '\\' && flavor === 'bash') i++;
    else if (text[i] === '$' && text[i + 1] === '(') {
      const j = closeParen(text, i + 2);
      subs.push(text.slice(i + 2, j));
      i = j;
    } else if (text[i] === '`' && flavor === 'bash') {
      const j = text.indexOf('`', i + 1);
      if (j < 0) throw new Untraceable('unterminated backtick', -1);
      subs.push(text.slice(i + 1, j));
      i = j;
    }
  }
  return subs;
}

function ansiC(body) {
  return body.replace(/\\(x[0-9a-fA-F]{1,2}|u[0-9a-fA-F]{1,4}|[0-7]{1,3}|[abefnrtv\\'"?])/g, (m, e) => {
    if (e[0] === 'x' || e[0] === 'u') return String.fromCharCode(parseInt(e.slice(1), 16));
    if (/^[0-7]/.test(e)) return String.fromCharCode(parseInt(e, 8));
    return { a: '\x07', b: '\b', e: '\x1b', f: '\f', n: '\n', r: '\r', t: '\t', v: '\v' }[e] || e;
  });
}

/**
 * lex(src, flavor) -> { segs: [{ words, pre, post, depth }], subs: [string] }
 * flavor: 'bash' | 'ps' | 'cmd'. Throws Untraceable on unbalanced quoting.
 */
function lex(src, flavor) {
  if (flavor === 'ps') src = src.replace(/[‘’‚‛]/g, "'").replace(/[“”„]/g, '"');
  const segs = [], subs = [], heredocs = [];
  let cur = [], w = null, i = 0, prev = 'start', depth = 0, curHere = [];
  const parens = [];
  const n = src.length;
  const add = (s) => { w = (w === null ? '' : w) + s; };
  const endWord = () => { if (w !== null) { cur.push(w); w = null; } };
  // `piped`: the segment's stdin is a pipe, directly (`x | sh`) or through a group the pipe feeds
  // (`x | ( sh )`, `x | { sh; }`, Dexter #3).
  let pipeIn = false;
  const groups = [];
  const endSeg = (sep) => {
    endWord();
    if (cur.length) {
      segs.push({ words: cur, pre: prev, post: sep, depth, here: curHere, piped: pipeIn || groups.includes(true) });
      pipeIn = false;
    }
    if (sep === '|') pipeIn = true;
    else if (sep === '(' || sep === '{') { groups.push(pipeIn); pipeIn = false; }
    else if (sep === ')' || sep === '}') groups.pop();
    else if (sep !== '&') pipeIn = false;   // `x | & powershell`: the call operator keeps the pipe
    cur = [];
    curHere = [];
    prev = sep;
  };
  const sub = (from) => {   // content starts at `from`; returns the index of the closing paren
    const j = closeParen(src, from);
    subs.push(src.slice(from, j));
    add(SUB);
    return j;
  };

  while (i < n) {
    const at = i, c = src[i], nx = src[i + 1];
    if (c === ' ' || c === '\t' || c === '\r' || c === '\v' || c === '\f') { endWord(); i++; continue; }
    if (c === '\n') {
      endSeg('\n');
      i++;
      for (const h of heredocs.splice(0)) {
        const r = heredocBody(src, i, h);
        i = r.next;
        h.body = r.body;
        if (!h.quoted) subs.push(...findSubs(r.body, 'bash'));
      }
      continue;
    }
    if (c === '#' && w === null) { while (i < n && src[i] !== '\n') i++; continue; }

    if (c === "'" && flavor !== 'cmd') {
      if (flavor === 'ps') {
        let s = '';
        for (i++; ; i++) {
          if (i >= n) throw new Untraceable('unterminated quote', at);
          if (src[i] === "'") { if (src[i + 1] === "'") { s += "'"; i++; continue; } break; }
          s += src[i];
        }
        add(s);
        i++;
      } else {
        const j = src.indexOf("'", i + 1);
        if (j < 0) throw new Untraceable('unterminated quote', at);
        add(src.slice(i + 1, j));
        i = j + 1;
      }
      continue;
    }
    if (c === '$' && nx === "'" && flavor === 'bash') {
      let j = i + 2;
      while (j < n && src[j] !== "'") j += src[j] === '\\' ? 2 : 1;
      if (j >= n) throw new Untraceable('unterminated quote', at);
      add(ansiC(src.slice(i + 2, j)));
      i = j + 1;
      continue;
    }
    if (c === '"' || (c === '$' && nx === '"' && flavor === 'bash')) {
      i += c === '"' ? 1 : 2;
      let s = '';
      for (;; i++) {
        if (i >= n) throw new Untraceable('unterminated quote', at);
        const d = src[i];
        if (d === '"') {
          if (flavor === 'ps' && src[i + 1] === '"') { s += '"'; i++; continue; }
          break;
        }
        if (d === '\\' && flavor === 'bash') {
          const e = src[++i];
          if (e === undefined) throw new Untraceable('unterminated quote', at);
          if (e === '\n') continue;
          s += '$\\`"'.includes(e) ? e : '\\' + e;
        } else if (d === '`' && flavor === 'ps') {
          const e = src[++i];
          if (e === undefined) throw new Untraceable('unterminated quote', at);
          s += { n: '\n', t: '\t', r: '\r', 0: '\0' }[e] ?? e;
        } else if (d === '$' && src[i + 1] === '(' && flavor !== 'cmd') {
          add(s); s = '';
          i = sub(i + 2);
        } else if (d === '`' && flavor === 'bash') {
          const j = src.indexOf('`', i + 1);
          if (j < 0) throw new Untraceable('unterminated backtick', at);
          add(s); s = '';
          subs.push(src.slice(i + 1, j));
          add(SUB);
          i = j;
        } else s += d;
      }
      add(s);
      i++;
      continue;
    }
    if (flavor === 'bash' && c === '\\') {
      if (nx === undefined) { i++; continue; }
      if (nx === '\n') { i += 2; continue; }
      add(nx); i += 2;
      continue;
    }
    if (flavor === 'cmd' && c === '^') {
      if (nx === undefined) { i++; continue; }
      if (nx !== '\n') add(nx);
      i += 2;
      continue;
    }
    if (flavor === 'ps' && c === '`') {
      if (nx === undefined) { i++; continue; }
      if (nx === '\n') { i += 2; continue; }
      add(nx); i += 2;
      continue;
    }
    if (flavor === 'bash' && c === '`') {
      const j = src.indexOf('`', i + 1);
      if (j < 0) throw new Untraceable('unterminated backtick', at);
      subs.push(src.slice(i + 1, j));
      add(SUB);
      i = j + 1;
      continue;
    }
    if (c === '$' && nx === '(' && flavor !== 'cmd') { i = sub(i + 2) + 1; continue; }
    if (c === '$' && nx === '{' && flavor !== 'cmd') {
      const j = src.indexOf('}', i + 2);
      if (j < 0) throw new Untraceable('unterminated ${', at);
      add(src.slice(i, j + 1));
      i = j + 1;
      continue;
    }
    if ((c === '<' || c === '>') && nx === '(' && flavor === 'bash') { i = sub(i + 2) + 1; continue; }
    if (flavor === 'ps' && c === '@' && (nx === "'" || nx === '"')) {
      const eol = src.indexOf('\n', i);
      if (eol > 0 && /^\s*$/.test(src.slice(i + 2, eol))) {
        const close = src.indexOf(`\n${nx}@`, eol);
        if (close < 0) throw new Untraceable('unterminated here-string', at);
        if (nx === '"') subs.push(...findSubs(src.slice(eol + 1, close), 'ps'));
        add('<here-string>');
        i = close + 3;
        continue;
      }
    }
    if (c === '<') {
      if (flavor === 'bash' && src.startsWith('<<<', i)) { add(REDIR + '<<<'); i += 3; continue; }
      if (flavor === 'bash' && nx === '<') {
        const h = heredocStart(src, i + 2);
        heredocs.push(h);
        curHere.push(h);
        i = h.next;
        continue;
      }
      add(REDIR + '<'); i++;
      continue;
    }
    if (c === '>') {
      let op = '>';
      i++;
      if (src[i] === '>') { op += '>'; i++; }
      if (src[i] === '|' ) { op += '|'; i++; } else if (src[i] === '&') { op += '&'; i++; }
      add(REDIR + op);
      continue;
    }
    if (c === '&') {
      if (nx === '&') { endSeg('&&'); i += 2; continue; }
      if (nx === '>' && flavor === 'bash') { add('&'); i++; continue; }
      endSeg('&'); i++;
      continue;
    }
    if (c === '|') {
      endSeg(nx === '|' ? '||' : '|');
      i += nx === '|' || nx === '&' ? 2 : 1;
      continue;
    }
    if (c === ';') { endSeg(';'); i++; continue; }
    if (c === '(') { endSeg('('); depth++; parens.push(i); i++; continue; }
    if (c === ')') { endSeg(')'); depth = Math.max(0, depth - 1); parens.pop(); i++; continue; }
    if (c === '{') {
      if (flavor === 'ps') {
        if (w === '@') { add(c); i++; continue; }
        if (nx === '}') { add('{}'); i += 2; continue; }
        endSeg('{'); i++;
        continue;
      }
      if (w === null && (nx === ' ' || nx === '\t' || nx === '\n')) { endSeg('{'); i++; continue; }
      add(c); i++;
      continue;
    }
    if (c === '}') {
      if (flavor === 'ps' || w === null) { endSeg('}'); i++; continue; }
      add(c); i++;
      continue;
    }
    add(c);
    i++;
  }
  endSeg('end');
  if (depth > 0) throw new Untraceable('unbalanced parenthesis', parens[parens.length - 1]);
  return { segs, subs };
}

// ---- paths -------------------------------------------------------------------------------

function makeCtx(input, opts) {
  const real = opts.env || process.env;
  const env = new Map(Object.entries(real).map(([k, v]) => [lower(k), String(v)]));
  const home = env.get('userprofile') || env.get('home') || os.homedir();
  const norm = (p) => path.win32.resolve(p).replace(/\\+$/, '');
  const temps = [];
  if (env.get('localappdata')) temps.push(norm(path.win32.join(env.get('localappdata'), 'Temp')));
  for (const k of ['temp', 'tmp']) if (env.get(k)) temps.push(norm(env.get(k)));
  const exists = opts.exists || ((p) => { try { return fs.statSync(p).isDirectory() ? 'dir' : 'file'; } catch { return null; } });
  const projectDir = 'projectDir' in opts ? opts.projectDir : process.env.CLAUDE_PROJECT_DIR;
  const ctx = { env, home, temps, exists, own: null, cwds: [null], ask: null, depth: 0, assigned: new Set(), watchSecret: 0, scans: 0 };
  const here = (p) => (typeof p === 'string' && p ? resolvePath(p, ctx, null) : null);
  ctx.cwds = [here(input.cwd) || here(projectDir)];
  const start = here(projectDir) || here(input.cwd);
  if (start) {
    let d = start;
    while (!exists(path.win32.join(d, '.git'))) {
      const up = path.win32.dirname(d);
      if (lower(up) === lower(d)) { d = null; break; }
      d = up;
    }
    ctx.own = d;
  }
  return ctx;
}

// Absolute, normalised Windows path for a word, or null when it can't be known.
function resolvePath(raw, ctx, cwd) {
  if (typeof raw !== 'string' || raw === '' || raw.includes(SUB) || raw.includes(REDIR)) return null;
  let s = raw;
  let bad = false;
  s = s.replace(/\$\{env:([A-Za-z_]\w*)\}|\$env:([A-Za-z_]\w*)|\$\{([A-Za-z_]\w*)\}|\$([A-Za-z_]\w*)|%([A-Za-z_]\w*)%/gi,
    (m, a, b, c, d, e) => {
      const name = lower(a || b || c || d || e);
      if (ctx.assigned.has(name)) { bad = true; return ''; }   // the command line sets it itself
      let v = ctx.env.get(name);
      if (v === undefined && name === 'home') v = ctx.home;
      if (v === undefined && name === 'tmpdir') v = ctx.temps[0];
      if (v === undefined) bad = true;
      return v === undefined ? '' : v;
    });
  if (bad || /[$`]|%[^%\\/]*%/.test(s)) return null;
  if (/^~(?=[\\/]|$)/.test(s)) { if (ctx.assigned.has('home')) return null; s = ctx.home + s.slice(1); }
  else if (s[0] === '~') return null;
  let m;
  if ((m = /^\/([a-zA-Z])(?:[\\/]|$)(.*)$/.exec(s))) s = `${m[1]}:\\${m[2]}`;
  else if ((m = /^\/tmp(?:[\\/](.*))?$/i.exec(s))) { if (!ctx.temps[0]) return null; s = path.win32.join(ctx.temps[0], m[1] || ''); }
  else if (/^[\\/](?![\\/])/.test(s)) return null;
  if (/^[a-zA-Z]:(?![\\/])/.test(s)) return null;
  if (!/^([a-zA-Z]:[\\/]|\\\\|\/\/)/.test(s)) {
    if (!cwd) return null;
    s = path.win32.join(cwd, s);
  }
  return path.win32.resolve(s).replace(/(?<=[^:])\\+$/, '');
}

const inside = (child, parent) => {
  const c = lower(child), p = lower(parent).replace(/\\+$/, '');
  return c === p || c.startsWith(p + '\\');
};
const strictlyInside = (child, parent) => lower(child) !== lower(parent).replace(/\\+$/, '') && inside(child, parent);

function deleteProblem(abs, ctx) {
  const inTemp = ctx.temps.some((t) => strictlyInside(abs, t));
  const parts = lower(abs).split('\\');
  const claude = path.win32.join(ctx.home, '.claude');
  if (inside(abs, claude)) return 'it is under ~\\.claude';
  if (!inTemp) {
    if (parts.some((p) => /obsidian-vault/.test(p))) return 'it is inside the Obsidian vault';
    if (ctx.own && inside(ctx.own, abs)) return 'it is a worktree root (or holds one)';
    if (ctx.exists(path.win32.join(abs, '.git'))) return 'it is a worktree root';
    if (ctx.own && inside(abs, ctx.own)) {
      const rel = lower(path.win32.relative(ctx.own, abs)).split('\\');
      if (rel.some((p) => ALLOWED_DELETE_NAMES.includes(p))) return null;
    }
    if (parts.includes('documentation')) return 'it is a documentation folder';
    return 'it is outside the allowed roots';
  }
  return null;
}

const DELETE_ADVICE = 'Delete inside the session scratchpad or %LOCALAPPDATA%\\Temp, or node_modules, dist, build, .venv or __pycache__ in this worktree; for anything else ask Ricardo';

function verifyDeleteTargets(raws, ctx, verb) {
  if (!raws.length) deny('a', `${verb} with no target I can see (it may come from stdin or a pipe)`, DELETE_ADVICE, R_DESTRUCTIVE);
  for (const raw of raws) {
    for (const cwd of ctx.cwds) {
      const abs = resolvePath(raw, ctx, cwd);
      if (abs === null) deny('a', `${verb} target ${JSON.stringify(raw)} can't be resolved to a path, so it's treated as outside the allowed roots`, DELETE_ADVICE, R_DESTRUCTIVE);
      const why = deleteProblem(abs, ctx);
      if (why) deny('a', `recursive delete of ${JSON.stringify(raw)} (resolves to ${abs}): ${why}`, DELETE_ADVICE, R_DESTRUCTIVE);
    }
  }
}

// ---- argv helpers ------------------------------------------------------------------------

const cmdName = (tok) => lower(tok.split(/[\\/]/).pop()).replace(/\.(exe|cmd|bat|com|ps1|sh)$/, '');
const isFlag = (a) => /^-/.test(a) && a !== '-';
const psParam = (a) => { const m = /^-([a-z]+)(?::(.*))?$/i.exec(a); return m ? { name: lower(m[1]), value: m[2] } : null; };
const prefixOf = (name, full, min = 1) => name.length >= min && full.startsWith(name);
const PS_VALUE_PARAMS = ['include', 'exclude', 'filter', 'credential', 'stream', 'erroraction', 'errorvariable', 'warningaction',
  'warningvariable', 'informationaction', 'outvariable', 'outbuffer', 'pipelinevariable', 'ea', 'ev', 'wa', 'wv', 'infa', 'iv', 'ov', 'ob', 'pv'];

// Positional words of an rm/Remove-Item/del style command, with PowerShell -Path values included.
function pathArgs(args) {
  const out = [];
  let rest = false;
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (rest) { out.push(a); continue; }
    if (a === '--') { rest = true; continue; }
    const p = isFlag(a) ? psParam(a) : null;
    if (p && (prefixOf(p.name, 'path') || prefixOf(p.name, 'literalpath', 1) || p.name === 'pspath')) {
      if (p.value !== undefined) out.push(p.value); else if (i + 1 < args.length) out.push(args[++i]);
      continue;
    }
    if (p && p.value === undefined && PS_VALUE_PARAMS.some((v) => prefixOf(p.name, v, 2) || p.name === v)) { i++; continue; }
    if (isFlag(a)) continue;
    if (/^\/[a-z](:.*)?$/i.test(a) || /^(\/[a-z])+$/i.test(a)) continue;   // cmd switches: /s /q /f
    out.push(a);
  }
  return out.flatMap((t) => (t.includes(',') ? t.split(',').filter(Boolean) : [t]));   // PowerShell path lists
}

function isRecursive(name, args) {
  const cmdSwitch = ['del', 'erase', 'rd', 'rmdir', 'remove-item', 'ri'].includes(name);
  return args.some((a) => {
    if (abbr(a, '--recursive', 3)) return true;
    if (/^-[rRfivIdPx]*[rR][rRfivIdPx]*$/.test(a)) return true;
    if (/^-r(e(c(u(r(s(e)?)?)?)?)?)?(:.*)?$/i.test(a)) return true;
    return cmdSwitch && a[0] === '/' && a.slice(1).split('/').some((p) => lower(p) === 's');
  });
}

const DELETE_NAMES = new Set(['rm', 'remove-item', 'ri', 'del', 'erase', 'rd', 'rmdir', 'rimraf']);

// ---- secrets and hosts -------------------------------------------------------------------

const SECRET_SAMPLES = ['.env', '.env.local', 'id_rsa', 'id_ed25519', 'x.pem', 'x.key', 'credentials'];
// A shell glob as a regex: * ? and a closed [class] (`id_rs[a]` is id_rsa, Dexter #1). A `[` with no
// closing `]` is literal, as in the shell; an unclosed one from a code snippet used to throw and fail closed.
function globRegex(glob) {
  let re = '';
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === '*') re += '.*';
    else if (c === '?') re += '.';
    else if (c === '[') {
      let j = i + 1;
      if (glob[j] === '!' || glob[j] === '^') j++;
      if (glob[j] === ']') j++;   // a leading ] is a member
      j = glob.indexOf(']', j);
      if (j < 0) { re += '\\['; continue; }
      let body = glob.slice(i + 1, j);
      const neg = body[0] === '!' || body[0] === '^';
      if (neg) body = body.slice(1);
      const cls = `[${neg ? '^' : ''}${body.replace(/[\\\]^[]/g, '\\$&')}]`;
      try { new RegExp(cls); } catch { re += '\\['; continue; }   // `[z-a]`: an invalid range is read literally
      re += cls;
      i = j;
    } else re += c.replace(/[.+^${}()|\\\]]/g, '\\$&');
  }
  return new RegExp(`^${re}$`);
}
function isSecretPath(tok) {
  if (typeof tok !== 'string') return false;
  let t = tok.replace(/^['"]|['"]$/g, '');
  if (/^-/.test(t)) { const m = /^-+[\w-]*[=:](.+)$/.exec(t); if (!m) return false; t = m[1]; }
  t = t.replace(/\\/g, '/');
  const p = lower(t);
  const base = p.split('/').pop();
  if (/[*?[]/.test(base)) {
    const re = globRegex(base);
    // A bash glob skips dotfiles unless it starts with a `.`; a leading [class] is read the stricter way,
    // since PowerShell's wildcards match `[.]env` to .env.
    return SECRET_SAMPLES.some((s) => re.test(s) && !(s[0] === '.' && base[0] !== '.' && base[0] !== '['));
  }
  if (base === '.env' || (base.startsWith('.env.') && !/\.(example|sample|template|dist)$/.test(base))) return true;
  if (/\.(pem|key|p12|pfx|ppk)$/.test(base)) return true;
  if (/^\.?credentials(\.json)?$/.test(base)) return true;
  if (base === 'hosts.yml' && /github cli|\/gh\/|\.config\/gh/.test(p)) return true;
  if (/^id_(rsa|dsa|ecdsa|ed25519)/.test(base) && !base.endsWith('.pub')) return true;
  if (/(^|\/)\.ssh\//.test(p) && !base.endsWith('.pub')) return true;
  return ['.netrc', '_netrc', '.pgpass'].includes(base);
}
const SECRET_ADVICE = 'Secrets are Ricardo\'s: ask him, or read a .example/.pub file instead';
const R_SECRET = 'global CLAUDE.md: credentials are Ricardo\'s';
const secretCheck = (tok, how) => {
  if (isSecretPath(tok)) deny('f', `${how} ${JSON.stringify(tok)}, a secret or credential file`, SECRET_ADVICE, R_SECRET);
};
const READERS = new Set(['cat', 'type', 'get-content', 'gc', 'less', 'more', 'head', 'tail', 'bat', 'grep', 'egrep', 'fgrep', 'rg', 'ag',
  'findstr', 'select-string', 'sls', 'sed', 'awk', 'strings', 'xxd', 'od', 'hexdump', 'nl', 'tac', 'sort', 'cut', 'paste', 'diff',
  'cp', 'copy', 'copy-item', 'xcopy', 'certutil', 'base64', 'wc', 'file']);
const COPIERS = new Set(['cp', 'copy', 'copy-item', 'xcopy']);
// Search and script tools take a pattern (or script) first; only their file operands are reads.
const PATTERN_TOOLS = new Set(['grep', 'egrep', 'fgrep', 'rg', 'ag', 'findstr', 'select-string', 'sls', 'sed', 'awk']);
const SEARCH_VALUE_FLAGS = new Set(['-A', '-B', '-C', '-m', '-g', '-t', '-T', '--include', '--exclude', '--exclude-dir', '--max-count',
  '--context', '--after-context', '--before-context', '--glob', '--type', '-d', '-D', '--binary-files', '--label']);
function searchOperands(name, args) {
  const paths = [];
  let havePattern = false;
  let first = null;
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') { for (const r of args.slice(i + 1)) { if (!havePattern && first === null) first = r; else paths.push(r); } break; }
    const ps = (name === 'select-string' || name === 'sls') && isFlag(a) ? psParam(a) : null;
    if (ps) {
      // -p, -pa and -pat are ambiguous between Pattern, Path and PSPath: take the value as both, the stricter reading.
      const isPat = prefixOf(ps.name, 'pattern', 1);
      const isPath = prefixOf(ps.name, 'path', 1) || prefixOf(ps.name, 'literalpath', 1) || prefixOf(ps.name, 'pspath', 2) || ps.name === 'lp';
      if (isPat || isPath) {
        const v = ps.value !== undefined ? ps.value : i + 1 < args.length ? args[++i] : undefined;
        if (isPat) havePattern = true;
        if (isPath && v !== undefined) paths.push(v);
        continue;
      }
      if (ps.value === undefined && ['include', 'exclude', 'context', 'encoding', 'inputobject'].some((v) => prefixOf(ps.name, v, 2))) i++;
      continue;
    }
    if (ps === null && isFlag(a)) {
      // Long options, abbreviated the way GNU getopt allows: --reg, --regexp=PAT, --file FILE. An ambiguous prefix counts as both.
      const lm = /^--([A-Za-z][\w-]*)(=(.*))?$/s.exec(a);
      if (lm) {
        const nm = lower(lm[1]);
        const val = () => (lm[2] !== undefined ? lm[3] : i + 1 < args.length ? args[++i] : undefined);
        if (nm === 'files') { havePattern = true; continue; }                              // rg --files: no pattern at all
        if (prefixOf(nm, 'file', 1)) { havePattern = true; const v = val(); if (v !== undefined) paths.push(v); continue; }
        if (prefixOf(nm, 'regexp', 2) || prefixOf(nm, 'expression', 2)) { havePattern = true; val(); continue; }
        if (SEARCH_VALUE_FLAGS.has(`--${nm}`) && lm[2] === undefined) i++;
        continue;
      }
      // Short options, possibly clustered: -rie PAT, -ePAT, -rfFILE. The first e or f ends the booleans and takes a value.
      if (/^-[A-Za-z]/.test(a)) {
        let stop = false;
        for (let c = 1; c < a.length && !stop; c++) {
          const ch = a[c];
          if (!/[A-Za-z]/.test(ch)) break;
          if (ch === 'e' || ch === 'f') {
            const attached = a.slice(c + 1);
            const v = attached || (i + 1 < args.length ? args[++i] : undefined);
            havePattern = true;
            if (ch === 'f' && v !== undefined) paths.push(v);
            stop = true;
          } else if (SEARCH_VALUE_FLAGS.has(`-${ch}`)) {
            if (c === a.length - 1) i++;
            stop = true;
          }
        }
        continue;
      }
    }
    if (/^\/c:/i.test(a)) { havePattern = true; continue; }
    if (/^\/[gf]:/i.test(a)) { havePattern = true; paths.push(a.slice(3)); continue; }
    if (SEARCH_VALUE_FLAGS.has(a)) { i++; continue; }
    if (isFlag(a) || /^\/[a-z]$/i.test(a)) continue;
    if (!havePattern && first === null) first = a; else paths.push(a);
  }
  return paths.flatMap((t) => (t.includes(',') ? t.split(',').filter(Boolean) : [t]));
}

// Uploads are denied. A download (GET from any host) only reads, so it isn't asked about; running
// what came down is checked where it runs (`| bash`, `| iex`).
function webCheck(name, args) {
  const up = (what) => deny('g', `${what} sends data out of this machine (upload)`, 'Ask Ricardo, or write the data to a file in the worktree instead', R_DESTRUCTIVE);
  const methods = /^(post|put|patch|delete)$/i;
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') break;
    if (/^--(data(-[a-z]+)?|form(-string)?|upload-file|json|post-file|post-data|body-data|body-file)(=|$)/i.test(a)) up(`${name} ${a}`);
    if (/^-[a-zA-Z]{1,5}$/.test(a) && /[dFT]/.test(a)) up(`${name} ${a}`);
    if (/^-[dFT][^A-Za-z]/.test(a)) up(`${name} ${a}`);
    if (/^(-X|--request|--method)(=.*)?$/i.test(a) || /^-X./.test(a)) {
      const v = /^--/.test(a) ? (a.split('=')[1] ?? args[i + 1]) : (a.length > 2 ? a.slice(2) : args[i + 1]);
      if (v && methods.test(v.replace(/^['"=]|['"]$/g, ''))) up(`${name} ${a} ${v}`);
    }
    const p = isFlag(a) ? psParam(a) : null;
    if (p && p.name.length >= 2 && prefixOf(p.name, 'method', 2)) {
      const v = p.value ?? args[i + 1];
      if (v && methods.test(v)) up(`${name} -Method ${v}`);
    }
    if (p && (prefixOf(p.name, 'infile', 2) || p.name === 'body' || p.name === 'form')) {
      if (prefixOf(p.name, 'infile', 2)) secretCheck(p.value ?? args[i + 1], '-InFile reads');
      up(`${name} ${a}`);
    }
  }
}

// ---- verdicts ----------------------------------------------------------------------------

const askV = (why) => ({ decision: 'ask', reason: `shell-guard: ${why}. Confirm with Ricardo before running it (global CLAUDE.md: confirm destructive or outward-facing actions).` });
const askNow = (ctx, why) => { ctx.ask = ctx.ask || askV(why); };

// ---- command checkers --------------------------------------------------------------------

const SHELLS = new Set(['bash', 'sh', 'zsh', 'dash', 'ksh', 'ash', 'fish']);

function psPayload(args, ctx) {
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    const p = /^[-/]/.test(a) ? psParam('-' + a.slice(1)) : null;
    if (!p) return { payload: args.slice(i).join(' ') };       // first bare argument is the command
    const nm = p.name;
    if (nm === 'e' || nm === 'ec' || (prefixOf(nm, 'encodedcommand') && !nm.startsWith('ex')) || prefixOf(nm, 'encodedarguments', 3)) {
      deny('e/h', 'an encoded PowerShell command can\'t be inspected', 'Pass the command in plain text with -Command', R_DESTRUCTIVE);
    }
    if (prefixOf(nm, 'command') ) return { payload: (p.value !== undefined ? [p.value, ...args.slice(i + 1)] : args.slice(i + 1)).join(' ') };
    if (prefixOf(nm, 'file') ) return { file: true };
    if (/^(ex|exe|exec|execu|executi|executio|execution|executionp|executionpo|executionpol|executionpoli|executionpolic|executionpolicy|w|wi|win|wind|windo|window|windows|windowst|windowsty|windowstyl|windowstyle|wd|workingdirectory|i|in|inp|inpu|input|inputf|inputfo|inputfor|inputform|inputforma|inputformat|o|ou|out|outp|outpu|output|outputf|outputfo|outputfor|outputform|outputforma|outputformat|v|ve|ver|vers|versi|versio|version|configurationname|settingsfile)$/.test(nm) && p.value === undefined) i++;
  }
  return { payload: '' };
}

function cmdPayload(args) {
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a[0] !== '/' && a[0] !== '-') continue;
    const glued = /^[\/-]([ckr])([\s\S]*\s[\s\S]*)$/i.exec(a);   // one word holding the payload: "/c rd /s /q x"
    if (glued) return [glued[2].trim(), ...args.slice(i + 1)].filter(Boolean).join(' ');
    const pieces = a.slice(1).split('/');
    for (let k = 0; k < pieces.length; k++) {
      if (/^[ckr]/i.test(pieces[k]) && !/^[ckr]:/i.test(pieces[k])) {
        return [pieces[k].slice(1), ...args.slice(i + 1)].filter(Boolean).join(' ');
      }
    }
  }
  return null;
}

// Quoted string literals of a code snippet, found in one linear pass (a regex here backtracked
// exponentially). An unterminated quote makes the rest of the text one literal.
function stringLiterals(code) {
  const out = [];
  for (let i = 0; i < code.length; i++) {
    const q = code[i];
    if (q !== '"' && q !== "'" && q !== '`') continue;
    let j = i + 1;
    while (j < code.length && code[j] !== q) j += code[j] === '\\' ? 2 : 1;
    out.push(j < code.length ? code.slice(i, j + 1) : code.slice(i) + q);
    i = j;
  }
  return out;
}

function inlineCode(code, ctx) {
  if (/base64|frombase64|atob\s*\(/i.test(code)) deny('e/h', 'inline code with a base64 payload can\'t be inspected', 'Write the command in plain text', R_DESTRUCTIVE);
  if (/\b(rmSync|rmdirSync|rimraf|rmtree|removedirs)\b|\bfs\.(promises\.)?rm\b|\bfsp\.rm\b|\.rm\s*\(|shutil\.rmtree|Directory\.Delete/i.test(code)) {
    deny('a', 'inline code deletes recursively and its target can\'t be checked', DELETE_ADVICE, R_DESTRUCTIVE);
  }
  const lits = stringLiterals(code);
  for (const lit of lits) secretCheck(lit.slice(1, -1), 'inline code reads');
  if (!/child_process|\bexec|\bspawn|\bsystem\b|subprocess|popen|\bshell|`|\bqx\b/i.test(code)) return;
  for (const lit of lits) {
    const body = lit.slice(1, -1).replace(/\\(['"`\\])/g, '$1');
    if (body.length > 1 && /\s/.test(body)) scan(body, 'bash', ctx, { quiet: true, guess: true });
  }
}

function sshArgs(args, valueFlags) {
  const pos = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') { pos.push(...args.slice(i + 1)); break; }
    if (isFlag(a)) { if (valueFlags.has(a)) i++; continue; }
    pos.push(a);
  }
  return pos;
}
const isRemote = (a) => /^[a-z]+:\/\//i.test(a) || /^([^@\/\\:]+@)?[^\/\\:@]{2,}:/.test(a) || /^[^@\/\\:]+@[^\/\\:]+:/.test(a);
const SSH_VALUE_FLAGS = new Set(['-p', '-i', '-l', '-o', '-F', '-J', '-L', '-R', '-D', '-b', '-c', '-e', '-m', '-O', '-S', '-W', '-w', '-E', '-B', '-I', '-Q', '-P']);
const RSYNC_VALUE_FLAGS = new Set(['-e', '-f', '-M', '-B', '-T', '--exclude', '--include', '--exclude-from', '--include-from', '--files-from',
  '--rsh', '--port', '--rsync-path', '--filter', '--log-file', '--backup-dir', '--partial-dir']);

function gitCheck(args, ctx, info) {
  let cwds = ctx.cwds;
  let i = 0;
  const aliases = new Map();
  for (; i < args.length; i++) {
    const a = args[i];
    if (a === '-c' || a === '--config-env') {
      const m = /^alias\.([^=]+)=(.*)$/is.exec(args[i + 1] || '');
      if (m) aliases.set(m[1], m[2]);
      i++;
    } else if (a === '-C') {
      cwds = cwds.map((c) => resolvePath(args[i + 1] || '', ctx, c));
      i++;
    } else if (['--git-dir', '--work-tree', '--namespace', '--super-prefix', '--exec-path'].includes(a)) i++;
    else if (isFlag(a)) continue;
    else break;
  }
  let sub = args[i];
  let rest = args.slice(i + 1);
  if (sub === undefined) return;
  if (aliases.has(sub)) {
    const target = aliases.get(sub);
    if (target[0] === '!') { scan(`${target.slice(1)} ${rest.join(' ')}`, 'bash', ctx); return; }
    const words = target.split(/\s+/).filter(Boolean);
    sub = words[0];
    rest = [...words.slice(1), ...rest];
  }
  const pos = rest.filter((a) => !isFlag(a));
  const cluster = (ch) => rest.some((a) => /^-[a-zA-Z]{1,6}$/.test(a) && a.includes(ch));
  const FORCE = 'Force-pushes and history rewrites need Ricardo; push normally from a feat/ branch and merge through a PR';
  const R_GIT = 'global CLAUDE.md: never force-push a shared branch; merges go through PRs';
  if (/[$]|\u0001/.test(sub)) askNow(ctx, 'the git subcommand is built at run time, so it can\'t be traced');
  switch (sub) {
    case 'config':
      if (rest.some((a) => /^alias\./i.test(a))) askNow(ctx, 'a git alias is being defined, so later uses of it can\'t be traced');
      return;
    case 'push':
      if (rest.some((a) => /[$]|\u0001/.test(a))) askNow(ctx, 'git push has an argument built at run time (it could be --force)');
      if (rest.some((a) => abbr(a, '--force-with-lease', 3) || abbr(a, '--force-if-includes', 3)) || cluster('f')) deny('c', 'force push', FORCE, R_GIT);
      if (rest.some((a) => /^\+/.test(a) || /:\+/.test(a))) deny('c', 'push with a +refspec (a force push)', FORCE, R_GIT);
      if (rest.some((a) => abbr(a, '--mirror', 3) || abbr(a, '--prune', 3))) deny('c', 'push --mirror / --prune can delete remote branches', FORCE, R_GIT);
      if ((rest.some((a) => abbr(a, '--delete', 3)) || cluster('d')) && pos.some((a) => PROTECTED_BRANCHES.test(a))) deny('c', 'deleting a protected remote branch', FORCE, R_GIT);
      if (pos.some((a) => /^:/.test(a) && PROTECTED_BRANCHES.test(a.slice(1)))) deny('c', 'deleting a protected remote branch with a :refspec', FORCE, R_GIT);
      return;
    case 'branch':
      if ((cluster('D') || ((cluster('d') || rest.some((a) => abbr(a, '--delete', 3))) && (cluster('f') || rest.some((a) => abbr(a, '--force', 3))))) && pos.some((a) => PROTECTED_BRANCHES.test(a))) {
        deny('c', 'deleting a protected branch', FORCE, R_GIT);
      }
      if ((cluster('f') || rest.some((a) => abbr(a, '--force', 3))) && !cluster('d') && pos.some((a) => PROTECTED_BRANCHES.test(a))) deny('c', 'moving a protected branch with -f', FORCE, R_GIT);
      return;
    case 'reflog':
      if (pos[0] === 'expire' || pos[0] === 'delete') deny('c', `git reflog ${pos[0]} destroys the recovery history`, FORCE, R_GIT);
      return;
    case 'gc':
      if (rest.some((a) => abbr(a, '--prune', 3))) deny('c', 'git gc --prune destroys unreachable commits', FORCE, R_GIT);
      return;
    case 'prune': case 'filter-branch': case 'filter-repo':
      deny('c', `git ${sub} rewrites or destroys history`, FORCE, R_GIT);
      return;
    case 'update-ref':
      if (cluster('d')) deny('c', 'git update-ref -d deletes a ref', FORCE, R_GIT);
      return;
    case 'stash':
      if (pos[0] === 'drop' || pos[0] === 'clear') askNow(ctx, `git stash ${pos[0]} discards stashed work`);
      return;
    case 'worktree':
      // Without --force git refuses a worktree with uncommitted changes, so only the forced form loses work.
      if (pos[0] === 'remove' && (cluster('f') || rest.some((a) => abbr(a, '--force', 3)))) askNow(ctx, 'git worktree remove --force deletes a lane\'s folder with its uncommitted work');
      return;
    case 'clean': {
      // The last of -n / --dry-run / --no-dry-run wins, as in git; a `--no-dry-run` after `-n` makes it a real clean.
      let dry = false;
      for (let k = 0; k < rest.length && rest[k] !== '--'; k++) {
        const a = rest[k];
        if (a === '-e') k++;
        else if (abbr(a, '--no-dry-run')) dry = false;
        else if (abbr(a, '--dry-run') || /^-[a-zA-Z]{1,6}$/.test(a) && a.includes('n')) dry = true;
      }
      if (dry) return;
      if (!(cluster('f') || rest.some((a) => abbr(a, '--force', 3))) || !(cluster('d') || cluster('x') || cluster('X'))) return;
      const specs = [];
      let past = false;
      for (let k = 0; k < rest.length; k++) {
        const a = rest[k];
        if (a === '--') { past = true; continue; }
        if (!past && a === '-e') { k++; continue; }
        if (!past && isFlag(a)) continue;
        specs.push(a);
      }
      const saved = ctx.cwds;
      ctx.cwds = cwds;
      try { verifyDeleteTargets(specs.length ? specs : ['.'], ctx, 'git clean'); } finally { ctx.cwds = saved; }
      return;
    }
    default:
  }
}

// Global options of docker and podman, split by whether they take a value. A value-taking option shifts the
// positionals, so `docker -H x system prune` has to be read as `system prune`. Compose's own options only count after
// `compose` (`-f` is --force for `docker rm`). The tables are precomputed; an option that is in neither table is read
// both ways (see dockerCheck).
const DOCKER_VALUE = ['--host', '--context', '--config', '--log-level', '--tlscacert', '--tlscert', '--tlskey',
  '--root', '--runroot', '--url', '--connection', '--identity', '--storage-driver', '--storage-opt', '--cgroup-manager',
  '--events-backend', '--hooks-dir', '--imagestore', '--namespace', '--network-cmd-path', '--network-config-dir', '--tmpdir'];
const DOCKER_BOOL = ['--debug', '--tls', '--tlsverify', '--version', '--help', '--remote', '--syslog', '--transient-store'];
const COMPOSE_VALUE = ['--file', '--project-name', '--project-directory', '--env-file', '--profile', '--ansi', '--parallel', '--progress'];
const COMPOSE_BOOL = ['--compatibility', '--dry-run', '--verbose', '--no-ansi', '--skip-hostname-check', '--all-resources'];
const DOCKER_OPTS = { value: DOCKER_VALUE, bool: DOCKER_BOOL };
const COMPOSE_OPTS = { value: DOCKER_VALUE.concat(COMPOSE_VALUE), bool: DOCKER_BOOL.concat(COMPOSE_BOOL) };
const DOCKER_SHORT = { value: new Set(['H', 'c', 'l']), bool: new Set(['D', 'h']) };
const COMPOSE_SHORT = { value: new Set(['H', 'c', 'l', 'f', 'p']), bool: new Set(['D', 'h']) };
const DOCKER_SAFE = new Set(['ps', 'images', 'run', 'exec', 'build', 'logs', 'pull', 'push', 'start', 'stop', 'restart', 'inspect',
  'version', 'info', 'login', 'logout', 'up', 'top', 'stats', 'cp', 'create', 'events', 'port', 'diff', 'config', 'pause', 'unpause']);
const MAX_UNKNOWN_OPTS = 8;

// 'value' | 'bool' | null (unknown) for a long option, exact or an unambiguous prefix.
function longOptKind(a, opts) {
  const n = a.split('=')[0];
  if (opts.value.includes(n)) return 'value';
  if (opts.bool.includes(n)) return 'bool';
  const kinds = new Set();
  for (const f of opts.value) if (abbr(a, f)) kinds.add('value');
  for (const f of opts.bool) if (abbr(a, f)) kinds.add('bool');
  return kinds.size === 1 ? [...kinds][0] : null;
}

// Reads a short option or cluster: 'bool', 'value' (the next word is its value) or 'glued' (the value is in the
// word); null when any letter is unknown, so the whole word counts as a subcommand option (`rm -fv`, `down -vt0`).
function shortOptKind(a, short) {
  const letters = a.slice(1).split('=')[0];
  if (!letters) return null;
  for (let j = 0; j < letters.length; j++) {
    const c = letters[j];
    if (short.bool.has(c)) continue;
    if (!short.value.has(c)) return null;
    return j < letters.length - 1 || a.includes('=') ? 'glued' : 'value';
  }
  return 'bool';
}

// In-order subsequence match of `seq` in `words`; at most `slack` words may be skipped in total (one per unrecognised
// option that could have swallowed a value). Elements are a word, a list of words, or '*'.
function seqMatch(words, seq, slack) {
  const hit = (w, e) => e === '*' || (Array.isArray(e) ? e.includes(w) : w === e);
  const go = (wi, si, used) => {
    if (si === seq.length) return true;
    for (let k = wi; k < words.length; k++) {
      const skipped = used + (k - wi);
      if (skipped > slack) return false;
      if (hit(words[k], seq[si]) && go(k + 1, si + 1, skipped)) return true;
    }
    return false;
  };
  return go(0, 0, 0);
}

function dockerCheck(args, ctx, { name } = {}) {
  const composeBin = name === 'docker-compose' || name === 'podman-compose';
  let compose = composeBin;
  const words = [], plain = [];
  let unknown = 0, unknownBefore = false, dynamic = false, safeSeen = false;
  const dyn = (x) => /[$]|\u0001/.test(x);
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (!isFlag(a)) {
      if (dyn(a) && !safeSeen) dynamic = true;
      if (DOCKER_SAFE.has(a)) safeSeen = true;
      words.push(a);
      if (a === 'compose' && words.length - 1 <= unknown) compose = true;
      continue;
    }
    const kind = a.startsWith('--') ? longOptKind(a, compose ? COMPOSE_OPTS : DOCKER_OPTS) : shortOptKind(a, compose ? COMPOSE_SHORT : DOCKER_SHORT);
    if (kind === 'value') { if (!a.includes('=')) i++; continue; }
    if (kind) continue;
    plain.push(a);
    if (dyn(a) && !safeSeen) dynamic = true;
    if (!a.includes('=')) unknown++;
    if (!words.length) unknownBefore = true;
  }
  // An option that isn't in the tables may or may not take a value: allow for both readings by letting that many words
  // be skipped between the words of a denied sequence.
  if (unknown > MAX_UNKNOWN_OPTS) {
    unknown = MAX_UNKNOWN_OPTS;
    askNow(ctx, 'docker has many options that aren\'t recognised, so the subcommand can\'t be found (class e: put the options after the subcommand, or ask Ricardo)');
  }
  if (composeBin) words.unshift('compose');
  const cluster = (x, c) => /^-[a-zA-Z0-9]{1,6}(=|$)/.test(x) && x.split('=')[0].includes(c);
  const force = plain.some((x) => abbr(x, '--force', 3) || cluster(x, 'f'));
  const volumes = plain.some((x) => abbr(x, '--volumes') || cluster(x, 'v'));
  const ADV = 'Ask Ricardo before removing containers, volumes or images';
  if (seqMatch(words, ['system', 'prune'], unknown)) deny('e', 'docker system prune', ADV, R_DESTRUCTIVE);
  if (seqMatch(words, ['*', 'prune'], unknown)) deny('e', 'docker ... prune', ADV, R_DESTRUCTIVE);
  if (seqMatch(words, ['volume', ['rm', 'remove', 'prune']], unknown)) deny('e', 'docker volume rm / prune', ADV, R_DESTRUCTIVE);
  if (seqMatch(words, ['compose', 'down'], unknown) && volumes) deny('e', 'docker compose down -v deletes volumes', ADV, R_DESTRUCTIVE);
  if (seqMatch(words, ['rm'], unknown) || seqMatch(words, ['container', ['rm', 'remove']], unknown)) {
    if (force) deny('e', 'docker rm -f', ADV, R_DESTRUCTIVE);
    askNow(ctx, 'docker rm removes a container');
  }
  if (dynamic) askNow(ctx, 'docker has a word built at run time before the subcommand, so it can\'t be traced (class e: spell the subcommand out, or ask Ricardo)');
  if (unknownBefore) askNow(ctx, 'docker has an option before the subcommand that isn\'t recognised, so the subcommand can\'t be found (class e: add the option to the guard\'s tables, or ask Ricardo)');
}

const CLOUD_VERB = /^(delete|rm|rb|destroy|purge|terminate|remove|drop)([-:][\w:-]+)?$|[:-](delete|destroy|remove|purge|terminate)$|^(delete|remove|terminate|destroy|purge|drop)-/i;

function checkArgv(argv, ctx, seg, flavor) {
  let uncertain = false;
  if (ctx.watchSecret > 0) { ctx.watchSecret--; for (const w of argv) secretCheck(w, 'a .NET file read of'); }
  const { rest, inputs, herestring } = stripRedirects(argv);
  for (const p of inputs) secretCheck(p, 'redirects input from');
  for (const w of rest) {
    if (/frombase64string/i.test(w)) deny('e/h', 'a base64 payload can\'t be inspected', 'Write the command in plain text', R_DESTRUCTIVE);
    if (/(^|[\w\]\)])\.(kill|closemainwindow|terminate)$/i.test(w)) deny('b', `${w}() kills a process object, which is how Get-Process | ... kills by name`, 'Kill by PID: Stop-Process -Id <pid> for a process this session started', R_KILL);
    if (/\]::(readall\w+|openread|readlines)$/i.test(w)) ctx.watchSecret = 2;
    if (/\.upload(string|file|data|values)(async)?$/i.test(w)) deny('g', `${w} uploads data out of this machine`, 'Ask Ricardo, or write the data to a file in the worktree instead', R_DESTRUCTIVE);
    if (/directory\]::delete|deletedirectory/i.test(w)) deny('a', 'a .NET recursive directory delete can\'t be checked', DELETE_ADVICE, R_DESTRUCTIVE);
  }
  // Git Bash (MSYS) spells a Windows switch with a doubled slash (`taskkill //IM x`, `cmd //c`, `rd //s //q`) so the path
  // converter leaves it alone. It is the same switch.
  for (let k = 1; k < rest.length; k++) rest[k] = rest[k].replace(/^\/\/(?=[A-Za-z?][\w?]*(?:[:=].*)?$)/, '/');
  const u = unwrap(rest, ctx, flavor);
  uncertain = u.uncertain;
  const av = u.argv;
  if (!av.length) return;
  let head = av[0];
  // A program at a path built from variables (`& "$HOME\x\run.ps1"`): its file name is literal, so it is
  // read as that command and gets that command's checks. Only a variable file name can't be traced,
  // whatever the folder in front of it (`/bin/$X`, Dexter #4).
  const sep = flavor === 'cmd' ? /\\/ : /[\\/]/;   // in cmd a `/` starts a switch (`rd/s/q`)
  const leaf = head.split(sep).pop();
  const varLeaf = /[$`\u0001]/.test(leaf) || (flavor === 'cmd' && /%/.test(leaf));
  if (head.includes(SUB) || /^[$%`]/.test(head) || /^\$\{/.test(head) || (sep.test(head) && varLeaf)) {
    const sigil = /^[$%`]/.test(head);
    if (sigil && /^[$]/.test(head) && (av[1] === '=' || /^[+\-*\/]?=/.test(av[1] || ''))) return;
    if (sigil && flavor === 'ps' && seg.pre !== '&') return;     // an expression, not a command
    if (flavor === 'bash' && /^%/.test(head)) return;
    if (/^[A-Za-z_]\w*=/.test(head)) return;
    if (!sep.test(head) || !leaf || varLeaf) {
      askNow(ctx, `the command name ${JSON.stringify(head.replace(SUB, '$(...)'))} is built at run time, so it can\'t be traced`);
      return;
    }
    av[0] = head = leaf;
  }
  // cmd accepts `rd/s/q x`: the switches are glued to the command name.
  const glued = flavor === 'cmd' ? /^([A-Za-z][\w.-]*)(\/.+)$/.exec(av[0]) : null;
  if (glued) av.splice(0, 1, glued[1], ...glued[2].split(/(?=\/)/));
  const name = cmdName(av[0]);
  const args = av.slice(1);
  const handler = HANDLERS.get(name);
  if (herestring && SHELLS.has(name)) askNow(ctx, `${name} reads a script from a here-string`);
  // `bash <(curl x)`, `bash < <(curl x)`, `source <(curl x)`: the script is another command's output (Miguel #1).
  if ((SHELLS.has(name) || name === 'source' || name === '.') && [...args, ...inputs].some((a) => a.includes(SUB))) {
    askNow(ctx, `${name} runs a script that comes from another command's output, so what it runs can't be traced`);
  }

  // -InFile on anything is a read of that file
  for (let i = 0; i < args.length; i++) {
    const p = isFlag(args[i]) ? psParam(args[i]) : null;
    if (p && prefixOf(p.name, 'infile', 2)) secretCheck(p.value ?? args[i + 1], '-InFile reads');
  }
  if (READERS.has(name)) {
    // `cp .env.example .env` writes .env; only the sources of a copy are reads.
    const reads = COPIERS.has(name) ? pathArgs(args).slice(0, -1) : PATTERN_TOOLS.has(name) ? searchOperands(name, args) : args;
    for (const a of reads) secretCheck(a, `${name} reads`);
  }
  if (handler) handler(args, ctx, { name, seg, flavor, uncertain, head });
}

function stripRedirects(words) {
  const rest = [], inputs = [];
  let herestring = false;
  for (let i = 0; i < words.length; i++) {
    const w = words[i];
    const k = w.indexOf(REDIR);
    if (k < 0 || !/^(\d*|&)$/.test(w.slice(0, k))) { rest.push(w); continue; }
    const op = /^(<<<|<|>>?[|&]?)/.exec(w.slice(k + 1))[0];
    const val = w.slice(k + 1 + op.length);
    if (op === '<<<') { herestring = true; if (!val) i++; continue; }
    if (op === '<') { inputs.push(val || words[++i] || ''); continue; }
    if (!val && !op.endsWith('&')) i++;
    else if (!val && op.endsWith('&')) i++;
  }
  return { rest, inputs, herestring };
}

const KEYWORDS = new Set(['if', 'then', 'else', 'elif', 'do', 'while', 'until', 'time', '!', 'function', 'foreach', 'for', 'case', 'in', 'select']);

function unwrap(argv, ctx, flavor) {
  let a = argv.slice();
  let uncertain = false;
  for (let guard = 0; guard < 40 && a.length; guard++) {
    const h = a[0];
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(h)) { a.shift(); continue; }
    const nm = cmdName(h);
    if (KEYWORDS.has(nm) && !h.includes('/')) { if (!['time', '!'].includes(nm)) uncertain = true; a.shift(); continue; }
    switch (nm) {
      case 'env': { a.shift(); while (a.length && isFlag(a[0])) a.splice(0, ['-u', '-C', '-S', '--unset', '--chdir', '--split-string'].includes(a[0]) ? 2 : 1); continue; }
      case 'timeout': {
        a.shift();
        while (a.length && isFlag(a[0])) a.splice(0, ['-s', '-k', '--signal', '--kill-after'].includes(a[0]) ? 2 : 1);
        a.shift();
        continue;
      }
      case 'nice': { a.shift(); if (a[0] === '-n') a.splice(0, 2); else if (/^-\d+$|^--adjustment/.test(a[0] || '')) a.shift(); continue; }
      case 'ionice': { a.shift(); while (a.length && isFlag(a[0])) a.splice(0, ['-c', '-n', '-p'].includes(a[0]) ? 2 : 1); continue; }
      case 'stdbuf': { a.shift(); while (a.length && isFlag(a[0])) a.shift(); continue; }
      case 'sudo': case 'doas': {
        a.shift();
        while (a.length && isFlag(a[0])) a.splice(0, ['-u', '-g', '-h', '-p', '-C', '-D', '-R', '-T', '-U'].includes(a[0]) ? 2 : 1);
        continue;
      }
      case 'exec': { a.shift(); while (a.length && isFlag(a[0])) a.splice(0, a[0] === '-a' ? 2 : 1); continue; }
      case 'nohup': case 'builtin': case 'setsid': case 'busybox': case 'call': case 'npx': case 'pnpx': case 'bunx': case 'command': {
        a.shift();
        while (a.length && isFlag(a[0])) a.splice(0, ['-p', '--package', '-c'].includes(a[0]) && nm === 'npx' ? 2 : 1);
        continue;
      }
      case 'start': { if (flavor === 'ps') break; a.shift(); while (a.length && (/^\/[a-z]+$/i.test(a[0]) || a[0] === '')) a.shift(); continue; }
      case 'xargs': {
        a.shift();
        while (a.length && isFlag(a[0])) a.splice(0, ['-I', '-n', '-P', '-L', '-d', '-E', '-s', '-a', '-J'].includes(a[0]) ? 2 : 1);
        continue;
      }
      case 'wsl': {
        a.shift();
        while (a.length && (isFlag(a[0]) || a[0] === '--')) a.splice(0, ['-d', '--distribution', '-u', '--user', '--cd'].includes(a[0]) ? 2 : 1);
        continue;
      }
      case 'pnpm': case 'npm': case 'yarn': case 'bun':
        if (['dlx', 'exec', 'x'].includes(a[1])) { a.splice(0, 2); while (a.length && isFlag(a[0])) a.shift(); continue; }
        break;
      default:
    }
    break;
  }
  return { argv: a, uncertain };
}

// ---- handlers ----------------------------------------------------------------------------

const HANDLERS = new Map();
const on = (names, fn) => names.split(' ').forEach((n) => HANDLERS.set(n, fn));

on('rm remove-item ri del erase rd rmdir rimraf', (args, ctx, { name }) => {
  if (args.some((a) => /^@[\w{]/.test(a))) askNow(ctx, `${name} is given splatted arguments, so -Recurse can't be seen`);
  const targets = pathArgs(args);
  if (HKEY_RE.test(targets.join(' '))) deny('h', 'deleting registry keys', 'Ask Ricardo before touching the registry', R_DESTRUCTIVE);
  if (name !== 'rimraf' && !isRecursive(name, args)) return;
  verifyDeleteTargets(targets, ctx, name);
});

on('robocopy', (args, ctx) => {
  if (!args.some((a) => /^\/(mir|purge)$/i.test(a))) return;
  const pos = args.filter((a) => !/^\/[a-z]/i.test(a));
  verifyDeleteTargets(pos.length >= 2 ? [pos[1]] : [], ctx, 'robocopy /mir');
});

on('find', (args, ctx) => {
  const roots = [];
  let i = 0;
  while (i < args.length && /^-[HLPO]/.test(args[i])) i++;
  while (i < args.length && !/^[-!(]/.test(args[i])) roots.push(args[i++]);
  let destructive = args.includes('-delete');
  for (let k = i; k < args.length; k++) {
    if (!['-exec', '-execdir', '-ok', '-okdir'].includes(args[k])) continue;
    const cmd = [];
    for (k++; k < args.length && args[k] !== ';' && args[k] !== '+'; k++) cmd.push(args[k]);
    if (!cmd.length) continue;
    if (DELETE_NAMES.has(cmdName(cmd[0])) || ['shred', 'unlink'].includes(cmdName(cmd[0]))) destructive = true;
    else checkArgv(cmd, ctx, { pre: 'start' }, 'bash');
  }
  if (destructive) verifyDeleteTargets(roots.length ? roots : ['.'], ctx, 'find -delete / -exec rm');
});

on('cd chdir pushd set-location sl push-location popd pop-location', (args, ctx, { name, seg, uncertain }) => {
  let next;
  if (name === 'popd' || name === 'pop-location') next = [null];
  else {
    const pos = pathArgs(args).filter((a) => !/^\/d$/i.test(a));
    if (!pos.length) next = name === 'cd' ? [ctx.assigned.has('home') ? null : ctx.home] : ctx.cwds.slice();
    else if (pos[0] === '-') next = [null];
    else next = ctx.cwds.map((c) => resolvePath(pos[0], ctx, c));
  }
  const certain = !uncertain && seg.depth === 0 && ['start', ';', '&&', '\n'].includes(seg.pre) && [';', '&&', '\n', 'end'].includes(seg.post);
  ctx.cwds = certain ? next : [...new Set([...ctx.cwds, ...next])];
});

const KILL_ADVICE = 'Kill by PID instead (taskkill /PID <pid>, Stop-Process -Id <pid>) and only a process this session started';
// Only a literal number or the shell's own $pid/$PID is trusted to be a PID this session knows.
// The shell's own PID is $pid in PowerShell and $$ in bash, where $pid is an ordinary variable.
const trustedPid = (v, flavor) => /^%?\d+$/.test(v) || (flavor === 'ps' ? /^\$pid$/i.test(v) : v === '$$');
const isExpr = (v) => /[$%\u0001]/.test(v);
on('taskkill', (args, ctx, { flavor }) => {
  if (args.some((a) => /^[-/](im|fi)$/i.test(a) || /^[-/](im|fi)[:=]/i.test(a))) deny('b', 'taskkill by image name or filter', KILL_ADVICE, R_KILL);
  args.forEach((a, i) => {
    if (!/^[-/]pid(:|=|$)/i.test(a)) return;
    const v = a.length > 4 ? a.slice(5) : args[i + 1];
    if (v !== undefined && !trustedPid(v, flavor) && isExpr(v)) askNow(ctx, `taskkill /PID ${v}: the PID comes from an expression, so it may belong to a process this session didn't start`);
  });
});
on('pkill killall killall5 skill', (args, ctx, { name }) => deny('b', `${name} kills by name`, KILL_ADVICE, R_KILL));
on('wmic', (args) => {
  if (lower(args[0] || '') === 'process' && args.some((a) => /^(delete|call)$/i.test(a) || /terminate/i.test(a))) deny('b', 'wmic process delete/terminate kills by name', KILL_ADVICE, R_KILL);
});
on('stop-process spps', (args, ctx, { flavor }) => {
  for (let i = 0; i < args.length; i++) {
    const p = isFlag(args[i]) ? psParam(args[i]) : null;
    if (p && p.name.length >= 1 && prefixOf(p.name, 'name') ) deny('b', 'Stop-Process -Name', KILL_ADVICE, R_KILL);
  }
  const idx = args.findIndex((a) => { const p = isFlag(a) ? psParam(a) : null; return p && (p.name === 'id' || p.name === 'pid'); });
  const val = idx < 0 ? undefined : (psParam(args[idx]).value ?? args[idx + 1]);
  const bare = args.find((a) => /^\d+$/.test(a));
  if (!bare && !(val !== undefined && (/^\d+$/.test(val) || isExpr(val)))) {
    deny('b', 'Stop-Process without a literal PID (by name, by object or from a pipeline)', KILL_ADVICE, R_KILL);
  }
  if (!bare && val !== undefined && !trustedPid(val, flavor)) askNow(ctx, `Stop-Process -Id ${val}: the PID comes from an expression, so it may belong to a process this session didn't start`);
});
on('kill', (args, ctx, { flavor }) => {
  // (in PowerShell `kill` is Stop-Process)
  if (flavor === 'ps') return HANDLERS.get('stop-process')(args, ctx, { flavor });
  const pids = args.filter((a) => !isFlag(a));
  if (args.some((a) => /^-[lL]$/.test(a))) return;
  if (!pids.length || pids.some((a) => a.includes(SUB) || (!isExpr(a) && !/^%?\d+$/.test(a)))) deny('b', 'kill with a PID that comes from a name lookup or stdin', KILL_ADVICE, R_KILL);
  const odd = pids.find((a) => !trustedPid(a, flavor));
  if (odd) askNow(ctx, `kill ${odd}: the PID comes from an expression, so it may belong to a process this session didn't start`);
});

on('git', gitCheck);

const GH_VALUE = new Set(['-R', '--repo', '--hostname']);
on('gh', (args) => {
  const pos = [];
  for (let i = 0; i < args.length; i++) {
    if (GH_VALUE.has(args[i])) { i++; continue; }
    if (!isFlag(args[i])) pos.push(args[i]);
  }
  const [a, b] = pos;
  const ADV = 'Ask Ricardo; repo settings, secrets and releases are his';
  if (a === 'repo' && ['delete', 'archive'].includes(b)) deny('d', `gh repo ${b}`, ADV, R_DESTRUCTIVE);
  if (a === 'repo' && b === 'edit' && args.some((x) => /^--visibility(=|$)/.test(x))) deny('d', 'gh repo edit --visibility', ADV, R_DESTRUCTIVE);
  if (a === 'secret' && ['set', 'delete', 'remove'].includes(b)) deny('d', `gh secret ${b}`, ADV, R_SECRET);
  if (a === 'release' && b === 'delete') deny('d', 'gh release delete', ADV, R_DESTRUCTIVE);
  if (a === 'api') {
    for (let i = 0; i < args.length; i++) {
      const x = args[i];
      const v = /^(-X|--method)$/i.test(x) ? args[i + 1] : /^--method=/i.test(x) ? x.slice(9) : /^-X./.test(x) ? x.slice(2) : null;
      if (v && /^delete$/i.test(v)) deny('d', 'gh api -X DELETE', ADV, R_DESTRUCTIVE);
    }
  }
});

on('docker podman docker-compose podman-compose', dockerCheck);
on('kubectl', (args) => { if (args.some((a) => a === 'delete')) deny('e', 'kubectl delete', 'Ask Ricardo before deleting cluster resources', R_DESTRUCTIVE); });
on('terraform tofu', (args) => {
  const pos = args.filter((a) => !isFlag(a));
  if (pos[0] === 'destroy' || args.includes('-destroy')) deny('e', 'terraform destroy', 'Ask Ricardo before destroying infrastructure', R_DESTRUCTIVE);
  if (args.some((a) => /^-auto-approve(=true)?$/.test(a))) deny('e', 'terraform -auto-approve', 'Run plan, and ask Ricardo to approve the apply', R_DESTRUCTIVE);
});
on('az aws gcloud gsutil azd doctl flyctl fly heroku firebase netlify railway', (args, ctx, { name }) => {
  if (args.some((a) => !isFlag(a) && CLOUD_VERB.test(a)) || args.includes('--delete')) deny('e', `${name} delete/remove verb`, 'Ask Ricardo before deleting cloud resources', R_DESTRUCTIVE);
});
// supabase options that take a value: their value is not a subcommand (`db diff -f reset` is a file). Any other option
// is read as a boolean, which keeps its next word in the list, so a denied sequence can't be shifted out of sight.
const SUPABASE_VALUE = new Set(['--workdir', '--network-id', '--dns-resolver', '--output', '-o', '--file', '-f', '--schema', '-s', '--db-url', '--project-ref', '--password', '-p']);
on('supabase', (args) => {
  const pos = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (isFlag(a)) { if (SUPABASE_VALUE.has(a)) i++; continue; }
    pos.push(a);
  }
  const db = pos.indexOf('db');
  if ((db >= 0 && pos.indexOf('reset', db + 1) >= 0) || pos.includes('delete')) deny('e', 'supabase db reset / delete', 'Ask Ricardo before resetting a database', R_DESTRUCTIVE);
});
on('vercel', (args) => { if (args.some((a) => a === 'rm' || a === 'remove')) deny('e', 'vercel rm', 'Ask Ricardo before removing deployments', R_DESTRUCTIVE); });
on('wrangler', (args) => { if (args.some((a) => a === 'delete')) deny('e', 'wrangler delete', 'Ask Ricardo before deleting Workers resources', R_DESTRUCTIVE); });

on('curl wget invoke-restmethod irm invoke-webrequest iwr', (args, ctx, { name }) => webCheck(name, args));
on('scp rsync sftp', (args, ctx, { name }) => {
  if (name === 'sftp') deny('g', 'sftp opens an upload channel to a remote host', 'Ask Ricardo', R_DESTRUCTIVE);
  const pos = sshArgs(args, name === 'scp' ? SSH_VALUE_FLAGS : RSYNC_VALUE_FLAGS);
  if (pos.length < 2) return;
  const dest = pos[pos.length - 1];
  if (isRemote(dest) || /::/.test(dest)) deny('g', `${name} to a remote target (${dest})`, 'Ask Ricardo before copying data to another machine', R_DESTRUCTIVE);
  if (pos.slice(0, -1).some((x) => isRemote(x) || /::/.test(x))) askNow(ctx, `${name} from a remote host`);
});
on('ssh', (args, ctx) => {
  const pos = sshArgs(args, SSH_VALUE_FLAGS);
  const remote = pos.slice(1).join(' ');
  if (remote) scan(remote, 'bash', ctx, { quiet: true });
  askNow(ctx, `ssh to ${pos[0] || 'a host'} runs commands on another machine`);
});

const HKEY_RE = /(^|[\s'"])(hklm|hkcu|hkcr|hku|hkcc)(:|\\)|registry::|hkey_/i;
on('schtasks', (args) => { if (args.some((a) => /^[-/](create|delete|change)$/i.test(a))) deny('h', 'schtasks create/delete/change', 'Ask Ricardo; scheduled tasks persist across reboots', R_DESTRUCTIVE); });
on('reg', (args) => { if (/^(add|delete|import|load|unload|copy|restore)$/i.test(args[0] || '')) deny('h', `reg ${args[0]}`, 'Ask Ricardo before editing the registry', R_DESTRUCTIVE); });
on('netsh set-mppreference add-mppreference remove-mppreference set-executionpolicy bcdedit diskpart format-volume shutdown restart-computer stop-computer setx register-scheduledtask unregister-scheduledtask',
  (args, ctx, { name }) => deny('h', `${name} changes the system`, 'Ask Ricardo; this changes persistence, security or the machine itself', R_DESTRUCTIVE));
on('format', (args, ctx) => { if (args.some((a) => /^[a-z]:$/i.test(a))) deny('h', 'format of a drive', 'Ask Ricardo', R_DESTRUCTIVE); });
on('set-itemproperty new-itemproperty remove-itemproperty clear-itemproperty rename-itemproperty copy-itemproperty move-itemproperty sp new-item ni', (args, ctx, { name }) => {
  if (HKEY_RE.test(args.join(' '))) deny('h', `${name} on the registry`, 'Ask Ricardo before editing the registry', R_DESTRUCTIVE);
});
on('winget', (args, ctx) => {
  if (args[0] === 'uninstall') deny('h', 'winget uninstall', 'Ask Ricardo before removing software', R_DESTRUCTIVE);
  if (args[0] === 'install') askNow(ctx, 'winget install adds software to the machine');
});
on('join-path', (args) => { for (const a of args) secretCheck(a, 'Join-Path builds the path of'); });
on('invoke-cimmethod invoke-wmimethod', (args) => {
  if (args.some((a) => /^terminate$/i.test(a))) deny('b', 'a CIM/WMI Terminate call kills a process found by name', KILL_ADVICE, R_KILL);
});
on('sc', (args) => { if (/^(create|delete|config|failure)$/i.test(args[0] || '')) deny('h', `sc ${args[0]}`, 'Ask Ricardo; services persist across reboots', R_DESTRUCTIVE); });
on('new-service set-service clear-disk remove-partition initialize-disk remove-volume',
  (args, ctx, { name }) => deny('h', `${name} changes services or disks`, 'Ask Ricardo; this changes persistence or the machine itself', R_DESTRUCTIVE));
on('nc ncat netcat socat telnet', (args, ctx, { name }) => askNow(ctx, `${name} opens a raw network connection`));
on('base64', (args) => {
  if (args.some((a) => /^(-d|-D|--decode)$/.test(a))) deny('e/h', 'base64 -d decodes a payload that can\'t be inspected', 'Write the command in plain text', R_DESTRUCTIVE);
});
on('certutil', (args) => { if (args.some((a) => /^[-/]decode/i.test(a))) deny('e/h', 'certutil -decode hides a payload', 'Write the command in plain text', R_DESTRUCTIVE); });

const hereBodies = (info) => ((info.seg && info.seg.here) || []).map((h) => h.body || '');
// A shell started on a script file runs it by name, like `node x.js`: not traced, not asked. A shell
// reading its commands from a pipe (`curl … | sh`) runs whatever came down it, so that asks.
const PIPED_SHELL = 'a shell reads its commands from a pipe, so what it runs can\'t be traced';
// The script operand names stdin in these spellings (`curl x | bash -`, `| bash /dev/stdin`, Dexter #2).
const STDIN_SCRIPT = /^(-|\/dev\/stdin|\/dev\/fd\/0|\/proc\/self\/fd\/0)$/;
on('bash sh zsh dash ksh ash fish', (args, ctx, info) => {
  let script = null;
  let fromStdin = false;   // -s: the script is stdin and every operand is an argument to it
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '--') { script = args[i + 1] ?? null; break; }
    if (['-o', '-O', '+o', '--rcfile', '--init-file'].includes(a)) { i++; continue; }
    if (/^-[a-zA-Z]+$/.test(a) && a.includes('c')) {
      if (i + 1 >= args.length) break;
      scan(args.slice(i + 1).join(' '), 'bash', ctx);
      return;
    }
    if (/^-[a-zA-Z]+$/.test(a) && a.includes('s')) fromStdin = true;
    if (isFlag(a)) continue;
    script = a;
    break;
  }
  const bodies = hereBodies(info);
  if (bodies.length) { for (const b of bodies) scan(b, 'bash', ctx); return; }
  if ((fromStdin || script === null || STDIN_SCRIPT.test(script)) && info.seg.piped) askNow(ctx, PIPED_SHELL);
});
on('powershell pwsh powershell_ise', (args, ctx, info) => {
  const r = psPayload(args, ctx);
  const bodies = hereBodies(info);
  if (!r.file && (r.payload === '-' || !r.payload) && bodies.length) { for (const b of bodies) scan(b, 'ps', ctx); return; }
  if (r.file) return;
  if ((r.payload === '-' || !r.payload) && info.seg.piped) return askNow(ctx, PIPED_SHELL);
  if (r.payload && r.payload !== '-') scan(r.payload, 'ps', ctx);
});
on('cmd', (args, ctx) => {
  const payload = cmdPayload(args);
  if (payload) scan(payload, 'cmd', ctx);
});
on('eval', (args, ctx, { flavor }) => { if (args.length) scan(args.join(' '), flavor, ctx, { merge: true }); });
on('invoke-expression iex', (args, ctx) => {
  if (args.length) scan(args.join(' '), 'ps', ctx, { merge: true });
  else askNow(ctx, 'Invoke-Expression runs text from a pipeline or a sub-expression, so what it runs can\'t be traced');
});
on('start-process saps start', (args, ctx) => {
  const keep = [];
  for (let i = 0; i < args.length; i++) {
    const p = isFlag(args[i]) ? psParam(args[i]) : null;
    if (p) {
      if (['wait', 'nonewwindow', 'passthru', 'usenewenvironment', 'loadenvironment'].includes(p.name)) continue;
      if (p.value === undefined && !prefixOf(p.name, 'argumentlist', 1) && !prefixOf(p.name, 'filepath', 2)) i++;
      continue;
    }
    keep.push(...args[i].split(',').filter(Boolean));
  }
  if (keep.length) scan(keep.join(' '), 'ps', ctx, { quiet: true });
});

on('node nodejs bun', (args, ctx, info) => {
  if (hereBodies(info).length) { inlineCode(hereBodies(info).join('\n'), ctx); return; }
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (/^(-e|--eval|-p|--print|-pe|-ep)$/.test(a)) { inlineCode(args.slice(i + 1).join(' '), ctx); return; }
    if (/^--eval=/.test(a)) { inlineCode(a.slice(7), ctx); return; }
    if (['-r', '--require', '--import', '--loader', '--input-type', '--env-file'].includes(a)) { i++; continue; }
    if (!isFlag(a)) return;
  }
});
on('python python3 py pythonw perl ruby php', (args, ctx, info) => {
  const { name } = info;
  if (hereBodies(info).length) { inlineCode(hereBodies(info).join('\n'), ctx); return; }
  const flagRe = name.startsWith('p') && name !== 'perl' && name !== 'php' ? /^-[A-Za-z]*c$/ : name === 'php' ? /^-r$/ : /^-[A-Za-z]*e$/;
  for (let i = 0; i < args.length; i++) {
    if (flagRe.test(args[i])) { inlineCode(args.slice(i + 1).join(' '), ctx); return; }
    if (!isFlag(args[i]) && !/^-\d/.test(args[i])) return;
  }
});
on('deno', (args, ctx) => { if (args[0] === 'eval') inlineCode(args.slice(1).join(' '), ctx); });

// ---- scanning ----------------------------------------------------------------------------

// Variables the command line sets itself (`TEMP=/c/Users; rm -rf $TEMP/x`) can't be looked up
// in the real environment, so a path that uses one is unresolvable.
function noteAssignments(src, ctx) {
  const add = (m) => ctx.assigned.add(lower(m[1]));
  for (const m of src.matchAll(/(?:^|[\s;&|({])(?:export\s+|declare\s+(?:-\w+\s+)?|local\s+|typeset\s+|readonly\s+|set\s+|setx\s+)?([A-Za-z_]\w*)=/g)) add(m);
  for (const m of src.matchAll(/\$(?:env:)?\{?([A-Za-z_]\w*)\}?\s*[-+*\/]?=(?!=)/gi)) add(m);
  for (const m of src.matchAll(/(?:set-item|\bsi|new-item|\bni|set-content)\s+(?:-path\s+)?['"]?env:([A-Za-z_]\w*)/gi)) add(m);
  for (const m of src.matchAll(/SetEnvironmentVariable\(\s*['"]([A-Za-z_]\w*)/gi)) add(m);
}


// Lexes `src`. An unbalanced quote, paren or backtick doesn't stop the scan: the stray character is
// blanked and the text lexed again, so a deny earlier in the same command is still found.
// Returns { lexed, repaired }, or null when the text can't be lexed at all.
function lexRepairing(src, flavor) {
  let text = src, repairs = 0;
  for (;;) {
    try { return { lexed: lex(text, flavor), repaired: text !== src }; } catch (e) {
      if (!(e instanceof Untraceable)) throw e;
      const pos = e.pos;
      if (pos >= 0 && repairs++ < MAX_REPAIRS) { text = text.slice(0, pos) + ' ' + text.slice(pos + 1); continue; }
      // Too many strays: blank every quote-like character from here on and try once more.
      const from = Math.max(pos, 0);
      text = text.slice(0, from) + text.slice(from).replace(/['"`(){}$@]/g, ' ');
      try { return { lexed: lex(text, flavor), repaired: true }; } catch (e2) {
        if (e2 instanceof Untraceable) return null;
        throw e2;
      }
    }
  }
}

function scan(src, flavor, ctx, o = {}) {
  if (ctx.depth >= MAX_DEPTH) return askNow(ctx, 'commands are nested too deeply to trace');
  if (++ctx.scans > MAX_SCANS) return askNow(ctx, 'the command nests too many pieces (substitutions, payloads) to read them all');
  ctx.depth++;
  noteAssignments(src, ctx);
  // `guess`: a string literal in inline code, only guessed to be a command. It can deny, never ask:
  // its odd shapes (`. ${x}`, a docstring line) were prompts with nothing behind them.
  const askBefore = ctx.ask;
  const outer = ctx.cwds;
  ctx.cwds = outer.slice();
  try {
    const r = lexRepairing(src, flavor);
    // A repaired text (a stray quote blanked) is still scanned in full for denies, so it doesn't ask:
    // the misreads were inline code (`node -e`, `python -`) whose real quoting the lexer got wrong.
    if (!r) { askNow(ctx, 'the command can\'t be traced (unbalanced quoting)'); return; }
    for (const seg of r.lexed.segs) checkArgv(seg.words, ctx, seg, flavor);
    for (const sub of r.lexed.subs) scan(sub, flavor, ctx);
  } finally {
    ctx.depth--;
    if (o.guess) ctx.ask = askBefore;
    ctx.cwds = o.merge ? [...new Set([...outer, ...ctx.cwds])] : outer;
  }
}

function decide(input, opts = {}) {
  try {
    if (!input || typeof input !== 'object') return askV('no tool input to inspect');
    const { tool, command } = input;
    if (typeof command !== 'string') return askV('the command is missing or isn\'t text');
    if (command.length > MAX_SCAN) return askV(`the command is ${command.length} characters, too long to read`);
    const ctx = makeCtx(input, opts);
    // Up to MAX_SCAN the whole text is scanned for deny classes, so a long clean command is allowed.
    scan(command, tool === 'PowerShell' ? 'ps' : 'bash', ctx);
    return ctx.ask || { decision: 'allow', reason: '' };
  } catch (e) {
    if (e instanceof Deny) return { decision: 'deny', reason: e.message };
    return askV(`internal error while reading the command (${e && e.message})`);
  }
}

// ---- hook wrapper ------------------------------------------------------------------------

// handle(raw, { before }) -> the verdict to print, or null to print nothing (allow).
// `before` is a test seam: called first, so a test can prove an internal error is an ask.
function handle(raw, opts = {}) {
  try {
    if (opts.before) opts.before();
    let input;
    try { input = JSON.parse(raw); } catch { input = null; }
    const ti = input && typeof input === 'object' ? input.tool_input : null;
    const r = input && typeof input === 'object' && ti && typeof ti === 'object'
      ? decide({ tool: input.tool_name, command: ti.command, cwd: input.cwd })
      : askV('the hook input was unreadable');
    return r.decision === 'allow' ? null : r;
  } catch (err) {
    process.stderr.write(`[shell-guard] asking after an error: ${err && err.message}\n`);
    return askV(`internal error (${err && err.message})`);
  }
}

function main(opts = {}) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (d) => { raw += d; });
  process.stdin.on('end', () => {
    const r = handle(raw, opts);
    if (r) {
      process.stdout.write(JSON.stringify({
        hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: r.decision, permissionDecisionReason: r.reason },
      }));
    }
    process.exitCode = 0;
  });
}

if (require.main === module) main();
module.exports = { decide, handle, lex };
