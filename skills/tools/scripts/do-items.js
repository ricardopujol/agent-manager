#!/usr/bin/env node
'use strict';
/**
 * Writes ~\.claude\reels\do-items.json for the /reel pick-up (step 4), the file
 * tools-waiting.js reads at session start. Design: designs/resource-allocation.md.
 *
 *   node do-items.js <incoming.json>
 *
 * `--retire <code>...` retires items that left the do set (see retireEntries).
 * incoming.json: [{code, title, projects[], status, note}] for the items this
 * pick-up handled. `projects` may be Project Map names or catalog tags: names
 * are mapped to catalog tags through the Project Map's "Catalog tag" column.
 *
 * The file is MERGED by `code`: an incoming item replaces the stored one, a
 * stored item the pick-up didn't touch stays, and an item leaves only when its
 * status is `done`. The write is atomic (temp file + rename).
 *
 * Env overrides (tests): REELS_DO_ITEMS, PROJECT_MAP_NOTE.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');

const STATUS = new Set(['todo', 'wait', 'queue', 'done']);
const stripBom = (t) => t.replace(/^﻿/, '');
const key = (s) => String(s).replace(/\s+/g, ' ').trim().toLowerCase();

function cells(line) {
  const t = line.trim().replace(/^\|/, '').replace(/\|$/, '');
  return t.split(/(?<!\\)\|/).map((s) => s.trim().replace(/\\\|/g, '|'));
}

// Every name a Project Map cell goes by: its wikilink targets and aliases, and
// the plain text left once the links and parentheses are removed (split on / and +).
function namesIn(cell) {
  const names = [];
  for (const m of cell.matchAll(/\[\[([^\]]+)\]\]/g)) {
    for (const part of m[1].split('|')) names.push(part);
  }
  const plain = cell.replace(/\[\[[^\]]*\]\]/g, ' ').replace(/[()]/g, ' ');
  for (const part of plain.split(/[/+]/)) names.push(part);
  return names.map(key).filter((n) => n && n !== '+');
}

/** Project Map note text -> Map(lowercase name -> catalog tag), by the "Catalog tag" header. */
function parseProjectMap(text) {
  const map = new Map();
  if (typeof text !== 'string') return map;
  let projectCol = -1, tagCol = -1;
  for (const l of stripBom(text).split(/\r?\n/)) {
    if (!l.trim().startsWith('|')) continue;
    const c = cells(l);
    if (tagCol < 0) {
      const lc = c.map(key);
      projectCol = lc.indexOf('project');
      tagCol = lc.indexOf('catalog tag');
      if (tagCol < 0) projectCol = -1;
      continue;
    }
    if (projectCol < 0 || c.length <= tagCol || /^[-:\s]+$/.test(c[0])) continue;
    const tag = key(c[tagCol]);
    if (!tag || tag === '—' || tag === '-') continue;
    for (const n of namesIn(c[projectCol])) if (!map.has(n)) map.set(n, tag);
    if (!map.has(tag)) map.set(tag, tag);
  }
  return map;
}

/** Names or tags -> { tags[], unmapped[] }. A name the map doesn't know stays in `unmapped`. */
function mapProjects(projects, nameToTag) {
  const tags = [], unmapped = [];
  for (const p of Array.isArray(projects) ? projects : []) {
    if (typeof p !== 'string' || !p.trim()) continue;
    const t = nameToTag.get(key(p));
    if (t) { if (!tags.includes(t)) tags.push(t); } else unmapped.push(p);
  }
  return { tags, unmapped };
}

function clean(item, nameToTag, warn) {
  if (!item || typeof item !== 'object' || typeof item.code !== 'string' || !item.code ||
      typeof item.title !== 'string') { warn('skipped an item without a code and title'); return null; }
  const { tags, unmapped } = mapProjects(item.projects, nameToTag);
  for (const u of unmapped) warn(`${item.code}: "${u}" is not in the Project Map's Catalog tag column; kept as written`);
  return {
    code: item.code,
    title: item.title,
    projects: [...tags, ...unmapped],
    status: STATUS.has(item.status) ? item.status : 'todo',
    note: typeof item.note === 'string' ? item.note : '',
  };
}

/** existing + incoming -> merged list. Keyed by code; an item leaves only when its status is done. */
function mergeDoItems(existing, incoming, nameToTag = new Map(), warn = () => {}) {
  const byCode = new Map();
  for (const e of Array.isArray(existing) ? existing : []) {
    const c = clean(e, new Map(), () => {});
    if (c) byCode.set(c.code, c);
  }
  for (const i of Array.isArray(incoming) ? incoming : []) {
    const c = clean(i, nameToTag, warn);
    if (c) byCode.set(c.code, c);
  }
  return [...byCode.values()].filter((i) => i.status !== 'done');
}

function writeAtomic(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(data, null, 2) + '\n', 'utf8');
  fs.renameSync(tmp, file);
}

function readJson(p) {
  try { return JSON.parse(stripBom(fs.readFileSync(p, 'utf8'))); } catch { return null; }
}

/** Codes that left the do set (re-reviewed as skip/later/keep, or merged) -> done entries that retire them. */
function retireEntries(codes) {
  return codes.filter((c) => typeof c === 'string' && c).map((code) => ({ code, title: code, status: 'done' }));
}

function main(argv) {
  const args = argv.slice(2);
  const r = args.indexOf('--retire');
  const retire = r < 0 ? [] : args.slice(r + 1);
  const rest = r < 0 ? args : args.slice(0, r);
  const incomingPath = rest[0];
  if (!incomingPath && !retire.length) {
    process.stderr.write('usage: node do-items.js [<incoming.json>] [--retire <code>...]\n'); return 2;
  }
  let incoming = [];
  if (incomingPath) {
    incoming = readJson(incomingPath);
    if (!Array.isArray(incoming)) { process.stderr.write(`[do-items] ${incomingPath} isn't a JSON array\n`); return 2; }
  }
  incoming = incoming.concat(retireEntries(retire));
  const file = process.env.REELS_DO_ITEMS || path.join(os.homedir(), '.claude', 'reels', 'do-items.json');
  const note = process.env.PROJECT_MAP_NOTE ||
    path.join(os.homedir(), 'Obsidian-Vault', 'AI', 'Project Map.md');
  let text = null;
  try { text = fs.readFileSync(note, 'utf8'); } catch { process.stderr.write('[do-items] Project Map not found; projects kept as written\n'); }
  const warn = (m) => process.stderr.write(`[do-items] ${m}\n`);
  const merged = mergeDoItems(readJson(file), incoming, parseProjectMap(text), warn);
  writeAtomic(file, merged);
  process.stdout.write(`do-items.json: ${merged.length} open (${incoming.length} handled this run)\n`);
  return 0;
}

if (require.main === module) process.exitCode = main(process.argv);
module.exports = { parseProjectMap, mapProjects, mergeDoItems, writeAtomic, retireEntries };
