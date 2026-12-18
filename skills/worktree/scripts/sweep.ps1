<#
.SYNOPSIS
    Lists (default) or removes (-Apply) every branch and worktree already merged
    via a GitHub PR into origin/develop: the PR's head commit must contain the
    whole branch. Clean worktrees only; never the one you're standing in;
    never develop/main/master; never forced. Exit 1 + one stderr line if it
    can't start (no origin, gh offline or not authenticated).
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\sweep.ps1" -Project C:\Users\you\VibeCode\assistant-bot
    & "C:\Users\you\.claude\skills\worktree\scripts\sweep.ps1" -Project C:\Users\you\VibeCode\assistant-bot -Apply
#>
param([Parameter(Mandatory)][string]$Project, [switch]$Apply)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Worktree.ps1')
    $dev = Get-DevPath $Project
    $plan = @(Get-SweepPlan -Project $Project -MergedPrs (Get-MergedPrs $dev))
} catch {
    [Console]::Error.WriteLine("sweep could not start: $($_.Exception.Message)")
    exit 1
}
if (-not $plan.Count) { 'sweep: nothing merged to clean.'; exit 0 }
$plan | Format-Table branch, action, worktree -AutoSize | Out-String -Width 250
if (-not $Apply) {
    "dry run: $(@($plan | Where-Object { $_.action -eq 'remove' }).Count) to remove. Re-run with -Apply after Ricardo approves."
    exit 0
}
$res = @(Invoke-SweepPlan -Project $Project -Plan $plan)
$res | Format-Table branch, result, error -AutoSize | Out-String -Width 250
if ($res | Where-Object { $_.result -eq 'failed' }) { exit 1 }
