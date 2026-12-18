# Pester 3.4 tests for scripts-global/heavy-lock.ps1, the machine-wide heavy-work lock (2026-11-07).
# Run: Invoke-Pester -Script .\tests\heavy-lock.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
#
# The script keys every file off $env:TEMP. Each test makes a fresh private folder (New-LockBox), and TEMP, TMP and
# the test seams are set on the CHILD process's environment only (Start-HeavyLock), never on this shell's: a Ctrl+C
# mid-run leaves nothing behind (Miguel PR #40 M5). The runner refuses to start without a box, or with the real TEMP.
# The exit codes and the status lines are a contract claude-custom's host/heavy-lock.js parses (parseStatus, the
# "(pid N start T)" owner form, the "busy: ..." and "machine too loaded: ..." lines).
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:LockScript = (Resolve-Path (Join-Path $here '..\scripts-global\heavy-lock.ps1')).Path
$script:RealTemp = $env:TEMP
$script:Box = $null
$script:Ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:Seams = 'HEAVY_LOCK_TEST_LOAD_FILE', 'HEAVY_LOCK_TEST_POLL_SECONDS', 'HEAVY_LOCK_TEST_PAUSE_MS', 'HEAVY_LOCK_TEST_RECLAIM_PAUSE_MS',
    'HEAVY_LOCK_TEST_RENAME_PAUSE_MS',
    'HEAVY_LOCK_TEST_PROGRESS_SECONDS', 'HEAVY_LOCK_TEST_RESAMPLE_SECONDS'

function New-LockBox {
    # A private TEMP for one test, a machine load that passes the gate, and a fast poll. The child's environment lives
    # in $b.Env (a test changes a seam there, before Start-HeavyLock); it becomes the box every run in this test uses.
    $box = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force $box | Out-Null
    $load = Join-Path $box 'load.txt'
    [IO.File]::WriteAllText($load, "16 10`n")
    $lockDir = Join-Path $box 'claude-custom-heavy.lock'
    $b = [pscustomobject]@{
        Box = $box; Load = $load; LockDir = $lockDir; OwnerFile = (Join-Path $lockDir 'owner.txt')
        Queue = (Join-Path $box 'claude-custom-heavy.queue'); Work = (Join-Path $box 'claude-custom-heavy.work.json')
        Env = @{ TEMP = $box; TMP = $box; HEAVY_LOCK_TEST_LOAD_FILE = $load; HEAVY_LOCK_TEST_POLL_SECONDS = '0.2'; HEAVY_LOCK_TEST_RESAMPLE_SECONDS = '0.2' }
    }
    $script:Box = $b
    $b
}

function Reset-LockEnv { $script:Box = $null }

function Start-HeavyLock([string[]]$ArgList) {
    # The script in its own powershell, stdout and stderr read apart, with the box's TEMP and seams on ITS environment
    # only. Returns a handle for Wait-HeavyLock.
    $b = $script:Box
    if (-not $b -or -not $b.Env.TEMP -or $b.Env.TEMP -eq $script:RealTemp) { throw 'refusing to run heavy-lock.ps1 without a private TEMP (New-LockBox)' }
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:LockScript) + @($ArgList)
    $quoted = foreach ($a in $all) { if ($a -eq '' -or $a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a } }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:Ps
    $psi.Arguments = $quoted -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    # A seam this shell happens to carry never reaches the child; only the box's do.
    foreach ($n in $script:Seams) { if ($psi.EnvironmentVariables.ContainsKey($n)) { $psi.EnvironmentVariables.Remove($n) } }
    foreach ($k in $b.Env.Keys) { if ($b.Env[$k]) { $psi.EnvironmentVariables[$k] = [string]$b.Env[$k] } }
    $p = [System.Diagnostics.Process]::Start($psi)
    [pscustomobject]@{ P = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync(); Started = Get-Date }
}

function Wait-HeavyLock($h, [int]$TimeoutSec = 120) {
    # Waits for the run this test started (its own handle); one that hangs is stopped by that handle, never by name.
    if (-not $h.P.WaitForExit($TimeoutSec * 1000)) { try { $h.P.Kill() } catch { }; throw 'heavy-lock.ps1 did not finish' }
    $h.P.WaitForExit()
    $out = $h.Out.Result
    [pscustomobject]@{
        Code = $h.P.ExitCode; Out = $out.Trim(); Err = $h.Err.Result.Trim()
        Lines = @($out -split "`r?`n" | Where-Object { $_ }); Seconds = ((Get-Date) - $h.Started).TotalSeconds
    }
}

function Stop-HeavyLock($h) {
    # Cleanup for a background run this test started: stopped by its own handle if it's still going.
    if ($h -and -not $h.P.HasExited) { try { $h.P.Kill(); $h.P.WaitForExit(10000) | Out-Null } catch { } }
}

