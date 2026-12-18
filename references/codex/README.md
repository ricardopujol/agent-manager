# Codex: a second opinion, outside the gate

Decided by Ricardo, 2026-10-26: Codex (`/codex:adversarial-review`, the openai-codex plugin) is **never part of the merge gate**. It runs when Ricardo asks for it, or when Claude recommends it and says why in one line, for example on a risky logic diff that Dexter and Miguel have already passed, or a parser whose failure loses data.

Trial (social-autopost PR #23, 2026-10-26): on the commit Miguel reviewed it found 1 Medium (a repeat of Dexter's) and missed both of Miguel's findings; on the PR head it found 1 new, verified High that nobody else had raised. Write-up: `C:\Users\you\.claude\reviews\social-autopost\2026-10-26-feat-brand-pack-manifest-codex-vs-miguel.md`.

## The Windows trap

On Windows, `/codex:adversarial-review` returns an empty **"No material findings"** for any diff over 2 files: the plugin only inlines the diff for 2 files or fewer, and Codex's read-only sandbox can't run `git` to collect it. Treat an empty result on a bigger diff as "didn't look", not "clean".

Use the helper instead, which runs the plugin's own prompt and schema with the diff forced inline:

```
node C:/Users/you/.claude/references/codex/codex-adv-inline.mjs <repo or worktree path> <base ref, e.g. develop> ["optional focus"]
```

- Findings come out as JSON on stdout; progress goes to stderr. It needs `codex login` done once.
- **Exit code 1 means Codex failed or returned nothing usable. Never read that as "clean".** Exit 2 means bad input, a missing plugin, or a diff over the inline cap (`CODEX_MAX_INLINE_BYTES`, default 400000; use a closer base ref).
- It uses the newest installed plugin version, or `CODEX_PLUGIN_ROOT` if set. It calls the plugin's **internal** libs (`scripts/lib/*.mjs`, checked against 1.0.6), so a plugin update can break it. If it does, re-check the six imported functions.
