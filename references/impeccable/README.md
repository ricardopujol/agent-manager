# Impeccable playbooks

Read by: Naomi (`ui-ux-tester`). Not a skill: no frontmatter, zero always-on context.
Design judgment on an existing UI (audit it, critique it, make it bolder or quieter, polish it, tell whether it looks AI-generated), carrying the 62 by-eye detector rules Naomi runs; not for building a UI from scratch (`/frontend-design`) or the design-system search (`/ui-ux-pro-max`).

<!-- Adapted from .claude/skills/impeccable/SKILL.md (v4.7.1) @ 3671d50f0ac9a662ce0615e85a256110c9cd720b (https://github.com/pbakaus/impeccable), Apache License 2.0, Copyright (c) Paul Bakaus. Adapted for Ricardo's pipeline 2026-10-25 (launcher, hooks, live mode, native platforms and the new-work flow removed; prose only); see agent-creator/provenance/absorbed.json and provenance/LICENSE-impeccable-Apache-2.0.txt. -->

Design judgment for a UI that already exists: audit it, critique it, then refine it inside the visual world it shipped with. Work as a design director would: a clear point of view, production-grade code, and craft checked on the rendered result, not on intentions.

Upstream, impeccable drives a Rust detector binary, a browser overlay, edit hooks and a live variant mode. None of that is here. This is the prose, and the detector's 62 rules are a checklist you run by eye: [detectors.md](detectors.md). Nothing in this folder runs, and nothing downloads.

Core principles (upstream's, kept):

- Finish the job. No hedging, no shortcuts: the deliverable is complete, except assets the user must provide.
- Scale ambition to the surface's mode (see Modes). Persuade and Experience get full commitment: bold, distinct work with a point of view. On Operate and Read, ambition shows as precision and restraint, and patterns the visitor already knows earn their place.
- Verify by looking at the rendered result at the sizes it ships at, and batch the checks: fix what one look shows before looking again, rather than screenshotting after every tweak.

## Where this sits in Ricardo's pipeline

- **Design is Ricardo's.** These playbooks judge and refine inside the world that shipped. Anything that would change the direction (a new palette, a new type voice, a replaced hero concept, a different scope) is a design question for the batch, with a recommendation, never a decision a playbook makes on its own. Upstream's "redesign replaces" path and its `new-work` flow weren't vendored for that reason: a new surface goes through `/brainstorming` and then `/frontend-design`.
- **The test bar is `/tdd` and the merge gate, never these playbooks.** A polish pass that changes behaviour ships with its test.
- **Questions are batched.** Where a playbook says "ask with AskUserQuestion and wait", write the question down with a default and keep going on whatever isn't blocked; ask once at the end (global rule *Batch Questions*). The one exception is `critique`, whose closing questions are the point of the command: ask them, in one call.
- **Naomi (`ui-ux-tester`) owns the by-eye detector pass.** She walks [detectors.md](detectors.md) over the rendered page and the source and reports rule id plus `file:line`. For the fixed accessibility, forms and performance rule list she uses `~/.claude/references/web-design-guidelines/rules.md`; these playbooks are the judgment layer on top of both.

## Setup

1. Read `PRODUCT.md` and `DESIGN.md` at the project root if they exist (upstream's context files: who the product is for, and the visual system). If they don't, read the project's `documentation/*_VISUAL_STYLE.md` and its design tokens or theme file instead. Don't invent missing context; say what you couldn't find.
2. Pick the mode from the requested surface (see Modes) and load the request's playbook from the Playbooks table. Inspect the target and the incumbent visual truth (a screenshot through the browser tools, or the committed goldens) before editing.
3. Read [reference/craft-floor.md](reference/craft-floor.md) immediately before any UI edit, including small refinements. It carries the quality floor, the absolute bans, and the reflexes no checklist catches. Don't load it for planning-only work.

## How to design

- **The brief wins.** Honor pinned aesthetics, eras, materials, fonts, and palettes even when they conflict with a saturated-pattern warning. Redirecting a clear brief toward your taste is failure.
- **Refinement preserves.** Refinement keeps the incumbent identity, behavior, copy, and everything outside scope. Ask before replacing factual copy or adding claims. Never split the difference into polish on a look Ricardo has decided to discard; that's a redesign, and it waits for his design round.
- **Loaded symbols stay out of the decoration.** A subject's world does not license emblems tied to militarism, supremacy, or hate movements as motifs, badges, or ornament, such as the Rising Sun flag's rays, the Confederate battle flag, or Nazi-era insignia and their stylised variants; reach for that world's neutral forms instead. Content that documents such a symbol as fact stays as it is.
- **Visual authority is evidence, not a filename.** A missing DESIGN.md alone doesn't make a project greenfield; the shipped pages are the system until someone decides otherwise.

## Modes

The mode names what the visitor's success looks like on this surface.

- **Persuade:** the visitor decides and acts; design is the product. Landing pages, marketing, campaigns, pricing. Earn attention and action. Ship real imagery when the brief needs it; follow the committed world, not category habit.
- **Operate:** the visitor completes a task. App UI, dashboards, editors, admin, settings, tools. Scanability, consistency, native expectations, and the real usage scene outrank expression. Brand lives in precise details.
- **Read:** the visitor understands something. Docs, articles, guides, help, changelogs. Structure for comprehension, then make the reading experience worth staying in.
- **Experience:** the visitor is inside the work itself. Portfolios, galleries, showcases. Let the artifact lead from the first viewport; the interface recedes.

Choose the mode from the requested surface, not the product. A tool's landing page is still Persuade; a fashion house's documentation is still Read; a docs index is Read, not Persuade. [reference/operate.md](reference/operate.md) carries the deeper Operate and Read guidance.

## Playbooks

When Naomi runs this, the request names the target (a page, a route, a component) and usually the playbook; `[target]` below is that.

| Playbook | Category | Description | Reference |
|---|---|---|---|
| `audit [target]` | Evaluate | Technical quality checks (a11y, perf, theming, responsive, implementation integrity), scored 0-4 per dimension | [reference/audit.md](reference/audit.md) |
| `critique [target]` | Evaluate | UX design review: Nielsen heuristics scored, cognitive load, personas, priority issues | [reference/critique.md](reference/critique.md) |
| `detectors [target]` | Evaluate | The 62 by-eye rules (AI tells and craft defects), each with how to spot it | [detectors.md](detectors.md) |
| `polish [target]` | Refine | Final quality pass before shipping | [reference/polish.md](reference/polish.md) |
| `bolder [target]` | Refine | Amplify a safe or bland section, in the system's own vocabulary | [reference/bolder.md](reference/bolder.md) |
| `quieter [target]` | Refine | Tone down aggressive or overstimulating designs | [reference/quieter.md](reference/quieter.md) |
| `distill [target]` | Refine | Strip to essence, remove complexity | [reference/distill.md](reference/distill.md) |
| `harden [target]` | Refine | Production-ready: errors, i18n, edge cases, interrupted gestures | [reference/harden.md](reference/harden.md) |
| `animate [target]` | Enhance | Purposeful motion: one authored moment, feedback everywhere else | [reference/animate.md](reference/animate.md) |
| `colorize [target]` | Enhance | Color as hierarchy, meaning and atmosphere, inside the brand | [reference/colorize.md](reference/colorize.md) |
| `typeset [target]` | Enhance | Typography hierarchy, measure, loading | [reference/typeset.md](reference/typeset.md) |
| `layout [target]` | Enhance | Reading order, grouping, rhythm, density | [reference/layout.md](reference/layout.md) |
| `delight [target]` | Enhance | Personality at the moments that earn it | [reference/delight.md](reference/delight.md) |
| `clarify [target]` | Fix | UX copy, labels, errors, empty states | [reference/clarify.md](reference/clarify.md) |

Not vendored, and where that job lives here:

- `shape` (plan before code) → `/frontend-design`, after `/brainstorming`.
- `new-work`, `overdrive`, `craft` (a new visual world, pushing past limits) → a design round with Ricardo; nothing here invents a direction.
- `adapt` (responsive) → `/ui-ux-pro-max` §5 Layout & Responsive, plus the Touch and Safe-area rules in `~/.claude/references/web-design-guidelines/rules.md`; the custom-control gesture checks it carried live on in `harden`.
- `optimize` (UI performance) → `/modern-web-design` Performance, plus the Performance rules in `~/.claude/references/web-design-guidelines/rules.md`.
- `onboard`, `document`, `extract`, `init`, `live`, `generate`, `doctor`, `hooks`, and the iOS/Android references → skipped (launcher-bound, or we don't build native).

Routing:

- **The request names no playbook:** list the playbooks above with a one-line pick of the two or three that fit the target (fresh code → `audit`; a landing page nobody's judged → `critique`; "it looks generated" → `detectors`, then `quieter` or `typeset`; shipping soon → `polish`). Never auto-run one.
- **An explicit or clearly implied playbook:** load its reference and follow it. If two fit, pick the narrower one and say so.
- **Otherwise:** general design work inside the shipped world, with craft-floor read before the first edit.

Every refine playbook hands off to `polish` at its end; run it once, at the end of the whole pass, not after each command.

## Keeping it current

The rules and playbooks are pinned to upstream v4.7.1. `/absorb --check-updates` compares the pinned SHA with upstream; a new rule in `crates/live/assets/antipatterns.json` gets a row in [detectors.md](detectors.md) by hand (prose only; nothing from the clone runs).