function Invoke-HeavyLock { Wait-HeavyLock (Start-HeavyLock ([string[]]$args)) }

function Test-StartReadable([int]$Id) {
    # PowerShell gives $null, not an error, for a start time it may not read (another user's process, non-elevated).
    try { return $null -ne (Get-Process -Id $Id -ErrorAction Stop).StartTime } catch { return $false }
}

function Get-MyStart { (Get-Process -Id $PID).StartTime.ToFileTimeUtc() }
function Get-LiveOwner([string]$Label = 'lane: live') { "$Label (pid $PID start $(Get-MyStart))" }

function Get-GoneProcess {
    # A process that has run and ended: its pid and start time, as a dead holder's owner string would carry them.
    $p = Start-Process -FilePath $script:Ps -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Milliseconds 700' -PassThru -WindowStyle Hidden
    $start = $p.StartTime.ToFileTimeUtc()
    $p.WaitForExit()
    [pscustomobject]@{ Id = $p.Id; Start = $start }
}

function Set-Holder($b, [string]$Owner, [double]$AgeMinutes = 0) {
    # A held slot as the script leaves it: the lock folder, its owner.txt, and the folder's age.
    New-Item -ItemType Directory -Force $b.LockDir | Out-Null
    [IO.File]::WriteAllText($b.OwnerFile, "$Owner (since 10:00:00)")
    if ($AgeMinutes) { (Get-Item -LiteralPath $b.LockDir).CreationTime = (Get-Date).AddMinutes(-$AgeMinutes) }
}

function Add-Ticket($b, [int]$ProcId, [long]$StartTicks, [string]$Who, [long]$Stamp = 1) {
    # A queue ticket as the script writes it; $Stamp 1 makes it older than any real one.
    New-Item -ItemType Directory -Force $b.Queue | Out-Null
    $t = Join-Path $b.Queue ('{0:D20}-{1}.ticket' -f $Stamp, $ProcId)
    [IO.File]::WriteAllLines($t, [string[]]@("$ProcId $StartTicks", "$Who (asked 10:00:00)"))
    $t
}

function Get-Tickets($b) { @(Get-ChildItem -LiteralPath $b.Queue -Filter '*.ticket' -ErrorAction SilentlyContinue) }

Describe 'the test runner itself leaves this shell alone (H9, Miguel PR #40 M5)' {
    AfterEach { Reset-LockEnv }

    It 'runs the script in a private TEMP without setting TEMP or any seam in the Pester shell' {
        $b = New-LockBox
        $env:TEMP | Should Be $script:RealTemp
        @(Get-ChildItem Env: | Where-Object { $_.Name -like 'HEAVY_LOCK_TEST_*' }).Count | Should Be 0
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0
        $r.Code | Should Be 0
        Test-Path $b.OwnerFile | Should Be $true
        $env:TEMP | Should Be $script:RealTemp
    }
}

Describe 'heavy-lock.ps1 status (the lines host/heavy-lock.js parseStatus reads)' {
    AfterEach { Reset-LockEnv }

    It 'says free, then the load, when nobody holds the slot' {
        $b = New-LockBox
        $r = Invoke-HeavyLock
        $r.Code | Should Be 0
        $r.Lines[0] | Should Be 'free'
        $r.Lines[-1] | Should Be 'load: 16 GB free RAM, 10% CPU'
    }
    It 'names the holder on a "held: " line' {
        $b = New-LockBox
        Set-Holder $b 'lane: a (pid 1 start 2)'
        $r = Invoke-HeavyLock
        $r.Lines[0] | Should Be 'held: lane: a (pid 1 start 2) (since 10:00:00)'
    }
    It 'lists live tickets oldest first as "queue n: " lines, and drops a dead one' {
        $b = New-LockBox
        $ticks = (Get-Process -Id $PID).StartTime.Ticks
        Add-Ticket $b $PID $ticks 'lane: first' 1 | Out-Null
        $dead = Add-Ticket $b $PID 1 'lane: dead' 2
        Add-Ticket $b $PID $ticks 'lane: second' 3 | Out-Null
        $r = Invoke-HeavyLock
        $r.Lines[1] | Should Be 'queue 1: lane: first (asked 10:00:00)'
        $r.Lines[2] | Should Be 'queue 2: lane: second (asked 10:00:00)'
        Test-Path -LiteralPath $dead | Should Be $false
    }
}

