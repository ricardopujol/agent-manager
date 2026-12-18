<#
.SYNOPSIS
    Contract C: removes a worktree that /merged marked (claude-merged.json),
    then deletes its branch (git branch -d) and prunes. Never forces. Refuses
    while the branch still has a handoff brief or something is using the
    folder. One removal per folder at a time; a folder another remover already
    took away counts as success ("already removed").
    Success: exit 0. Kept on purpose (the branch still has a handoff brief,
    so there's more work on it): exit 2, one stderr line. Failure: exit 1,
    one stderr line. Either way the folder is left in place.
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\remove-worktree.ps1" -Path C:\Users\you\VibeCode\music-pipeline\feat-music
#>
param([Parameter(Mandatory)][string]$Path)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Worktree.ps1')
    $result = Remove-FinishedWorktree -Path $Path
    [Console]::Out.WriteLine("$(if ($result -eq 'already-removed') { 'already removed' } else { 'removed' }): $Path")
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    if ($_.Exception.Data['reason'] -eq 'has-brief') { exit 2 }
    exit 1
}
