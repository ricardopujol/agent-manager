<#
.SYNOPSIS
    Prints the absolute path of this session's handoff brief: one per branch
    (documentation\handoffs\CURRENT-<branch>.md), so parallel lanes of work
    never overwrite each other's brief. /handoff writes it; /pickup reads it.

    -Branch <b>: the brief for ANOTHER lane. A brief never exists without its
    worktree, so in a worktree-layout project this creates the lane's
    worktree first when it has none (new branch from develop, or the
    existing branch). Prints one JSON line
    {"brief","worktree","branch","created"[,"warning"]}; exit 1 and one
    stderr line on refusal (e.g. a flat repo).
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\brief-path.ps1"
    & "C:\Users\you\.claude\skills\sync-docs\scripts\brief-path.ps1" -Branch feat/next-step
#>
param([string]$Path = '.', [string]$Branch)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
if (-not $Branch) {
    Get-BriefPath -Cwd (Resolve-Path -LiteralPath $Path).Path
    exit 0
}
try {
    . (Join-Path $PSScriptRoot '..\..\worktree\scripts\Worktree.ps1')
    $r = Resolve-LaneBrief -Path (Resolve-Path -LiteralPath $Path).Path -Branch $Branch
    [Console]::Out.WriteLine(($r | ConvertTo-Json -Compress))
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
