---
name: ost-intake
description: "Collect and normalise the four required inputs for OST work — business outcome, journey nodes, interview transcripts/snippets, constraints — before running /opportunity-solution-tree. Use when user is about to build an OST but inputs are raw, incomplete, or solution-flavoured. Triggers on: 'let's start the OST', 'I want to run an OST session', 'I have interviews ready for OST'. Run this FIRST in the OST workflow; after /ost-intake run /opportunity-solution-tree; then /ost-target-selection."
---

# OST Intake

Collect high-quality, normalized inputs for OST work.

## Instructions

### Step 1: Parse existing context first
- Use provided context before asking questions.

### Step 2: Collect four required fields
- `business_outcome`
- `journey_nodes_as_list` (JSON array of moments)
- `interview_transcripts_or_story_snippets`
- `constraints_or_principles` (or `None stated`)

### Step 3: Normalize quality
- Reframe solution-flavored outcomes into measurable outcomes.
- Reframe feature-like nodes into moments in time.
- Add minimal attribution to transcript snippets when possible.

### Step 4: Ask only missing critical questions
- Ask concise questions only for missing required inputs.
- Stop when all four fields are complete and clear.

## Output

- Final normalized values for all four required fields.

## When to Use

Use this skill when the task directly matches the workflow described above.

## When Not to Use

Do not use this skill when the request is unrelated, low-stakes, or better handled by a simpler direct response.
