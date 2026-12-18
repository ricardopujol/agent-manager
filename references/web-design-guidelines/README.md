# Web Interface Guidelines checklist

Read by: Naomi (`ui-ux-tester`). Not a skill: no frontmatter, zero always-on context.
Review built UI code against Vercel's Web Interface Guidelines, a fixed rule list (a11y, focus, forms, motion, type, images, perf, i18n, dark mode), reporting findings as `file:line`; not for design direction (the impeccable playbooks, `/frontend-design`).

<!-- Adapted from skills/web-design-guidelines/SKILL.md @ 063bee94c3f4df8453406c830b0a7df0f2860278 (https://github.com/vercel-labs/agent-skills), MIT License as declared in that repo's README (no LICENSE file or copyright line at that SHA), Copyright (c) Vercel. The rules it fetched are vendored in rules.md from vercel-labs/web-interface-guidelines @ 434b7f91364665f2f733b310ec54809bf8f37937, MIT License, Copyright (c) 2025 Vercel Labs. Adapted for Ricardo's pipeline 2026-10-25 (WebFetch replaced by the vendored file); see agent-creator/provenance/absorbed.json. -->

Review built UI files against a fixed rule list and report `file:line` findings. This is Naomi's (`ui-ux-tester`) mechanical checklist for a page that already exists: accessibility, focus states, forms, animation, typography, content handling, images, performance, navigation state, touch, safe areas, dark mode, i18n, hydration, hover states, copy. Design judgment (is it good, is it generic, is it the right direction) is the impeccable playbooks (`~/.claude/references/impeccable/`); a UI that doesn't exist yet is `/frontend-design`.

## How it works

1. Read [rules.md](rules.md) next to this file. It's the vendored copy of upstream's `command.md`. Upstream fetches it from GitHub on every run; we don't, and nothing here touches the network.
2. When Naomi runs this, the request names the target: the files, or a pattern. Read those. If it names none, ask which files as one question with a default: the markup, style and component files changed on the branch (`git diff --name-only develop...HEAD`).
3. Check every rule in rules.md against each file. The rules are terse on purpose; apply them literally (an icon-only button without `aria-label` is a finding, whatever it looks like).
4. Output the findings in the `file:line` format at the end of rules.md: grouped by file, one line per finding, `✓ pass` for a clean file, no preamble. State the issue and the location; skip the explanation unless the fix isn't obvious.

## Scope notes

- The rules assume React/Next.js idioms in places (`onKeyDown`, `priority`, `nuqs`, `suppressHydrationWarning`, Tailwind class names). On plain HTML, Astro, Vue or Svelte, read through to the intent (keyboard handler, fetch priority, URL-synced state, hydration guard, the CSS equivalent) and cite that.
- "Title Case for headings/buttons (Chicago style)" is an English-copy convention. On a Spanish surface (FluxLatam, es-CL) sentence case is the convention; report a Title Case miss there as advisory and let Ricardo decide. Everything else in Content & Copy applies as written.
- Don't fix as you go. Report; the fix is then a change like any other: `/tdd` where behaviour changes, the merge gate, and a design question for Ricardo when a finding would change what someone sees (replacing a marquee, rewording a label).
- Overlap with the impeccable detectors (`~/.claude/references/impeccable/detectors.md`) is deliberate: a few rules appear in both (contrast, `prefers-reduced-motion`, text overflow, `…` vs `...`). Report once, under whichever checklist you're running.

## Keeping the rules current

`rules.md` is pinned to vercel-labs/web-interface-guidelines @ `434b7f91364665f2f733b310ec54809bf8f37937`. `/absorb --check-updates` diffs that SHA against upstream `main`; when it moves, re-vendor `command.md` over `rules.md`, keep the attribution line, and read the diff before trusting a new rule.
