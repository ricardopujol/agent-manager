<#
.SYNOPSIS
    /merged bookkeeping, run after `gh pr merge` succeeded: fast-forward dev,
    prove the merge landed, mark this worktree merged (claude-merged.json),
    archive its handoff brief, drop its Active Lanes row, log the merge.
    -KeepBrief (Ricardo said there's more work on this branch) keeps the
    brief and the lane row, and with them the worktree: it writes no merged
    marker (claude-custom #220), so nothing treats the lane as finished.
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\merged-finish.ps1" -Pr 42
#>
param([Parameter(Mandatory)][int]$Pr, [string]$Path = '.', [switch]$KeepBrief)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Worktree.ps1')
$sd = Join-Path $PSScriptRoot '..\..\sync-docs\scripts\SyncDocs.ps1'
if (Test-Path -LiteralPath $sd) { . $sd }
$r = Complete-Merge -Path $Path -Pr $Pr -KeepBrief:$KeepBrief
if (-not $r.marked) {
    "merged: $($r.branch) (PR #$($r.pr)); the worktree is not marked finished (-KeepBrief): it stays open for the remaining work."
    if ($r.briefKept) { "brief kept ($($r.brief)): the worktree stays until that work is merged too." }
    else { "no brief was found for $($r.branch): write one with /handoff for the remaining work." }
} else {
    "merged: $($r.branch) (PR #$($r.pr)); worktree marked finished."
    "the worktree is removed by itself once this session ends and nothing is using the folder (log: ~\.claude\logs\worktree-reap.log)."
    "to remove it by hand instead, from another folder: $($r.removeCommand)"
}
