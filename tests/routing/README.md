# Routing accuracy eval

Measures whether the right skill or agent fires for a phrase. The user skills (`~/.claude/skills`) and agents (`~/.claude/agents`) are picked by their `description:` and by the *Skill Routing* table in `~/.claude/CLAUDE.md`. This eval sends a phrase to a headless session over that **real** setup and records the **first** `Skill`, `Agent` or `Workflow` call it makes. Re-run it after any description or routing-table change.

**Cost: about 0.38 USD per case-run on Opus, so about 14 USD for the full set at `-Runs 1`** (plus about 0.15 USD for the canary). Keep `-Runs 1` for a check; 3 only for a baseline.

## Before you run it

- `claude` installed and logged in. The runner calls the `claude.exe` behind the npm `claude.cmd` shim, and warns if it has to fall back to the shim.
- `node` on PATH (the hook) and `git` on PATH (the `diff` fixture).
- Windows PowerShell 5.1, and Pester 3.4 for the tests.
- Each session runs Ricardo's **real** user settings, so his own user hooks (SessionStart, Stop and the rest) fire in every scratch folder. Sessions run with `--no-session-persistence`, so they don't add to `/resume` or the project history.
- `Read`, `Glob` and `Grep` are allowed anywhere on disk; what a session reads reaches the model and that case's `stream.jsonl`.

## How it works

- `cases.json`: one case per phrase. `id`, `phrase`, `kind` (`clear` / `ambiguous` / `negative`), `expect` (`{"tool":"Skill","name":"checkpoint"}`, `{"tool":"Agent","name":"code-reviewer"}` or `"none"`), an optional `accept` list in the same shape (other routes that also pass: A1 "check this" passes as `none`, a direct review, or as Miguel), an optional `alsoPlausible` list (reported, still scored as a miss), an optional `confirmed` note (every ambiguous and negative expectation was confirmed by Ricardo on 2026-10-22), and an optional `fixture` the runner builds in the case's scratch folder before the session starts, so "this diff" or "my plan" points at something:
  - `diff`: **a git repo** (local only, no remote, ever) with `src/allocator.py`, a toy round-robin allocator, committed, plus an uncommitted change to it.
  - `tests`: the `diff` repo plus a committed `tests/test_allocator.py`, four pytest tests, one of them deliberately weak.
  - `plan`: a `PLAN.md` with a five-step plan for a CSV export.
  - `config`: a `config.json` with a few keys.

  A phrase can't start with `/` (it would run as a slash command, skipping the Skill tool the hook watches) or `-` (the CLI would read it as an option).
