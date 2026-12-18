<#
.SYNOPSIS
    Adds, updates or removes this branch's row in the build log's Active Lanes
    table. new-worktree.ps1 and /merged call it; it is safe to call by hand.
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\set-lane.ps1" -Branch feat/music -Folder feat-music -Status active
    & "C:\Users\you\.claude\skills\sync-docs\scripts\set-lane.ps1" -Branch feat/music -Remove
#>
param(
    [Parameter(Mandatory)][string]$Branch,
    [string]$Folder = '', [string]$Status = '', [string]$Pr = '',
    [switch]$Remove,
    [string]$ProjectRoot = '.'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
Set-ActiveLane -ProjectRoot (Resolve-ProjectRoot -Path $ProjectRoot) -Branch $Branch -Folder $Folder -Status $Status -Pr $Pr -Remove:$Remove
"lane: $Branch $(if ($Remove) { 'removed' } else { 'set' })"
