# sync-docs templates

Read this file **only** on a first run (scaffolding) or when replacing an outdated CLAUDE.md block. Substitute the real `<NAME>` (project folder name, uppercased, separators removed) and `<Project>` (folder name as-is) everywhere.

## `<NAME>_PLAN.md` — frozen original plan

The header mirrors the `/writing-plans` convention, so a plan-mode plan drops straight in.

```markdown
# <Project Name> — Original Plan (Frozen)

> The **original plan and idea** for this project. This document is **frozen**: `/sync-docs`
> never edits it. How the build diverged is recorded in `<NAME>_HISTORY.md` ([change] entries),
> and where the build is now is in `<NAME>_BUILD_LOG.md`.

**Goal:** <one sentence describing what this builds>
**Architecture (as planned):** <2-3 sentences about the intended approach>
**Tech Stack (as planned):** <key technologies / libraries>
**Authored:** <YYYY-MM-DD>

---

## Build Sequence

Steps are grouped by phase (letter). Steps in the same phase that don't depend on each other can run in parallel (see "Parallel with"). A later phase can't start until its prerequisites are 🟢 Done. Each step is sized for a **single focused context window**.

| Step | Task | Prereqs | Parallel with |
|------|------|---------|---------------|
| A1 | <first task> | — | A2 |
| A2 | <second task> | — | A1 |
| B1 | <task that requires A1> | A1 | B2 |

## Planned Solutions / Scope

### A1: <task name>
- **Intent:** what we plan to do and why
- **Output:** concrete, verifiable deliverables this context window must produce
  - [ ] `path/to/file.ts` — <what it contains / does>
  - [ ] <test suite / observable behavior that proves the work is real>
- **Acceptance:** "done when ___", tied to the spec

## Original Open Questions
- <questions known at planning time>
```

## `<NAME>_BUILD_LOG.md` — current state (living source of truth, ≤ 400 lines)

```markdown
# <Project Name> — Build Log (Current State)

**Plan of record:** `<NAME>_PLAN.md` (frozen) · **Last synced:** <YYYY-MM-DD>

> **History:** decisions, problems and solutions, learnings, changes from the plan, and finished steps live in `<NAME>_HISTORY.md`. Grep it by step ID or keyword; never read it whole.

## Status Legend
🔵 Planned · 🟡 In Progress · 🟣 Testing · 🟢 Done · ⚪ Parked · 🔴 Blocked

## Now
- **Current step:** <ID> — <one line>
- **Next action:** <the very next concrete thing to do>
- **Blockers:** none

## Active Lanes
| Branch | Folder | Status | PR |
|---|---|---|---|

## Build State
### A1: <task name> — 🔵 Planned
- **Approach:** what we're actually doing and why
- **Files:** key paths
- **Output:** ✅ / ❌ per item from the plan's Output checklist
- **Verification:** how it's (or will be) tested
- **Open:** open questions

## Standing Decisions & Constraints
- <decision that still binds current work> (history: grep "<keyword>")

## Open Problems
- <problem> — <status / next attempt>
```

Limits: each active step ≤ 15 lines; "Standing Decisions" ≤ 15 lines; "Open Problems" ≤ 10 lines. Finished steps become one-line stubs via `split-build-log.ps1 -Auto`. *Active Lanes* is maintained by `new-worktree.ps1` and `/merged` (one row per open worktree); don't hand-edit rows except to fix them.

## `<NAME>_HISTORY.md` — append-only

Created automatically by `add-history.ps1` / `split-build-log.ps1`. Never scaffold it by hand. Entries look like:

```markdown
- 2026-09-25 [decision] B2: SQLite over Postgres — single user, no server to run
- 2026-09-25 [problem] B2: WAL file locked under the test runner → solution: close the pool in teardown → fixed
```

Kinds: `decision`, `problem` (write problem → solution → outcome in one entry), `learning`, `change` (divergence from the plan), `doc-change` (a satellite doc changed and why), `status`, `note`.

