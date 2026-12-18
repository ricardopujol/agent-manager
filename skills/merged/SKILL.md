---
name: merged
description: "Merge the current worktree's PR through Ricardo's merge gate, then clean up: fast-forward develop, mark the worktree finished, archive its handoff brief (or keep it when there's more work on the branch), drop its Active Lanes row, and let the worktree remove itself once its session ends. Use when user says '/merged', 'merge this', 'merge the PR', 'ship this branch', 'this PR is approved, merge it', 'we're done with this branch'. Also '/merged --sweep' to clean up every already-merged branch and worktree in the project. NOT for opening a PR, NOT for starting a branch (use the worktree skill)."
---

# /merged

Scripts: `$S = "$HOME\.claude\skills\worktree\scripts"`. Layout and terms are in the `worktree` skill.

## 0. Where am I?

Run `git branch --show-current` and `git rev-parse --git-dir`.

- **In a worktree** (the git-dir contains `\worktrees\`) → continue with step 1.
- **In `dev\` on develop** → only a develop→main release PR can be merged here: `gh pr list --head develop --base main --state open`. If there's none, stop and say "run /merged inside the worktree you want to merge".
- **Flat repo** (no `dev\` folder above) → run steps 1–4, skip 5–6, then `git switch develop`, `git pull --ff-only`, `git branch -d <branch>`.
- **No `origin` remote** → stop: "this repo has no GitHub remote, so there's no PR to merge. Create the remote first."
- **`--sweep`** → jump to the Sweep section.

## 1. Find the PR

Run `gh pr view --json number,title,state,baseRefName,headRefName,mergeable,statusCheckRollup,url`.
- If there's no PR, stop.
- If it's already merged, skip to step 5.
- If the base is `develop`, `main` for the develop→main release PR, or `main` in a repo that has no `develop` branch, carry on. Any other base is unexpected: park it in the question batch and don't merge.

## 2. Check the gate (tiered, per the global CLAUDE.md merge gate)

1. **CI.** Every check in `statusCheckRollup` must be SUCCESS. If the repo has no checks, run the test command recorded in the build log or CLAUDE.md, and it must pass. Show the tail of the output.
2. **Tier.** Read `git diff --stat origin/develop...HEAD` and the diff itself, then classify:
   - docs / comments / config / dependency bumps only → no reviewers;
   - code with no logic (UI markup, wiring, renames, model/GPU wrappers) → Miguel;
   - logic-bearing code (parsers, validators, state machines, cache keys, time/money/units math, CLI args) → Dexter + Miguel.
   - When in doubt, take the higher tier.
3. **Reviews.** Run `& "$S\review-status.ps1" -Repo <project folder name> -Branch <branch>`.
   - Each reviewer the tier requires needs a report.
   - Read each latest report's findings. No Critical or High finding may still be open. The verdict column is only a hint, because report formats vary.
   - If a report is missing, stop, name who needs to run, and give them the diff (`git diff origin/develop...HEAD`) plus the changed-file list.
   - **El Gordo isn't in the gate** (his trial ended KILL on 2026-10-15; he's manual-only now). A `-gordo` report, if one exists, is informational: no ledger row, no classification.
4. **Release PR (develop→main).** Since 2026-10-15 (Ricardo: "release = develop") it merges on items 1–3 and 5 alone, in the daytime; **Mortimer is a night audit, not a gate.** Note in the lane's brief which range his next `/bedtime` run should audit (or that it has no logic-bearing code). Murray and Dewey are night squad too and never part of this step.
5. **Mergeable.** `mergeable` must be `MERGEABLE`. If it's conflicting, stop and say so.

## 3. Decide whether to ask. Typing `/merged` (or "merge this") is already Ricardo's yes.

Step 2 has just proven the gate, so a passing PR doesn't need a second approval. Ask only when there's a real decision.

First find the branch's brief: run `& "C:\Users\you\.claude\skills\sync-docs\scripts\brief-path.ps1"` and check whether the file it prints exists. If it does, read only its **Next action** section.

**Merge without asking** (any PR, including develop→main) when every step-2 check passed. The brief question below is settled from the brief itself, or defaults to keeping it. Print one status block, then go straight to step 4: PR number and title, the tier and why, the CI result, each reviewer's latest round and verdict, and what's about to happen.

**Settle the brief without asking** (a worktree is only removed once its branch is merged **and** has no brief left):
- no brief, or its next action is empty, "merge", "done" or "nothing left" → **done**: archive it, and the worktree removes itself after this session;
- its next action names further work on this same branch → **more work**: use `-KeepBrief`, and the brief, its Active Lanes row and the worktree all stay;
- its next action belongs on a *different* branch (a new step) → **done here**: the brief for that lane is written there with `/handoff` (which creates its worktree).

**Hold the merge and put a question in the batch only when**:
- the brief's next action is ambiguous and you can't tell whether this branch has more work. Default to **keep the brief** (`-KeepBrief`), merge anyway, and add *"Is <branch>'s work done?"* to the batch;
- anything in step 2 was unusual: a reviewer finding you judged acceptable, a failing or missing check you're overriding, a diff that's larger or riskier than the tier suggests. This one holds the merge, since it's a gate exception.

A **develop→main release PR** that passed the gate merges like any other (changed 2026-10-03); it no longer needs an explicit yes.

Never ask just to be polite, and never stop a session for one question: park it, keep working, and ask in one batch at the end (see the global "Batch Questions" rule). A routine, fully green PR gets merged.

## 4. Merge

- `gh pr merge <n> --merge`. **Don't** pass `--delete-branch`: it tries to check out develop in this folder, and develop is already checked out in `dev\`.
- `git push origin --delete <branch>`. If it says the branch is already gone, that's fine.

## 5. Bookkeeping

Run `& "$S\merged-finish.ps1" -Pr <n>`, adding `-KeepBrief` when Ricardo said there's more work on this branch. It:
- fast-forwards `dev\`;
- proves the merge landed;
- writes the `claude-merged.json` marker (with `-KeepBrief`: writes none, so nothing treats the lane as finished);
- archives `CURRENT-<branch>.md` (with `-KeepBrief`: keeps it);
- removes the Active Lanes row (with `-KeepBrief`: keeps it);
- logs "merged PR #n" in the history file.

If it refuses ("develop does not contain …"), stop and show why. Don't retry around it.

## 6. The worktree removes itself

Nothing to run. A session can't delete the folder it's running in on Windows, so removal waits for the session to end:

- **Brief archived, plain terminal:** tell Ricardo to exit this session. The `SessionEnd` hook starts a hidden helper that removes the worktree as soon as nothing is using the folder. If something still holds the folder (a terminal that was *started* there, or an open file; a PowerShell `cd` doesn't count), it goes the next time a session starts anywhere in this project. The log is `~\.claude\logs\worktree-reap.log`, and merged-finish also prints a by-hand `remove-worktree.ps1` command if he'd rather.
- **Brief archived, claude-custom:** it closes this tab once the session ends and removes the folder. Tell Ricardo he can close the tab.
- **Brief kept:** say the worktree stays for the remaining work, and that it goes once that work is merged and its brief archived by the next `/merged`.

## 7. Release PR variant (in dev\)

Once step 2 passes (including Mortimer's report), no yes is needed:
- `gh pr merge <n> --merge`
- `git fetch origin main:main`
- `git merge --ff-only origin/develop`

Never delete develop or main.

## Sweep (`/merged --sweep`)

1. Run `& "$S\sweep.ps1" -Project <project folder>`. It's a dry run, so show the table.
2. Explain the `skip-*` rows: they stay put, each with its reason.
3. Don't wait for a yes: it only removes merged, idle worktrees (see item 4). Run `& "$S\sweep.ps1" -Project <project folder> -Apply`, then report what was removed and anything that failed.
4. It never removes the worktree this session is running in, a folder something else is using, or a branch that still has a handoff brief. It never touches a branch without a merged PR, and never forces.
