---
name: gordo-debt
description: "List every `shortcut:` comment (El Gordo's deliberate deferrals; older code may say `ponytail:`) as a debt ledger with its ceiling and upgrade trigger. One-shot, read-only, changes nothing. Use for 'gordo debt', 'what did El Gordo defer', 'list the shortcuts', '/gordo-debt', and as the FIRST step of a prototype's hardening pass at graduation (the ledger is the input list). NOT a dead-code sweep (Murray) and NOT a doc audit (Dewey)."
---

<!-- Adapted from skills/ponytail-debt/SKILL.md (ponytail v5.1.0) @ 9b58c1ffb790c075ca32e70a89cf1d80588f4abf (https://github.com/DietrichGebert/ponytail), MIT License, Copyright (c) 2026 DietrichGebert. Renamed and adapted for Ricardo's pipeline 2026-10-10; scan command carried over from 09c434ab73ca43761c5d8b0c5d341926c2fba710 on 2026-10-25; see agent-creator/provenance/absorbed.json. -->

# El Gordo's debt ledger

Every deliberate shortcut taken under `/gordo` is marked with a `shortcut:` comment naming its ceiling and upgrade path (older code may say `ponytail:`). This collects them into one ledger so a deferral can't quietly become permanent.

## Where it sits in the pipeline

- **Prototype graduation.** When Ricardo graduates a `Mode: prototype` repo and picks the hardening pass, run this first: the ledger is the list Dexter and Miguel review against, and each row is either upgraded (with its test) or re-affirmed with a fresh trigger.
- **Any time.** A one-shot read of what's been deferred, before a release or a refactor lane.

## Scan

Grep the repo for comment markers, skipping `.git` and everything the `.gitignore` files ignore (dependencies, build output, caches, `documentation/`, in any stack):

```
git grep --no-index --exclude-standard -nE '(#|//|/[*]|<!--|--) ?(shortcut|ponytail):'
```

(The Grep tool with pattern `(#|//|/\*|<!--|--) ?(shortcut|ponytail):` does the same, since it honours `.gitignore` too; add other comment prefixes if the stack needs them. In a repo whose `documentation/` isn't gitignored, add `-- ':!documentation'`.) If Ricardo names his own marker word (`/gordo-debt TODO`), grep for that word instead.

Each hit is one ledger row. The comment prefix keeps prose that merely mentions the convention out of the ledger. Skip hits that aren't a deferral, like a note about a keyboard shortcut.

## Output

One row per marker, grouped by file, with the full absolute path on EVERY row:

`<file>:<line>, <what was simplified>. ceiling: <the limit named>. upgrade: <the trigger to revisit>.`

**Absolute path rule (mandatory).**
- Get the repo root with its own call (`git rev-parse --show-toplevel`). Join that root with each hit's repo-relative path, so a row reads `<root>/src/server.js:3, ...`.
- Write the complete string out in every row. Do NOT use a `<base>` placeholder, a separate 'Base path:' header with relative rows, or a bare relative path like `lib/fmt.js:1`. A file-name group header is fine, but each row below it still starts with the full absolute path.
- Use one separator style throughout. Convert a Git Bash path such as `/c/Users/...` to `C:/Users/...`, which is still absolute. Keep forward slashes inside rows.
- Before sending, check that every row begins with a drive letter or `/`.

The convention is `shortcut: <ceiling>, <upgrade path>`, so pull the ceiling and the trigger straight from the comment. For an owner per row, add `git blame -L<line>,<line>`. This is optional. If the call is denied or unavailable, leave it out and do not mention it. Never let it displace the absolute-path rule or the closing count line.

Flag the rot risk: any marker that names no upgrade path or trigger gets a `no-trigger` tag; those are the ones that silently rot.

End with `<N> markers, <M> with no trigger.` Nothing found: `No shortcut debt. Clean ledger.`

## Boundaries

Reads and reports only, changes nothing. To persist it, Ricardo asks and it's written to `documentation/GORDO-DEBT.md` (full path stated). One-shot: it doesn't stay active.
