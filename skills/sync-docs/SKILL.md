---
name: sync-docs
description: "Keep a project's documentation/ folder as a small, current source of truth at minimal token cost: <NAME>_BUILD_LOG.md (current state, capped at 400 lines), <NAME>_HISTORY.md (append-only, grep-only), <NAME>_PLAN.md (frozen), <NAME>_VISUAL_STYLE.md (UI projects), mirrored to the Obsidian vault by script. Use when user says 'sync the docs', 'update the build log', 'set up documentation', 'initialise project docs', 'sync-docs', 'note that…', 'remember that…', 'write that down', or right after a plan-mode session. '/sync-docs <a fact>' records that fact cheaply, without reading anything; a bare '/sync-docs' runs a full checkpoint sync. NOT for agent sync (use /align-agents), NOT for ending a session before /clear (use /checkpoint, which runs this plus /handoff)."
argument-hint: "<a fact to note> | (nothing) for a full sync | focus: <doc or area>"
---

# Sync Docs

Keeps `documentation/` true **without paying for it every time**. The old version re-read every doc on every run, so a sync cost as much as the docs were big (up to ~150k tokens). This version costs roughly what *changed*: scripts do the mechanical work (appending, archiving, mirroring), and the model reads only a small current-state file plus the docs that actually changed.

