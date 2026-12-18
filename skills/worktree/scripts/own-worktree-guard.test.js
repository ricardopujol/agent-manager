'use strict';
// node --test skills/worktree/scripts/own-worktree-guard.test.js
// (also run by tests/own-worktree-guard.Tests.ps1, so Invoke-Pester covers it)
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { decide } = require('./own-worktree-guard');

const P = 'C:\\Users\\you\\VibeCode\\claude-custom';
// A fake layout: dev\ (real repo) and two lanes with a .git file each.
const LAYOUT = [
  [`${P}\\dev\\.git`, 'dir'],
  [`${P}\\feat-a\\.git`, 'file'],
  [`${P}\\feat-b\\.git`, 'file'],
];
const fakeFs = (extra = []) => {
  const m = new Map([...LAYOUT, ...extra].map(([k, v]) => [k.toLowerCase(), v]));
  return { exists: (p) => m.get(p.toLowerCase()) || null };
};
const run = (cwd, target, extra = {}, fsx = fakeFs()) => decide({ cwd, target, ...extra }, fsx);

test('own worktree: allowed, from its root or a subfolder, any slash style, relative too', () => {
  assert.ok(run(`${P}\\feat-a`, `${P}\\feat-a\\app\\x.js`).allow);
  assert.ok(run(`${P}\\feat-a\\app`, 'c:/users/you/vibecode/claude-custom/feat-a/app/x.js').allow);
  assert.ok(run(`${P}\\feat-a`, '/c/Users/you/VibeCode/claude-custom/feat-a/x.md').allow);
  assert.ok(run(`${P}\\feat-a`, 'app\\x.js').allow, 'relative resolves against the session (Miguel #4)');
  assert.strictEqual(run(`${P}\\feat-a`, '..\\feat-b\\x.js').allow, false);
});

test('another lane, or dev\\ code from a lane, or a lane from dev\\: refused, naming the brief', () => {
  const r = run(`${P}\\feat-a`, `${P}\\feat-b\\app\\x.js`);
  assert.strictEqual(r.allow, false);
  assert.match(r.reason, /CURRENT-feat-b\.md/);
  const toDev = run(`${P}\\feat-a`, `${P}\\dev\\app\\x.js`);
  assert.strictEqual(toDev.allow, false);
  assert.match(toDev.reason, /CURRENT-develop\.md/);
  assert.strictEqual(run(`${P}\\dev`, `${P}\\feat-a\\app\\x.js`).allow, false);
});

test('the session root is CLAUDE_PROJECT_DIR, not wherever the shell cd-ed to (Dexter F1)', () => {
  const r = (target) => run(`${P}\\feat-b`, target, { projectDir: `${P}\\dev` });
  assert.ok(r(`${P}\\dev\\app\\renderer.js`).allow, 'a dev session that cd-ed into feat-b still owns dev');
  assert.strictEqual(r(`${P}\\feat-b\\app\\x.js`).allow, false, 'and still may not write feat-b');
});

test('a lane prefix is not a lane: feat-a-2 is not inside feat-a', () => {
  const fsx = fakeFs([[`${P}\\feat-a-2\\.git`, 'file']]);
  assert.strictEqual(run(`${P}\\feat-a`, `${P}\\feat-a-2\\x.js`, {}, fsx).allow, false);
});

test('shared folders in dev\\ (documentation, .claude-custom) are allowed from every lane', () => {
  assert.ok(run(`${P}\\feat-a`, `${P}\\dev\\documentation\\handoffs\\CURRENT-feat-b.md`).allow);
  assert.ok(run(`${P}\\feat-a`, `${P}\\DEV\\Documentation\\X_BUILD_LOG.md`).allow);
  assert.ok(run(`${P}\\feat-a`, `${P}\\dev\\.claude-custom\\worktree-setup.json`).allow, 'Dexter F2');
  assert.strictEqual(run(`${P}\\feat-a`, `${P}\\dev\\documentation-old\\x.md`).allow, false);
});

test('short names are compared after canon (Dexter F3)', () => {
  const canon = (p) => p.replace(/\\FEAT-A~1(?=\\|$)/i, '\\feat-a');
  const fsx = { ...fakeFs(), canon };
  assert.ok(run(`${P}\\FEAT-A~1`, `${P}\\feat-a\\x.js`, {}, fsx).allow);
  assert.ok(run(`${P}\\feat-a`, `${P}\\FEAT-A~1\\x.js`, {}, fsx).allow);
});

