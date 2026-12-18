<#
.SYNOPSIS
    Parks one lane for a shutdown: commits its uncommitted work on its own
    branch as "wip: pause <time>" and pushes the branch (never forced, never
    waiting on a prompt). The files on disk don't change. -Path is the lane's
    worktree (or any folder in it). Prints one JSON line
    {"path","branch","committed","head","pushed","pushError","skipped"}.

    `skipped` lists the untracked files it left out of the commit, on disk:
    {"path","reason"} with reason nested-repo, excluded, looks-like-secret or
    too-large (over 50 MB).

    Exit 1 + one stderr line on refusal, with nothing committed and the index
    as it was: develop/main/master, a detached HEAD, a git operation or a
    conflict half-done in that worktree, a lane /merged has finished, or a
    commit git refused (a hook).

    -Exclude: untracked files (or folders) to leave out as well, relative to
    the worktree. -NoPush skips the push.
.EXAMPLE
    & "C:\Users\you\.claude\skills\pause\scripts\pause-save.ps1" -Path C:\Users\you\VibeCode\music-pipeline\feat-music
    & "C:\Users\you\.claude\skills\pause\scripts\pause-save.ps1" -Path C:\Users\you\VibeCode\music-pipeline\feat-music -Exclude 'data\dump.bin','scratch'
#>
param([Parameter(Mandatory)][string]$Path, [string[]]$Exclude = @(), [switch]$NoPush)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Pause.ps1')
    $r = Save-PauseLane -Path $Path -Exclude $Exclude -NoPush:$NoPush
    [Console]::Out.WriteLine(($r | ConvertTo-Json -Compress -Depth 3))
    exit 0
} catch {
    [Console]::Error.WriteLine("pause-save: $($_.Exception.Message)")
    exit 1
}
