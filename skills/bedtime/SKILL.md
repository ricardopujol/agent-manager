---
name: bedtime
description: "Wrap up the session, checkpoint the repo, and hand off to an autonomous overnight run (up to ~8 hours) that keeps working while Ricardo sleeps — self-paced via ScheduleWakeup, running in bypass-permissions mode, landing work as PRs on feat/* branches (merged into develop once their gate passes, never into main). Use when user says 'bedtime', 'I'm going to sleep, keep working', 'wrap up and work overnight', 'checkpoint and go autonomous', 'let it run while I sleep', 'good night, keep going'. NOT for a same-session handoff to a fresh agent with no autonomy (use /handoff), NOT for a recurring short-interval poll (use /loop for that pattern generically — bedtime is a specific dynamic /loop preset for overnight work)."
argument-hint: "Optional: what to focus on overnight, or leave blank to let Claude propose"
---

Bedtime turns the end of a session into the start of an unattended overnight one. It has two halves: a **checkpoint conversation** (still supervised, still asks before anything risky) and an **autonomous run** (bypass mode, self-paced, runs for up to ~8 hours without Ricardo present).

Never skip the checkpoint half to get to the autonomous half faster — the entire point of bedtime is that no one will be there to catch a bad call once it starts.

## Step 1 — Recap current state

Before proposing anything, ground the conversation in what's actually true right now:

