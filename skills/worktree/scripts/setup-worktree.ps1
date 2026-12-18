<#
.SYNOPSIS
    Contract E: gets a new worktree ready to run, from the project's manifest
    dev\.claude-custom\worktree-setup.json:
        {"copy": [".env", "config/local.json", "certs/"],
         "run":  ["python -m venv .venv", "npm ci"]}
    "copy": paths relative to dev\, copied to the same place in the worktree.
    Files or folders, real copies merged into what's there: a file the
    worktree already has is kept, a missing one is copied, so a run that
    failed partway is completed by the next. Never links: a link anywhere on
    the way fails. Missing in dev\ = failure.
    "run": commands run in order in the worktree via cmd /c, stdin closed,
    stopping at the first non-zero exit; each is killed (with its children)
    after -CommandTimeoutSeconds (default 30 min). Output streams to
    <git-dir>\claude-setup.log. No manifest: nothing to do.
    After the commands, a worktree with node_modules\electron that fails
    electron's own install check (dist\version, path.txt, dist\electron.exe;
    its postinstall stops after one file on Node 26, claude-custom #238) gets
    electron's cached zip unpacked by tar.exe and path.txt written; no cached
    zip = failure. ELECTRON_SKIP_BINARY_DOWNLOAD or ELECTRON_OVERRIDE_DIST_PATH
    set = left alone (electronSkipped). tar gets -CommandTimeoutSeconds too.
    stdout: one JSON line {"path","manifest","copied","kept","ran",
    "electronUnpacked" (the zip, or null),"electronSkipped","log"}, exit 0.
    Failure: exit 1 and one line on stderr naming the step.
    Run it right after new-worktree.ps1 (claude-custom's + button, /bedtime, Paris).
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\setup-worktree.ps1" -Path C:\Users\you\VibeCode\music-pipeline\feat-music
#>
param([Parameter(Mandatory)][string]$Path, [int]$CommandTimeoutSeconds = 1800)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Worktree.ps1')
    $r = Invoke-WorktreeSetup -Path $Path -CommandTimeoutSeconds $CommandTimeoutSeconds
    [Console]::Out.WriteLine(($r | ConvertTo-Json -Compress))
    exit 0
} catch {
    [Console]::Error.WriteLine(($_.Exception.Message -replace '\s+', ' ').Trim())
    exit 1
}
