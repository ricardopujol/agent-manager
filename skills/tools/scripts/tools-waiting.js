#!/usr/bin/env node
'use strict';
/**
 * SessionStart hook: lists the tools-catalog rows allocated to the project the
 * session opened in, so every session there knows what's waiting.
 * Design: designs/resource-allocation.md ("The session-start note").
 *
 * stdin: the SessionStart JSON (`cwd`). stdout: one
 * {"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"..."}}
 * or nothing. Fails quiet: a missing vault file, a parse error or a non-project
 * cwd prints nothing on stdout and exits 0 (a failure writes one line on
 * stderr); it never blocks a session.
 *
 * The project is keyed on $CLAUDE_PROJECT_DIR (the launch root, stable across
 * `cd`), then the payload's `cwd`, then process.cwd().
 *
 * Paths (env overrides are for tests):
 *   TOOLS_CATALOG      the vault's AI\Curated AI Resources.md
 *   TOOLS_PROJECT_MAP  skills/tools/project-folders.json (default: next to this script's parent)
 *   REELS_DO_ITEMS     ~\.claude\reels\do-items.json (written by do-items.js at every /reel pick-up)
 */
const fs = require('fs');
const os = require('os');
const path = require('path');

const WAITING = new Set(['noted', 'cloned', 'trialled']);
const DO_STATUS = new Set(['todo', 'wait', 'queue', 'done']);
const MAX_TOOLS = 8;
const MAX_DO = 4;
const DOES_MAX = 60;

const warn = (msg) => { try { process.stderr.write(`[tools-waiting] ${msg}\n`); } catch { /* nothing */ } };
const norm = (p) => String(p).replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase();
const oneLine = (s) => String(s).replace(/\s+/g, ' ').trim();
const slug = (s) => oneLine(s).toLowerCase().replace(/\s+/g, '-');
const stripBom = (t) => (typeof t === 'string' ? t.replace(/^﻿/, '') : t);

/**
 * The catalog tags a cwd belongs to. `map` is { tag: [entry, ...] }. An entry is
 * either a folder name directly under a `VibeCode` folder (so `<project>\dev`
 * and worktree siblings `<project>\<branch>` all match) or an absolute path
 * (prefix match on a folder boundary). The first `VibeCode` segment wins.
 */
