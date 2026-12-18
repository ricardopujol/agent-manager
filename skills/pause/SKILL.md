---
name: pause
description: "Park ALL work on a repo, every worktree included, so the computer can be shut down and the work continued later with /unpause. Stops live sessions and background agents at a safe point, commits each lane's uncommitted work as a wip commit on its own branch and pushes it, brings the briefs up to date, and writes one manifest (PAUSED.md) of what was running. Use when user says 'pause', 'pause everything', 'I need to turn off my computer', 'shutting down', 'park all the work', 'stop everything safely', 'I'm leaving, save it all'. NOT for clearing one session's context (use /checkpoint), NOT for handing one lane to a fresh session (use /handoff), NOT for working overnight unattended (use /bedtime)."
argument-hint: "(optional) another project's folder, or a note for the manifest"
---

# Pause

A shutdown doesn't lose files on disk. It loses each session's context, everything still running (agents, tests, a Mortimer run), and the knowledge of what was running. `/pause` writes all of that down, per lane and for the whole repo, and puts a copy of every branch on origin.

Scripts: `$P = "$HOME\.claude\skills\pause\scripts"`. Run it from any session in the project. `pause-status.ps1` and `pause-archive.ps1` take any folder of the repo as `-Path` (default: here); if the argument names another project, pass `-Path <that project>\dev`. `pause-save.ps1` takes the lane's own worktree as `-Path`.

**One writer per lane, also now.** A lane with a live session is saved by that session, never by this one. This session saves only its own lane and lanes nobody is working in.

## 1. Inventory

```powershell
& "$P\pause-status.ps1"
```

One JSON line: `project`, `main` (the real repo), `manifest` (where PAUSED.md goes) and one `lanes` row per worktree. Keep this first result: step 3 compares against it.

| Field | Meaning |
|---|---|
| `protected` | on `develop`/`main`/`master`, or a detached HEAD: never gets a wip commit |
| `changes`, `changeCount` | `git status --porcelain` lines (`?? ` ones are untracked files). At most 40 are printed; when `changeCount` is higher, `git -C <lane> status --short` shows the rest, collapsed by folder |
| `fingerprint` | changes whenever the lane does: HEAD, a change line, or the write time or size of any changed or untracked file. Same fingerprint in two inventories a minute or more apart = nothing is writing there |
| `unpushed` | commits on no origin branch (`null`: the repo has no origin) |
| `inProgress` | half-done: `merge`, `rebase`, `am`, `cherry-pick`, `revert`, `sequencer`, `bisect`, `conflict` (unmerged files, e.g. after `merge --squash` or `stash apply`), or an `index.lock` |
| `brief`, `briefStale` | the lane's handoff brief, and whether the branch has commits newer than it |
| `merged` | `/merged` already finished this lane |
| `missing` | the worktree's folder is gone: report it, skip it |
| `error` | git couldn't read this worktree: report the message under **Not safe**, skip it |

Also run `gh pr list --state all --limit 50 --json number,state,headRefName,headRefOid` once in the main repo: the manifest's PR column comes from it, and step 3 needs to know which lanes' PRs are already merged.

## 2. Stop what's running, at a safe point

Note everything you stop: it goes in the manifest's **Restart on unpause** list, and `/unpause` restarts exactly that list.

- **Live sessions in the repo's other worktrees** (`ListAgents`): `SendMessage` each one:
  > Pausing for a shutdown. Stop at the next safe point and don't start a new step. Stop any background agent you launched, or let it finish if it's minutes from done. Then save your lane by running `& "$HOME\.claude\skills\pause\scripts\pause-save.ps1" -Path <your worktree>`: don't commit or push by hand. If it refuses (you're on develop or main, or a merge, rebase or conflict is half-done), leave everything as it is: don't work around it. Bring your brief up to date (Where it stands, Next action, anything in flight under Gotchas). Reply "paused" with: one line on what you were in the middle of, the script's JSON line or its refusal, and every agent you stopped (type, worktree, how far it got).

  Wait for the replies (a few minutes). Each reply is that lane's result: don't save it again.
- **A session that doesn't answer, or whose message is held for approval, is still a live writer.** Don't save its lane. Its files are safe on disk, but its context isn't written down, so it goes under **Not safe** as "live session didn't confirm" and Ricardo checks that tab before shutting down.
- **Background agents this session launched** (builders, reviewers, Mortimer): let one finish if it's minutes from done. Otherwise stop it and record its agent type, worktree, what its prompt was built from, and how far it got. A Mortimer gate run can't be saved mid-run: record which files already have a number in his report, so only the rest are re-run.
- **This session's own work:** reach a safe point (tests not mid-run, no half-applied edit).
- **Other processes** (dev servers, `docker ps` containers): they die with the shutdown. List them with their start command if you know it. Never kill a process by name.

## 3. Save the lanes nobody is working in

Run the inventory again, at least a minute after step 1's (if no session had to be waited for, do step 1's `gh` call and the manifest's first sections in between), and compare each row's `fingerprint` with step 1's. The change lines alone aren't enough: a file that was already modified looks the same while it's being rewritten.

**If any live session is unconfirmed, save only your own lane.** That session's background agents may be writing in a lane that has no session of its own, and nothing here can prove they aren't. Every other lane with `changes` goes under **Not safe** as "not saved: <session> didn't confirm". Once Ricardo has dealt with that tab, `/pause` is run again.

Otherwise, for each row that isn't `missing`, has no `error`, and wasn't already saved by its own session in step 2:

