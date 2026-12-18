---
name: handoff
description: "Write the brief a fresh session needs to continue, so the conversation can be cleared. Two modes: checkpoint (default mid-step: overwrites one short brief per branch, documentation/handoffs/CURRENT-<branch>.md) and step-complete (a versioned HANDOFF-<LETTER>.md that checks the BUILD_LOG for current and next step, verifies the output checklist, and flags READY / INCOMPLETE / BLOCKED / ALREADY DONE; it also refreshes the branch brief). Use when user says 'handoff', 'wrap up this session', 'create a handoff', 'hand this off', 'I'm done for now', 'prepare for next session', 'checkpoint', or before a /clear. Run /sync-docs first so the build log is current."
argument-hint: "(optional) checkpoint | step, and what the next session will focus on"
---

Write the brief a fresh agent needs to continue after `/clear`. **The handoff is what makes clearing safe**: it has to carry the context the conversation held, in as few tokens as possible.

## Token rules

- Run `/sync-docs` first. If it ran in this session, **the build log is already in context: don't read it again.**
- **Don't read the PLAN whole.** Grep its Build Sequence table and the `### <STEP>:` section you need.
- **Never read `<NAME>_HISTORY.md` whole.** Grep it if you need a past decision.
- Reference docs, commits and files by path; never paste their content.

## Pick the mode

