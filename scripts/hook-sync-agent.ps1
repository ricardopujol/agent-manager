<#
.SYNOPSIS
    PostToolUse hook - keeps ~/.claude/agents|skills|commands in sync with
    the agent-creator git repo (and vice-versa) on every Write/Edit.

    Claude Code pipes a JSON payload to stdin:
      { "tool_name": "Write", "tool_input": { "file_path": "...", ... } }
#>

$ErrorActionPreference = 'SilentlyContinue'

# --- Read stdin ---------------------------------------------------------------
$stdin = [Console]::In.ReadToEnd()
if (-not $stdin.Trim()) { exit 0 }

try   { $hook = $stdin | ConvertFrom-Json }
catch { exit 0 }

$filePath = $hook.tool_input.file_path
if (-not $filePath) { exit 0 }

# Normalise separators and resolve any mixed slashes
$filePath = $filePath.Replace('/', '\')

# --- Locations ----------------------------------------------------------------
$claudeBase = "$env:USERPROFILE\.claude"
$repoBase   = 'c:\Users\you\VibeCode\agent-creator\dev'
if ($env:AGENT_SYNC_REPO_BASE) { $repoBase = $env:AGENT_SYNC_REPO_BASE }   # test seam (tests/hook-sync-agent.Tests.ps1)

# Each entry: which source tree triggers a copy and where the copy goes.
# Only .md files (and skills sub-directories) are tracked.
$pairs = @(
    # ~/.claude  ->  repo
    [pscustomobject]@{ Src = "$claudeBase\agents";   Dst = "$repoBase\agents";   Dir = 'claude->repo' }
    [pscustomobject]@{ Src = "$claudeBase\skills";   Dst = "$repoBase\skills";   Dir = 'claude->repo' }
    [pscustomobject]@{ Src = "$claudeBase\commands"; Dst = "$repoBase\commands"; Dir = 'claude->repo' }
    # repo  ->  ~/.claude
    [pscustomobject]@{ Src = "$repoBase\agents";   Dst = "$claudeBase\agents";   Dir = 'repo->claude' }
    [pscustomobject]@{ Src = "$repoBase\skills";   Dst = "$claudeBase\skills";   Dir = 'repo->claude' }
    [pscustomobject]@{ Src = "$repoBase\commands"; Dst = "$claudeBase\commands"; Dir = 'repo->claude' }
)

$syncedFile = $null
$syncDir    = $null
$repoFile   = $null

foreach ($pair in $pairs) {
    $srcNorm = $pair.Src.TrimEnd('\')

    if ($filePath -notmatch '\.md$') { continue }
    # Match on the folder boundary: 'agents\' must not also match
    # 'agents-for-review\' or 'agents.md' (Dexter F1 / Miguel F1, 2026-09-28).
    if (-not $filePath.StartsWith($srcNorm + '\', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
    if (-not (Test-Path -LiteralPath $filePath)) { continue }   # write may have failed

    # Relative path under the source tree (handles nested skills/ subdirs)
    $relative = $filePath.Substring($srcNorm.Length).TrimStart('\')
    $destPath = Join-Path $pair.Dst $relative
    $destDir  = Split-Path $destPath -Parent

    if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
    }

    Copy-Item -LiteralPath $filePath -Destination $destPath -Force
    $syncedFile = $relative
    $syncDir    = $pair.Dir
    # The repo-side copy is whichever end of the pair lives under $repoBase
    $repoFile   = if ($pair.Dir -eq 'claude->repo') { $destPath } else { $filePath }
    break   # first match wins; no circular trigger (Copy-Item != Claude Write)
}

# --- Git: commit + push in the repo ------------------------------------------
if ($syncedFile) {
    $commitOk = $false
    $pushOk   = $false
    # A partial commit fails mid-merge, and one made mid-rebase lands inside the
    # rebase: don't commit then, say so (Dexter F3).
    $busy = @('MERGE_HEAD', 'rebase-merge', 'rebase-apply', 'CHERRY_PICK_HEAD', 'REVERT_HEAD') |
        Where-Object { Test-Path -LiteralPath (Join-Path $repoBase ".git\$_") }
    if (-not $busy) {
        Push-Location -LiteralPath $repoBase
        try {
            # Stage and commit ONLY the synced file. `git add -A` here used to sweep any
            # untracked work in the repo (e.g. portrait WIP) into a "sync:" commit.
            # The add is needed: `git commit -- <path>` rejects a file git doesn't know yet.
            git add -- $repoFile 2>$null
            $msg = "sync: $syncedFile ($syncDir)"
            git commit -m $msg --quiet -- $repoFile 2>$null
            $commitOk = ($LASTEXITCODE -eq 0)
            if ($commitOk) {
                git push --quiet 2>$null
                $pushOk = ($LASTEXITCODE -eq 0)
            }
        } finally {
            Pop-Location
        }
    }

    # Tell Claude what really happened (Dexter F2 / Miguel F2). AGENT_SYNC*
    # triggers the mandatory /align-agents invocation in ~/.claude/CLAUDE.md.
    if (-not $commitOk) {
        Write-Output "AGENT_SYNC_NOT_COMMITTED: $syncedFile mirrored ($syncDir) but NOT committed in $repoBase$(if ($busy) { " (repo busy: $($busy -join ', '))" }). Commit it by hand, then run /align-agents."
    } elseif (-not $pushOk) {
        Write-Output "AGENT_SYNCED: $syncedFile mirrored ($syncDir) and committed, but the push failed (no upstream?). Push it by hand. Run /align-agents now."
    } else {
        Write-Output "AGENT_SYNCED: $syncedFile mirrored ($syncDir). Run /align-agents now."
    }
}
