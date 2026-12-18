<#
.SYNOPSIS
    Contract A: the only way worktrees get created. Fetches, fast-forwards
    develop in dev\, then adds <project>\<branch-dir>\ on a new branch from it
    and records the lane in the build log. -Base main (hotfixes) branches from
    the latest origin/main instead. stdout: one JSON line {"path","branch"};
    failure: exit 1 and one line on stderr.
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\new-worktree.ps1" -Project C:\Users\you\VibeCode\music-pipeline -Branch feat/music
#>
param([Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][string]$Branch,
      [ValidateSet('develop', 'main')][string]$Base = 'develop')
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Worktree.ps1')
    $lanes = Join-Path $PSScriptRoot '..\..\sync-docs\scripts\SyncDocs.ps1'
    if (Test-Path -LiteralPath $lanes) { . $lanes }
    $wt = New-ProjectWorktree -Project $Project -Branch $Branch -Base $Base
    # The worktree exists now, so a lane failure is a warning in the JSON
    # (optional "warning" field), not a failed call (Miguel F1).
    $warning = Add-LaneRow -Worktree $wt.path -Branch $wt.branch
    if ($warning) { $wt | Add-Member -NotePropertyName warning -NotePropertyValue $warning }
    [Console]::Out.WriteLine(($wt | ConvertTo-Json -Compress))
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
