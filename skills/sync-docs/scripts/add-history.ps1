<#
.SYNOPSIS
    Appends dated entries to <NAME>_HISTORY.md without reading the file. This
    is the cheap "write it down" path: use it the moment something is worth
    keeping. Several -Text values of the same kind go in one call.
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\add-history.ps1" -Kind decision -Text 'B2: SQLite over Postgres -- single user, no server to run'
    & "C:\Users\you\.claude\skills\sync-docs\scripts\add-history.ps1" -Kind learning -Text 'first', 'second'
#>
param(
    [Parameter(Mandatory)][ValidateSet('decision', 'problem', 'learning', 'change', 'doc-change', 'status', 'note')][string]$Kind,
    [Parameter(Mandatory)][string[]]$Text,
    [string]$ProjectRoot = '.'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
Add-HistoryEntry -ProjectRoot (Resolve-ProjectRoot -Path $ProjectRoot) -Kind $Kind -Text $Text
"history: +$($Text.Count) $Kind"
