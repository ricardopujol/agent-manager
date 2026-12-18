<#
.SYNOPSIS
    Pull ~/.claude runtime directories -> agent-creator canonical store.

.DESCRIPTION
    Copies agents, skills, commands and references from the Claude runtime
    locations back into this repo, and from ~/.claude/scripts only the scripts
    scripts-global/ already holds. Use this when you've edited files directly
    in ~/.claude (e.g. via Claude Code) and want to commit those changes.

.EXAMPLE
    .\scripts\sync-pull.ps1
.NOTES
    Copies only; it never deletes. A folder removed from the repo stays under
    the destination until someone removes it by hand (2026-10-25, Miguel r2).
    PUSH BEFORE PULL: after a merge touches scripts-global/, run sync-push first.
    An installed global script older than the repo's is skipped (-Force pulls it).
#>

param(
    [string]$Root = '',      # this repo (default: the folder above scripts\); a test points both at temp folders
    [string]$Claude = '',    # the runtime (default: ~\.claude)
    [switch]$Force           # global scripts: pull an installed copy even when it's older than the repo's
)

$ErrorActionPreference = 'Stop'
if (-not $Root)   { $Root   = Split-Path $PSScriptRoot -Parent }
if (-not $Claude) { $Claude = "$env:USERPROFILE\.claude" }

function Sync-Directory {
    param($Src, $Dst, $Label)
    if (-not (Test-Path $Src)) { Write-Host "  SKIP $Label (source not found: $Src)"; return }
    if (-not (Test-Path $Dst)) { New-Item -ItemType Directory -Force $Dst | Out-Null }
    Copy-Item "$Src\*" $Dst -Recurse -Force
    $count = (Get-ChildItem $Src -Recurse -File).Count
    Write-Host "  OK   $Label ($count files)"
}

function Sync-Tracked {
    # Pulls back only the files the repo folder already holds: ~/.claude/scripts also has
    # scripts this repo doesn't track (key helpers among them), and those never come in.
    # An installed copy OLDER than the repo's is skipped unless -Force: between a merge and
    # its sync-push the installed script is stale by design, and pulling it would undo the
    # merge (Dexter PR #40 finding 4). Push before pull.
    param($Src, $Dst, $Label)
    if (-not (Test-Path -LiteralPath $Dst)) { Write-Host "  SKIP $Label (repo folder not found: $Dst)"; return }
    $count = 0
    foreach ($f in Get-ChildItem -LiteralPath $Dst -File) {
        $from = Join-Path $Src $f.Name
        if (-not (Test-Path -LiteralPath $from)) { continue }
        $src = Get-Item -LiteralPath $from
        if ((Get-FileHash -LiteralPath $from).Hash -eq (Get-FileHash -LiteralPath $f.FullName).Hash) { continue }
        if ($src.LastWriteTime -lt $f.LastWriteTime -and -not $Force) {
            Write-Host "  SKIP $Label\$($f.Name) (the installed copy is older than the repo's: run sync-push first, or -Force)"
            continue
        }
        Copy-Item -LiteralPath $from -Destination $f.FullName -Force
        $count++
    }
    Write-Host "  OK   $Label ($count files)"
}

Write-Host ""
Write-Host "~/.claude -> agent-creator  [PULL]"
Write-Host "-----------------------------------"
Sync-Directory "$Claude\agents"     "$Root\agents"     "agents"
Sync-Directory "$Claude\skills"     "$Root\skills"     "skills"
Sync-Directory "$Claude\commands"   "$Root\commands"   "commands"
Sync-Directory "$Claude\references" "$Root\references" "references"
Sync-Tracked   "$Claude\scripts"    "$Root\scripts-global" "global scripts"
Write-Host ""
Write-Host "Done. Review changes with 'git diff', then commit."