test('outside the project, outside the layout, not a worktree, or a subagent: allowed', () => {
  assert.ok(run(`${P}\\feat-a`, 'C:\\Users\\you\\.claude\\CLAUDE.md').allow);
  assert.ok(run(`${P}\\feat-a`, 'C:\\Users\\you\\VibeCode\\music-comparer\\x.py').allow);
  assert.ok(run(`${P}\\feat-a`, `${P}\\notes.txt`).allow, 'a loose file in the project folder');
  assert.ok(run('C:\\Users\\you\\VibeCode\\other', `${P}\\feat-b\\x.js`).allow, 'cwd not in a repo');
  assert.ok(run(`${P}\\feat-a`, `${P}\\feat-b\\x.js`, { isSubagent: true }).allow);
});

test('a repo that is not the dev\\ layout is never guarded (Dexter F5)', () => {
  const V = 'C:\\Users\\you\\VibeCode';
  const fsx = fakeFs([[`${V}\\agent-creator-x\\.git`, 'file'], [`${V}\\music-comparer\\.git`, 'dir']]);
  assert.ok(run(`${V}\\agent-creator-x`, `${V}\\music-comparer\\x.py`, {}, fsx).allow);
});

test('missing input fails open', () => {
  assert.ok(run(undefined, `${P}\\feat-b\\x.js`).allow);
  assert.ok(run(`${P}\\feat-a`, undefined).allow);
});

// --- the hook as Claude Code runs it: stdin JSON in, deny JSON out (Miguel #1) ---
test('end to end on a real temp layout: deny JSON, silence on allow, agent_id and notebook_path read', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'owg-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const proj = path.join(root, 'proj');
  fs.mkdirSync(path.join(proj, 'dev', '.git'), { recursive: true });
  for (const lane of ['feat-a', 'feat-b']) {
    fs.mkdirSync(path.join(proj, lane), { recursive: true });
    fs.writeFileSync(path.join(proj, lane, '.git'), 'gitdir: x\n');
  }
  const hook = (input, projectDir) => {
    const env = { ...process.env };
    if (projectDir) env.CLAUDE_PROJECT_DIR = projectDir; else delete env.CLAUDE_PROJECT_DIR;
    return spawnSync(process.execPath, [path.join(__dirname, 'own-worktree-guard.js')],
      { input: typeof input === 'string' ? input : JSON.stringify(input), env, encoding: 'utf8' });
  };
  const laneA = path.join(proj, 'feat-a');

  const denied = hook({ cwd: laneA, tool_input: { file_path: path.join(proj, 'feat-b', 'x.js') } }, laneA);
  assert.strictEqual(denied.status, 0);
  const out = JSON.parse(denied.stdout);
  assert.strictEqual(out.hookSpecificOutput.hookEventName, 'PreToolUse');
  assert.strictEqual(out.hookSpecificOutput.permissionDecision, 'deny');
  assert.match(out.hookSpecificOutput.permissionDecisionReason, /CURRENT-feat-b\.md/);

  const nb = hook({ cwd: laneA, tool_input: { notebook_path: path.join(proj, 'dev', 'n.ipynb') } }, laneA);
  assert.strictEqual(JSON.parse(nb.stdout).hookSpecificOutput.permissionDecision, 'deny');

  const own = hook({ cwd: laneA, tool_input: { file_path: path.join(laneA, 'new', 'x.js') } }, laneA);
  assert.deepStrictEqual([own.status, own.stdout], [0, '']);

  const agent = hook({ cwd: laneA, agent_id: 'a1', tool_input: { file_path: path.join(proj, 'feat-b', 'x.js') } }, laneA);
  assert.deepStrictEqual([agent.status, agent.stdout], [0, '']);

  const cdOnly = hook({ cwd: path.join(proj, 'feat-b'), tool_input: { file_path: path.join(proj, 'dev', 'a.js') } },
    path.join(proj, 'dev'));
  assert.deepStrictEqual([cdOnly.status, cdOnly.stdout], [0, ''], 'CLAUDE_PROJECT_DIR wins over cwd');

  const broken = hook('not json', laneA);
  assert.deepStrictEqual([broken.status, broken.stdout], [0, '']);
  assert.match(broken.stderr, /allowed after an error/, 'fail-open leaves a trace (Miguel #3)');
});
