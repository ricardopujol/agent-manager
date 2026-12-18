<#
.SYNOPSIS
    SessionStart and SessionEnd hook: finished worktrees go away without
    anyone running a command. When the session's project has a worktree
    /merged marked, it starts reap-worktrees.ps1 hidden in the background
    (from dev\, so it never holds a folder it removes) and returns at once:
    - SessionEnd in a finished worktree: waits until this session has let go
      of the folder, then removes it.
    - SessionStart: removes the finished worktrees nothing is using, a
      catch-up for any a session end couldn't (e.g. a terminal that was
      started in the folder was still open).
    Decisions live in Get-ReapLaunch (Worktree.ps1). Must never fail or slow
    the session: it always exits 0 with no output, and writes what went wrong
    to the reap log (~\.claude\logs\worktree-reap.log) instead (Miguel 3).
#>
$ErrorActionPreference = 'SilentlyContinue'
try {
    . (Join-Path $PSScriptRoot 'Worktree.ps1')
    # stdin as UTF-8: PS 5.1 would decode it with the console code page and
    # mangle a non-ASCII project path (Miguel 8).
    $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding($false)))
    $stdin = $reader.ReadToEnd()
    if (-not $stdin.Trim()) { exit 0 }
    $ErrorActionPreference = 'Stop'
    $launch = Get-ReapLaunch -HookInput ($stdin | ConvertFrom-Json)
    if ($launch) {
        $argv = @('-NoProfile', '-NonInteractive', '-File', (Join-Path $PSScriptRoot 'reap-worktrees.ps1')) + @($launch.arguments)
        $line = ($argv | ForEach-Object { ConvertTo-CommandLineArg ([string]$_) }) -join ' '
        # The full path, not whatever `powershell` PATH finds first (Miguel 9).
        Start-Process (Join-Path $PSHOME 'powershell.exe') -ArgumentList $line -WorkingDirectory $launch.workingDirectory -WindowStyle Hidden | Out-Null
        $i = [array]::IndexOf([string[]]$launch.arguments, '-WaitFor')
        if ($i -ge 0) { Write-ReapLog (Get-ReapLogPath) "waiting  $($launch.arguments[$i + 1]) (its session ended)" }
    }
} catch {
    try { Write-ReapLog (Get-ReapLogPath) "hook     error: $($_.Exception.Message)" } catch { }
}
exit 0
