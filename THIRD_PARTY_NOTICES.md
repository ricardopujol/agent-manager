# Third-party notices

Most of this repo is mine (MIT, see `LICENSE`). The items below came from other projects. Each keeps its own licence. Where I changed the text, the file says "adapted" or "folded" in a comment at the top. My private copy of this library keeps the pinned upstream commit of everything I brought in with `/absorb`.

## Agents

| What | Where | Upstream | Licence | Copyright |
|---|---|---|---|---|
| 24 agents in the VoltAgent subagent format: agent-organizer, backend-developer, cli-developer, code-reviewer (its checklist, translated), compliance-auditor, content-marketer, devops-engineer, django-developer, electron-pro, frontend-developer, fullstack-developer, hermes-integration-engineer, javascript-pro, llm-finops-strategist, llm-serving-engineer, m365-admin, node-specialist, project-idea-validator, prompt-engineer, python-pro, research-analyst, security-auditor, ui-designer, ui-ux-tester. Many are heavily rewritten; some I wrote in that format myself. | `agents/` | https://github.com/VoltAgent/awesome-claude-code-subagents | MIT | Copyright (c) 2025 VoltAgent |
| 111 of the 121 retired agents | `agents-archive/` | same as above | MIT | Copyright (c) 2025 VoltAgent |
| el-gordo (adapted from ponytail-review) | `agents/el-gordo.md` | https://github.com/DietrichGebert/ponytail | MIT | Copyright (c) 2026 DietrichGebert |
| vladimir (adapted from thermo-nuclear-code-quality-review) | `agents/vladimir.md` | https://github.com/cursor/plugins (cursor-team-kit) | MIT | Copyright (c) 2026 Cursor |
| The image, video and voice prompt section of prompt-engineer | `agents/prompt-engineer.md` | https://github.com/nidhinjs/prompt-master | MIT | Copyright (c) 2026 Nidhin Joseph Nelson |

## Skills

| What | Where | Upstream | Licence | Copyright |
|---|---|---|---|---|
| 40 skills: assumption-mapping, assumption-prioritization, backend-design, brainstorming, challenging-stakeholder-questions, competitor-analysis, crux-diagnosis, davci, decision-journal, decision-reversibility, difficult-conversations, executive-update-review, experiment-design, frontend-design, hidden-agendas, hypothesis-design, ideas-summary, influence-strategies, interview-cleanup, jtbd-clustering, jtbd-extraction, limit-based-strategy, llm-coding-guardrails, mece-analysis, meeting-power-dynamics, message-framing-comms, opportunity-solution-tree, ost-intake, ost-target-selection, power-map, prd-writing, problem-structuring, root-cause-analysis, signal-identification, spec-writing, stakeholder-risk-review, structured-product-strategy, tdd, value-chain-mapping, writing-plans. Several are rewritten since. | `skills/` | https://github.com/itseffi/agentic-os (`.agents/skills/`) | MIT | Copyright (c) 2025 itseffi |
| animated-component-libraries, gsap-scrolltrigger, lottie-animations, modern-web-design, motion-framer, react-three-fiber, threejs-webgl | `skills/` | https://github.com/freshtechbro/claudedesignskills | MIT (the repo licence; `skills/modern-web-design/assets/README.md` says its assets are Apache 2.0) | Copyright (c) 2025 Claude Skills Project |
| ui-ux-pro-max (search data and scripts verbatim) | `skills/ui-ux-pro-max/` (its `LICENSE` is the upstream one) | https://github.com/nextlevelbuilder/ui-ux-pro-max-skill | MIT | Copyright (c) 2024 Next Level Builder |
| ui-styling | `skills/ui-styling/` | same as above (author "claudekit" in its front matter) | MIT per its front matter; the folder also ships an Apache-2.0 `LICENSE.txt`, which applies as well | Copyright (c) 2024 Next Level Builder |
| The fonts in ui-styling, and part of its canvas design guide | `skills/ui-styling/canvas-fonts/` (the font files are the canvas-design ones, unchanged), `skills/ui-styling/references/canvas-design-system.md` | https://github.com/anthropics/skills (`skills/canvas-design/`) | Apache-2.0 for the canvas-design skill (see `skills/ui-styling/LICENSE.txt`); each font family also keeps its SIL Open Font License 1.1 file next to the fonts | Anthropic, PBC; each font's own copyright is in its `*-OFL.txt` |
| gordo, gordo-debt, and section 2a of llm-coding-guardrails | `skills/` | https://github.com/DietrichGebert/ponytail | MIT | Copyright (c) 2026 DietrichGebert |
| blast-radius, correct, benchmark-checklist, and the "test behavior" section of tdd | `skills/` | https://github.com/cursor/plugins (pstack) | MIT | Copyright (c) 2026 Lauren Tan |
| brag | `skills/brag/` | https://github.com/latent-spaces/brag | MIT | Copyright (c) 2026 Shunit Haviv Hakimi |
| humanizer | `skills/humanizer/` | https://github.com/blader/humanizer | MIT | Copyright (c) 2025 Siqi Chen |
| diagnose | `skills/diagnose/` | not recorded; it matches the diagnose skill in https://github.com/mattpocock/skills | MIT | Copyright (c) 2026 Matt Pocock |

## References

| What | Where | Upstream | Licence | Copyright |
|---|---|---|---|---|
| The ffmpeg toolbox (58 scripts verbatim) | `references/ffmpeg/` (its `LICENSE` is the upstream one) | https://github.com/kajisho5/ffmpeg-skill | MIT | Copyright (c) 2026 kajisho5 |
| The security-audit method | `references/security-audit/` | https://github.com/cloudflare/security-audit-skill | MIT | Copyright (c) 2025-2026 Cloudflare, Inc. |
| The impeccable playbooks and detectors | `references/impeccable/` | https://github.com/pbakaus/impeccable | Apache-2.0, full text in `provenance/LICENSE-impeccable-Apache-2.0.txt` | Copyright (c) Paul Bakaus |
| Web interface guidelines | `references/web-design-guidelines/` | https://github.com/vercel-labs/web-interface-guidelines | MIT | Copyright (c) 2025 Vercel Labs |
| Social media platform specs and pattern analysis | `references/social-media/` | https://github.com/blacktwist/social-media-skills | MIT | Copyright (c) 2026 Social Media Skills Contributors |

A Higgsfield prompt reference I absorbed isn't in this snapshot. Its upstream licence only covers part of its text, so I keep it private.

## The MIT licence text

Every item marked MIT above is under this text, with its own copyright line from the table:

```
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
