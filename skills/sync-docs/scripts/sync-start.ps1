<#
.SYNOPSIS
    /sync-docs step 1. Marks the sync as running (mutes the doc hook) and prints
    a short report: build-log size and cap, whether a migration is needed, and
    which satellite docs are new, changed or deleted since the last completed
    sync. Read only what it lists. Run from a git worktree, it resolves to the
    main checkout's documentation/.
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\sync-start.ps1"
#>
param(
    [string]$ProjectRoot = '.',
    [int]$MaxLines = 400
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
Start-DocsSync -ProjectRoot (Resolve-ProjectRoot -Path $ProjectRoot) -MaxLines $MaxLines