## `<NAME>_VISUAL_STYLE.md` — mandatory for UI projects

```markdown
# <Project Name> — Visual Style (Source of Truth)

> Visual design source of truth. All UI implementation references this doc.
> **Last updated:** <YYYY-MM-DD>

## Brand & Aesthetic
- **Overall feel:** <1–2 sentences>
- **Reference / inspiration:** <links, Figma, local image paths>

## Color Palette
| Role | Token | Hex | Usage |
|------|-------|-----|-------|
| Primary | `--color-primary` | `#______` | CTAs, key accents |
| Secondary | `--color-secondary` | `#______` | supporting elements |
| Background | `--color-bg` | `#______` | page / app background |
| Surface | `--color-surface` | `#______` | cards, panels, modals |
| Text primary | `--color-text` | `#______` | body copy |
| Text muted | `--color-text-muted` | `#______` | labels, captions |
| Error | `--color-error` | `#______` | validation, alerts |

## Typography
| Role | Family | Weight | Size | Line height |
|------|--------|--------|------|-------------|
| Display | | | | |
| Heading 1 | | | | |
| Body | | | | |
| Caption | | | | |
| Code (mono) | | | | |

## Spacing & Layout
- **Base unit:** <4 px or 8 px> · **Grid:** <columns, max width, gutter>
- **Border radius:** <sm / md / lg / pill> · **Shadow scale:** <light / medium / heavy>

## Component Style Rules
- **Buttons:** <shape, sizes, hover / focus / disabled>
- **Inputs:** <border, focus ring, error state>
- **Cards / surfaces:** <elevation, padding, radius>
- **Navigation:** <style, active states>

## Motion & Animation
- **Durations:** fast 100 ms · normal 200 ms · slow 400 ms
- **Easing:** <entrances / exits> · honor `prefers-reduced-motion`

## Image & Icon Guidelines
- **Icon set:** <Lucide, Heroicons, custom> · **Image style:** <style, aspect ratios>

## Accessibility
- Contrast ≥ 4.5 : 1 for text, ≥ 3 : 1 for large text and UI components; visible focus on every interactive element
```

## `documentation/README.md` — index

List each doc with a one-line purpose: the plan (*frozen original*), the build log (*current state, canonical*), the history (*append-only, grep only*), `handoffs/CURRENT-<branch>.md` (*where the last session on each branch stopped*), plus the status legend. Note that the docs are mirrored to the Obsidian vault and gitignored; this README is the only tracked file in `documentation/`.

## CLAUDE.md block

Append to the project's `CLAUDE.md`. If a `<!-- sync-docs:begin -->` block already exists and differs from this one, replace everything between the markers. Include the VISUAL_STYLE line only for UI projects.

```markdown
<!-- sync-docs:begin -->
## Documentation
Living docs are in `documentation/` (gitignored, mirrored to Obsidian by `/sync-docs`):
- `<NAME>_BUILD_LOG.md`: **current state**, canonical, capped at 400 lines. Read it at the start of work.
- `<NAME>_HISTORY.md`: append-only history. **Grep it; never read it whole.**
- `<NAME>_PLAN.md`: frozen original plan. Grep the step you need; never edit it.
- `<NAME>_VISUAL_STYLE.md`: visual source of truth; read it before UI work.
- `handoffs/CURRENT-<branch>.md`: where the last session on each branch stopped. Read your branch's brief first when resuming.
Record anything worth keeping the moment it happens (`/sync-docs <the fact>`). At a natural break (a step finishes, before a commit, context getting big), run `/checkpoint`, then `/clear` and say "continue".
<!-- sync-docs:end -->
```

## `.gitignore` block

Idempotent: skip if the marker line already exists.

```gitignore
# --- sync-docs (gitignore) ---
# documentation/ is mirrored to the Obsidian vault and kept OUT of GitHub by
# default. Only the index README is tracked. Delete this block to push the docs.
documentation/*
!documentation/README.md
# --- end sync-docs (gitignore) ---
```