Describe 'heavy-lock.ps1 -Acquire (today''s contract)' {
    AfterEach { Reset-LockEnv }

    It 'takes a free slot: exit 0, "acquired: <owner>", owner.txt written, its ticket gone' {
        $b = New-LockBox
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a (pid 1 start 2)' -WaitMinutes 0
        $r.Code | Should Be 0
        $r.Lines[-1] | Should Be 'acquired: lane: a (pid 1 start 2)'
        (Get-Content -LiteralPath $b.OwnerFile -Raw).Trim() | Should Match '^lane: a \(pid 1 start 2\) \(since \d\d:\d\d:\d\d\)$'
        (Get-Tickets $b).Count | Should Be 0
    }
    It 'needs an owner: exit 1' {
        $b = New-LockBox
        $r = Invoke-HeavyLock -Acquire -WaitMinutes 0
        $r.Code | Should Be 1
        Test-Path $b.LockDir | Should Be $false
    }
    It 'gives up on a live holder after the wait: exit 2, "busy: <holder>", the lock untouched' {
        $b = New-LockBox
        $owner = Get-LiveOwner
        Set-Holder $b $owner
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
        $r.Lines[0] | Should Be "busy: $owner (since 10:00:00)"
        (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Be "$owner (since 10:00:00)"
    }
    It 'gives up on a by-hand holder under 60 minutes old the same way' {
        $b = New-LockBox
        Set-Holder $b 'ricardo: by hand' 30
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
        $r.Lines[0] | Should Be 'busy: ricardo: by hand (since 10:00:00)'
    }
    It 'takes over a by-hand hold older than 60 minutes (the age rule a hold with no pid keeps)' {
        $b = New-LockBox
        Set-Holder $b 'ricardo: by hand' 61
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
        (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Match '^lane: b \(since '
    }
    It 'goes in queue order: a live older ticket keeps a free slot from a later asker (exit 2, "n ahead in the queue")' {
        $b = New-LockBox
        Add-Ticket $b $PID (Get-Process -Id $PID).StartTime.Ticks 'lane: first' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: later' -WaitMinutes 0
        $r.Code | Should Be 2
        $r.Lines[0] | Should Be 'busy: 1 ahead in the queue'
        Test-Path $b.LockDir | Should Be $false
    }
    It 'drops a dead ticket ahead of it and takes the slot' {
        $b = New-LockBox
        $dead = Add-Ticket $b $PID 1 'lane: dead'
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: later' -WaitMinutes 0
        $r.Code | Should Be 0
        Test-Path -LiteralPath $dead | Should Be $false
    }
    It 'refuses on load: exit 3, "machine too loaded: <free> GB free, <cpu>% CPU", nothing held' {
        $b = New-LockBox
        [IO.File]::WriteAllText($b.Load, "2 90`n")
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0
        $r.Code | Should Be 3
        $r.Lines[-1] | Should Match '^machine too loaded: 2 GB free, 90% CPU'
        Test-Path $b.LockDir | Should Be $false
    }
}

Describe 'heavy-lock.ps1 -Release (today''s contract)' {
    AfterEach { Reset-LockEnv }

    It 'releases for the owner string the holder starts with: exit 0, "released", the lock gone' {
        $b = New-LockBox
        Set-Holder $b 'lane: a (pid 1 start 2)'
        $r = Invoke-HeavyLock -Release -Owner 'lane: a (pid 1 start 2)'
        $r.Code | Should Be 0
        $r.Lines[-1] | Should Be 'released'
        Test-Path $b.LockDir | Should Be $false
    }
    It 'refuses another owner: exit 2, "held by someone else: <holder>", the lock kept' {
        $b = New-LockBox
        Set-Holder $b 'lane: a (pid 1 start 2)'
        $r = Invoke-HeavyLock -Release -Owner 'lane: b (pid 1 start 2)'
        $r.Code | Should Be 2
        $r.Lines[-1] | Should Be 'held by someone else: lane: a (pid 1 start 2) (since 10:00:00)'
        Test-Path $b.LockDir | Should Be $true
    }
    It 'refuses a bare -Release: exit 2, the lock kept' {
        $b = New-LockBox
        Set-Holder $b 'lane: a (pid 1 start 2)'
        $r = Invoke-HeavyLock -Release
        $r.Code | Should Be 2
        $r.Lines[-1] | Should Match '^refused: -Release needs -Owner'
        Test-Path $b.LockDir | Should Be $true
    }
    It 'says "not held" with exit 0 when nobody holds it' {
        $b = New-LockBox
        $r = Invoke-HeavyLock -Release -Owner 'lane: a'
        $r.Code | Should Be 0
        $r.Lines[-1] | Should Be 'not held'
    }
}

Describe 'heavy-lock.ps1 takes over an old hold only when its owner is gone (fix 1, Dexter PR #237 finding 3)' {
    AfterEach { Reset-LockEnv }

    It 'keeps an hour-old hold whose "(pid N start T)" owner still runs' {
        $b = New-LockBox
        $owner = Get-LiveOwner 'lane: long suite'
        Set-Holder $b $owner 61
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
        $r.Lines[0] | Should Be "busy: $owner (since 10:00:00)"
        (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Be "$owner (since 10:00:00)"
    }
    It 'keeps an hour-old hold whose asker is gone while the work it recorded still runs' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "lane: wrapper (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner 61
        [IO.File]::WriteAllText($b.Work, ('{"owner":"' + $owner + '","work":[{"pid":' + $PID + ',"start":"' + (Get-MyStart) + '"}]}'))
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
        (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Be "$owner (since 10:00:00)"
    }
    It 'takes an hour-old hold whose owner pid is gone' {
        $b = New-LockBox
        $g = Get-GoneProcess
        Set-Holder $b "lane: dead (pid $($g.Id) start $($g.Start))" 61
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
        (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Match '^lane: b \(since '
    }
    It 'takes an hour-old hold whose owner pid now belongs to another process (another start time)' {
        $b = New-LockBox
        Set-Holder $b "lane: reused (pid $PID start 1)" 61
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
    }
    It 'keeps the age rule when the work record cannot be read (can''t tell is never live forever)' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "lane: wrapper (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner 61
        [IO.File]::WriteAllText($b.Work, '{ not json')
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
    }
}

Describe 'heavy-lock.ps1 never frees a slot whose owner is not written yet (fix 7, Dexter PR #237 finding 4)' {
    AfterEach { Reset-LockEnv }

    It '-Release refuses a held slot with no owner.txt: exit 2, the lock kept' {
        $b = New-LockBox
        New-Item -ItemType Directory -Force $b.LockDir | Out-Null
        $r = Invoke-HeavyLock -Release -Owner 'lane: dead (pid 1 start 2)'
        $r.Code | Should Be 2
        $r.Lines[-1] | Should Match '^refused: '
        Test-Path $b.LockDir | Should Be $true
    }
    It 'a second reclaimer landing between the winner''s folder and its owner write is refused, and the winner holds the slot' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = '10000'
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: winner', '-WaitMinutes', '1')
        try {
            $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = ''
            $until = (Get-Date).AddSeconds(30)
            while (-not (Test-Path $b.LockDir) -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 50 }
            Test-Path $b.LockDir | Should Be $true
            Test-Path $b.OwnerFile | Should Be $false
            # The Node-side reclaimer: a non-owner -Release. The line proves it landed in the ownerless window (Miguel M4).
            $rel = Invoke-HeavyLock -Release -Owner 'lane: dead (pid 1 start 2)'
            $rel.Code | Should Be 2
            $rel.Lines[-1] | Should Match '^refused: the slot has no readable owner\.txt'
            # The script-side reclaimer: another -Acquire sees a fresh ownerless hold ('unknown', not old) and keeps it.
            $other = Invoke-HeavyLock -Acquire -Owner 'lane: other' -WaitMinutes 0
            $other.Code | Should Be 2
            $other.Lines[0] | Should Match '^busy: '
            Test-Path $b.LockDir | Should Be $true
            $r = Wait-HeavyLock $h
            $r.Code | Should Be 0
            $r.Lines[-1] | Should Be 'acquired: lane: winner'
            (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Match '^lane: winner \(since '
            @(Get-ChildItem -LiteralPath $b.LockDir | ForEach-Object { $_.Name }) -join ',' | Should Be 'owner.txt'
        } finally { Stop-HeavyLock $h }
    }
}

Describe 'heavy-lock.ps1 frees a dead holder inside its own wait, so the waiter keeps its place (fix 2)' {
    AfterEach { Reset-LockEnv }

    It 'takes a fresh slot whose "(pid N start T)" owner is gone, in the same call, ahead of a later ticket' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "lane: killed (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner
        $later = Add-Ticket $b $PID (Get-Process -Id $PID).StartTime.Ticks 'lane: later' ([long]::MaxValue)
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: waiter' -WaitMinutes 0
        $r.Code | Should Be 0
        $r.Lines[-1] | Should Be 'acquired: lane: waiter'
        $r.Err | Should Match ([regex]::Escape("freed the slot of a dead holder: $owner"))
        Test-Path -LiteralPath $later | Should Be $true
    }
    It 'keeps a fresh slot whose asker is gone while its recorded work runs' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "lane: wrapper (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner
        [IO.File]::WriteAllText($b.Work, ('{"owner":"' + $owner + '","work":[{"pid":' + $PID + ',"start":null}]}'))
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: waiter' -WaitMinutes 0
        $r.Code | Should Be 2
        (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Be "$owner (since 10:00:00)"
    }
    It 'keeps a fresh slot whose work record cannot be read (can''t tell is not dead)' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "lane: wrapper (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner
        [IO.File]::WriteAllText($b.Work, '{ not json')
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: waiter' -WaitMinutes 0
        $r.Code | Should Be 2
    }
}

Describe 'heavy-lock.ps1 says on stderr, once a minute, why -Acquire still waits (fix 3)' {
    AfterEach { Reset-LockEnv }

    It 'names the holder and the wait so far, and leaves stdout''s lines as they were' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PROGRESS_SECONDS = '1'
        $owner = Get-LiveOwner
        Set-Holder $b $owner
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0.05
        $r.Code | Should Be 2
        $r.Lines[0] | Should Be "busy: $owner (since 10:00:00)"
        $r.Err | Should Match ('(?m)^\[heavy-lock\] waited \d+:\d\d for the slot, held by ' + [regex]::Escape($owner))
    }
    It 'names the tickets ahead when the slot is free but it is not this one''s turn' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PROGRESS_SECONDS = '1'
        Add-Ticket $b $PID (Get-Process -Id $PID).StartTime.Ticks 'lane: first' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: later' -WaitMinutes 0.05
        $r.Err | Should Match '(?m)^\[heavy-lock\] waited \d+:\d\d for the slot: 1 ahead in the queue'
    }
    It 'prints nothing on stderr but the test-seam line when the slot is taken at once' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PROGRESS_SECONDS = '1'
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0.05
        $r.Code | Should Be 0
        @($r.Err -split "`r?`n" | Where-Object { $_ }).Count | Should Be 1
        $r.Err | Should Match '^\[heavy-lock\] test seam on: '
    }
    It 'names every seam that is on, in one stderr line (an inherited seam is never silent; Miguel PR #40 S3)' {
        $b = New-LockBox
        $r = Invoke-HeavyLock
        $r.Err | Should Match '^\[heavy-lock\] test seam on: .*HEAVY_LOCK_TEST_LOAD_FILE'
        $r.Err | Should Match 'HEAVY_LOCK_TEST_POLL_SECONDS'
        $r.Lines[0] | Should Be 'free'
    }
}