- `git status` and `git log --oneline -10` (per-repo, no `cd` prefix — run bare in the current working directory; if Ricardo's message implies a different project, say so and ask which directory).
- Recent commits, open branches, any uncommitted work.
- Anything left dangling from this session — a plan not yet executed, a review not yet actioned, a question not yet answered.
- Relevant memory (`MEMORY.md` and linked files) for standing project context, feedback, or in-flight initiatives that bear on tonight's work.
- If the project uses the worktree layout (`VibeCode\<project>\dev\` + one sibling folder per branch):
  - Check `git -C <project>\dev rev-list --count main..develop` and `gh pr list --base main --head develop --state open`.
  - If develop is ahead and no release PR is open, propose "open the develop→main release PR + Mortimer gate" as a task for tonight. Mortimer runs on a release PR whenever it's ready (daytime too, per the global CLAUDE.md); a night with a develop→main PR in its list is just a good time for his long run. **Order matters:** a night that both merges feature PRs into `develop` and runs the release gate puts the release task LAST, after every feature merge, so his score measures the `develop` that actually ships.

Present this recap in a few sentences, not a wall of text — Ricardo is about to go to bed, not read a report.

## Step 2 — Propose the overnight task list

Using the recap plus any focus Ricardo gave as `$ARGUMENTS`, propose a concrete task list for the night: a short ordered list of discrete work items, each scoped enough to be independently checkpointable (own branch, own PR).

- If `$ARGUMENTS` names a focus, build the list around it.
- If not, infer candidates from memory, open plans, `documentation/*_BUILD_LOG.md` files, or obviously unfinished work surfaced in Step 1 — but always show the list before starting anything, never start silently.
- Order by priority: put the safest, most well-specified task first, since it sets the pattern the rest of the night follows.
- Flag any task that's underspecified as underspecified, rather than quietly guessing scope for it.

This is the moment for Ricardo to edit scope, drop a task, add one, or grant standing permissions he wants understood for the whole night (e.g. "you can install packages without asking," "don't touch the database migration files," "skip the Otto-class irreversible actions entirely"). Ask explicitly: **"Anything you want to adjust, restrict, or pre-approve before I go heads-down?"** Capture the answer verbatim — it becomes the operating brief for the whole run and overrides default caution where it says so explicitly.

## Step 3 — Decide the merge-gate policy for tonight

Ask, don't assume. Options to offer explicitly:

- **Full gate** — the tiered merge gate in CLAUDE.md: tests, then reviewers by tier (docs/config-only → none; no logic-bearing code → Miguel only; logic-bearing → Dexter + Miguel in parallel), each handed the diff. Overnight PRs target `develop`, so Mortimer (`mutation-tester`) doesn't run on them. **Mortimer, Murray and Dewey are the night squad (global CLAUDE.md, set 2026-10-10): they run ONLY inside a `/bedtime` run.** Since 2026-10-15 Mortimer is a **night audit, not a merge gate** (Ricardo: "release = develop"): he runs once per night on the develop range shipped since his last audit, after every feature PR of the night has merged (the audit goes last, so he measures the final `develop`), and his survivors become a kill-test lane in the morning report. El Gordo is manual-only since the same date and never part of a night batch.

**Night-squad step (every bedtime run, in this order):**
1. **Murray** (`dead-code-hunter`) and **Dewey** (`doc-auditor`) first, in parallel, read-only and cheap: Dewey on every repo touched today that has a `documentation/` folder; Murray on every repo where code changed today. Reports only; their findings go to the morning report and the backlog (Murray's High-confidence rows → a `chore/dead-code` lane proposal; Dewey's drift → a `/sync-docs` pass). Never into a gate.
2. **The tools check**, once: `& "C:\Users\you\.claude\skills\tools\scripts\tools-check.ps1" -Report` with the PowerShell tool (the `/tools` catalog; a direct call, because the shell guard asks on `powershell -File`, which would stall the night). Its once-a-day guard makes a second bedtime run on the same night a no-op, so every run calls it and only the first does the work. Exit 2 → run `/tools review` in this session. Read-only on every repo (`git fetch`, never pull); it writes only the catalog note. The report block, and the review's block when it ran, go into the morning report under `Tools`. On a machine without the vault (exit 3) say so in the report and move on.
3. **The Reel Inbox pick-up**, once: follow `/reel`'s *Picking up the inbox* section (`C:\Users\you\.claude\skills\reel\SKILL.md`). **Do it** items may become the night's tasks under this run's limits (PRs into `develop`, nothing into `main`, design calls queued); everything else goes in the morning report.
4. **Mortimer** last, as the night audit (not a gate, since 2026-10-15): once, on the logic-bearing files of the develop range shipped since his last audit, one mutation run at a time, throttled per the global CLAUDE.md, against the final `develop`. His survivors become a kill-test lane in the morning report. Nothing merges into `main` overnight.
- **Reviewers only, no Mortimer** — the reviewer tiers above, and skip mutation testing even on a develop→main PR (use when the night is about breadth over depth, or Mortimer's wall-clock cost isn't worth it for tonight's scope).
- **No gate** — ship straight to PR without review agents; Ricardo reviews everything fresh in the morning. Appropriate for exploratory/spike work that was going to get thrown away or heavily reworked anyway. **A no-gate PR is never merged overnight**: with no review it has nothing to merge on.

Record the choice per task if it varies (e.g. "full gate on the parser rewrite, no gate on the doc cleanup"). Remind Ricardo of the standing rule this overrides only if he picks something other than "full gate": a reviewer's fix ships with its test in the same commit, and Mortimer never runs in parallel with Dexter/Miguel — these apply whenever a gate is used at all, tonight's choice is only about *whether* the gate runs, not how it behaves when it does.

## Step 4 — Checkpoint the repo

Once the task list and gate policy are settled:

1. Run `git status`. If there are uncommitted changes belonging to this session's work, commit them now on the current branch with a clear message — this is the rollback point the whole night is built on. Do not commit anything that looks like an unrelated in-progress edit that isn't part of tonight's brief; ask first if unsure whose work it is.
2. Confirm the working tree is clean before proceeding. An overnight run starting from a dirty, ambiguous tree has no reliable "before" state to diff against or roll back to.
3. State plainly what was committed and its hash.

## Step 5 — Confirm the transition to autonomous mode

**Claude cannot switch its own session into bypass-permissions mode.** There is no tool for it — bypass mode is set outside the conversation, either interactively (Shift+Tab, cycling permission modes) or at launch (`claude --dangerously-skip-permissions` / `--permission-mode bypassPermissions`). A skill step that just *says* "switch to bypass mode" is a no-op: it doesn't touch the actual permission classifier, and anything not covered by an explicit `permissions.allow` rule in settings.json will keep prompting — which stalls an unattended run dead the first time it hits something unanticipated. Don't repeat that mistake here.

So, before asking for go-ahead, check whether this session is already running in bypass mode (the permission-mode indicator in the UI/status line, or the fact that tool calls haven't been prompting). Then:

- **Already in bypass mode:** proceed straight to the summary below.
- **Not in bypass mode:** tell Ricardo plainly that the session needs to be relaunched with `claude --dangerously-skip-permissions` (or switched via Shift+Tab if he's staying at the keyboard for the transition) before the loop starts — Claude cannot do this itself. Wait for confirmation that it's done (or for him to relaunch and re-invoke `/bedtime`) before continuing.

Once bypass mode is confirmed, summarize back in one short block before starting the loop:

- The task list, in order, each tagged with its gate policy.
- Branch strategy: **each task gets its own worktree**, made with `& "$HOME\.claude\skills\worktree\scripts\new-worktree.ps1" -Project <project> -Branch feat/<task>`, so tasks (and parallel agents) never share a folder. For a repo still in the old flat layout, fall back to a `feat/*` branch in place, off `develop` (or `main` if the repo has no `develop`). **Claude opens a PR per task when done. A PR into `develop` is merged by Claude once the gate chosen for that task has passed** (tests green, no Critical or High reviewer finding left open and each one fixed with its test in the same commit, at most one fix-scoped re-review round; Medium/Low findings may stay open and are noted in the PR). **Nothing is ever merged into `main` overnight**, not even a develop→main release PR with a clean gate: that PR is opened and left for the daytime. This includes a repo with no `develop` branch, where every PR targets `main`: all of that night's PRs are opened and left, and the morning report lists them under "Opened but not merged". A task on the "No gate" policy is never merged overnight, since nothing reviewed it. Anything needing a round 3, or a gate exception, waits for Ricardo. In the morning Ricardo opens a claude-custom tab per still-open worktree and runs `/merged` in each one he accepts; merged lanes just need the `/merged` bookkeeping (or `/merged --sweep`).
- The bypass-permissions scope: with the session already in bypass mode, permission prompts are suspended for the rest of it — every tool call for the whole run executes without asking, including the ones that would normally stop for confirmation (destructive git operations aside — see the hard limits below).
- The time budget: work until either the task list is exhausted, ~8 hours have elapsed, or Claude hits something it cannot resolve alone.

Ask for explicit go-ahead: **"Ready to go autonomous for the night?"** Do not proceed past this point without a clear yes — this is the last human checkpoint before unattended execution begins.

### Hard limits that survive bypass mode

Bypass mode removes permission *prompts*, not judgment. Regardless of bypass status, still stop and do not act (queue it as a flagged item in the morning report instead) on:

- Force-pushing, or any push to `develop`/`main` directly.
- Merging into `main`, ever. Merging into `develop` is allowed, but only for a PR whose gate (Step 3) passed: never a "No gate" PR, never one with an open Critical/High finding, never one that needed a round 3 or a gate exception. Merge with `gh pr merge <n> --merge` and stop there: leave the remote branch and the worktree for the morning `/merged`, because deleting branches and removing worktrees stays under the limit below.
- Deleting branches or removing worktrees, except the throwaway `spike/*` branches and `gate-*` worktrees Claude itself created earlier in this run.
- Anything touching credentials, secrets, billing, or external services with real-world side effects (sending email, posting publicly, spending money) unless Step 2's brief explicitly pre-approved that specific action.
- Any action the Step 2 brief explicitly restricted.

If blocked by a hard limit, don't stall silently — note the blocker, skip to the next independent task if one exists, and surface it clearly in the morning report.

## Step 6 — Enter the autonomous loop

Once confirmed (bypass mode already active per Step 5 — this step does not, and cannot, set it):

1. Work the task list in order. For each task: create its worktree with `new-worktree.ps1` (flat repos: its branch) and work inside that folder, do the work (delegating to specialized agents via `Agent` where a task matches an agent's domain — this is exactly the kind of unattended, well-scoped work agents are good at), run its gate policy from Step 3, open the PR, merge it into `develop` if its gate passed (Step 5 and the hard limits say when it can't be), then move to the next task.
   - **Every task ends with an `ended:` line**, and so does every agent a task launches (its prompt asks for it as the last line of its return, next to Paris's evidence rule in `agent-organizer.md` Step 5). It's required, one of four values: `ended: done` (finished and verified), `ended: blocked: <reason>` (a hard limit, a missing input or a design call), `ended: budget` (out of time or tokens) or `ended: error: <what>` (it crashed or failed in a way it couldn't fix). A return without one is treated as `ended: error: no ended line`, never as done.
   - A new worktree has no `.venv`, `.env` or `node_modules`. Run `& "$HOME\.claude\skills\worktree\scripts\setup-worktree.ps1" -Path <worktree>` right after creating it (Contract E, the project's `dev\.claude-custom\worktree-setup.json`). If the project has no manifest, set up per its README/CLAUDE.md before running tests there. If it exits 1, the worktree itself is fine: read the one stderr line (and the log it names), fix the setup by hand if you can, and list it under "What got blocked" in the morning report if you can't.
   - **Mortimer's gate run** gets a throwaway detached worktree, so it can never collide with a lane: `git -C <project>\dev fetch origin` first (so earlier merges made on GitHub tonight are in the tree), then `git -C <project>\dev worktree add --detach <project>\gate-<yyyyMMdd> origin/develop`. Run him there, and when he's done remove it with `git -C <project>\dev worktree remove <project>\gate-<yyyyMMdd>`.
2. Between natural checkpoints (a task finishing, a gate completing, a blocker hit), call `ScheduleWakeup` to self-pace rather than polling:
   - Actively waiting on something with a known cadence (a test run, a review agent) — pick a delay matched to that.
   - Otherwise use the idle default (1200–1800s) so the loop checks back regularly without wasting cycles.
   - Always pass the same resumable prompt so the next wakeup continues the run: reference this skill and the current task-list position.
   - Set `noop: true` on ticks where nothing new happened (still waiting on something), `noop: false` whenever a task, PR, or gate result landed.
3. Stop the loop (`ScheduleWakeup` with `stop: true`) when: the task list is exhausted, the ~8 hour budget is reached, or every remaining task is blocked on a hard limit or missing input. The run itself gets an `ended:` line too: `done`, `budget`, `blocked: <reason>`, or `error: <what>` if the loop died.

## Step 7 — Morning report

When the loop ends (exhausted, timed out, or fully blocked), don't just stop — leave a clear morning report as the final message of the run (and, if the repo has a `documentation/` folder, also worth a `/sync-docs` pass so the build log reflects the night's work):

- **The run's `ended:` line first** (Step 6), then **one `ended:` line per task**, on that task's line wherever it's listed below. A task with no `ended:` line isn't reported as done.
- **Check before you list, never from memory.** Before writing "Merged into `develop`" and "Opened but not merged", run `gh pr view <n> -R <owner/repo> --json state,mergeCommit,url` for each PR and `git -C <path> status -sb` for each worktree line. A line whose check disagrees with what you were about to write moves to "What got blocked" with the check's output, and it's never reported as merged.
- **Merged into `develop`:** each task, its branch, its PR link and merge commit, its gate result. Listed on its own, apart from everything below.
- **Opened but not merged:** each PR still waiting (a no-gate PR, a develop→main release PR, anything held for a round 3 or a gate exception), with the reason it wasn't merged.
- What's still open: anything mid-flight, its state, and exactly what it needs to resume.
- Open lanes: one line per worktree the night created (folder, branch, PR link), so Ricardo can open a claude-custom tab per lane and run `/merged`.
- What got blocked: hard-limit stops, with enough context for a same-morning decision.
- Anything Ricardo explicitly needs to review before merging (per gate policy — "no gate" tasks especially).
- **Reel Inbox:** what was picked up (one line per item, by choice), what got started, and the questions from Let's talk items.

This report is what Ricardo reads first, so lead with it — don't bury it under the night's tool-call history.
