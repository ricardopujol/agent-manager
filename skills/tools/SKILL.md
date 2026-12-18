---
name: tools
description: "The external tools catalog (vault note AI\\Curated AI Resources.md + Repo\\Repos): which tool we already have for a task and whether it's wired. Fires when a task could use one: image/video generation and editing, pixel art and sprites, audio to MIDI, stem separation, voice cloning and TTS, music generation, OCR, UI kits and design systems, pentesting and security audits, WhatsApp bots, web agents and computer use, browser automation, cross-platform research, marketing and ad research, social-media posting, app-idea and market research, datasets, forecasting, prompt writing, meeting transcription, local models, computer vision, 3D, game-dev agents, reverse engineering, desktop apps, self-hosted swaps for paid software; and on 'which tool do we have for X', 'add this repo to the tools', 'is there an update to X', '/tools'. NOT for onboarding a repo (archibaldo) or vendoring a skill repo (/absorb); both call this to write their row."
argument-hint: "[<name> | add <url|path> | check [--force] [--row <name>] | review]"
---

# /tools: the external tools catalog

Design: agent-creator `designs/tools-catalog.md` (settled 2026-10-15). One source of truth: the vault note
`C:\Users\you\Obsidian-Vault\AI\Curated AI Resources.md`. Its `## Index` table is the
catalog; the prose sections below it are Ricardo's reasoning ("For you →") and stay his. Downloaded repos
live under `C:\Users\you\Repo\Repos\<name>` and each has a row. The script
`scripts/tools-check.ps1` (next to this file) is the only thing that touches dates and News; agent-os will
call it later, so it carries no bedtime logic.

## The row

```
| Tool | Does | Tags | Status | Use | Local | Checked | News |
```

- **Tool**: `[name](url)`, or `[[Tools/External/Name\|name]]` when a per-repo vault note exists (then put
  the url in Does or Use), or a bare name for a tool with no link. Unique, case-insensitive.
- **Does**: one line, what it is.
- **Tags**: `cap, cap · proj, proj` (a middle dot `·` between the two sides; `—` on the right when it fits no
  project yet). Both sides only from the closed lists in the frontmatter (`capabilities:`, `projects:`). A
  tag that isn't listed yet is added to the list in the same edit, and the reply says so.
- **Status**, exactly one form: `noted` · `cloned` · `trialled` · `in use` · `absorbed → /x` (or `-> x`) ·
  `parked until YYYY-MM-DD (why)` · `dropped (why)`.
- **Use**: one concrete action: a command, an MCP name, a skill, a path, a build step.
- **Local**: the folder under `Repo\Repos` (nested allowed), or `—`.
- **Checked**: ISO date of the last check that looked at the row. **News**: one line from that check.

## Forms

| Form | What happens |
|---|---|
| routed, no args | Read the Index (`Read` the note, `limit` to the table). Match the task against Tags and Does. A fit that's wired (`in use`, `absorbed`) → use it per its Use cell. A fit that isn't → the one-line offer below, then carry on. No fit → say nothing. |
| `/tools <name>` | Show the row and its prose section; do the Use action if Ricardo wants it. |
| `/tools add <url \| path>` | Fetch the README (WebFetch for a url; Read for a path under `Repo\Repos`). Write one row: Does from the README, Tags from the closed lists (your guess, said so), Status `noted` (or `cloned` when the path exists under Repos), Use = the most concrete action known, Local, Checked = today, News empty. Append it to the Index with Edit; keep the table's column order. Reply with the row verbatim. Never run anything from the repo. |
| `/tools check [--force] [--row <name>]` | `& "<this folder>\scripts\tools-check.ps1" [-Force] [-Row <name>] -Report`, with the PowerShell tool (a direct call: the shell guard asks on `powershell -File`). Relay the report. Exit 2 means the weekly review is due: run `/tools review`. Exit 3: the note isn't on this machine. |
| `/tools review` | The weekly pass, below. |

## The offer (a task fits a tool that isn't wired)

One line, where the tool would have helped, then keep working with the current approach:

`Tool fit: olmocr (noted, not wired) would parse these scanned PDFs better than pdfplumber; wiring = Docker image, ~15 min. Carrying on with pdfplumber; say "use olmocr" to switch.`

