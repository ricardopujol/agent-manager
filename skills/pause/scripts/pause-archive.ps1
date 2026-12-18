<#
.SYNOPSIS
    Moves the repo's pause manifest (PAUSED.md) into the handoffs archive, so
    no later session resumes from it a second time. /unpause runs it BEFORE
    restarting anything: whoever archives the manifest owns the restart.
    Prints the archived path; prints nothing when there is no manifest.
.EXAMPLE
    & "C:\Users\you\.claude\skills\pause\scripts\pause-archive.ps1"
#>
param([string]$Path = '.')
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Pause.ps1')
    $main = @(Get-Worktrees (Resolve-Path -LiteralPath $Path).Path)[0].path
    $manifest = Get-PauseManifestPath -Main $main
    if (Test-Path -LiteralPath $manifest -PathType Leaf) { Move-BriefToArchive -Brief $manifest }
    exit 0
} catch {
    [Console]::Error.WriteLine("pause-archive: $($_.Exception.Message)")
    exit 1
}