- **`fingerprint` differs from step 1's, in a lane with no live session:** something is still writing there (another session's agent). Don't save it. List it under **Not safe** as "still changing, writer unknown".
- **`inProgress` isn't empty:** don't save it. A half-done merge, rebase or conflict survives a shutdown on disk as it is; list it under **Not safe** with what's half-done. An `index.lock` with no git running is a leftover from a crashed git: report it, don't delete it.
- **`protected` with changes** (usually `dev\` on `develop`): leave them on disk and list them under **Left on disk**.
- **`merged`:** finished. If it has `changes`, list them under **Left on disk** (edits made after the merge); otherwise skip it.
- **Its PR is already merged on GitHub** (step 1's `gh` list) but `/merged` hasn't run: save it with `-NoPush`, so the push doesn't bring back a remote branch GitHub deleted, and note in the manifest that it needs `/merged`.
- **A feature lane with `changes` or `unpushed` commits** (and this session's own lane):

  ```powershell
  & "$P\pause-save.ps1" -Path <lane path>
  ```

  It commits everything as `wip: pause <time>` on the lane's own branch and pushes it (never a stash, never forced, files on disk untouched), and prints `{"path","branch","committed","head","pushed","pushError","skipped"}`.

  - `skipped` is what it left out of the commit by itself, still on disk: untracked files that look like secrets (`.env`, keys, credentials), files over 50 MB, and repositories nested in the lane. List every one under **Left on disk** with its reason. If a skipped file is real work under an unlucky name, say so there: it's safe on disk, just not in the copy on origin.
  - Before running it, look at the lane's untracked files (`?? ` lines). The script's list is short on purpose. Anything else that shouldn't be published (a data dump, a customer file, a generated artifact that should've been gitignored) goes in `-Exclude 'path','folder'`, and under **Left on disk**.
  - `pushed: false` isn't a blocker: the commit is safe locally, there's just no copy off the machine. Put `pushError` in the manifest.

  This is the one write `/pause` makes in another lane's worktree, and only through this script, never with Edit/Write (the housekeeping exception in the global own-worktree rule). The wip commit stays in the branch's history: nobody resets or amends it later.
- A refusal (exit 1) changes nothing in that lane, the index included. Put its one stderr line under **Not safe**.

## 4. Briefs

- **This session's lane:** run `/sync-docs` (checkpoint mode, only if the project has `documentation/`) and then `/handoff`, skipping their "Ready to clear" closing line. Do it **after** saving the lane when the docs are gitignored (the worktree layout), so the brief isn't older than the wip commit. Do it **before** saving when `documentation/` is tracked in git (a flat repo), so the wip commit carries the brief and leaves nothing dirty behind.
- **A lane whose live session replied "paused":** it wrote its own brief. Nothing to do.
- **A lane you saved yourself that has a brief:** add one line under *Where it stands*: `Paused <date>: uncommitted work is in wip commit <sha7>.` If `briefStale` was already true before the save, the brief describes older work than the branch holds: say so in that line ("this brief predates the last commits; trust `git log`").
- **A lane with work but no brief:** don't invent one. Its manifest row carries what git shows.

## 5. Write the manifest

Write it to the `manifest` path from the inventory. If one is already there, the last pause was never unpaused: read it first and carry over its **Restart on unpause** entries for lanes whose HEAD hasn't moved since. For a project without `documentation/` the manifest lives in `%TEMP%`, which Windows may clean after a long time: say so in the closing message.

Fill the sections first and the header's **Safe to shut down** last: it's `yes` only when **Not safe** says "nothing".

```markdown
# PAUSED: <project> · <YYYY-MM-DD HH:mm>

**Paused from:** <this session's worktree>   **Safe to shut down:** yes | no (see Not safe)

## Lanes
| Branch | Worktree | HEAD | Saved | Pushed | Brief | PR |
|---|---|---|---|---|---|---|
| feat/x (or "detached, mid-rebase") | <absolute path> | <sha7> | wip commit / clean / by its session / left on disk / not saved: <why> | yes / no: <why> / no origin | CURRENT-feat-x.md (stale before pause) / none | #12 open / #12 merged, needs /merged / none |

## Restart on unpause
Only what this pause stopped.
- **feat/x**: live session. Was: <its one-line answer>. Restart: `/pickup` in that worktree.
- **feat/y**: background agent <type>, <what it was doing>, stopped at <point>. Restart: <agent type>, in <absolute path>, from <brief or prompt source>.
- **develop**: Mortimer gate run on PR #n. Has a number: a.py, b.py. Still to run: c.py.

## Idle at pause (not restarted)
- feat/z: has a brief, nobody was working on it.

## Left on disk, uncommitted
- <path>: <files>, and why (protected branch / looks-like-secret / too-large / nested-repo / excluded / edited after its merge)

## Not safe
- <lane>: <what and why>   (or "nothing")

## Open questions
- Q: <decision>. Default: <what happens if Ricardo doesn't say otherwise>.
```

If the project has `documentation/`, mirror it: `& "$HOME\.claude\skills\sync-docs\scripts\sync-finish.ps1" -MirrorOnly`.

## 6. Verify, then say so

Run the inventory one last time. It's **safe to shut down** only when all of these hold:

- **Not safe** is empty: no unconfirmed live session, no lane still changing, nothing `inProgress`, no refusal, no `error` row.
- Every feature lane that isn't `missing` or `merged` has no `changes` left, apart from the files listed under **Left on disk**.
- No agent of this session is still running.

Unpushed commits and files left on disk don't block: they're on disk and in the manifest.

Close in 8 lines or fewer: lanes saved, what was stopped, what's left on disk, anything not safe, the manifest's full path. End with exactly one of:

> Safe to shut down. When you're back, open any session in this project and run `/unpause`.

> NOT safe to shut down yet: <what's left>. <What you're doing about it, or the one thing Ricardo has to do.>
