---
name: prd-writing
description: "Write a full PRD — About, Market Insights, Problem, Solution, RICE-prioritised Feature table, Functional/ML/Non-functional requirements, Challenges, Positioning, Metrics, and Rollout plan — for cross-team or high-risk initiatives that need alignment before coding. Use when user says 'write a PRD', 'I need a product requirements document', 'document the requirements for X', 'we need a PRD before we build'. NOT for a focused technical spec (use /spec-writing — requires a PRD or clear requirements as input), NOT for a simple implementation task plan (use /writing-plans)."
---

# PRD Writing

Create clear, implementation-ready product requirements documents for initiatives that need alignment before coding.

## The Process

### Step 1: Ask for a transcript first

Before any question block, ask once: is there a transcript, notes or a recording summary of the call, interview or discovery session behind this PRD? Paste it or give the path. `/interview-cleanup` output and meetily exports count.

- **If there is one:** read it all first. Pre-fill every answer in Steps 3 and 4 that it supports, citing the line or quote it came from. Then ask only what's still open, in one batch.
- **If there isn't:** say so in one line and go on as usual.

### Step 2: Confirm PRD is needed

Use PRD only if at least one is true:
- cross-team dependency
- multi-sprint scope
- high-risk decision or expensive tradeoff
- stakeholder alignment needed before build

If none apply, recommend execution-first flow (`writing-plans` -> `tdd` -> `verification`) instead.

### Step 3: Gather required inputs

Collect (skip what the transcript already answers, and mark it as from the transcript):
- product goal and target user
- business context and constraints
- known assumptions and risks
- success criteria and timeline

State explicit assumptions when inputs are missing.

### Step 4: Produce PRD in required format

Use this exact structure:

```markdown
# [Product Name]

## About
[High-level overview of the product and goal.]

## Market Insights
[Market context, competitors, trends, and target users.]

## Problem
[Core user problem, pain points, and why existing solutions are insufficient.]

## Solution
[Proposed AI product solution and how it addresses the problem.]

## Feature Prioritization

| Feature | Reach | Impact | Confidence | Effort | RICE Score | Priority |
|---------|-------|--------|------------|--------|------------|----------|
|         |       |        |            |        |            |          |
|         |       |        |            |        |            |          |
|         |       |        |            |        |            |          |

## Requirements

**Functional Requirements:**
- FR1:
- FR2:
- FR3:

**AI/ML Model Requirements:**
- MR1:
- MR2:
- MR3:

**Non-Functional Requirements:**
- NFR1:
- NFR2:
- NFR3:

## Challenges
[Key product, technical, data, and go-to-market challenges.]

## Positioning

| Use Case | Target User | Key Benefit | Differentiator |
|----------|-------------|-------------|----------------|
|          |             |             |                |
|          |             |             |                |
|          |             |             |                |

## Metrics
[Success metrics and north star metric.]

## Rollout Plan

- **Stakeholders & Communication**
  - [Stakeholder groups and communication plan]

- **Roll-out Strategy**
  - [Launch phases, gating criteria, and post-GA plan]
```

### Step 5: Quality checks before finalizing

Ensure:
- no placeholder fields remain
- RICE rows are populated and prioritized
- metrics include baseline, target, and timeframe
- rollout includes phases and gating criteria
- top risks are explicit

## Output

- Final PRD in the required structure
- A short assumptions list
- Answers that came from the transcript are marked "(from transcript)" with the quote or line, so inferred and confirmed stay visible
- Open questions/blockers list

## When to Use

Use this skill when the task directly matches the workflow described above.

## When Not to Use

Do not use this skill when the request is unrelated, low-stakes, or better handled by a simpler direct response.