Describe 'heavy-lock.ps1 give-up lines say when the load gate was the reason (fix 4)' {
    AfterEach { Reset-LockEnv }

    It 'exit 3 says since when the slot was free but gated, at the end of its line' {
        $b = New-LockBox
        [IO.File]::WriteAllText($b.Load, "2 90`n")
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0.02
        $r.Code | Should Be 3
        $r.Lines[-1] | Should Match '^machine too loaded: 2 GB free, 90% CPU \(slot free since \d\d:\d\d:\d\d\)$'
    }
    It 'a queue give-up keeps "busy: n ahead in the queue" whole and says on the next line that the first is load-gated' {
        $b = New-LockBox
        [IO.File]::WriteAllText($b.Load, "2 90`n")
        $first = Start-HeavyLock @('-Acquire', '-Owner', 'lane: first', '-WaitMinutes', '1')
        try {
            $until = (Get-Date).AddSeconds(30)
            while (-not @(Get-ChildItem -LiteralPath $b.Queue -Filter '*.gate' -ErrorAction SilentlyContinue).Count -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 100 }
            $r = Invoke-HeavyLock -Acquire -Owner 'lane: later' -WaitMinutes 0
            $r.Code | Should Be 2
            $r.Lines[0] | Should Be 'busy: 1 ahead in the queue'
            $r.Lines[1] | Should Match '^first in line: held back by the load gate since \d\d:\d\d:\d\d$'
        } finally { Stop-HeavyLock $first }
    }
    It 'says the first in line is not load-gated when it has not said so' {
        $b = New-LockBox
        Add-Ticket $b $PID (Get-Process -Id $PID).StartTime.Ticks 'lane: first' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: later' -WaitMinutes 0
        $r.Lines[0] | Should Be 'busy: 1 ahead in the queue'
        $r.Lines[1] | Should Be 'first in line: not held back by the load gate'
    }
}

