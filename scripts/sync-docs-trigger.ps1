<#
.SYNOPSIS
    Forwarding shim. The sync-docs hook now lives with the skill, so it works
    whichever branch this repo has checked out. This file stays so that
    settings.json entries pointing here keep working. Point the hook at
    C:\Users\you\.claude\skills\sync-docs\scripts\sync-docs-trigger.ps1
    and this shim can be deleted. The target reads the same stdin.
#>
$target = Join-Path $env:USERPROFILE '.claude\skills\sync-docs\scripts\sync-docs-trigger.ps1'
if (Test-Path -LiteralPath $target) { & $target }
exit 0