- **Checkpoint** (default when the current step isn't finished, or the user says "checkpoint"): overwrite this branch's brief (see below). Skip the step checks.
- **Step-complete** (the current step's outputs are done, or the user asks for a full handoff): write `HANDOFF-<LETTER>.md` following Steps 1–4, **then** also overwrite the branch brief so it points at the new handoff.

**Where the brief goes:** run `& "C:\Users\you\.claude\skills\sync-docs\scripts\brief-path.ps1"` and write to the path it prints. It's one brief per git branch (`documentation/handoffs/CURRENT-<branch>.md`), so two lanes of work, usually two worktrees, never overwrite each other's brief. Outside git it's `CURRENT.md`; without a `documentation/` folder it's `%TEMP%\CURRENT-<project>[-<branch>].md` (say so).

**A brief always has its worktree.** When the next action belongs on a *different* branch (this branch is done or about to merge, the next step is new work, or you're splitting into lanes), write that lane's brief, not this branch's:

```powershell
& "C:\Users\you\.claude\skills\sync-docs\scripts\brief-path.ps1" -Branch feat/<lane>
```

- It creates the lane's worktree first if it has none (a new branch from `develop`, or the existing branch), then prints one JSON line: `{"brief","worktree","branch","created"}`. Write the brief to `brief`, and tell Ricardo the `worktree` path to open (plus any `warning`). The resume line at the end then applies to *that* folder.
- Same prefixes as the worktree skill (`feat/` `fix/` `spike/` `chore/` `docs/` `refactor/` `test/`).
- In a flat repo (no `dev\` folder) it refuses. Keep the lane in the step handoff instead and say it gets its worktree once the project is migrated.
- Never write another branch's brief any other way, and don't leave a stale brief on a finished branch: a branch with a brief keeps its worktree alive.

## The brief (both modes, ≤ 60 lines, overwritten every time)

```markdown
# CURRENT — <project> · <YYYY-MM-DD HH:mm>

**Step:** <ID> — <name> — <status>   **Branch:** <git branch>
**Folder:** <absolute path of the project/worktree root where the next session must work>
**Goal of this step:** <one line>

## Where it stands
- <what's done, 3–6 bullets, facts only>
- (Written by a builder or unattended run: its last `ended:` line, `done` / `blocked: <reason>` / `budget` / `error: <what>`)

## Next action
<the exact next thing to do: command, file, function; one short paragraph>

## Read first (only these)
- `documentation/<NAME>_BUILD_LOG.md`, "Now" and the <ID> entry
- `<path>:<lines>` — <why>
- (Latest step handoff, if any: `documentation/handoffs/HANDOFF-<X>.md`)

## Gotchas
- <things the next session will trip on that aren't written anywhere else>

## Verify with
- `<test command>`: expected <result>
```

The "Read first" list is a budget: name the few files that matter, with line ranges where you know them. Anything the next session needs that isn't in the build log, the code or git goes under **Gotchas**. That's the knowledge that's lost on `/clear` if you don't write it here.

**Always state the absolute folder path** on the `**Folder:**` line: the `worktree` path from `brief-path.ps1` when you used `-Branch`, otherwise the project root (current working directory, or `git rev-parse --show-toplevel`). Use the real absolute path (never relative, never `.`), so a fresh session knows exactly where to work. In step-complete mode also put a `**Folder:**` line under the handoff's header.

## Step-complete mode

### Step 1: check the plan

1. **Current step:** the step in the BUILD_LOG that's 🟡 In Progress, or the last one marked 🟢 Done.
2. **Next step:** from the PLAN's Build Sequence table (Grep for it), the step after the current one in phase order.
3. **Prerequisites:** for the next step, check each listed prereq's status in the BUILD_LOG.
4. **Status flag:**
   - **✅ READY**: all prerequisites are 🟢 Done.
   - **⚠️ ALREADY DONE**: the next step is already 🟢 Done. Find what's actually next and flag the skip.
   - **🚫 BLOCKED**: one or more prerequisites aren't 🟢 yet. Name them.

No PLAN or BUILD_LOG: skip this and name the file `HANDOFF-NNN.md` (next sequential number).

### Step 1b: verify the current step's outputs

Grep the PLAN's `### <STEP>:` section for its **Output** checklist and check each item against real state (files exist, tests pass, BUILD_LOG status). If the step is already 🟢, `/sync-docs` has archived its build-log entry: grep `<NAME>_HISTORY.md` for `<STEP>:` instead of looking in the build log.
- **✅ OUTPUTS COMPLETE**: every item is produced and verifiable.
- **🔴 INCOMPLETE**: something's missing. Write the handoff anyway, flag it prominently, and tell the next session to finish it before starting the next step.

No Output field in the PLAN for this step: note it and suggest adding one.

### Step 2: one handoff or several

Default to **one**. Split only when the remaining work has genuinely disjoint tracks (the PLAN's "Parallel with" column) worth separate context windows. Each split handoff declares its lane (what it owns and must NOT touch), its merge points, and names its siblings, marking which one is the main roadmap thread. Each lane gets its own branch and worktree through `brief-path.ps1 -Branch` (see *Where the brief goes*), and its `CURRENT-<branch>.md` brief points at its `HANDOFF-<LETTER>-<slug>.md`.

### Step 3: name and save

`documentation/handoffs/HANDOFF-<LETTER>.md`, named after the **next** step's phase letter (`HANDOFF-B.md`). Parallel tracks get a slug (`HANDOFF-B-api.md`). Never overwrite an existing step handoff. Create `handoffs/` if missing.

### Step 4: write it

```
# Handoff — Step <LETTER>: <step name from PLAN>
**Completed:** <what this session did>
**Next up:** <step ID and task name>
**Date:** <YYYY-MM-DD>

**Output status:** ✅ OUTPUTS COMPLETE — all Output items for step <X> are produced.
**Prerequisite status:** ✅ READY — all prerequisites for step <Y> are 🟢 Done.
```

Replace the status lines with the matching block when needed:

```
> 🔴 INCOMPLETE — Step <X> isn't fully done. Missing:
> - ❌ `path/to/file.ts` — not created / not complete
> The next session must finish these before starting step <Y>.
```
```
> 🚫 BLOCKED — Step <Y> needs these 🟢 Done first:
> - <prereq ID>: <task> — current status: 🟡 In Progress
> Consider an unblocked parallel step instead (see the PLAN's Build Sequence).
```
```
> ⚠️ ALREADY DONE — Step <Y> is already 🟢. Jump to step <next actual step>.
```

Then these sections, each tight:
- **What was accomplished:** files changed, decisions, problems solved. Reference the BUILD_LOG and history by path; don't duplicate them.
- **Next step:** the Build Sequence row and the step's Planned Solutions section, quoted.
- **Prerequisite status table:** `| Prereq step | Task | Status |`
- **Context the next agent needs:** decisions not yet in the docs, gotchas, where to look first.
- **Suggested skills:** `/sync-docs` (quick notes as you go, a checkpoint before any `/clear`), `/handoff`, plus any domain skills for the next step.

## Finish

If the project has a `documentation/` folder, mirror the handoff to the vault: `& "C:\Users\you\.claude\skills\sync-docs\scripts\sync-finish.ps1" -MirrorOnly` (`-MirrorOnly` so it doesn't mark a sync as done). Without one, skip this. Then end your message with the resume instruction, verbatim:

> Ready to clear. Type `/clear`, then just say **continue**. The brief loads by itself.

(After `/clear`, a `SessionStart` hook injects the brief for the branch that session is on, if it's under 12 hours old. `/pickup` does the same by hand in a fresh session on another day.)

A `Stop` hook (`brief-stale-stop.ps1`) keeps the brief honest between handoffs: when the branch's newest commit is newer than its brief, it blocks the end of that turn once and asks for the brief to be brought up to date, or deleted if the work is finished and merged. Answer it by rewriting Step, Where it stands and Next action in place (no `/handoff` or `/checkpoint` needed). "Newest commit" means the branch's own work: author time, merges skipped, so a rebase or a merge of develop doesn't trigger it. A brief loaded after `/clear` carries the same `BRIEF_STALE` warning, so it isn't trusted blindly. The hook only runs once it's registered under `Stop` in `~/.claude/settings.json`.

Redact secrets (API keys, passwords, personal data). If the user passed arguments, treat them as the next session's focus and tailor the brief to it.