Describe 'heavy-lock.ps1 gives up on time (fix 5)' {
    AfterEach { Reset-LockEnv }

    It 'sleeps no longer than the time left, so a 3-second wait under the 20-second poll ends in seconds, not 20' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_POLL_SECONDS = ''
        Set-Holder $b (Get-LiveOwner)
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0.05
        $r.Code | Should Be 2
        $r.Seconds | Should BeLessThan 12
    }
}

Describe 'heavy-lock.ps1 samples the load twice before refusing on it (fix 6)' {
    AfterEach { Reset-LockEnv }

    It 'takes the slot when a loaded first sample is followed by a calm one' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_RESAMPLE_SECONDS = '0.2'
        [IO.File]::WriteAllText($b.Load, "2 90`n16 10`n")
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0
        $r.Code | Should Be 0
    }
    It 'refuses when both samples are loaded, and names the load that refused it' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_RESAMPLE_SECONDS = '0.2'
        [IO.File]::WriteAllText($b.Load, "2 90`n3 80`n16 10`n")
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0
        $r.Code | Should Be 3
        $r.Lines[-1] | Should Match '^machine too loaded: 3 GB free, 80% CPU'
    }
}

Describe 'heavy-lock.ps1 counts a holder live only when proven: doubt keeps the 60-minute takeover (H1, Dexter PR #40 finding 1)' {
    AfterEach { Reset-LockEnv }

    It 'takes an hour-old hold whose asker is gone and whose only recorded child has no start (start: null)' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "npm test (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner 61
        [IO.File]::WriteAllText($b.Work, ('{"owner":"' + $owner + '","work":[{"pid":' + $PID + ',"start":null}]}'))
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
    }
    It 'takes an hour-old hold whose owner pid now runs with a start that cannot be read (pid 4, System)' {
        $readable = Test-StartReadable 4
        if ($readable) { Set-TestInconclusive 'pid 4''s start is readable in this (elevated) shell, so it is not an unreadable-start case here' }
        $b = New-LockBox
        Set-Holder $b 'npm test (pid 4 start 133000000000000000)' 61
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
    }
    It 'keeps a fresh hold whose owner pid runs with a start that cannot be read (doubt is not dead)' {
        $readable = Test-StartReadable 4
        if ($readable) { Set-TestInconclusive 'pid 4''s start is readable in this (elevated) shell' }
        $b = New-LockBox
        Set-Holder $b 'npm test (pid 4 start 133000000000000000)'
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
    }
    It 'still keeps an hour-old hold whose recorded child is proven live (readable, matching start)' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $owner = "npm test (pid $($g.Id) start $($g.Start))"
        Set-Holder $b $owner 61
        [IO.File]::WriteAllText($b.Work, ('{"owner":"' + $owner + '","work":[{"pid":9,"start":null},{"pid":' + $PID + ',"start":"' + (Get-MyStart) + '"}]}'))
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
    }
}