Scripts live in `C:\Users\you\.claude\skills\sync-docs\scripts\`. Call each one as a single command from the project root (no `cd`, no chaining). All take `-ProjectRoot` (default `.`). Run from a git worktree, they resolve to the main checkout's `documentation/` (the folder is gitignored, so worktrees don't have their own).

## The doc set

| File | Role | How to touch it |
|---|---|---|
| `<NAME>_BUILD_LOG.md` | **Current state.** Canonical, wins any disagreement. Now / Active Lanes / Build State / Standing Decisions / Open Problems. *Active Lanes* has one row per open worktree (branch, folder, status, PR); `new-worktree.ps1` adds it, `/merged` removes it, `set-lane.ps1 -Branch <b> [-Status|-Pr|-Remove]` fixes it by hand. **≤ 400 lines.** | Read whole (it's small), edit surgically |
| `<NAME>_HISTORY.md` | **Append-only record**: decisions, problems → solutions, learnings, changes from the plan, doc changes, archived steps | `add-history.ps1` / `split-build-log.ps1` only. **Grep it; never Read it whole** |
| `<NAME>_PLAN.md` | **Frozen** original plan | Never edit. Grep the Build Sequence table or one step's section; don't read it whole |
| `<NAME>_VISUAL_STYLE.md` | Visual source of truth (**mandatory for UI projects**) | Edit when the design changes |
| satellites (`<NAME>_API.md`, `<NAME>_UI_DESIGN.md`, ADRs, subfolders…) | Depth on one slice; subordinate to the build log | Read only when `sync-start` lists them |
| `handoffs/CURRENT-<branch>.md` | Where the last session on that branch stopped (written by `/handoff`); one per lane of work | `/handoff` owns it |

`<NAME>` is whatever the existing `*_BUILD_LOG.md` is called (`MELODY` in `audio-project/`, `SOUND_LIB` in `sfx-linux/`). Only a brand-new project derives it from the folder name, uppercased with separators removed (`alien-tv` → `ALIENTV`). The scripts resolve it for you: `sync-start` prints it. Never create a literal `PROJECT_PLAN.md`.

## Iron rules (these are where the tokens go)

1. **Never Read `<NAME>_HISTORY.md` whole.** Grep it by step ID or keyword.
2. **Never Read the PLAN whole** after the first run. Grep the step you need.
3. **Read only the docs `sync-start` lists as changed** (plus the build log). Don't open the others "to check".
4. **Never re-type text a script can move.** Archiving, appending and mirroring are script jobs; the model writes only new sentences.
5. **Write each fact once.** A decision goes into history once, not into a changelog *and* a decision log *and* a doc-changes list.
6. **Keep the build log under the cap.** If `sync-start` says `OVER CAP`, compacting comes before anything else.

## Which mode? Read the argument

- **An argument that states a fact** (a decision, a problem and its fix, a learning, a status change), with or without a `note:` prefix, e.g. `/sync-docs we chose SQLite, single user` or "note that A2 is done" → **Mode 1**. Never escalate a fact into a full sync.
- **No argument**, or "sync", "checkpoint", "catch the docs up" → **Mode 2**.
- **`focus: <doc or area>`**, or a request about *which* doc to reconcile → **Mode 2**, reading that doc even if `sync-start` doesn't list it.
- **No `documentation/` folder** → ask the user before *Mode 3*.

## Mode 1: quick note (any time something is worth keeping)

The cheap path. Use it the moment a decision, a problem and its fix, or a learning happens, instead of letting it live only in the conversation:

```powershell
& "C:\Users\you\.claude\skills\sync-docs\scripts\add-history.ps1" -Kind decision -Text "B2: SQLite over Postgres, single user, no server to run"
```

Kinds: `decision`, `problem` (problem → solution → outcome in one entry), `learning`, `change` (divergence from the plan), `doc-change`, `status`, `note`. Several facts of one kind go in one call: `-Text 'first', 'second'`. If a step's status changed, flip it with a script too:

```powershell
& "C:\Users\you\.claude\skills\sync-docs\scripts\set-status.ps1" -Step A2 -Status done
```

(`planned`, `in-progress`, `testing`, `done`, `parked`, `blocked`.) **Read nothing, edit nothing.** No mirror, no reconcile: the next checkpoint does that.

## Mode 2: checkpoint (the default run)

Run it when a step finishes, before a commit, and **always before `/clear`**.

1. **Start:** `& "C:\Users\you\.claude\skills\sync-docs\scripts\sync-start.ps1"`. It marks the sync running (which mutes the doc hook) and prints the build log's size, `OVER CAP` / `MIGRATION NEEDED` flags, and the satellite docs that are `new`, `changed` or `deleted` since the last sync (subfolders included; edits made *during* the last sync show up once more, which is expected). It never lists the build log, history, plan, README or handoffs; a hand-edited plan gets its own `PLAN edited` line. **No `documentation/` folder: stop and ask the user** before scaffolding (*Mode 3*); it may be the wrong folder.
2. **Migrate or compact if flagged** (see *Keep the build log small*).
3. **Read** the build log (whole) and each doc `sync-start` listed, and nothing else. If you already read the build log in this session and nothing else edited it, don't read it again. A `deleted` doc: remove its references from the build log and README.
4. **Update the build log surgically** with `Edit`: advance statuses (🔵 → 🟡 → 🟣 → 🟢, or ⚪ / 🔴), refresh *Now* (current step, next action, blockers), keep each active step ≤ 15 lines, update *Standing Decisions* and *Open Problems*, set **Last synced** to today.
5. **Append to history** with `add-history.ps1`, once per fact from this session that isn't in history yet: decisions, problems → solutions, learnings, `change` entries for divergence from the plan, and a `doc-change` entry for each changed satellite doc. Tried-and-rejected approaches are high-value `learning` entries.
6. **Propagate changed satellite docs.** For each doc listed as changed, work out what changed, then **Grep** the other docs for the concept it touches and fix only the matches. Land the authoritative summary in the build log. Preserve the user's wording in the doc they edited, and never silently delete: mark obsolete content ⚪ Parked or strike it through.
7. **Archive finished steps:** `& "C:\Users\you\.claude\skills\sync-docs\scripts\split-build-log.ps1" -Auto`. It moves every 🟢 / ⚪ step to history verbatim and leaves one-line stubs.
8. **Finish:** `& "C:\Users\you\.claude\skills\sync-docs\scripts\sync-finish.ps1"`. It mirrors every doc and handoff into the vault (skipping unchanged notes), records the sync and clears the running marker. Add `-ExtraTags python, audio` when new tech/domains appeared, and `-Status paused|shipped|blocked` when the project's status changed.
9. **Report in ≤ 5 lines:** steps advanced, history entries added, docs propagated, notes mirrored. Don't paste doc content.

**Inline or subagent?** Before a `/clear`, run it inline: the context is about to be discarded anyway. If you'll **keep working in this session** and the changed docs are large (over ~1,000 lines together), run steps 1–8 in a `general-purpose` subagent on `model: sonnet` so the reads don't pile up in the main context. Give it a delta brief like this, and relay its ≤ 5-line result:

```
Run /sync-docs (checkpoint mode) for <project root>. Follow C:\Users\you\.claude\skills\sync-docs\SKILL.md.
This session: <step IDs and new statuses>
Decisions: <one line each>
Problems → solutions: <one line each>
Learnings: <one line each>
Docs edited: <paths>
Next action: <one line>
Reply in ≤ 5 lines.
```

## Keep the build log small

- **`MIGRATION NEEDED`** (an old-format log with history sections and no history file): run `split-build-log.ps1 -Auto` first. It moves the history sections (Changes from the Plan, Problems & Solutions, Learnings, Decision Log, Document Changes, Changelog, dated `## YYYY-MM-DD` sections) and every finished step to history verbatim. **Act on every `WARNING active …` line it prints:** that step is still live, so give it a Build State entry. It refuses a log with an unclosed code fence: close the fence and re-run. Then add the *Now*, *Standing Decisions* and *Open Problems* sections from `templates.md` if they're missing. A **journal-style log** (nothing but dated `## YYYY-MM-DD` entries) is archived whole and the script warns that no current state is left: grep `<NAME>_HISTORY.md` for the most recent dates, read those entries once, and write the current-state sections from them. Watch for entries marked authoritative or binding, which belong in *Standing Decisions*.
- **`OVER CAP`:** read the build log once and note every active step longer than 15 lines. Move them all in **one** call, `split-build-log.ps1 -Heading '^(R3|R4|R7):'`, which moves their full text to history verbatim and leaves stubs. Then read the log **once more** and `Edit` each stub back into a ≤ 10-line summary with its heading and status (what you read in the first pass is enough to write them). Two reads in total, not one per step. This is a one-time cost per bloated log. `-Heading` only ever matches `###` steps, never a whole section.
- If the project's `CLAUDE.md` still has the old long `<!-- sync-docs:begin -->` block, replace it with the short one from `templates.md`.

