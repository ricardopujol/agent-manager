---
name: worktree
description: "Create, list and clean git worktrees in Ricardo's worktree layout (<project>\\dev\\ = the real repo on develop; every other branch = sibling folder <project>\\<branch-with-dashes>\\). Use when user says 'new worktree', 'start a branch for X', 'open a lane for X', 'clean up merged branches', 'sweep worktrees', 'which worktrees are open?'. Also used by /bedtime and claude-custom's + button. NOT for merging a PR (use /merged), NOT for moving an old flat repo into the layout (migrate-project.ps1, see agent-creator designs/worktree-layout.md)."
---

# Worktree layout

```
C:\Users\you\VibeCode\<project>\
├── dev\          ← the real repo (.git inside), always on develop, never removed
├── feat-music\   ← worktree for feat/music
└── fix-login\    ← worktree for fix/login
```

Docs live in `dev\documentation\` and every worktree shares them (one build log, one vault mirror, one handoff brief per branch).

**A brief and its worktree live and die together.** A branch with a handoff brief (`CURRENT-<branch>.md`) always has a worktree: writing a brief for another lane creates it (`brief-path.ps1 -Branch`, see `/handoff`). A worktree is removed only once its branch is merged **and** has no brief left, and then it's removed by itself (see *Finish a branch*).

Scripts: `$S = "$HOME\.claude\skills\worktree\scripts"`.

## Start a branch

```powershell
& "$S\new-worktree.ps1" -Project C:\Users\you\VibeCode\<project> -Branch feat/<name>
```

- Fetches, fast-forwards `develop` in `dev\`, branches from it, and adds an Active Lanes row to the build log.
- Prints one JSON line: `{"path":...,"branch":...}`. Work in that `path` from then on. An optional `"warning"` field means the worktree was created but something secondary failed (e.g. the Active Lanes row). Tell Ricardo.
- Allowed prefixes: `feat/` `fix/` `spike/` `chore/` `docs/` `refactor/` `test/`.
- Refuses if `dev\` isn't on `develop`, or if `develop` has diverged from `origin/develop`. Report that to Ricardo. Never "fix" it with a reset.
- Never create a worktree with raw `git worktree add`, and never put one next to the project folder in `VibeCode\`.
- **Hotfix:** add `-Base main` to branch from the latest `origin/main` instead of `develop` (no tracking; a diverged `develop` doesn't block it). By convention, name it `fix/…`; nothing enforces that.
- **Then set it up** (Contract E): `& "$S\setup-worktree.ps1" -Path <path>`. A new worktree has no `.venv`, `.env` or `node_modules`. This runs the project's `dev\.claude-custom\worktree-setup.json`: it copies files from `dev\` (real copies, never links), then runs the setup commands. After them, if the worktree has `node_modules\electron` but not a complete install (electron's postinstall stops early on Node 26), it unpacks electron's cached zip with `tar.exe`; `electronUnpacked` in the JSON names the zip. With `ELECTRON_SKIP_BINARY_DOWNLOAD` or `ELECTRON_OVERRIDE_DIST_PATH` set it leaves electron alone and says `electronSkipped: true`. It prints one JSON line, and the command output is in the `log` it names. With no manifest it does nothing: set up by hand the way the project's README/CLAUDE.md says, and suggest Ricardo add a manifest. If it fails (exit 1, one stderr line), tell Ricardo; the worktree itself is fine.

  ```json
  {"copy": [".env", "config/local.json"], "run": ["python -m venv .venv", ".venv\\Scripts\\python -m pip install -r requirements.txt"]}
  ```

## Subagents that write

Give each one its own worktree from `new-worktree.ps1`, and tell it to work only in the absolute `path` that comes back. Never use the Agent/Workflow `isolation: "worktree"` option or `EnterWorktree` for repo-writing work. Claude Code puts those in `dev\.claude\worktrees\`, nested inside the repo, where claude-custom's tabs skip them. Read-only subagents need no worktree. Old `dev\.claude\worktrees\*` folders are legacy, and `sweep.ps1` cleans the merged ones (since 2026-09-29, agent-creator `designs/worktree-layout.md` §1).

## Finish a branch

Run `/merged` inside the worktree. It merges through the gate, asks whether the branch's brief is done, and marks the worktree finished. Then:

- **Brief done (archived):** the worktree goes by itself. When the session ends, a `SessionEnd` hook (`worktree-hook.ps1`) starts a hidden helper from `dev\`. It waits until nothing is using the folder, then removes it (`git worktree remove` and `git branch -d`, never forced). If something still holds the folder after 30 minutes, the next session started anywhere in the project removes it (`SessionStart`, same hook). What holds a folder is a process whose *working folder* it is (a terminal started there, or a cmd/bash one that `cd`'d in; a PowerShell `Set-Location` doesn't count) or an open file in it. In claude-custom the tab closes and removes it too; whichever gets there first wins, the other sees "already removed".
- **Brief kept (more work on this branch):** the worktree stays until that work is merged and its brief archived. Writing a new brief for a finished lane (`brief-path.ps1 -Branch`) takes back its "finished" mark, too.

Removal refuses, never forces, and leaves everything in place when:
- the folder is on a different branch (or a detached HEAD) than the one `/merged` finished;
- the branch still has a brief;
- the branch has commits outside `develop`;
- there are uncommitted changes;
- another worktree lives inside it (e.g. `<lane>\.claude\worktrees\agent-x`), whose files would go with it;
- gitignored documentation sits in the worktree (living docs `git worktree remove` would silently delete);
- the folder is in use.

Before removing, it unlinks any directory junctions or symlinks in the worktree (e.g. a `.venv` or `node_modules` junction into `dev\`), because `git worktree remove` would otherwise delete what they point at. It never runs `git worktree prune`. Each attempt is logged in `~\.claude\logs\worktree-reap.log`. To run the catch-up by hand: `& "$S\reap-worktrees.ps1" -Project <project>`.

**Setup:** the hook lives in `~/.claude/settings.json`, outside this repo. It needs one entry under both `SessionStart` and `SessionEnd`:

```json
{ "matcher": "", "hooks": [ { "type": "command", "timeout": 15,
  "command": "powershell -NoProfile -NonInteractive -File C:\\Users\\you\\.claude\\skills\\worktree\\scripts\\worktree-hook.ps1" } ] }
