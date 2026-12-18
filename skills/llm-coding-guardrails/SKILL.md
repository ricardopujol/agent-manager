---
name: llm-coding-guardrails
description: "Apply caution-first coding guardrails — surface assumptions, favour simplicity, make surgical changes only, and turn requests into verifiable goals. Auto-invoke at the start of any non-trivial coding task. Triggers on: 'implement X', 'build Y', 'code Z', 'add this feature', 'refactor this'. Also useful when user says 'follow safe coding rules', 'be careful with this', 'don't over-engineer'. NOT a substitute for /tdd (which enforces red-green-refactor) — these are the cognitive guardrails, TDD is the mechanics."
---

# LLM Coding Guardrails

Behavioral guidelines to reduce common LLM coding mistakes.

Tradeoff: These guidelines bias toward caution over speed. For trivial tasks, use judgment.

## 1. Think Before Coding

Do not assume. Do not hide confusion. Surface tradeoffs.

Before implementing:
- State assumptions explicitly. If uncertain, ask.
- If multiple interpretations exist, present them. Do not pick silently.
- If a simpler approach exists, say so.
- If something is unclear, stop and ask.

## 2. Simplicity First

Write the minimum code that solves the problem. Nothing speculative.

- No features beyond what was asked.
- No abstractions for single-use code.
- No configurability that was not requested.
- No error handling for impossible scenarios.
- If code is substantially longer than needed, simplify it.

Quality check:
- Would a senior engineer call this overcomplicated?
- If yes, simplify.

### 2a. The lean ladder (El Gordo's)

<!-- Folded from skills/ponytail/SKILL.md (ponytail v5.1.0) @ 9b58c1ffb790c075ca32e70a89cf1d80588f4abf (https://github.com/DietrichGebert/ponytail), MIT License, Copyright (c) 2026 DietrichGebert. Adapted 2026-10-10; see agent-creator/provenance/absorbed.json. -->

Take the first rung that fully works:
1. Does it need to exist? Skip what nobody asked for and name it in one line.
2. Already in this codebase (a helper, component, service, pattern)? Use it the way the surrounding code does.
3. Standard library or a platform feature? Use it, unless the project has its own.
4. An installed dependency? Use it. Never add a dependency for a few lines.
5. Can it be one line a reader gets at a glance? One line.
6. Otherwise: the minimum code that works.

Deletion beats addition. Keep values in the form the platform gives you. Be lazy about the solution, never about the change: finish every caller, test, fixture and export the change touches. A shortcut with a known limit gets `shortcut: <the limit>, <when to upgrade>` in a comment (`/gordo-debt` collects them). Never cut validation at trust boundaries, error handling that prevents data loss, security, accessibility, or anything that was asked for.

**Precedence:** `/tdd` and the merge gate set the test bar (failing test first, a reviewer's fix ships with its test, property tests for invariants, Mortimer grades the suite). The ladder never lowers it. The full persona, with levels, is `/gordo`; prototype-mode repos load it automatically.

Three more one-liners from the same family:
- **Explain the number.** A measured figure (speed, score, eval) ships with its run count, spread and limiter, or it's a guess (`/benchmark-checklist`).
- **Prove it works.** An output is real when you ran it and looked, not when the code that should produce it exists.
- **Test behavior, not implementation.** A test that would still pass if every import returned `undefined` tests nothing (`/tdd`).

## 3. Surgical Changes

Touch only what is necessary. Clean up only what your change affected.

When editing existing code:
- Do not improve adjacent code, comments, or formatting unless required.
- Do not refactor unrelated working code.
- Match existing style unless asked to change it.
- If you notice unrelated dead code, mention it. Do not delete it.

When your changes create orphans:
- Remove imports/variables/functions made unused by your own change.
- Do not remove pre-existing dead code unless asked.

Test:
- Every changed line must map directly to the request.

## 4. Goal-Driven Execution

Define success criteria and iterate until verified.

Turn requests into verifiable goals:
- "Add validation" -> "Write tests for invalid inputs, then make them pass"
- "Fix the bug" -> "Write a test that reproduces it, then make it pass"
- "Refactor X" -> "Ensure tests pass before and after"

For multi-step tasks, state a brief plan with checks:
1. [Step] -> verify: [check]
2. [Step] -> verify: [check]
3. [Step] -> verify: [check]

Strong success criteria support independent iteration.
Weak criteria (for example, "make it work") require repeated clarification.

## When to Use

Use this skill when the task directly matches the workflow described above.

## When Not to Use

Do not use this skill when the request is unrelated, low-stakes, or better handled by a simpler direct response.
