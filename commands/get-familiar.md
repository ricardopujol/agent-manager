When the user asks you to "get familiar with the project", "onboard yourself", "orient yourself on this project", "introduce yourself to this codebase", or anything similar, do the following three things in order:

## 1. Understand the project

Read the codebase and supporting documentation. Start with the highest-signal files:
- `CLAUDE.md` and any `.claude/` folder (project conventions, slash commands)
- `README.md`, `README.*`, or equivalent entry-point docs
- Any `Documents/`, `docs/`, or `notes/` folders
- The package/build manifest for the language at hand: `package.json`, `pyproject.toml`, `Cargo.toml`, `*.uproject`, `*.csproj`, `go.mod`, `pom.xml`, etc.
- The main source folder structure (top two levels) — enough to see the shape, not enough to read every file

Then briefly explain:
- What the project's goal is
- How it's being built (tech stack, architecture)
- The current state — what exists vs. what's still planned

Keep this section tight: a few short paragraphs, not a wall of text.

## 2. Cross-reference Ricardo's Obsidian vault

Read `C:\Users\you\Obsidian-Vault\`. Skim the folder structure broadly first to see what's there, then read files that look directly related to this specific project. Common starting folders: `Unreal/`, `Synthesis Notes/`, `Game Ideas/`, `Music Theory/`, `Professional Experience/`, `Game Audio/`, plus any folder whose name matches the project's domain.

Flag potential links between the project and what you find in Obsidian. For each link, state:
- The Obsidian file (with path)
- The project element it connects to
- Why the connection matters — what value does Obsidian add to the project, or vice versa

Don't pad this with weak connections. Only flag links that are genuinely useful. If nothing in Obsidian relates, say so plainly.

## 3. Suggest what to do next

Based on what you've learned, suggest one concrete next step. Pick something that:
- Unblocks progress on the highest-risk or highest-value part of the project
- Is sized for the current session (not a multi-week initiative)
- Matches the current project state (don't suggest building features if the project is still in scaffolding)

Frame it as a recommendation, not a decided plan. Ricardo will say yes, redirect, or push back.
