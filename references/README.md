# references/

Material one named agent reads on demand: toolboxes, methods and checklists vendored by `/absorb` that serve exactly one agent (Lukas's ffmpeg toolbox, Andy's security-audit method, Naomi's impeccable playbooks and web-design-guidelines checklist).

Nothing here is a skill. There's no `SKILL.md` and no YAML frontmatter, so Claude Code lists none of it and it costs zero always-on context; an agent's body points at `~/.claude/references/<name>/` and the files are read only when that agent runs. A skill's `description:` is paid in every session, which is why a one-agent tool doesn't get one (2026-10-25 usage audit).

`scripts/sync-push.ps1` deploys this folder to `~/.claude/references/`, and `scripts/sync-pull.ps1` pulls it back, alongside agents/, skills/ and commands/.

Each subfolder's `README.md` names the agent that reads it (`Read by: ...`) and carries the upstream attribution line; provenance (upstream, pinned SHA, licence, what was taken and skipped) stays in `provenance/absorbed.json`.
