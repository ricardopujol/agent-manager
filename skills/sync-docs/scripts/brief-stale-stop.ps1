<#
.SYNOPSIS
    Stop hook. When this branch's handoff brief is older than the branch's
    newest commit, block the end of the turn once and ask for the brief to be
    brought up to date (or deleted if the work is finished), so a later
    /pickup or /clear never resumes from a brief that describes old state.

    Lets the stop through when it has already blocked this turn
    (stop_hook_active), so it can never loop. Silent when there is no brief,
    no branch, no commit, or the brief is current. Runs at the end of every
    turn in every project, so it must never fail the stop: every error exits 0
    with no output.
#>
$ErrorActionPreference = 'SilentlyContinue'
try {
    $stdin = [Console]::In.ReadToEnd()
    if (-not $stdin.Trim()) { exit 0 }
    $hook = $stdin | ConvertFrom-Json
    if ($hook.stop_hook_active -eq $true) { exit 0 }
    $cwd = [string]$hook.cwd
    if (-not $cwd -or -not (Test-Path -LiteralPath $cwd -PathType Container)) { exit 0 }

    . (Join-Path $PSScriptRoot 'SyncDocs.ps1')
    $stale = Get-StaleBrief -Cwd $cwd
    if (-not $stale) { exit 0 }
    ConvertTo-HookJson @{ decision = 'block'; reason = (Get-StaleBriefStopReason $stale) }
} catch { }
exit 0
