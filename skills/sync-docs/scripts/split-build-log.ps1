<#
.SYNOPSIS
    Moves history out of <NAME>_BUILD_LOG.md into <NAME>_HISTORY.md verbatim,
    leaving one-line stubs. -Auto moves the history sections and every step
    whose status is only Done or Parked; -Heading <regex> moves named steps
    (never a whole section). Refuses a log with an unclosed code fence.
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\split-build-log.ps1" -Auto
    & "C:\Users\you\.claude\skills\sync-docs\scripts\split-build-log.ps1" -Heading '^(R3|R4|R7):'
#>
param(
    [switch]$Auto,
    [string]$Heading = '',
    [string]$ProjectRoot = '.'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
Move-BuildLogBlocks -ProjectRoot (Resolve-ProjectRoot -Path $ProjectRoot) -Auto:$Auto -Heading $Heading
