<#
.SYNOPSIS
    Contract D / Phase 1: move a flat repo into the worktree layout
    (<repo>\dev\ + sibling worktrees). Dry run by default: prints the plan and
    changes nothing (it does `git fetch --prune`, which only moves
    remote-tracking refs). -Apply only after Ricardo says the project's
    sessions are stopped AND backup-project.ps1 -Apply verified the repo.
    Exit codes: 0 ok; 1 blocked or could not start (nothing changed, one stderr
    line); 2 moved but verification failed; 3 INCOMPLETE -- failed after the
    move, repo half-migrated (see the rollback steps in the plan, Task 18).
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\migrate-project.ps1" -Path C:\Users\you\VibeCode\music-pipeline
    & "C:\Users\you\.claude\skills\worktree\scripts\migrate-project.ps1" -Path C:\Users\you\VibeCode\music-pipeline -Apply
#>
param([Parameter(Mandatory)][string]$Path, [switch]$Apply)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Migration.ps1')
    $merged = @()
    if ((Test-Path -LiteralPath (Join-Path $Path '.git') -PathType Container) -and (Test-HasOrigin $Path)) { $merged = Get-MergedPrs $Path }
    $plan = Get-MigrationPlan -Path $Path -MergedPrs $merged
} catch {
    [Console]::Error.WriteLine("could not plan: $($_.Exception.Message)")
    exit 1
}
"== migration plan for $($plan.path)"
@($plan.actions) | Format-Table kind, branch, from, to, file, count -AutoSize | Out-String -Width 250
@($plan.notes) | ForEach-Object { "note: $_" }
if (@($plan.blocked).Count) { [Console]::Error.WriteLine("blocked: $(@($plan.blocked) -join ' | ')"); exit 1 }
if (-not $Apply) { 'dry run: nothing changed.'; exit 0 }
try { $r = Invoke-MigrationPlan -Plan $plan }
catch {
    $msg = $_.Exception.Message
    [Console]::Error.WriteLine($msg)
    if ($msg -like 'MIGRATION INCOMPLETE*') { exit 3 }
    exit 1   # failed at the first rename: nothing changed
}
$r.log | ForEach-Object { "done: $_" }
@($r.problems) | ForEach-Object { "problem: $_" }
if (-not $r.ok) {
    [Console]::Error.WriteLine("verification failed: changed=$(@($r.changedBranches) -join ',') fsck=$($r.fsck) problems=$(@($r.problems).Count). See the rollback steps in designs/worktree-layout-plan.md Task 18.")
    exit 2
}
'verified: every branch has the same working state and fsck is clean.'
