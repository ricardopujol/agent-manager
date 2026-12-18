# Shared Pester fixtures for the worktree and migration suites.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.

# Removal asks claude-custom to stop a worktree's sessions first (Stop-WorktreeSessions).
# Tests never reach the real one: 'none' skips it, and a test that needs it sets a fake.
$env:CLAUDE_WORKTREE_STOP_COMMAND = 'none'

function New-FakeStop {
    # A stand-in for `claude-custom <folder> --stop`: logs its arguments, stops the
    # process $env:FAKE_STOP_PID (a "background session" holding the folder), prints
    # $env:FAKE_STOP_OUT, and exits $env:FAKE_STOP_EXIT (default 0).
    $p = Join-Path $TestDrive ('fake-stop-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.ps1')
    $log = "$p.log"
    $body = @(
        "if (`$args -contains '--help') { if (`$env:FAKE_STOP_OLD) { 'claude-custom [folder]' } else { 'claude-custom [folder] --stop' }; exit 0 }",
        "Add-Content -LiteralPath '$log' -Value (`$args -join ' | ')",
        "if (`$env:FAKE_STOP_SLEEP) { Start-Sleep -Seconds ([int]`$env:FAKE_STOP_SLEEP) }",
        "if (`$env:FAKE_STOP_PID) { Stop-Process -Id ([int]`$env:FAKE_STOP_PID) -Force -ErrorAction SilentlyContinue; try { Wait-Process -Id ([int]`$env:FAKE_STOP_PID) -Timeout 10 -ErrorAction SilentlyContinue } catch { } }",
        "if (`$env:FAKE_STOP_OUT) { `$env:FAKE_STOP_OUT -split '\|' | ForEach-Object { `$_ } }",
        "exit ([int](`$(if (`$env:FAKE_STOP_EXIT) { `$env:FAKE_STOP_EXIT } else { '0' })))"
    ) -join "`r`n"
    [IO.File]::WriteAllText($p, $body)
    [pscustomobject]@{ Path = $p; Log = $log }
}

function Use-FakeStop($Fake, [scriptblock]$Body, [int]$StopPid = 0, [string]$Out = '', [int]$Exit = 0) {
    # Runs $Body with $Fake as the stop command, then puts 'none' back.
    $env:CLAUDE_WORKTREE_STOP_COMMAND = $Fake.Path
    $env:FAKE_STOP_PID = $(if ($StopPid) { [string]$StopPid } else { '' })
    $env:FAKE_STOP_OUT = $Out
    $env:FAKE_STOP_EXIT = [string]$Exit
    try { & $Body }
    finally {
        $env:CLAUDE_WORKTREE_STOP_COMMAND = 'none'
        foreach ($n in 'FAKE_STOP_PID', 'FAKE_STOP_OUT', 'FAKE_STOP_EXIT') { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
    }
}

function G {
    # Test-side git with a throwaway identity; output discarded.
    $repo = $args[0]; $rest = @($args | Select-Object -Skip 1)
    & git -C $repo -c user.email=t@t -c user.name=t @rest 2>$null | Out-Null
}

function New-Layout {
    # <box>\origin.git (bare) and <box>\<Name>\dev cloned from it, on develop,
    # with main + develop pushed. -Flat puts the repo at <box>\<Name> instead.
    param([string]$Name = 'proj', [switch]$Flat, [switch]$NoDevelop)
    $box = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $origin = Join-Path $box 'origin.git'
    New-Item -ItemType Directory -Force $box | Out-Null
    & git init -q --bare $origin 2>$null | Out-Null
    $repo = if ($Flat) { Join-Path $box $Name } else { Join-Path $box "$Name\dev" }
    New-Item -ItemType Directory -Force $repo | Out-Null
    & git init -q -b main $repo 2>$null | Out-Null
    [IO.File]::WriteAllText((Join-Path $repo 'readme.txt'), 'x')
    [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "documentation/`n.venv/`n")
    G $repo add -A
    G $repo commit -q -m init
    G $repo remote add origin $origin
    G $repo push -q -u origin main
    if (-not $NoDevelop) {
        G $repo switch -q -c develop
        G $repo push -q -u origin develop
    }
    [pscustomobject]@{ Box = $box; Origin = $origin; Repo = $repo; Container = $(if ($Flat) { $null } else { Join-Path $box $Name }) }
}

function PrOf($Repo, [string]$Branch) {
    # Merged-PR evidence as gh reports it: head branch name + head commit at merge time.
    [pscustomobject]@{ name = $Branch; oid = ((& git -C $Repo rev-parse $Branch 2>$null) -join '') }
}

function Add-Commit($Repo, $File = 'f.txt', $Msg = 'c') {
    [IO.File]::AppendAllText((Join-Path $Repo $File), "$Msg`n")
    G $Repo add -A
    G $Repo commit -q -m $Msg
}
