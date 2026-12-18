<#
.SYNOPSIS
    Removes a project's finished worktrees: marked by /merged, still on the
    branch /merged finished, merged into develop, no handoff brief left,
    nothing using the folder (Remove-FinishedWorktree decides, under each
    folder's lock). -WaitFor first waits (up to -TimeoutSeconds) for that
    folder to be free: that's the session-end helper waiting for the session
    that just exited. -Exclude leaves one folder alone (the session that's
    starting). Logs one line per worktree removed, busy or failed.
    worktree-hook.ps1 starts it in the background; it's also safe to run by hand.
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\reap-worktrees.ps1" -Project C:\Users\you\VibeCode\music-pipeline
#>
param(
    [Parameter(Mandatory)][string]$Project,
    [string]$Exclude, [string]$WaitFor,
    [int]$TimeoutSeconds = 1800, [int]$IntervalSeconds = 10,
    # One removal pass this far into the wait, and the ONLY one that may stop
    # sessions (Ricardo, 2026-10-02; Dexter, PR #11 R2-2): for the -WaitFor
    # worktree alone (its own session just ended), it stops the windowless
    # claude-custom sessions that would otherwise keep the folder busy for the
    # whole timeout (Stop-WorktreeSessions, after every removal check). Not at
    # once: the session that just ended is still closing its own window. Not
    # later either: a session opened there since is someone's. Like the final
    # pass it covers every marked worktree of the project (Miguel 9), but stops
    # sessions for none of the others (Dexter, PR #11 F1).
    [int]$StopAfterSeconds = 60,
    [string]$Log
)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'Worktree.ps1')
    if (-not $Log) { $Log = Get-ReapLogPath }
    $logged = @{}
    function Write-ReapRows($rows) {
        foreach ($r in @($rows | Where-Object { @('removed', 'busy', 'failed') -contains $_.result })) {
            $line = '{0,-8} {1} ({2}){3}' -f $r.result, $r.path, $r.branch, $(if ($r.error) { ": $($r.error)" } else { '' })
            if ($logged.ContainsKey($line)) { continue }    # the mid-wait pass logged it already
            $logged[$line] = $true
            Write-ReapLog $Log $line
        }
    }
    if ($WaitFor) {
        $started = Get-Date
        $deadline = $started.AddSeconds($TimeoutSeconds)
        $passDone = $false
        $failedMid = $false
        while ((Test-Path -LiteralPath $WaitFor) -and -not (Test-FolderFree $WaitFor) -and (Get-Date) -lt $deadline) {
            if (-not $passDone -and ((Get-Date) - $started).TotalSeconds -ge $StopAfterSeconds) {
                $passDone = $true
                # removed AND failed (Dexter F4): a worktree removed with its
                # branch kept is gone from the final pass, so log it here. A
                # busy one is left for the final pass to log once.
                $mid = @(Invoke-WorktreeReap -Project $Project -Exclude $Exclude -StopFor $WaitFor)
                if ($mid | Where-Object { $_.result -eq 'failed' }) { $failedMid = $true }    # Dexter R2 L2: it counts in the exit code
                Write-ReapRows @($mid | Where-Object { $_.result -ne 'busy' })
                continue
            }
            Start-Sleep -Seconds $IntervalSeconds
        }
    }
    # Stops nothing (Ricardo, 2026-10-02): only the pass above may.
    $rows = @(Invoke-WorktreeReap -Project $Project -Exclude $Exclude)
    Write-ReapRows $rows
    if ($rows.Count) { $rows | Format-Table path, branch, result, error -AutoSize | Out-String -Width 250 }
    if ($failedMid -or ($rows | Where-Object { $_.result -eq 'failed' })) { exit 1 }
    exit 0
} catch {
    if (Get-Command Write-ReapLog -ErrorAction SilentlyContinue) {
        if (-not $Log) { $Log = Get-ReapLogPath }
        Write-ReapLog $Log "error    ${Project}: $($_.Exception.Message)"
    }
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
