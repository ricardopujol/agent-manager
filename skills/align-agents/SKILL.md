---
name: align-agents
description: "Audit and reconcile agent .md files across the runtime (~/.claude/agents/) and the repo (agent-creator/agents/), hash-compare every file, report drift categories, and resolve discrepancies. Use when user says 'sync the agents', 'are agents in sync?', 'align agents', 'agents are out of sync', 'check agent drift', 'the hook isn't working'. Also auto-invoked by the PostToolUse hook after any agent .md edit. NOT for syncing skills or commands (use sync-push.ps1 directly for those)."
---

# Align Agents

Audit and reconcile agent `.md` files across both canonical locations.

**Runtime** (what Claude Code loads): `C:\Users\you\.claude\agents\`  
**Repo** (source of truth, git-tracked): `c:\Users\you\VibeCode\agent-creator\dev\agents\`

## Step 1 — Inventory both directories

```powershell
$runtime = Get-ChildItem "C:\Users\you\.claude\agents\" -Filter *.md -Name | Sort-Object
$repo    = Get-ChildItem "c:\Users\you\VibeCode\agent-creator\dev\agents\" -Filter *.md -Name | Sort-Object
```

## Step 2 — Categorise every file

Compute MD5 hash for each file present in both locations.

- **Only in repo** — in `agent-creator/agents/` but absent from `~/.claude/agents/`
- **Only in runtime** — in `~/.claude/agents/` but absent from `agent-creator/agents/`
- **Content differs** — present in both but hashes don't match; note which copy is newer (`LastWriteTime`)
- **In sync** — present in both with identical hash

## Step 3 — Report

Present in this format:

```
ALIGN-AGENTS REPORT
===================

✅ In sync          (<N> files)

🔴 Repo only        (<N> files — not yet deployed to ~/.claude)
   - example-agent.md

🟡 Runtime only     (<N> files — not yet committed to repo)
   - example-agent.md

🟠 Content differs  (<N> files)
   - example-agent.md  [repo newer | runtime newer | same timestamp]
```

If everything is in sync, say so and stop.

## Step 4 — Resolve

For each discrepancy, resolve as follows unless the user says otherwise:

| Category | Default action |
|----------|---------------|
| Repo only | Copy repo → runtime (`~/.claude/agents/`) |
| Runtime only | Copy runtime → repo (`agent-creator/agents/`) |
| Content differs, repo newer | Copy repo → runtime |
| Content differs, runtime newer | Copy runtime → repo |
| Content differs, same timestamp | Show a diff, ask the user which version to keep |

After resolving, if anything was copied **into** the repo, commit and push:

```powershell
git -C c:\Users\you\VibeCode\agent-creator\dev add agents\
git -C c:\Users\you\VibeCode\agent-creator\dev commit -m "sync: align-agents reconciliation"
git -C c:\Users\you\VibeCode\agent-creator\dev push
```

## When not to use

Do not use this skill for skills, commands, or other non-agent files — it targets `agents/` only.
For a full sync of all tracked directories (agents + skills + commands), run `.\scripts\sync-pull.ps1` or `sync-push.ps1` directly.