function tagsForCwd(cwd, map) {
  if (typeof cwd !== 'string' || !cwd || !map || typeof map !== 'object') return [];
  const c = norm(cwd);
  const segs = c.split('/');
  const vc = segs.indexOf('vibecode');
  const project = vc >= 0 ? segs[vc + 1] : undefined;
  const tags = [];
  for (const [tag, entries] of Object.entries(map)) {
    if (!Array.isArray(entries)) continue;
    const hit = entries.some((e) => {
      if (typeof e !== 'string' || !e) return false;
      const n = norm(e);
      if (/^([a-z]:)?\//.test(n)) return c === n || c.startsWith(n + '/');
      return project !== undefined && project === n;
    });
    if (hit) tags.push(tag);
  }
  return tags;
}

/**
 * The catalog tags a do item's project string stands for. The pick-up writes
 * tags; a Project Map name ("Music Pipeline") is accepted too, through the
 * folder list: its slug (music-pipeline) is a bare folder entry of some tag.
 */
function tagsForProject(p, map) {
  if (typeof p !== 'string' || !p.trim() || !map || typeof map !== 'object') return [];
  const lc = oneLine(p).toLowerCase();
  const sl = slug(p);
  const out = [];
  for (const [tag, entries] of Object.entries(map)) {
    if (tag.toLowerCase() === lc) { out.push(tag); continue; }
    if (Array.isArray(entries) && entries.some((e) => typeof e === 'string' && !/[\\/:]/.test(e) && e.toLowerCase() === sl)) out.push(tag);
  }
  return out;
}

// Split a table row on unescaped pipes only: wikilink cells hold `\|`.
function cells(line) {
  const t = line.trim().replace(/^\|/, '').replace(/\|$/, '');
  return t.split(/(?<!\\)\|/).map((s) => s.trim().replace(/\\\|/g, '|'));
}

function cleanName(s) {
  const m = s.match(/^\[\[(?:[^\]|]*\|)?([^\]]+)\]\]$/) || s.match(/^\[([^\]]+)\]\([^)]*\)$/);
  const n = m ? m[1] : s;
  return n.replace(/\*\*/g, '').replace(/`/g, '').trim();
}

const REQUIRED = ['tool', 'does', 'tags', 'status', 'checked'];

/**
 * Rows of the `## Index` table: { name, does, projects[], status, checked }.
 * Columns are found by header name, so an inserted column doesn't shift them.
 * A missing required header gives [] and one stderr line; broken rows are skipped.
 */
function parseCatalog(text) {
  if (typeof text !== 'string') return [];
  const lines = stripBom(text).split(/\r?\n/);
  const start = lines.findIndex((l) => /^##\s+Index\s*$/.test(l));
  if (start < 0) { warn('catalog has no "## Index" heading'); return []; }
  let col = null;
  const rows = [];
  for (let i = start + 1; i < lines.length; i++) {
    const l = lines[i];
    if (/^##\s/.test(l)) break;
    if (!l.trim().startsWith('|')) continue;
    const c = cells(l);
    if (!col) {
      col = {};
      c.forEach((h, j) => { const k = h.toLowerCase(); if (!(k in col)) col[k] = j; });
      const missing = REQUIRED.filter((k) => !(k in col));
      if (missing.length) { warn(`catalog header lacks: ${missing.join(', ')}`); return []; }
      continue;
    }
    if (/^[-:\s]+$/.test(c[0])) continue;
    if (c.length < Object.keys(col).length) continue;
    const tagCell = c[col.tags];
    const dot = tagCell.indexOf('·');
    const projects = dot < 0 ? [] : tagCell.slice(dot + 1).split(',').map((s) => s.trim()).filter((s) => s && s !== '—');
    const checked = c[col.checked];
    rows.push({
      name: cleanName(c[col.tool]),
      does: c[col.does],
      projects,
      status: c[col.status].toLowerCase(),
      checked: /^\d{4}-\d{2}-\d{2}$/.test(checked) ? checked : '',
    });
  }
  return rows;
}

/** One line, at most DOES_MAX characters, cut on a word boundary with an ellipsis. */
function cut(s) {
  const t = oneLine(s);
  if (t.length <= DOES_MAX) return t;
  let head = t.slice(0, DOES_MAX);
  if (t[DOES_MAX] !== ' ') {
    const i = head.lastIndexOf(' ');
    if (i > 0) head = head.slice(0, i);
  }
  return head.trimEnd() + '…';
}

/**
 * Ranking: rows tagged only to this project first, then cloned/trialled before
 * noted (already local = more actionable), then newest Checked, then name.
 */
function rank(tags) {
  const key = (r) => [
    r.projects.every((p) => tags.includes(p)) ? 0 : 1,
    r.status === 'noted' ? 1 : 0,
  ];
  return (a, b) => {
    const ka = key(a.r), kb = key(b.r);
    for (let i = 0; i < ka.length; i++) if (ka[i] !== kb[i]) return ka[i] - kb[i];
    if (a.r.checked !== b.r.checked) return a.r.checked < b.r.checked ? 1 : -1;
    const na = a.r.name.toLowerCase(), nb = b.r.name.toLowerCase();
    if (na !== nb) return na < nb ? -1 : 1;
    return a.i - b.i;
  };
}

/** The additionalContext text, or null when there's nothing to say. */
function build({ cwd, catalogText, map, doItems }) {
  const tags = tagsForCwd(cwd, map);
  if (!tags.length) return null;
  const tools = parseCatalog(catalogText)
    .filter((r) => WAITING.has(r.status) && r.projects.some((p) => tags.includes(p)))
    .map((r, i) => ({ r, i }))
    .sort(rank(tags))
    .map((x) => x.r);
  const dos = (Array.isArray(doItems) ? doItems : []).filter((d) =>
    d && typeof d === 'object' && typeof d.title === 'string' && Array.isArray(d.projects) &&
    d.status !== 'done' &&
    d.projects.some((p) => tagsForProject(p, map).some((t) => tags.includes(t))));

  const label = tags.join(', ');
  const out = [];
  if (tools.length) {
    out.push(`Tools allocated to ${label} in the catalog (AI\\Curated AI Resources.md); use /tools <name> before building your own:`);
    for (const r of tools.slice(0, MAX_TOOLS)) {
      out.push(`- ${oneLine(r.name)}: ${cut(r.does)}${r.status === 'noted' ? '' : ` (${r.status})`}`);
    }
    if (tools.length > MAX_TOOLS) out.push(`+${tools.length - MAX_TOOLS} more: /tools`);
  } else if (dos.length) {
    out.push(`Open Reel Inbox items for ${label}:`);
  }
  for (const d of dos.slice(0, MAX_DO)) {
    out.push(`- do: ${oneLine(d.title)} (${DO_STATUS.has(d.status) ? d.status : 'todo'})`);
  }
  if (dos.length > MAX_DO) out.push(`+${dos.length - MAX_DO} more do items: /reel`);
  return out.length ? out.join('\n') : null;
}

function readText(p) {
  try { return stripBom(fs.readFileSync(p, 'utf8')); } catch { return null; }
}
function readJson(p) {
  const t = readText(p);
  if (t === null) return null;
  try { return JSON.parse(t); } catch { warn(`not valid JSON: ${p}`); return null; }
}

function main() {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (d) => { raw += d; });
  process.stdin.on('error', () => {});
  process.stdin.on('end', () => {
    try {
      const env = process.env;
      let cwd = env.CLAUDE_PROJECT_DIR;
      if (typeof cwd !== 'string' || !cwd) {
        try { cwd = JSON.parse(stripBom(raw)).cwd; } catch { /* no usable stdin: fall back */ }
      }
      if (typeof cwd !== 'string' || !cwd) cwd = process.cwd();
      const catalog = env.TOOLS_CATALOG ||
        path.join(os.homedir(), 'Obsidian-Vault', 'AI', 'Curated AI Resources.md');
      const mapPath = env.TOOLS_PROJECT_MAP || path.join(__dirname, '..', 'project-folders.json');
      const doPath = env.REELS_DO_ITEMS || path.join(os.homedir(), '.claude', 'reels', 'do-items.json');
      const text = build({
        cwd, catalogText: readText(catalog), map: readJson(mapPath), doItems: readJson(doPath),
      });
      if (text) {
        process.stdout.write(JSON.stringify({
          hookSpecificOutput: { hookEventName: 'SessionStart', additionalContext: text },
        }));
      }
    } catch (err) {
      warn(`nothing printed after an error: ${err && err.message}`);
    }
    process.exitCode = 0;
  });
}

if (require.main === module) main();
module.exports = { tagsForCwd, tagsForProject, parseCatalog, build, cut };
