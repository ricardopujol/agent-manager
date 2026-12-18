---
name: unpause
description: "Continue ALL the work a /pause parked on a repo, every worktree included: reads the pause manifest (PAUSED.md), checks it against what's on disk now, restarts everything the pause stopped (each lane's session or builder agent, interrupted background agents and gate runs), and archives the manifest. Use when user says 'unpause', 'continue everything', 'I'm back, pick it all up', 'resume all the worktrees', 'restart what was paused', 'carry on where we left off' after a shutdown. NOT for resuming one lane from its brief (use /pickup), NOT for Claude Code's built-in /resume (that reopens one past conversation)."
argument-hint: "(optional) another project's folder, or a focus for this session"
---

# Unpause

The other half of `/pause`. The pause wrote down what was running and saved every lane; this restarts **everything the pause stopped**, all at once, and nothing else.

Scripts: `$P = "$HOME\.claude\skills\pause\scripts"`. Run it from any session in the project. If the argument names another project, pass `-Path <that project>\dev` to the scripts.

## 1. Read the manifest and the current state

```powershell
& "$P\pause-status.ps1"
```

Read the file at `manifest`. If there isn't one, nothing is waiting to be unpaused: say so and stop. Look in the archive folder next to it (`handoffs\archive\`, or `%TEMP%\claude-handoffs-archive\`) for a `<today>-PAUSED*.md`: if there is one, an `/unpause` already ran, or was cut short, today. Name that file and list the lanes that have a `brief`, so Ricardo can say what's still missing. Never restart from an archived manifest by yourself.

Then, in the main repo: `git -C <main> fetch origin --quiet` and `gh pr list --state merged --limit 50 --json number,headRefName,headRefOid`, to see what was merged while the machine was off.

## 2. Check the manifest against reality

For each lane in the manifest, compare with its inventory row:

- **Its PR was merged meanwhile** (the `gh` list has its branch, and the PR's head commit contains the lane's HEAD), or the row says `merged`: the lane is finished. Don't restart it. It needs `/merged` housekeeping instead: list it.
- **`missing`:** the folder is gone. Don't restart it.
- **HEAD moved**, or new `changes`: someone worked there after the pause. Go by what's true now, and read its brief again before restarting it.
- **A wip commit at the tip:** leave it. Work continues on top of it; nobody resets, amends or force-pushes it away.
- **`inProgress`** (a half-done merge, rebase or conflict the pause listed as not safe): it's still there. It goes to whoever restarts that lane, as the first thing to finish or abort.

A mismatch never blocks the rest. Note each one for the report.

## 3. Claim the manifest

Before launching anything:

```powershell
& "$P\pause-archive.ps1"
```

It moves PAUSED.md into the handoffs archive and prints where. Whoever archives it owns the restart: a second `/unpause`, or one in another tab, finds no manifest and stops at step 1, so no lane ever gets two writers. If it prints nothing, another session got there first: stop and say so.

## 4. Restart everything under "Restart on unpause"

All of it, with no cap, launched in one message so it runs at the same time. Lanes under "Idle at pause" aren't started, and neither is a lane step 2 found finished or missing.

- **A lane that had a live session:** if `ListAgents` shows a session open in that worktree now, `SendMessage` it `/pickup`. If not, launch a builder agent (the type that fits the lane's work) in the background into the worktree's absolute path, with the lane's brief as the source of its prompt and these rules: work only in that path; continue on top of the wip commit, which holds the unfinished work; never kill a process by name; don't edit `documentation/` beyond its own brief and the build log; keep its brief current. That agent is the lane's one writer.
- **A background agent the pause stopped** (builder, reviewer): launch the same agent type again, in the same worktree, from the prompt source the manifest names, telling it how far the last run got.
- **A Mortimer gate run:** his partial numbers only count if the tree he measured is unchanged (the manifest's HEAD is still the HEAD). Then run him on the files listed as still to run, nothing more. If the tree moved, it's one fresh run once the range is fixed and green, not now.
- **Processes the pause listed** (dev servers, containers): start one only when a restarted lane needs it.
- **This session's own lane**, if it's on the list: do its `/pickup` yourself, after the others are launched.

## 5. Report, then keep going

In 10 lines or fewer: what was restarted (lane, and whether a session or an agent took it), each mismatch from step 2, lanes that need `/merged`, what stayed idle, what's left on disk uncommitted, the archived manifest's full path, and the manifest's **Not safe** and **Open questions** entries as one batch with their defaults. Then carry on with this lane's next action. If the argument gave a focus, say how it relates to that next action.