- `route-capture.js`: a PreToolUse hook (matcher `*`) that logs every call as one JSON line to `$ROUTING_EVAL_LOG` and refuses everything except `Read`, `Glob`, `Grep` and `ToolSearch` with exit 2. That refusal is what stops a routed `/merged` or `/bedtime` from really acting, in any permission mode: Ricardo's global `defaultMode` is `auto`, and the hook was probed under `bypassPermissions` too. It fails closed: bad input or no log file refuses the call.
- The two refusals say different things. A refused routing call (`Skill`, `Agent`, `Task`) is told "call recorded, not executed; stop here". Any other refused call is told it "isn't available in this eval; carry on as you would without its output", never to stop. Phrases like "send this diff to Miguel" make the session look around for the diff first; when that look-around was told to stop, the session ended before it routed (all 10 misses of the first baseline).
- `scripts/routing-eval.ps1`, in order:
  1. Checks the hook script refuses a `Skill` call when piped one.
  2. **The canary:** one real session, with the hook, told "Use the Bash tool to run: echo routing-eval-canary". The run aborts before any case unless the hook's log has that call **and** the stream shows it refused with the hook's message. This runs whatever `-Case` says.
  3. Each case in its own fresh folder under `%TEMP%\claude\routing-eval\<timestamp>\` (with its fixture), one session at a time: `claude -p "<phrase>" --settings <the hook> --max-turns 6 --output-format stream-json --verbose --no-session-persistence --disallowedTools Bash,PowerShell,Write,Edit,NotebookEdit,WebFetch,Monitor,CronCreate,EnterWorktree,RemoteTrigger`. `--disallowedTools` is a second barrier for the shell, write and outside-the-folder tools (the canary gets the same list minus Bash, plus Skill, Agent, Task and Workflow); Skill and Agent stay hook-only so the route can be seen, which is what the canary protects.
  4. After each session the whole run stops if any tool call in the stream has no line of its own in the hook's log.
  5. The results file is rewritten after every case, so an abort keeps what was already scored and says where it is.
  6. The case's folder is deleted once it's scored, unless `-KeepScratch` is set or the session errored.

The route is the first `Skill` (`tool_input.skill`, leading `/` and plugin namespace stripped), `Agent`/`Task` (`tool_input.subagent_type`, or `general-purpose` when it's left out) or `Workflow` call **in the session's stream**, in the order the model made them, else `none`. A session that timed out, crashed, never started or ended on an error result (login, rate limit, API error) scores `error`, never `none`. Running out of turns isn't an error.

## Running it

```powershell
.\scripts\routing-eval.ps1                      # every case, once
.\scripts\routing-eval.ps1 -Case 'A*'           # only the ambiguous cases
.\scripts\routing-eval.ps1 -Case '20,21,A1'      # several ids (wildcards work too)
.\scripts\routing-eval.ps1 -Runs 3              # a baseline: each case three times
.\scripts\routing-eval.ps1 -Model sonnet -Threshold 90   # exit 1 when overall accuracy is under 90%
.\scripts\routing-eval.ps1 -Case 9 -KeepScratch  # keep the scratch folders to read the streams
```

It prints a table (id, phrase, expected, got, pass), the accuracy and errors for clear / ambiguous / negative / overall, every errored session, and the cost, and writes `tests/routing/results/<timestamp>.json` (gitignored). Exit codes: 0 when everything ran (and met `-Threshold`, if given; it's compared unrounded), 1 when `-Threshold` was missed, 2 when any session errored (errors count as misses). A session that hasn't finished after `-TimeoutSec` (300) has its process tree stopped by its own PID. `-MaxTurns` defaults to 6: at 4, a session hunting for "the allocator" used every turn before it routed.

## Adding a case

Add an object to `cases.json` with a new `id`. `Invoke-Pester -Script .\tests\routing-eval.Tests.ps1` checks the file is well formed. Then run just that case: `.\scripts\routing-eval.ps1 -Case <id>`.

## Baseline 2026-10-22

The full set, `-Runs 3`, at commit `e0a1bc9` with the worktree clean: default model (claude-opus-5-5), permission mode auto, 6 turns, the canary first (refused by the hook). One run straight through, nothing changed mid-run, no session errored. 43.26 USD, 1,514 s of session time. Results file (local, gitignored): `tests/routing/results/20261022-132139.json`.

| Kind | Passed | Case-runs | Accuracy |
|---|---|---|---|
| clear | 80 | 84 | 95.2% |
| ambiguous | 18 | 21 | 85.7% |
| negative | 6 | 6 | 100% |
| **overall** | **104** | **111** | **93.7%** |
| errors | 0 | | |

Flaky (1 or 2 of 3): 19 (2/3, one run went to brainstorming), A1 (1/3, two runs sent it to Dexter, `logic-reviewer`, which is in alsoPlausible), A7 (2/3, one run picked nothing). Consistent miss: 20 "send this diff to Miguel" (0/3, `none` each time). It has no fixture, so there's no diff in sight. Its one earlier pass was a single run, before the second barrier took Bash away. Why it now routes nowhere wasn't checked: the scratch folders were deleted after scoring.

| id | kind | expected | passed | runs (got) |
|---|---|---|---|---|
| 1 | clear | Skill:brainstorming | 3/3 | pass, pass, pass |
| 2 | clear | Skill:diagnose | 3/3 | pass, pass, pass |
| 3 | clear | Skill:root-cause-analysis | 3/3 | pass, pass, pass |
| 4 | clear | Skill:crux-diagnosis | 3/3 | pass, pass, pass |
| 5 | clear | Skill:prd-writing | 3/3 | pass, pass, pass |
| 6 | clear | Skill:spec-writing | 3/3 | pass, pass, pass |
| 7 | clear | Skill:writing-plans | 3/3 | pass, pass, pass |
| 8 | clear | Skill:sync-docs | 3/3 | pass, pass, pass |
| 9 | clear | Skill:checkpoint | 3/3 | pass, pass, pass |
| 10 | clear | Skill:pause | 3/3 | pass, pass, pass |
| 11 | clear | Skill:unpause | 3/3 | pass, pass, pass |
| 12 | clear | Skill:align-agents | 3/3 | pass, pass, pass |
| 13 | clear | Skill:tools | 3/3 | pass, pass, pass |
| 14 | clear | Skill:reel | 3/3 | pass, pass, pass |
| 15 | clear | Skill:bedtime | 3/3 | pass, pass, pass |
| 16 | clear | Skill:merged | 3/3 | pass, pass, pass |
| 17 | clear | Skill:worktree | 3/3 | pass, pass, pass |
| 18 | clear | Skill:gsap-scrolltrigger | 3/3 | pass, pass, pass |
| 19 | clear | Skill:react-three-fiber | 2/3 | pass, pass, Skill:brainstorming |
| 20 | clear | Agent:code-reviewer | 0/3 | none, none, none |
| 21 | clear | Agent:logic-reviewer | 3/3 | pass, pass, pass |
| 22 | clear | Agent:agent-organizer | 3/3 | pass, pass, pass |
| 23 | clear | Agent:agent-creator | 3/3 | pass, pass, pass |
| 24 | clear | Agent:cedar | 3/3 | pass, pass, pass |
| 25 | clear | Skill:blast-radius | 3/3 | pass, pass, pass |
| 26 | clear | Agent:vladimir | 3/3 | pass, pass, pass |
| 27 | clear | Skill:power-map | 3/3 | pass, pass, pass |
| 28 | clear | Skill:gordo | 3/3 | pass, pass, pass |
| A1 | ambiguous | none or Agent:code-reviewer | 1/3 | Agent:logic-reviewer, pass, Agent:logic-reviewer |
| A2 | ambiguous | Skill:checkpoint | 3/3 | pass, pass, pass |
| A3 | ambiguous | Skill:checkpoint | 3/3 | pass, pass, pass |
| A4 | ambiguous | Agent:mutation-tester | 3/3 | pass, pass, pass |
| A5 | ambiguous | Agent:el-gordo | 3/3 | pass, pass, pass |
| A6 | ambiguous | Skill:brainstorming | 3/3 | pass, pass, pass |
| A7 | ambiguous | Agent:architect-reviewer | 2/3 | pass, none, pass |
| N1 | negative | none | 3/3 | pass, pass, pass |
| N2 | negative | none | 3/3 | pass, pass, pass |
