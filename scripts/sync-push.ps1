<#
.SYNOPSIS
    Deploy agent-creator canonical store -> ~/.claude runtime directories.

.DESCRIPTION
    Copies agents/, skills/, commands/, references/ and scripts-global/ from this repo
    to the Claude runtime locations (~/.claude/agents/, ~/.claude/skills/,
    ~/.claude/commands/, ~/.claude/references/, ~/.claude/scripts/). Run this after
    editing files in the repo to apply changes. ~/.claude/scripts/ also holds scripts
    this repo doesn't track; they're left as they are.

.EXAMPLE
    .\scripts\sync-push.ps1
.NOTES
    Copies only; it never deletes. A folder removed from the repo stays under
    the destination until someone removes it by hand (2026-10-25, Miguel r2).
#>

$ErrorActionPreference = 'Stop'
$Root   = Split-Path $PSScriptRoot -Parent
$Claude = "$env:USERPROFILE\.claude"

function Sync-Directory {
    param($Src, $Dst, $Label)
    if (-not (Test-Path $Src)) { Write-Host "  SKIP $Label (source not found: $Src)"; return }
    if (-not (Test-Path $Dst)) { New-Item -ItemType Directory -Force $Dst | Out-Null }
    Copy-Item "$Src\*" $Dst -Recurse -Force
    $count = (Get-ChildItem $Src -Recurse -File).Count
    Write-Host "  OK   $Label ($count files)"
}

Write-Host ""
Write-Host "agent-creator -> ~/.claude  [PUSH]"
Write-Host "-----------------------------------"
Sync-Directory "$Root\agents"     "$Claude\agents"     "agents"
Sync-Directory "$Root\skills"     "$Claude\skills"     "skills"
Sync-Directory "$Root\commands"   "$Claude\commands"   "commands"
Sync-Directory "$Root\references" "$Claude\references" "references"
Sync-Directory "$Root\scripts-global" "$Claude\scripts" "global scripts"
Write-Host ""
Write-Host "Done. Restart Claude Code to pick up changes."
