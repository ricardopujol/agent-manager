# Social media reference

Read by: growth-engineer (Marcos), content-marketer, and any session writing or analysing social posts in style-notes, viral, social-autopost, agency-app, agency-site, review-loop and portfolio-site. Not a skill: no frontmatter, zero always-on context.
Platform limits and norms for writing a post, and a method for judging which posts work. Not a voice, not a writer, not a hook library.

<!-- Adapted from blacktwist/social-media-skills (skills 1.0.0 to 1.2.0) @ 4f85b07069983b3b0b9bbe6519fed7017edcce81 (https://github.com/blacktwist/social-media-skills), MIT License, Copyright (c) 2026 Social Media Skills Contributors. Adapted for Ricardo's pipeline 2026-11-11; see agent-creator/provenance/absorbed.json. -->

## The evidence file wins

`C:\Users\you\vibecode\style-notes\documentation\04_PUBLIC_VOICE_RESEARCH.md` is the evidence this folder has to agree with. Wherever the two disagree, the research file wins. Upstream's numbers are vendor guidance with no sources. Treat every number here as "unsourced, verify before relying on it", and never present one as proven.

## What's in each file

| File | What it holds | Upstream source |
|---|---|---|
| [platform-specs.md](platform-specs.md) | Per-platform character limits, truncation points, link placement, hashtag norms, caption and alt-text fields, and where the native analytics live. LinkedIn, X, Threads, Bluesky, Facebook, Instagram, TikTok, Pinterest and YouTube. | `post-writer-sms`, `caption-writer-sms`, `platform-strategy-sms`, and the "Platform Native Analytics" table from `tools/REGISTRY.md` |
| [pattern-analysis.md](pattern-analysis.md) | How to judge what's working: sample-size minimums, the seven dimensions, the recency-bias flag, reach versus resonance, gaps framed as experiments, and the Do More / Do Less / Experiment report. Aligned with the research's test method. | `content-pattern-analyzer-sms`, plus parts of `performance-analyzer-sms` and `optimization-advisor-sms` |

## Where it helps

- **style-notes:** only the analysis method, for the "real results later" half of proof. Nothing here touches the voice itself.
- **viral:** the TikTok, Shorts and Instagram caption specs, and the analysis method for its 30-post test. The hook type names in `pattern-analysis.md` can label its `hook_id` log.
- **social-autopost:** the Instagram caption specs as a cross-check against its output gate, and the LinkedIn specs for its LinkedIn lane.
- **agency-app, agency-site, review-loop, portfolio-site:** client or project social work, through Marcos and content-marketer.

## What was left out, and why

- **The writer skills** (`post-writer-sms`, `thread-writer-sms`, `caption-writer-sms` as a writer, `carousel-writer-sms`, `content-repurposer-sms`). They format LinkedIn as a line break every 1 or 2 sentences, end every post with a CTA question or "DM me [word]", add 3 to 5 hashtags, and their example posts are broetry with arrows and dashes. The research names broetry as the most generic LinkedIn voice, and LinkedIn names "comment to agree" prompts and irrelevant hashtags as engagement bait. Only their platform facts were kept.
- **The hook skill** (`hook-writer-sms`). It's a library of contrarian, bold-claim and confession openers with invented performance claims like "3x more comments". That's the generic, engaging style Ricardo said he doesn't want. Its pattern names survive only as labels for analysis, never as a recipe.
- **The voice capture skill** (`social-media-context-sms`). It's a weaker duplicate of style-notes.
- **Strategy, calendar and growth skills** (`content-strategy-sms`, `content-calendar-sms`, `audience-growth-tracker-sms`). They overlap content-marketer and Marcos.
- **BlackTwist.** Every upstream skill routes to the vendor's paid BlackTwist MCP, whose tools publish, edit, delete and schedule posts on the user's accounts. That's an outward-facing path, so all of it was stripped: no tool names, no "Path A", no scheduling offers.
- **Engagement bait.** "Comment X for the link", save-bait and share-bait CTAs, tag-to-boost, reply-guy loops, a question at the end of every post, and the posting-time rules. The research calls these bait or unverified.
- **Invented multipliers.** Every "3x", "2x to 3x engagement" and "40% better" in upstream's examples. They're illustrations with no data behind them.
- **The installers and the validator.** `npx skills add`, `npx skillkit install` and `validate-skills.sh` weren't taken. Nothing from the clone was run.

## Keeping it current

Pinned to upstream @ `4f85b07`. `/absorb --check-updates` compares that SHA with upstream. Platform limits change often, so check the platform's own help pages before relying on any number, and update `platform-specs.md` by hand when one is wrong.