Describe 'heavy-lock.ps1 frees only the hold it judged, and a maker that loses the owner rename keeps its hands off (H2)' {
    AfterEach { Reset-LockEnv }

    It 'a waiter held between judging a dead holder and freeing it does not free the live holder that took the slot meanwhile' {
        $b = New-LockBox
        $g = Get-GoneProcess
        Set-Holder $b "npm test (pid $($g.Id) start $($g.Start))"
        $b.Env.HEAVY_LOCK_TEST_RECLAIM_PAUSE_MS = '6000'
        $marker = Join-Path $b.Box 'heavy-lock-test-reclaim-paused'
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: a', '-WaitMinutes', '0.15')
        try {
            $b.Env.HEAVY_LOCK_TEST_RECLAIM_PAUSE_MS = ''
            $until = (Get-Date).AddSeconds(30)
            while (-not (Test-Path -LiteralPath $marker) -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 50 }
            Test-Path -LiteralPath $marker | Should Be $true
            # Meanwhile B freed the dead holder and took the slot (B lives: this test process).
            Remove-Item -LiteralPath $b.LockDir -Recurse -Force
            $live = Get-LiveOwner 'lane: B'
            Set-Holder $b $live
            $r = Wait-HeavyLock $h
            $r.Code | Should Be 2
            (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Be "$live (since 10:00:00)"
            $r.Err | Should Not Match 'freed the slot'
        } finally { Stop-HeavyLock $h }
    }
    It 'a maker whose owner rename finds another owner already there removes only its temp file and says it lost the race' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = '4000'
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: loser', '-WaitMinutes', '0.15')
        try {
            $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = ''
            $until = (Get-Date).AddSeconds(30)
            while (-not (Test-Path $b.LockDir) -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 50 }
            $winner = Get-LiveOwner 'lane: winner'
            [IO.File]::WriteAllText($b.OwnerFile, "$winner (since 10:00:00)")
            $r = Wait-HeavyLock $h
            $r.Code | Should Be 2
            $r.Err | Should Match 'lost the race'
            (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Be "$winner (since 10:00:00)"
            @(Get-ChildItem -LiteralPath $b.LockDir | ForEach-Object { $_.Name }) -join ',' | Should Be 'owner.txt'
        } finally { Stop-HeavyLock $h }
    }
}

Describe 'heavy-lock.ps1 reads claude-custom''s work file as UTF-8 (H3, Dexter PR #40 finding 3)' {
    AfterEach { Reset-LockEnv }

    It 'keeps a hold whose non-ASCII owner (written by Node as BOM-less UTF-8) recorded a live child' {
        $b = New-LockBox
        $g = Get-GoneProcess
        $label = 'prueba an' + [char]0xE1 + 'lisis'
        $owner = "$label (pid $($g.Id) start $($g.Start))"
        New-Item -ItemType Directory -Force $b.LockDir | Out-Null
        # owner.txt as the script writes it (Set-Content -Encoding utf8: with a BOM); the work file as Node writes it (no BOM).
        [IO.File]::WriteAllText($b.OwnerFile, "$owner (since 10:00:00)", (New-Object System.Text.UTF8Encoding $true))
        $json = '{"owner":"' + $owner + '","work":[{"pid":' + $PID + ',"start":"' + (Get-MyStart) + '"}]}'
        [IO.File]::WriteAllText($b.Work, $json, (New-Object System.Text.UTF8Encoding $false))
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
        Test-Path $b.OwnerFile | Should Be $true
    }
}

Describe 'heavy-lock.ps1 -Release says so when the delete fails (H6, Miguel PR #40 M1)' {
    AfterEach { Reset-LockEnv }

    It 'exits 1 with "release failed" on stderr, never "released", and the hold stays where it was' {
        $b = New-LockBox
        Set-Holder $b 'lane: a (pid 1 start 2)'
        # owner.txt open for reading without delete sharing, as a reader in another process holds it.
        $fs = [IO.File]::Open($b.OwnerFile, 'Open', 'Read', 'Read')
        try {
            $r = Invoke-HeavyLock -Release -Owner 'lane: a (pid 1 start 2)'
        } finally { $fs.Dispose() }
        $r.Code | Should Be 1
        $r.Out | Should Not Match 'released'
        $r.Err | Should Match 'release failed'
        Test-Path $b.OwnerFile | Should Be $true
    }
}

Describe 'heavy-lock.ps1 says when it could not take a free slot, and never calls that load (H7, Miguel PR #40 M2)' {
    AfterEach { Reset-LockEnv }

    function Add-PlantedTemp($b, [int]$ChildPid) {
        # A folder where the child's owner temp file goes: Set-Content on it throws, as a failed write would.
        New-Item -ItemType Directory -Force (Join-Path $b.LockDir "owner.$ChildPid.tmp") -ErrorAction SilentlyContinue | Out-Null
    }

    It 'a failed owner write is said on stderr, gives the folder back, and the next pass takes the slot whole' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = '3000'
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: a', '-WaitMinutes', '0.5')
        try {
            $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = ''
            $until = (Get-Date).AddSeconds(30)
            while (-not (Test-Path $b.LockDir) -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 20 }
            Add-PlantedTemp $b $h.P.Id
            $r = Wait-HeavyLock $h
            $r.Err | Should Match '(?m)^\[heavy-lock\] could not take the slot: '
            $r.Code | Should Be 0
            @($r.Lines | Where-Object { $_ -like 'acquired:*' }).Count | Should Be 1
            (Get-Content -LiteralPath $b.OwnerFile -Raw) | Should Match '^lane: a \(since '
            @(Get-ChildItem -LiteralPath $b.LockDir | ForEach-Object { $_.Name }) -join ',' | Should Be 'owner.txt'
        } finally { Stop-HeavyLock $h }
    }
    It 'a write that fails until the deadline ends with its own line and exit 1, not "machine too loaded"' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = '700'
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: a', '-WaitMinutes', '0.1')
        try {
            $b.Env.HEAVY_LOCK_TEST_PAUSE_MS = ''
            $until = (Get-Date).AddSeconds(60)
            while (-not $h.P.HasExited -and (Get-Date) -lt $until) {
                if (Test-Path $b.LockDir) { Add-PlantedTemp $b $h.P.Id }
                Start-Sleep -Milliseconds 20
            }
            $r = Wait-HeavyLock $h
            $r.Code | Should Be 1
            $r.Lines[-1] | Should Match '^could not take the slot: '
            $r.Out | Should Not Match 'machine too loaded'
            Test-Path $b.LockDir | Should Be $false
        } finally { Stop-HeavyLock $h }
    }
}

