<#
.SYNOPSIS
    SessionStart hook (matcher "clear"). After the user runs /clear, inject the
    project's fresh handoff brief (documentation\handoffs\CURRENT.md, or
    %TEMP%\CURRENT-<project>.md for projects without docs) into the new
    session, so the next message can simply be "continue" instead of /pickup.

    Silent when the session didn't start from /clear, when there is no brief,
    or when the brief is older than 12 hours. Must never fail the session
    start: every error exits 0 with no output.
#>
$ErrorActionPreference = 'SilentlyContinue'
try {
    $stdin = [Console]::In.ReadToEnd()
    if (-not $stdin.Trim()) { exit 0 }
    $hook = $stdin | ConvertFrom-Json
    if ($hook.source -ne 'clear') { exit 0 }
    $cwd = [string]$hook.cwd
    if (-not $cwd) { exit 0 }

    . (Join-Path $PSScriptRoot 'SyncDocs.ps1')
    $brief = Get-ClearBrief -Cwd $cwd
    if (-not $brief) { exit 0 }
    ConvertTo-HookJson @{ hookSpecificOutput = @{ hookEventName = 'SessionStart'; additionalContext = $brief } }
} catch { }
exit 0
