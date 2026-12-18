<#
.SYNOPSIS
    The inventory /pause and /unpause work from: one JSON line with a row per
    worktree of the repo at -Path (any folder in the repo): branch, HEAD,
    uncommitted changes (the first 40 lines; `changeCount` is how many there
    are), commits not on origin, half-done git operations,
    handoff brief and whether it's stale, merged marker, and `error` for a
    worktree git couldn't read. Plus the path of the pause manifest. Reads only.
    Exit 1 + one stderr line when -Path isn't in a git repo.
.EXAMPLE
    & "C:\Users\you\.claude\skills\pause\scripts\pause-status.ps1"
    & "C:\Users\you\.claude\skills\pause\scripts\pause-status.ps1" -Path C:\Users\you\VibeCode\music-pipeline\dev
#>
param([string]$Path = '.')
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Pause.ps1')
    $status = Get-PauseStatus -Path $Path
    # A lane with hundreds of untracked files would flood the session reading
    # this: the first 40 change lines, with the real count beside them.
    foreach ($lane in $status.lanes) {
        $lane | Add-Member -NotePropertyName changeCount -NotePropertyValue (@($lane.changes).Count)
        $lane.changes = @($lane.changes | Select-Object -First 40)
    }
    [Console]::Out.WriteLine(($status | ConvertTo-Json -Compress -Depth 4))
    exit 0
} catch {
    [Console]::Error.WriteLine("pause-status: $($_.Exception.Message)")
    exit 1
}
