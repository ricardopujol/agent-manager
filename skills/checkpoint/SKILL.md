---
name: checkpoint
description: "One call to end a chunk of work cleanly: runs /sync-docs (checkpoint mode) then /handoff, so the session can be cleared without losing anything. After the user types /clear, a hook loads the brief into the fresh session automatically, so they only need to say 'continue'. Use when user says 'checkpoint', 'wrap up', 'let's clear', 'save and clear', 'I want to clear the context', 'context is getting big', or at a natural break (a step finished, before a commit, switching topics). NOT for a quick note mid-work (use /sync-docs note), NOT for the overnight autonomous run (use /bedtime)."
argument-hint: "(optional) what the next session should focus on"
---

# Checkpoint

Save everything worth keeping, then hand the user a clean `/clear`. Claude can't run `/clear` itself (only the user can), so this skill does everything up to it.

1. **Sync:** invoke the `sync-docs` skill in **checkpoint mode** (Mode 2). If the project has no `documentation/` folder, skip this step and say so in one line; don't scaffold docs just to checkpoint.
1b. **Project step:** if the project has `scripts/checkpoint-step.ps1` (in the checkout this session is in), run it
   with the PowerShell tool as `& scripts/checkpoint-step.ps1` (not `powershell -File`: the shell guard asks on that)
   and put its one output line in the summary. A
   non-zero exit doesn't stop the checkpoint: report the line as it is. (reaper-bridge's copies the live REAPER config to
   its `reaper-config` branch; set 2026-10-22.)
2. **Hand off:** invoke the `handoff` skill. Pass along this skill's argument, if any, as the next session's focus. The build log is already in context from step 1: don't read it again.
3. **Close with exactly this, as the final line:**

   > Ready to clear. Type `/clear`, then just say **continue**. The brief loads by itself.

   Put a ≤ 3-line summary above it (steps advanced, where the brief is). Nothing else: the conversation is about to be discarded, so every extra token here is wasted.

How the resume works: a `SessionStart` hook (`session-clear-brief.ps1`, matcher `clear`) injects the brief for **the branch that session is on**, `documentation/handoffs/CURRENT-<branch>.md` (or `%TEMP%\CURRENT-<project>[-<branch>].md` for projects without docs), when it's under 12 hours old. Parallel lanes (one worktree and branch each) each get their own brief; the build log and history stay shared. The new session reads only what that brief lists. `/pickup` does the same job by hand, for resuming in a fresh session on another day.
