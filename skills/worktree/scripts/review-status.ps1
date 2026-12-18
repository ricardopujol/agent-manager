<#
.SYNOPSIS
    The merge gate's review input: the latest report (newest date, then
    highest round) per reviewer (Dexter, Miguel, Mortimer, El Gordo, Vladimir)
    for a branch, with its verdict line. Read the report's findings table
    before trusting the verdict word alone.
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\review-status.ps1" -Repo music-pipeline -Branch feat/music
#>
param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Branch)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Worktree.ps1')
$rows = @(Get-ReviewStatus -Repo $Repo -Branch $Branch)
if (-not $rows.Count) { "no reviewer reports for $Branch under ~/.claude/reviews/$Repo/"; exit 0 }
$rows | Format-Table reviewer, date, round, verdict, file -AutoSize | Out-String -Width 250
