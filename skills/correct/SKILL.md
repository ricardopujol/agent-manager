---
name: correct
description: "Find the mistakes agents keep repeating in this repo and make each one impossible: architecture first, then types, then a lint or hook whose error names the fix, then a test, and a CLAUDE.md rule last. Prove each check fails on a real past mistake. Use for '/correct', 'agents keep doing X', 'this keeps happening', 'make this mistake impossible', or after Ricardo corrects the same thing twice. NOT /diagnose (one bug) and NOT /root-cause-analysis (one incident): this is the class of mistake, fixed at the highest level that works."
---

<!-- Adapted from pstack/skills/correct/SKILL.md @ d73344bee8cf22e53b9d5f4cf5749d38ba38c174 (https://github.com/cursor/plugins), MIT License, Copyright (c) 2026 Lauren Tan. Adapted for Ricardo's pipeline 2026-10-10 (Cursor-specific references removed); see agent-creator/provenance/absorbed.json. -->

# Correct

Ricardo keeps correcting agents in this repo for the same mistakes. Change the repo so the next agent can't make them.

Assume every contributor is an agent that sees only the files it opened, copies the nearest example, and takes the shortest path that compiles. Design the repo so a change that looks right from one file is right for the whole repo.

## Why this exists here

Today almost every lesson in this pipeline is encoded as prose: a CLAUDE.md rule with a date and a "set after X happened" note, or a reviewer finding cited in a comment. That's the lowest rung below. Prose is right for judgment calls; for a mechanical mistake it's a reminder that nothing fails when an agent skips it. The 2026-08-02 principle in Paris's gap log says the same from the other side: prefer a CI check that makes a bug class unrepresentable over a reviewer who keeps re-checking for it by hand.

## Find the mistake classes

Read recent commits, reverts, review reports (`C:\Users\you\.claude\reviews\<repo>\`), the project CLAUDE.md's dated rules, the build log, and comments that explain workarounds or cite a reviewer finding. Group the mistakes into classes. A class counts once it has happened twice.

## Fix each class at the highest level that works

1. **Eliminate it with architecture.** Give each piece of state one owner and each task one supported way. Hide internals so the wrong import fails. Replace hand-synced lists with one source of truth. Delete old ways and dead code an agent would copy.
2. **Enforce it with types so the bad state can't be written.** If bad code still compiles, add a lint, a CI check, or a Claude Code hook whose error names the file, type or function to use instead. If the pattern is already common, fail only when a change adds more. (This repo's own-worktree guard hook is the house example: a refused Edit names the rule.)
3. **Test the behavior.** Fix or delete any test that would still pass if every function it calls returned nothing (`/tdd`'s "would it pass if every import returned undefined?" check).
4. **Write docs or CLAUDE.md rules last, only for judgment calls.** Nothing fails when an agent skips them.

## Fix and prove

Fix the most frequent classes now, one commit each, under the merge gate like any change. Prove each new check fails on a real past mistake: check out or replay the offending commit and run the check against it; paste the failure. Run the same command locally and in CI. Exceptions go on the offending line with a reason, an expiry date and Ricardo's approval.

## Keep the rule table

Keep a table in the project's CLAUDE.md, "Rules and what enforces them", pairing each rule with its enforcement (architecture / type / lint / hook / test / prose). When Ricardo corrects you, fix the mistake and add the rule. If the rule was already there and nothing enforces it, that's a repeat, so fix it at the highest level in the same change. Drop a rule once its mistake can't happen.

**Reply:** each class with its evidence, the level you picked, why a higher level didn't work, and the full path of every file changed; then the call to action.
