---
name: tdd
description: "Enforce red-green-refactor TDD — write one failing test, watch it fail, write minimal code to pass, watch it pass, then refactor. Iron law: no production code without a failing test first. Use when user says 'implement X', 'add this feature', 'build Y', 'fix this bug', or any time you are about to write implementation code. Also triggers on 'use TDD', 'test-first'. NOT for debugging an existing failure (use /diagnose), NOT for writing the high-level plan (use /writing-plans) — this is the micro-cycle that governs each individual implementation step."
---

# Test-Driven Development (TDD)

Use when implementing any feature or bugfix, before writing implementation code.

## The Iron Law

```
NO PRODUCTION CODE WITHOUT A FAILING TEST FIRST
```

Write code before the test? Delete it. Start over.

**No exceptions:**
- Don't keep it as "reference"
- Don't "adapt" it while writing tests
- Delete means delete

## Red-Green-Refactor

### RED - Write Failing Test
Write one minimal test showing what should happen.
- One behavior
- Clear name
- Real code (no mocks unless unavoidable)

### Verify RED - Watch It Fail
**MANDATORY. Never skip.**
- Run the test, confirm it fails (not errors)
- Failure message is expected
- Test passes? You're testing existing behavior. Fix test.

### GREEN - Minimal Code
Write simplest code to pass the test.
- Just enough to pass
- No extra features
- Don't add behavior beyond the test

### Verify GREEN - Watch It Pass
**MANDATORY.**
- Test passes
- Other tests still pass
- Output pristine (no errors, warnings)

### REFACTOR - Clean Up
After green only:
- Remove duplication
- Improve names
- Extract helpers
Keep tests green. Don't add behavior.

## Why Order Matters

**"I'll write tests after"**
Tests written after pass immediately. Passing immediately proves nothing. Test-first forces you to see the test fail, proving it actually tests something.

**"Tests after achieve same goals"**
No. Tests-after answer "What does this do?" Tests-first answer "What should this do?"

**"Deleting X hours of work is wasteful"**
Sunk cost fallacy. The time is gone. The waste is keeping code you can't trust.

## Red Flags - STOP and Start Over

- Code before test
- Test after implementation
- Test passes immediately
- "I already manually tested it"
- "Tests after achieve the same purpose"
- "This is different because..."

**All mean: Delete code. Start over with TDD.**

## Common Rationalizations

| Excuse | Reality |
|--------|---------|
| "Too simple to test" | Simple code breaks. Test takes 30 seconds. |
| "I'll test after" | Tests passing immediately prove nothing. |
| "Already manually tested" | Ad-hoc ≠ systematic. No record, can't re-run. |
| "TDD will slow me down" | TDD faster than debugging later. |

## Test Behavior, Not Implementation — the `undefined` check

<!-- Folded from pstack/skills/principle-test-behavior-not-implementation/SKILL.md @ d73344bee8cf22e53b9d5f4cf5749d38ba38c174 (https://github.com/cursor/plugins), MIT License, Copyright (c) 2026 Lauren Tan. Adapted 2026-10-10; see agent-creator/provenance/absorbed.json. -->

A test calls the code the way its users do and asserts the result they observe against a literal expected value. Before you keep a test, ask: **would it still pass if every function it imports returned `undefined` (or `None`)?** If yes, it observes no behavior and can't fail for a defect. Rewrite the assertion or delete the test. (This is the cheap, by-hand cousin of what Mortimer measures at the release gate: a test that survives the undefined check usually survives his mutants too.)

Five shapes that still pass when every import returns nothing:
- **Weak or no assertion.** No `expect`/`assert`, or only `toBeDefined`, `toBeTruthy`, `not.toThrow`, `toBeInstanceOf`, `toBeGreaterThan(0)`, `is not None`.
- **Mock or absence only.** Only `toHaveBeenCalled`, `not.toHaveBeenCalled`, `toBeUndefined`, `toEqual([])`, `toHaveLength(0)`, `not.toBe(wrongValue)`.
- **Self-referential.** The expected value comes from the code under test: `expect(f(a)).toBe(f(a))`, `expect(parsed.url).toBe(buildUrl(...))`.
- **Constant pin.** The assertion restates a hand-maintained constant, config default, table row or prompt string: `expect(LIMITS.maxTools).toBe(8)`, `expect(PROMPT).toContain("You are")`.
- **Fixture asserts fixture.** The assertion reads data the test built or computed in `beforeEach`, and the subject never runs inside the body.

The fix: call the subject inside the test body with one concrete input and assert the literal output or the observable effect (`expect(slugify("Hello, World!")).toBe("hello-world")`). For an absence, assert the presence on the other input in the same test. For a constant, test the mechanism that reads it with one input instead of restating the value. For a mock, assert the payload it received or the state after the call, not that it was called. When no such assertion exists, delete the test.

Keep: a test of a relation across a table's rows (a key present in two tables, a parent that exists), a compile-time check in a `*.test-d.ts` file, and a source-grep test that pins a house rule (this pipeline uses them on purpose).

## Verification Checklist

Before marking work complete:
- [ ] Every new function/method has a test
- [ ] Watched each test fail before implementing
- [ ] Each test failed for expected reason
- [ ] Wrote minimal code to pass each test
- [ ] No test would still pass if every import returned `undefined`
- [ ] All tests pass
- [ ] Output pristine (no errors, warnings)

Can't check all boxes? You skipped TDD. Start over.

## When to Use

Use this skill when the task directly matches the workflow described above.

## When Not to Use

Do not use this skill when the request is unrelated, low-stakes, or better handled by a simpler direct response.