```

## Clean up the backlog

```powershell
& "$S\sweep.ps1" -Project C:\Users\you\VibeCode\<project>          # dry run: shows the table
& "$S\sweep.ps1" -Project C:\Users\you\VibeCode\<project> -Apply   # only after Ricardo says yes
```

A branch is swept only when **a merged PR's head commit contains the whole branch** (a matching name alone isn't enough) and its tip is in `origin/develop`. `develop`, `main` and `master` are never swept. Rows marked `skip-*` stay put:
- `skip-has-brief`: the branch still has a handoff brief, so there's more work on it. Archive the brief first if that work is really done.
- `skip-dirty`: uncommitted changes.
- `skip-nested-worktree`: another worktree lives inside this one; removing it would delete that one's files too. Deal with the inner one first.
- `skip-ignored-docs`: gitignored documentation in the worktree that removing it would delete. Move it into `dev\documentation` first.
- `skip-busy` (only after `-Apply`, checked right before each removal): something is using the folder (a session, a terminal, an open file).
- `skip-branch-changed` (only after `-Apply`): the folder switched to another branch since the dry run.
- `skip-current-session`: this session is running there.
- `skip-locked`.
- `skip-missing-folder`: the worktree folder is gone. Run `git worktree prune` in `dev\`, then sweep again.
- `skip-checked-out-in-dev`.

## Old flat repos

If the project has no `dev\` folder, it hasn't been migrated yet, and `new-worktree.ps1` refuses. Work in it the old way (a `feat/*` branch in place, off `develop`) until it's migrated with `migrate-project.ps1`.