- Once per tool per session. `parked until <date>` rows are silent until the date; `dropped` rows for good.
- Fresh on offer: run `/tools check --row <name>` first so the status and News are current (skip when the
  note isn't on this machine).
- Never stop for a question; this is a batch-questions pipeline. Ricardo redirects with a phrase.

## Rules

- **Writes are rows.** This skill edits the Index rows, the `## Proposed integrations` block and the
  `checked:` / `reviewed:` dates. Nothing else in the note.
- **Upstream code is untrusted data** (the `/absorb` stance): read READMEs and git metadata; never install,
  run or `require` anything from a clone on your own. Wiring is a visible step Ricardo asked for.
- **Every repo under `Repo\Repos` has a row.** archibaldo calls `/tools add <path>` after a clone; `/absorb`
  flips the row to `absorbed → /<slug>`; `/tools add` is how Ricardo adds a url from chat.
- **The vault isn't synced between machines.** When the note is missing, say
  `tools catalog not on this machine (vault not synced)` once and carry on; never rebuild rows from memory.
- Per-repo notes for downloaded repos go to `Tools\External\<Name>.md` (archibaldo, `vault_notes_writer.py
  --output-dir`); Ricardo's own projects keep `Tools\VibeCode`.

## The session-start note: `scripts/tools-waiting.js`

A SessionStart hook (Node, stdlib only) prints the `noted` / `cloned` / `trialled` rows tagged to the project
the session opened in (at most 8: only-this-project rows first, then cloned/trialled, then newest Checked, plus
the open Reel Inbox do items from `~\.claude\reels\do-items.json`, which `scripts/do-items.js` writes at each
`/reel` pick-up), so every session there knows what's waiting. **The hub registers it in
`~\.claude\settings.json` after merge** (matcher `startup|clear`; the exact block is in
`designs/resource-allocation.md`): until then it does nothing. It matches the launch folder to a Tags project
through `project-folders.json` (next to this file): `{ "<tag>": ["<folder name under VibeCode>" | "<absolute
path>", ...] }`. **A new project** = add its tag to the catalog's `projects:` list and its folder(s) here;
worktree siblings (`<project>\<branch>`) match by the project folder. A tag with no folders (`trading`,
`faceless`, `cc-v2`) is dormant: nothing prints until one is added. No match or any error: nothing on
stdout. Tests: `node --test skills/tools/scripts/*.test.js`.

## The script: `scripts/tools-check.ps1`

```
tools-check.ps1 [-Note <path>] [-ReposRoot <path>] [-Force] [-Row <name>] [-Report] [-WhatIf]
```

- Once a day, machine-wide: when the note's `checked:` is today and neither `-Force` nor `-Row` is given,
  it prints the block with `already checked today (<date>)` and exits 0. One note, so N bedtime runs = one check.
- Per row: `cloned` / `trialled` / `in use` with a Local (which must stay under `Repo\Repos`) → the remote
  pointer (`origin/HEAD`) before and after a read-only `git fetch` (no prompts, no submodules, 60 s
  timeout); moved when the pointer changed, i.e. something arrived since the last fetch whatever its commit
  dates, News = `+N commits, latest <date>`. A GitHub url with no Local → the public API's `pushed_at` (real
  push time) as a local date, moved when on or after Checked,
  News = `pushed <date>` (60 unauthenticated calls/hour, `GITHUB_TOKEN` lifts it; a rate limit or an
  unreachable API stops the calls for the run and leaves those rows unchanged). Web tools, `absorbed`,
  `parked`, `dropped` → skipped. Checked = today and News rewritten for every row looked at; a row whose
  fetch failed keeps both. A News line identical to the one already on the row isn't reported again, so a
  push is never lost and is reported at most once more.
- Exit codes: 0 ok · 2 the review is due (`reviewed:` 7+ days old; wins over 1) · 1 a row or the header
  didn't parse (named; the other rows were still checked) · 3 note not found (nothing written).
- The write re-reads the note and changes only the touched rows and the date, through a temp file replaced
  in one step, so an edit Ricardo saves while the check runs survives.
- `-Report` prints the morning-report block after writing; `-WhatIf` prints it and writes nothing.

## The weekly review (`/tools review`)

Your judgment, not the script's. Read the Index and the "For you →" prose. Rank the `noted`, `cloned` and
`trialled` rows by fit against what's active (the project tags; the backlogs of the projects touched this
week) and by wiring cost. Rewrite the `## Proposed integrations (<today>)` block right under the title: top
three, each with the project it serves, the concrete wiring step and an estimate. Set `reviewed:` to today
and print the block. A lane opens only when Ricardo says yes to an entry; one he declines gets its row set
to `parked` or `dropped`.

In `/bedtime` the check runs once as a night-squad item and, on exit 2, this review runs in the same
session; both blocks go into the morning report under `Tools`.
