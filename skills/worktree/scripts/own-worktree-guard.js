#!/usr/bin/env node
'use strict';
/**
 * PreToolUse guard (Edit / Write / NotebookEdit): a session writes only inside
 * its own worktree. Global CLAUDE.md, "A worktree's work happens in that
 * worktree's own session" (set 2026-10-02).
 *
 * Layout (designs/worktree-layout.md): <project>\dev\ is the real repo, every
 * other branch is a sibling folder <project>\<branch-with-dashes>\. The
 * session's own worktree is the folder holding `.git` at or above the folder
 * the SESSION started in: $CLAUDE_PROJECT_DIR, not the hook's `cwd`, which
 * follows every `cd` (PR #13 Dexter F1). `cwd` is only the fallback.
 *
 * Refused: a write into ANOTHER worktree of the same project (a sibling folder
 * with its own `.git`, or dev\ itself from a lane).
 * Allowed: the session's own worktree; the shared, gitignored folders under
 * dev\ that every lane writes, documentation\ and .claude-custom\ (the Contract
 * E manifest, Dexter F2); anything outside the project; anything when the
 * session isn't in the layout; any call made by a subagent (`agent_id` set:
 * agents launched into a fresh worktree of their own).
 *
 * Paths are compared after resolving 8.3 short names and links through the
 * nearest existing folder (Dexter F3). Old nested worktrees under
 * dev\.claude\worktrees\ aren't in the layout: a session started in one is
 * not guarded (Dexter F4).
 *
 * Fails OPEN, with one line on stderr: an unreadable input or an unexpected
 * error allows the write. It's a guard against a habit, not a security
 * boundary, and Bash isn't covered. Node rather than PowerShell like its
 * neighbours because it runs on every Edit/Write: ~60 ms against ~400 ms.
 */
const fs = require('fs');
const path = require('path');

const SHARED_IN_DEV = ['documentation', '.claude-custom'];

const lower = (p) => p.toLowerCase();
const inside = (child, parent) => {
  const c = lower(child), p = lower(parent).replace(/\\+$/, '');
  return c === p || c.startsWith(p + '\\');
};

// Absolute win32 path; Git Bash `/c/x` becomes `c:\x`; a relative path is
// taken against `base` (the session's folder), never the hook's own cwd.
function absolute(p, base) {
  const s = String(p).replace(/^\/([a-zA-Z])\//, '$1:/');
  return path.win32.resolve(base, s);
}

/**
 * decide({ projectDir, cwd, target, isSubagent }, { exists, canon })
 *   exists(p) -> 'dir' | 'file' | null
 *   canon(p)  -> the path with short names and links resolved (identity is fine)
 * -> { allow: true } | { allow: false, reason }
 */
function decide({ projectDir, cwd, target, isSubagent }, { exists, canon = (p) => p }) {
  if (isSubagent) return { allow: true };
  const start = typeof projectDir === 'string' && projectDir ? projectDir : cwd;
  if (typeof start !== 'string' || !start || typeof target !== 'string' || !target) return { allow: true };
  const here = canon(absolute(start, start));
  const file = canon(absolute(target, here));

  let own = here;
  while (!exists(path.win32.join(own, '.git'))) {
    const up = path.win32.dirname(own);
    if (lower(up) === lower(own)) return { allow: true };     // not in a repo
    own = up;
  }
  const project = path.win32.dirname(own);
  if (exists(path.win32.join(project, 'dev', '.git')) !== 'dir') return { allow: true };   // not the layout

  if (inside(file, own) || !inside(file, project)) return { allow: true };
  const dev = path.win32.join(project, 'dev');
  if (SHARED_IN_DEV.some((d) => inside(file, path.win32.join(dev, d)))) return { allow: true };

  const top = path.win32.relative(project, file).split('\\')[0];
  if (!top || !exists(path.win32.join(project, top, '.git'))) return { allow: true };   // not a worktree

  // dev\ is the develop branch; every other folder is already the branch with / -> -.
  const branch = lower(top) === 'dev' ? 'develop' : top;
  const brief = path.win32.join(dev, 'documentation', 'handoffs', `CURRENT-${branch}.md`);
  return {
    allow: false,
    reason: `This session's worktree is ${own}. ${file} belongs to the ${top} worktree, ` +
      `and a worktree's work happens in that worktree's own session (global CLAUDE.md). ` +
      `Write or update its brief instead (${brief}) and tell Ricardo to open that tab. ` +
      `Shared folders under ${dev} (${SHARED_IN_DEV.join(', ')}) are always allowed.`,
  };
}

function realExists(p) {
  try { return fs.statSync(p).isDirectory() ? 'dir' : 'file'; } catch { return null; }
}
// Resolve through the nearest folder that exists, so a file not yet written
// (a Write) still gets its folder's long name.
function realCanon(p) {
  let head = p, tail = [];
  for (;;) {
    try { return path.win32.join(fs.realpathSync.native(head), ...tail); } catch { /* go up */ }
    const up = path.win32.dirname(head);
    if (lower(up) === lower(head)) return p;
    tail.unshift(path.win32.basename(head));
    head = up;
  }
}

function main() {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (d) => { raw += d; });
  process.stdin.on('end', () => {
    try {
      const input = JSON.parse(raw);
      const ti = input.tool_input || {};
      const r = decide({
        projectDir: process.env.CLAUDE_PROJECT_DIR,
        cwd: input.cwd,
        target: ti.file_path || ti.notebook_path,
        isSubagent: typeof input.agent_id === 'string' && input.agent_id !== '',
      }, { exists: realExists, canon: realCanon });
      if (!r.allow) {
        process.stdout.write(JSON.stringify({
          hookSpecificOutput: {
            hookEventName: 'PreToolUse',
            permissionDecision: 'deny',
            permissionDecisionReason: r.reason,
          },
        }));
      }
    } catch (err) {
      process.stderr.write(`[own-worktree-guard] allowed after an error: ${err && err.message}\n`);
    }
    process.exitCode = 0;
  });
}

if (require.main === module) main();
module.exports = { decide };
