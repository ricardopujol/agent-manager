---
name: brainstorming
description: "Collaborative design loop that turns a fuzzy idea into a design Ricardo has decided: Claude researches and proposes, Ricardo decides. Questions come in rounds (AskUserQuestion, each with a recommendation and its trade-offs), anything visual or interactive is shown as three live alternatives in an Artifact before he picks, and every round ends by asking whether he wants another round. Use when user says 'I want to build X', 'I'm thinking about adding Y', 'help me design Z', 'what's the best approach for…', 'let's brainstorm', 'let's design N', or before any new feature, component, or behaviour change. NOT for debugging (use /diagnose), NOT for writing a step-by-step plan (use /writing-plans), NOT for a formal spec (use /spec-writing) — use this first to settle the design, then hand off."
---

# Brainstorming Ideas Into Designs

Use this before any creative work: features, components, new functionality, behaviour changes.

## Who decides (read this first)

**Design decisions are Ricardo's.** Claude researches, lays out options, recommends one and explains why,
but doesn't pick. That holds unless Ricardo grants design freedom in words ("you decide", "your call",
"you have freedom on X"), and then only for the scope he named. (Set 2026-10-04: Claude is autonomous
on building, reviewing and merging, so the iterations with Ricardo are about design.)

- **A design decision** is anything that changes what someone sees, does, or gets: behaviour, UX, look,
  motion, wording on screen, scope (what's in or out), defaults a user meets, and trade-offs between
  behaviours (safety vs. speed, automatic vs. manual).
- **Not a design decision** (Claude's call, no question needed): how it's built when the behaviour is the
  same. That covers module boundaries, function signatures, test structure, file layout and internal names.
- **Already decided** facts (from the code, the docs, an earlier pick of Ricardo's) aren't asked again,
  but they're **listed** in the round so he can overturn one. Nothing gets decided silently.
- A question Claude can answer by reading the code or measuring isn't a question: answer it.

## The process

### 1. Understand
- Read the project state that matters: the backlog entry, related designs, the code it touches.
- Write down what's already settled (and where it was settled), and what's genuinely open.

### 2. Show it live, then ask (rounds)
**Anything that can be judged by looking at it or using it is shown as three live alternatives first.**
That covers layout, visual style, motion, interaction flow, on-screen wording in context, and data shown
in a panel.
- Build **one Artifact** with **A / B / C** side by side (or tabbed on narrow screens). Make each one
  interactive enough to judge (hover, click, states such as empty, loading, error and busy), and label
  each with its one-line trade-off. Mark the recommended one.
- Load the `artifact-design` skill before writing it (an Artifact's `quickstart` counts). Use realistic
  content from the project, never lorem ipsum. Give Ricardo the link.
- Only behaviour that can't be shown (a storage format, a concurrency rule) skips the artifact. Use an
  `AskUserQuestion` option `preview` (ASCII mockup or snippet) when a picture still helps.

**Then ask the round with `AskUserQuestion`** (at most 4 questions per call):
- **Up to 3 design questions**, ordered by what blocks the most. Each option says what it means and what
  it costs. Put the recommended option first, labelled "(Recommended)", with the reason in its
  description. A question about the artifact names its alternatives ("A: ...", "B: ...", "C: ...").
- **The last question is always "Another round of design questions?"** with these options:
  - **"Yes, another round"**: Claude digs into what the answers opened up and asks again.
  - **"No, write the design"**: anything still open is listed in the design as open, not decided.
  - **"No, you decide the rest"**: design freedom for what's left. Claude decides it and marks each of
    those choices "Claude's call" in the design, so he can overturn one later.
- In the message before the call, give 2–4 lines: what this round decides, what's already settled (one
  bullet per fact, with its source), and the artifact link.
- Read the answers as written, including free text ("Other" and notes). An answer that adds a requirement
  or asks a question is answered in the next round, not ignored.

### 3. Approaches
For the overall shape, propose 2–3 approaches with trade-offs, lead with the recommended one, and let
Ricardo pick (it can be one of the round's questions). Show them live too when they differ visibly.

### 4. Write the design
- Once the rounds end, write the design document: Ricardo's picks (quoted where he gave words), the
  architecture, the components, the data flow, error handling, testing, open questions, and anything
  marked "Claude's call".
- Present the whole design in one pass. Don't ask "does this look right?" as a separate step: the next
  round's question already covers it.
- Don't add design he didn't pick. If writing it surfaces a new design decision, it goes into another
  round (or under open questions if he said "write the design"), never quietly into the doc.

## After the design

- Write the validated design to the project's design doc (and commit it where docs are tracked).
- Go straight to `writing-plans` and then the build; don't ask "ready to implement?".
- **Builders keep the rule.** A design decision found mid-build goes into the lane brief's "Open
  questions" as a design question. The builder may build the recommended option so the lane doesn't idle,
  but **the PR doesn't merge until Ricardo answers**, unless he granted freedom for it. Implementation
  choices (see above) stay with the builder.

## Key principles

- **Ricardo decides design; Claude makes deciding easy.** Good options, honest trade-offs, a clear
  recommendation, nothing decided silently.
- **Show, don't describe.** Three live alternatives beat three paragraphs whenever it can be seen.
- **Rounds, not a drip.** One `AskUserQuestion` call per round, always ending with "another round?".
- **YAGNI ruthlessly.** Propose less; let him add.
- **Answer from the code first.** Only real decisions reach him.

## When not to use

Not for unrelated, low-stakes requests, or for ones a simple direct answer handles better.
