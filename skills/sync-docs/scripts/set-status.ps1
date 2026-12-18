<#
.SYNOPSIS
    Changes one step's status in <NAME>_BUILD_LOG.md (the glyph and word in its
    "### <ID>:" heading) without the model reading or editing the log.
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\set-status.ps1" -Step A2 -Status done
#>
param(
    [Parameter(Mandatory)][string]$Step,
    [Parameter(Mandatory)][ValidateSet('planned', 'in-progress', 'testing', 'done', 'parked', 'blocked')][string]$Status,
    [string]$ProjectRoot = '.'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
Set-StepStatus -ProjectRoot (Resolve-ProjectRoot -Path $ProjectRoot) -Step $Step -Status $Status
