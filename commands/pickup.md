---
description: Resume work from this branch's handoff brief (documentation/handoffs/CURRENT-<branch>.md), reading only what it lists.
argument-hint: (optional) a different focus for this session
---

Resume the work a previous session handed off, spending as few tokens as possible on re-orientation. (Right after `/clear` this runs by itself: a hook loads the brief, so the user only says "continue". Use this command when resuming in a fresh session, e.g. the next day.)

1. Run `& "C:\Users\you\.claude\skills\sync-docs\scripts\brief-path.ps1"` and read the brief at the path it prints: the one for **this branch** (`documentation/handoffs/CURRENT-<branch>.md`), never another branch's or project's. If it doesn't exist, say so, list the other `CURRENT-*.md` briefs in `documentation/handoffs/` so the user can pick a lane, and stop.
2. Read `documentation/<NAME>_BUILD_LOG.md`, but only its **Now** section and the entry for the step the brief names (use the line ranges if given; otherwise Grep for the step ID and read around it).
3. Read **only** the files under "Read first". Don't explore further until the work needs it. **Don't read `<NAME>_HISTORY.md` or the PLAN whole**; Grep them if a question comes up.
4. Check that reality matches the brief: nothing major changed since it was written (`git log --oneline -5`). Other lanes may have updated the shared build log; that's expected.
5. Reply in ≤ 6 lines: the step, where it stands, the next action you're about to take, and any mismatch you found. Then start on the next action unless something in step 4 needs a decision.

If the user passed an argument (`$ARGUMENTS`), treat it as this session's focus and say how it relates to the handed-off next action.

While working, record anything worth keeping with `/sync-docs note: …` as it happens. Run `/sync-docs` then `/handoff` at the next checkpoint.