Describe 'heavy-lock.ps1 counts only the tickets ahead of its own (H8, Miguel PR #40 M3)' {
    AfterEach { Reset-LockEnv }

    It 'one ticket ahead and one behind: "1 ahead", in the give-up line and the progress line' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PROGRESS_SECONDS = '1'
        $ticks = (Get-Process -Id $PID).StartTime.Ticks
        Add-Ticket $b $PID $ticks 'lane: ahead' 1 | Out-Null
        Add-Ticket $b $PID $ticks 'lane: behind' ([long]::MaxValue) | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: me' -WaitMinutes 0.05
        $r.Code | Should Be 2
        $r.Lines[0] | Should Be 'busy: 1 ahead in the queue'
        $r.Err | Should Match '(?m)^\[heavy-lock\] waited \d+:\d\d for the slot: 1 ahead in the queue'
    }
    It 'a run whose own ticket vanished while it waited writes it back in its place and still counts right' {
        $b = New-LockBox
        Add-Ticket $b $PID (Get-Process -Id $PID).StartTime.Ticks 'lane: ahead' 1 | Out-Null
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: me', '-WaitMinutes', '0.1')
        try {
            $until = (Get-Date).AddSeconds(30)
            $mine = $null
            while (-not $mine -and (Get-Date) -lt $until) {
                $mine = Get-Tickets $b | Where-Object { $_.Name -like "*-$($h.P.Id).ticket" } | Select-Object -First 1
                if (-not $mine) { Start-Sleep -Milliseconds 50 }
            }
            Remove-Item -LiteralPath $mine.FullName -Force
            $r = Wait-HeavyLock $h
            $r.Code | Should Be 2
            $r.Lines[0] | Should Be 'busy: 1 ahead in the queue'
        } finally { Stop-HeavyLock $h }
    }
}