## Mode 3: first run (no `documentation/` yet)

1. Find the project root (nearest ancestor with `.git`, `CLAUDE.md`, or a package manifest) and create `documentation/` and `documentation/handoffs/`.
2. **Read `C:\Users\you\.claude\skills\sync-docs\templates.md`**. Templates live there so maintenance runs don't pay for them.
3. Scaffold `<NAME>_PLAN.md` (seed it from a plan-mode plan in `C:\Users\you\.claude\plans\` matching the project, or from a plan the user pasted; this is the only time the plan is written), `<NAME>_BUILD_LOG.md` (Build State seeded from the plan's Build Sequence, every step 🔵 Planned), `<NAME>_VISUAL_STYLE.md` if the project has a UI (`.tsx/.jsx/.vue/.svelte` files, a `components/` dir, or a frontend framework in the manifest; seed from `ui-designer` output if any), and `documentation/README.md`. Add `<NAME>_UI_DESIGN.md` only when the scope clearly needs a separate UX doc. Don't create `<NAME>_HISTORY.md` by hand: the scripts create it on first append.
4. Append the **CLAUDE.md block** and the **`.gitignore` block** from `templates.md` (both idempotent via their markers). The docs stay out of GitHub by default; only `documentation/README.md` is tracked unless the user opts in.
5. Run `sync-finish.ps1` to mirror into the vault.

## Vault mirror (handled by `sync-finish.ps1`)

One-way, `documentation/` → `C:\Users\you\Obsidian-Vault\Tools\VibeCode\<Project>\<Project> — <DocName>.md`, subfolders and handoffs included. The script writes frontmatter with the five baseline tags (`vibecode`, `project/<slug>`, `documentation`, doc type, `status/*`) and at least two wikilinks (`[[VibeCode]]` plus the build log, or the plan and history for the build log's own note). **In the frontmatter it merges and never strips:** tags, links and every other property the user added in Obsidian survive; `-Status` replaces only its own `status/active|paused|shipped|blocked` tag. **The note's body is always replaced by the doc's body**, so inline `#tags` or text typed into the vault note's body don't survive; put those in the doc itself. It refuses to overwrite a note whose `source:` is another project that still exists (two projects with the same folder name), and it skips any file that isn't valid UTF-8 rather than corrupting it. Never copy vault edits back into `documentation/`. Your only job is choosing `-ExtraTags` (plain words like `python`, `audio`) and `-Status`.

## The doc hook

A PostToolUse hook (`scripts\sync-docs-trigger.ps1`) leaves a one-line reminder when Claude edits a satellite doc outside a sync. It's silent for the build log, history, README, handoffs, the vault, during a running sync, and for repeat edits within 45 s per project. **The reminder doesn't mean "sync now"**: the next checkpoint finds the edit on its own, because `sync-start` compares every doc against the state recorded at the last completed sync, so hand edits made in an editor count too.

## Working rhythm (how this saves tokens across a session)

1. **While working:** the moment something's worth keeping, say it ("note that…") or run `/sync-docs <the fact>`. That's **Mode 1**, a few hundred tokens. Keep going.
2. **At a natural break** (step done, before a commit, context past ~150k tokens, switching topics): run **`/checkpoint`**. It runs Mode 2 and then `/handoff`.
3. **`/clear`**, then just say **continue**. A hook loads your branch's brief (`handoffs/CURRENT-<branch>.md`) into the fresh session, which starts from ~10k tokens of focused state instead of the whole old conversation. (Resuming another day in a fresh session: `/pickup`.)

Don't clear after every note. Clearing throws away what the session has already read (code, gotchas), and re-reading it costs tokens. Clear at natural boundaries.

## When not to use

Throwaway scripts or experiments that don't warrant a documentation trail, or when the user only wants a one-off snapshot (use `/handoff`).
