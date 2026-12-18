<#
.SYNOPSIS
    PostToolUse hook (Write|Edit). When Claude edits a satellite doc under a
    project's documentation/ folder outside a /sync-docs run, leave a short
    reminder that a sync is owed. It does NOT ask for an immediate sync: the
    next /sync-docs run finds the edit itself (sync-start lists changed docs).

    Silent for: the build log, history, README and handoffs (sync-docs owns
    them), the Obsidian vault, any edit made while a sync is running, and
    repeat edits in the same project within 45 seconds.

    Runs on every Write/Edit in every project, so it bails out on a cheap
    string check before loading the library, and it must never fail the tool
    call: every error exits 0 with no output.
#>
$ErrorActionPreference = 'SilentlyContinue'
try {
    $stdin = [Console]::In.ReadToEnd()
    if (-not $stdin.Trim()) { exit 0 }
    if ($stdin -notmatch '(?i)documentation') { exit 0 }
    $filePath = [string](($stdin | ConvertFrom-Json).tool_input.file_path)
    if ($filePath.Replace('/', '\') -notmatch '(?i)\\documentation\\.+\.md$') { exit 0 }

    . (Join-Path $PSScriptRoot 'SyncDocs.ps1')
    if (-not (Test-ShouldNudge -FilePath $filePath -StateDir $env:TEMP)) { exit 0 }

    $leaf = Split-Path $filePath -Leaf
    $msg = "SYNC_DOCS_TRIGGER: '$leaf' changed outside a /sync-docs run. No need to sync now; the next /sync-docs checkpoint will list it as changed and roll it into the build log. Run one before any /clear."
    ConvertTo-HookJson @{ hookSpecificOutput = @{ hookEventName = 'PostToolUse'; additionalContext = $msg } }
} catch { }
exit 0