function Set-DeadAskerHold($b, [string]$WorkJson) {
    # A fresh hold whose asker has ended, and a work file; returns the owner. {OWNER}, {PID}, {START} are filled in.
    $g = Get-GoneProcess
    $owner = "npm test (pid $($g.Id) start $($g.Start))"
    Set-Holder $b $owner
    $json = $WorkJson.Replace('{OWNER}', $owner).Replace('{PID}', "$PID").Replace('{START}', "$(Get-MyStart)")
    [IO.File]::WriteAllText($b.Work, $json)
    $owner
}

Describe 'heavy-lock.ps1 guards each pinned by a test that fails without it (H5, Dexter PR #40 finding 5, Miguel M4 S6)' {
    AfterEach { Reset-LockEnv }

    It 'ignores a work record that belongs to another owner, even one listing a live child: the dead holder is freed' {
        $b = New-LockBox
        Set-DeadAskerHold $b '{"owner":"someone else (pid 1 start 2)","work":[{"pid":{PID},"start":"{START}"}]}' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
    }
    It 'ignores a work field that is not an array (as Node does): the dead holder is freed' {
        $b = New-LockBox
        Set-DeadAskerHold $b '{"owner":"{OWNER}","work":{"pid":{PID},"start":"{START}"}}' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 0
    }
    It 'treats a malformed work entry (a negative pid) as can''t tell: a fresh hold is kept' {
        $b = New-LockBox
        Set-DeadAskerHold $b '{"owner":"{OWNER}","work":[{"pid":-5,"start":null}]}' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
    }
    It 'treats a null or non-numeric work entry as can''t tell: a fresh hold is kept' {
        $b = New-LockBox
        Set-DeadAskerHold $b '{"owner":"{OWNER}","work":[null,{"pid":"x"}]}' | Out-Null
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: b' -WaitMinutes 0
        $r.Code | Should Be 2
    }
    It 'writes the owner under a temp name and renames it: while paused there, owner.txt is absent and the temp is whole' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_RENAME_PAUSE_MS = '4000'
        $h = Start-HeavyLock @('-Acquire', '-Owner', 'lane: winner', '-WaitMinutes', '0.5')
        try {
            $b.Env.HEAVY_LOCK_TEST_RENAME_PAUSE_MS = ''
            $until = (Get-Date).AddSeconds(30)
            $tmp = $null
            while (-not $tmp -and (Get-Date) -lt $until) {
                $tmp = Get-ChildItem -LiteralPath $b.LockDir -Filter 'owner.*.tmp' -ErrorAction SilentlyContinue | Select-Object -First 1
                if (-not $tmp) { Start-Sleep -Milliseconds 50 }
            }
            $tmp | Should Not BeNullOrEmpty
            Test-Path $b.OwnerFile | Should Be $false
            (Get-Content -LiteralPath $tmp.FullName -Raw -Encoding UTF8) | Should Match '^lane: winner \(since \d\d:\d\d:\d\d\)'
            $r = Wait-HeavyLock $h
            $r.Code | Should Be 0
            @(Get-ChildItem -LiteralPath $b.LockDir | ForEach-Object { $_.Name }) -join ',' | Should Be 'owner.txt'
        } finally { Stop-HeavyLock $h }
    }
    It 'the progress line says when a free slot is held back by the load gate' {
        $b = New-LockBox
        $b.Env.HEAVY_LOCK_TEST_PROGRESS_SECONDS = '1'
        [IO.File]::WriteAllText($b.Load, "2 90`n")
        $r = Invoke-HeavyLock -Acquire -Owner 'lane: a' -WaitMinutes 0.05
        $r.Code | Should Be 3
        $r.Err | Should Match '(?m)^\[heavy-lock\] waited \d+:\d\d for the slot: the slot is free, but the load gate holds it \(2 GB free, 90% CPU\)'
    }
    It 'drops a dead ticket''s .gate file along with the ticket' {
        $b = New-LockBox
        $dead = Add-Ticket $b $PID 1 'lane: dead'
        $gateFile = $dead -replace '\.ticket$', '.gate'
        [IO.File]::WriteAllText($gateFile, '10:00:00')
        Invoke-HeavyLock | Out-Null
        Test-Path -LiteralPath $dead | Should Be $false
        Test-Path -LiteralPath $gateFile | Should Be $false
    }
}
