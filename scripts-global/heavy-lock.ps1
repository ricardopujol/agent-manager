<#
  heavy-lock.ps1: one machine-wide slot for heavy work (Electron probes, full test runs, heap snapshots).
  Ricardo, 2026-10-08: "be careful when spawning probes, you're eating too much memory and CPU."
  Ricardo, 2026-10-10: first come, first served (lanes waited 1.5-2+ h while later askers got the slot).

  Acquire:  heavy-lock.ps1 -Acquire -Owner "<lane>: <what>" [-WaitMinutes 20]
            exit 0 = you hold it; 2 = still busy after waiting (prints the holder); 3 = machine too loaded;
            1 = no -Owner, or the free slot couldn't be taken (the last line says why).
  Release:  heavy-lock.ps1 -Release -Owner "<lane>: <what>"   (only the holder's owner string releases it)
            exit 0 = released or not held; 2 = refused (someone else's, or no owner recorded); 1 = the delete failed.
  Status:   heavy-lock.ps1   (holder, the queue in order, load)

  The lock is a directory holding owner.txt. The claim is the rename of the owner's temp file to owner.txt, which fails
  when one is already there, so of two makers of one folder exactly one wins; a hold is freed only after it's moved
  aside and its owner read there (Remove-LockIf), so a free never lands on a newer hold. Waiters queue: each takes a ticket (a file named by the time it asked)
  and only the oldest live ticket may take a free slot, so the slot goes in the order it was asked for. A ticket whose
  waiting process has ended (pid + start time) is dropped by whoever sees it. A hold older than 60 minutes counts as
  abandoned and is taken over, unless its owner is PROVEN live: a "(pid N start T)" owner whose process, or a heavy
  child it recorded in claude-custom's work file, runs with its recorded start (readable and equal) keeps its slot
  however long it runs. Everything short of proof keeps the 60-minute rule: a by-hand owner (no pid form), a start that
  can't be read, a child recorded with no start, a work file that can't be read. A provably dead one (that process and its
  recorded children all gone) is freed by any waiter at any age, so the waiter keeps its place in the queue.
  Before granting, it also waits for at least 8 GB free RAM and under 70% CPU (a refusing sample is taken again 2 s
  later, and that one decides).

  Source: agent-creator scripts-global/heavy-lock.ps1 (tests: tests/heavy-lock.Tests.ps1), deployed by sync-push.ps1.
  Test seams (never set them outside a test; any that is set prints "[heavy-lock] test seam on: <names>" on stderr):
  HEAVY_LOCK_TEST_LOAD_FILE, a file of "<free GB> <cpu %>" lines read one per
  load sample (the last repeats), instead of the machine's load; HEAVY_LOCK_TEST_POLL_SECONDS, the wait loop's poll (20);
  HEAVY_LOCK_TEST_PAUSE_MS, a pause between making the lock folder and writing its owner (a race's window, held open);
  HEAVY_LOCK_TEST_RENAME_PAUSE_MS, a pause between writing the owner's temp file and renaming it to owner.txt;
  HEAVY_LOCK_TEST_RECLAIM_PAUSE_MS, a pause between judging a hold free-able and freeing it (marks heavy-lock-test-reclaim-paused);
  HEAVY_LOCK_TEST_PROGRESS_SECONDS, how often a waiting -Acquire prints its progress line on stderr (60);
  HEAVY_LOCK_TEST_RESAMPLE_SECONDS, the gap before a refusing load sample is taken again (2).
#>
param(
  [switch]$Acquire,
  [switch]$Release,
  [string]$Owner = '',
  [double]$WaitMinutes = 20
)

$lock = Join-Path $env:TEMP 'claude-custom-heavy.lock'
$info = Join-Path $lock 'owner.txt'
$queue = Join-Path $env:TEMP 'claude-custom-heavy.queue'
$workFile = Join-Path $env:TEMP 'claude-custom-heavy.work.json'
$staleMinutes = 60
$pollSeconds = 20
if ($env:HEAVY_LOCK_TEST_POLL_SECONDS) { $pollSeconds = [double]$env:HEAVY_LOCK_TEST_POLL_SECONDS }
$progressSeconds = 60
if ($env:HEAVY_LOCK_TEST_PROGRESS_SECONDS) { $progressSeconds = [double]$env:HEAVY_LOCK_TEST_PROGRESS_SECONDS }
$resampleSeconds = 2
if ($env:HEAVY_LOCK_TEST_RESAMPLE_SECONDS) { $resampleSeconds = [double]$env:HEAVY_LOCK_TEST_RESAMPLE_SECONDS }
$script:loadSamples = 0
# A seam left on (inherited from a test shell) is never silent: one stderr line names them (Miguel PR #40 S3).
$seamsOn = @(Get-ChildItem Env: | Where-Object { $_.Name -like 'HEAVY_LOCK_TEST_*' -and $_.Value } | ForEach-Object { $_.Name } | Sort-Object)
if ($seamsOn.Count) { [Console]::Error.WriteLine("[heavy-lock] test seam on: $($seamsOn -join ', ')") }

function Get-Holder {
  if (-not (Test-Path $info)) { return $null }
  try { return (Get-Content -LiteralPath $info -Raw -Encoding UTF8 -ErrorAction Stop).Trim() } catch { return $null }
}

function Get-Load {
  if ($env:HEAVY_LOCK_TEST_LOAD_FILE) {
    $lines = @(Get-Content -LiteralPath $env:HEAVY_LOCK_TEST_LOAD_FILE | Where-Object { $_.Trim() })
    $parts = $lines[[math]::Min($script:loadSamples, $lines.Count - 1)].Trim().Split(' ')
    $script:loadSamples++
    return [pscustomobject]@{ FreeGB = [double]$parts[0]; Cpu = [int]$parts[1] }
  }
  $os = Get-CimInstance Win32_OperatingSystem
  $freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
  $cpu = (Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average
  [pscustomobject]@{ FreeGB = $freeGB; Cpu = [int]$cpu }
}

function Test-LoadOk($l) { $l.FreeGB -ge 8 -and $l.Cpu -lt 70 }

# The load the gate decides on: one LoadPercentage instant is noise, so a sample that would refuse is taken again
# $resampleSeconds later, and that second one decides.
function Get-GateLoad {
  $l = Get-Load
  if (Test-LoadOk $l) { return $l }
  Start-Sleep -Milliseconds ([int]($resampleSeconds * 1000))
  return Get-Load
}

# A ticket names its waiter as "<pid> <start ticks>"; it's live only while that exact process runs.
function Test-TicketLive([string]$path) {
  try { $parts = (Get-Content $path -TotalCount 1 -ErrorAction Stop).Trim().Split(' ') } catch { return $false }
  if ($parts.Count -lt 2) { return $false }
  try { $p = Get-Process -Id ([int]$parts[0]) -ErrorAction Stop } catch { return $false }
  try { return $p.StartTime.Ticks -eq [long]$parts[1] } catch { return $false }
}

# A pid's start as a FILETIME string (UTC, as host/proc-start.js reads it); $null when it isn't running, '?' when it
# runs but its start can't be read (another user's process, read non-elevated).
function Get-StartOf([int]$id) {
  try { $p = Get-Process -Id $id -ErrorAction Stop } catch { return $null }
  try { if ($p.HasExited) { return $null } } catch { }
  try { return [string]$p.StartTime.ToFileTimeUtc() } catch { return '?' }
}

# One recorded process, three answers (Dexter PR #40 finding 1: folding the last two together kept a reused pid's hold forever):
#   'proven' - it runs with a readable start equal to the recorded one: the only proof of life;
#   'gone'   - it isn't running, or runs with another readable start (the pid was reused);
#   'doubt'  - it runs, but its start can't be read, or no start was recorded: can't tell.
function Get-ProcState([int]$id, $start) {
  $now = Get-StartOf $id
  if ($null -eq $now) { return 'gone' }
  if ($now -eq '?' -or $null -eq $start -or "$start" -eq '') { return 'doubt' }
  if ($now -eq "$start") { return 'proven' }
  return 'gone'
}

# The holder: 'live', 'dead' or 'unknown'. Only an owner in the wrapper form "(pid N start T)" can be judged. It's 'live'
# only when PROVEN: that process, or a heavy child it recorded in claude-custom's work file (claude-custom-heavy.work.json,
# the same TEMP), runs with its recorded start. It's 'dead' when that process and every recorded child are gone. Anything
# in between - a start that can't be read, a child recorded with no start, a malformed entry, a work file that can't be
# read - is 'unknown', which the 60-minute rule frees: no hold outlives that rule without proof. A by-hand owner and a
# lock with no owner.txt are 'unknown' too.
function Get-HolderState([string]$holder) {
  if (-not $holder) { return 'unknown' }
  $m = [regex]::Match($holder, '\(pid (\d+) start (\d+)\)')
  if (-not $m.Success) { return 'unknown' }
  $asker = Get-ProcState ([int]$m.Groups[1].Value) $m.Groups[2].Value
  if ($asker -eq 'proven') { return 'live' }
  $doubt = $asker -eq 'doubt'
  if (Test-Path -LiteralPath $workFile) {
    # UTF-8 explicitly: Node writes it BOM-less, which Windows PowerShell 5.1 would read as ANSI, and a non-ASCII owner
    # would then never match owner.txt (Dexter PR #40 finding 3).
    try { $d = Get-Content -LiteralPath $workFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { return 'unknown' }
    if ($d -and $d.owner -is [string] -and $holder.StartsWith($d.owner) -and $d.work -is [array]) {
      foreach ($w in $d.work) {
        if ($null -eq $w -or -not ($w.pid -is [int] -or $w.pid -is [long]) -or $w.pid -le 0) { $doubt = $true; continue }
        $child = Get-ProcState ([int]$w.pid) $w.start
        if ($child -eq 'proven') { return 'live' }
        if ($child -eq 'doubt') { $doubt = $true }
      }
    }
  }
  if ($doubt) { return 'unknown' }
  return 'dead'
}

function Get-ErrorText($err) {
  $e = $err.Exception
  while ($e.InnerException -and $e -is [System.Management.Automation.MethodInvocationException]) { $e = $e.InnerException }
  ($e.Message -replace '\s+', ' ').Trim()
}

# Frees the lock only if it still holds what was judged: $expect is that owner line, or '' for "no owner.txt yet".
# Re-reading and then deleting leaves a gap where another waiter frees the judged hold and takes the slot, and the
# delete then hits the new holder (Dexter PR #40 finding 2). So the folder is first moved aside (a directory rename is
# atomic), and its owner is read there, where no one else can change it: the judged hold is deleted; anything else is
# put back at once. Returns 'removed', 'changed' (not the judged hold, or no lock at all: left as it was) or 'failed'
# ($script:lockError says why: a file inside is open, say).
function Remove-LockIf([string]$expect) {
  if (-not (Test-Path -LiteralPath $lock)) { return 'changed' }
  $aside = "$lock.free-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
  try { [IO.Directory]::Move($lock, $aside) } catch {
    if (-not (Test-Path -LiteralPath $lock)) { return 'changed' }
    $script:lockError = Get-ErrorText $_
    return 'failed'
  }
  $f = Join-Path $aside 'owner.txt'
  $now = ''
  if (Test-Path -LiteralPath $f) { try { $now = (Get-Content -LiteralPath $f -Raw -Encoding UTF8 -ErrorAction Stop).Trim() } catch { $now = $null } }
  if ($now -ne $expect) {
    try { [IO.Directory]::Move($aside, $lock) } catch {
      [Console]::Error.WriteLine("[heavy-lock] moved a hold aside that wasn't the judged one and could not put it back ($(Get-ErrorText $_)): $aside")
    }
    return 'changed'
  }
  Remove-Item -LiteralPath $aside -Recurse -Force -ErrorAction SilentlyContinue
  return 'removed'
}

# Live tickets, oldest first; dead ones are removed as they're seen.
function Get-Queue {
  if (-not (Test-Path $queue)) { return @() }
  $live = @()
  foreach ($t in @(Get-ChildItem -LiteralPath $queue -Filter '*.ticket' -ErrorAction SilentlyContinue | Sort-Object Name)) {
    if (Test-TicketLive $t.FullName) { $live += $t } else {
      Remove-Item -LiteralPath $t.FullName -Force -ErrorAction SilentlyContinue
      Remove-Item -LiteralPath (Get-GateFile $t.FullName) -Force -ErrorAction SilentlyContinue
    }
  }
  return $live
}

# A ticket's load-gate marker: written by the first in line while the slot is free and the gate holds it back (it holds
# the time that began), removed when that ends. Its name doesn't end in .ticket, so it's never read as a ticket.
function Get-GateFile([string]$ticketPath) { $ticketPath -replace '\.ticket$', '.gate' }

if ($Release) {
  $holder = Get-Holder
  if (-not (Test-Path $lock)) { 'not held'; exit 0 }
  # An owner is required: a bare -Release used to remove whoever held the slot (the hub freed a builder's lock mid-run, 2026-10-15).
  if (-not $Owner) { "refused: -Release needs -Owner (the holder is: $holder)"; exit 2 }
  # No owner recorded (yet): nothing proves -Owner holds it. A reclaimer used to land between a winner's lock folder and its
  # owner.txt and free the fresh slot (Dexter PR #237 finding 4). An ownerless hold is freed by the 60-minute rule.
  if (-not $holder) { 'refused: the slot has no readable owner.txt, so nothing proves -Owner holds it (the 60-minute rule frees it)'; exit 2 }
  if (-not $holder.StartsWith($Owner)) { "held by someone else: $holder"; exit 2 }
  # Freed through Remove-LockIf, so it frees only this holder's hold. A delete that fails (a file inside is open in
  # another process) is retried, then reported: never "released" while the hold is still there (Miguel PR #40 M1).
  $res = 'failed'
  for ($i = 0; $i -lt 5; $i++) {
    $res = Remove-LockIf $holder
    if ($res -ne 'failed') { break }
    Start-Sleep -Milliseconds 200
  }
  if ($res -eq 'removed') { 'released'; exit 0 }
  if ($res -eq 'changed') {
    if (Test-Path -LiteralPath $lock) { "held by someone else: $(Get-Holder)"; exit 2 }
    'not held'; exit 0
  }
  [Console]::Error.WriteLine("[heavy-lock] release failed: $($script:lockError)")
  exit 1
}

if (-not $Acquire) {
  if (Test-Path $lock) { "held: $(Get-Holder)" } else { 'free' }
  $n = 0
  foreach ($t in (Get-Queue)) {
    $n++
    $who = try { (Get-Content $t.FullName -ErrorAction Stop | Select-Object -Skip 1 -First 1) } catch { '?' }
    "queue $($n): $who"
  }
  $l = Get-Load; "load: $($l.FreeGB) GB free RAM, $($l.Cpu)% CPU"
  exit 0
}

if (-not $Owner) { 'pass -Owner "<lane>: <what>"'; exit 1 }
New-Item -ItemType Directory -Path $queue -Force | Out-Null
$me = Get-Process -Id $PID
$ticket = Join-Path $queue ('{0:D20}-{1}.ticket' -f (Get-Date).ToUniversalTime().Ticks, $PID)
$ticketName = Split-Path $ticket -Leaf
$ticketLines = @("$PID $($me.StartTime.Ticks)", "$Owner (asked $(Get-Date -Format 'HH:mm:ss'))")
# A run with no ticket can never get its turn, so a ticket that can't be written ends the run now (Miguel PR #40 M3).
try { Set-Content -Path $ticket -Value $ticketLines -Encoding utf8 -ErrorAction Stop } catch { "could not queue: $(Get-ErrorText $_)"; exit 1 }

# How many live tickets are ahead of this run's: only OLDER ones (the name is the time asked), never the askers behind
# it, and never -1 (claude-custom would read "-1 ahead in the queue" as a holder's name; Miguel PR #40 M3).
function Get-AheadCount($q) { @($q | Where-Object { [string]::CompareOrdinal($_.Name, $ticketName) -lt 0 }).Count }

# The wait loop's steps, one function each (Miguel PR #40 S1); the loop at the end only sequences them.

# Frees the slot's holder when it may be freed: provably dead, at any age (so this waiter keeps its ticket's place
# instead of a caller's retry sending it to the back), or 'unknown' and older than 60 minutes. A live owner keeps its
# slot however long it runs (a suite under load ran 43 minutes on 2026-11-06; Dexter PR #237 finding 3). Only the hold
# that was judged is freed (Remove-LockIf), and the line says so only when it was.
function Invoke-Reclaim {
  if (-not (Test-Path -LiteralPath $lock)) { return }
  $holder = Get-Holder
  $state = Get-HolderState $holder
  $item = Get-Item -LiteralPath $lock -ErrorAction SilentlyContinue
  if (-not $item) { return }
  $old = ((Get-Date) - $item.CreationTime).TotalMinutes -gt $staleMinutes
  if (-not ($state -eq 'dead' -or ($old -and $state -eq 'unknown'))) { return }
  if ($env:HEAVY_LOCK_TEST_RECLAIM_PAUSE_MS) {
    New-Item -ItemType File -Force -Path (Join-Path $env:TEMP 'heavy-lock-test-reclaim-paused') | Out-Null
    Start-Sleep -Milliseconds ([int]$env:HEAVY_LOCK_TEST_RECLAIM_PAUSE_MS)
  }
  if ((Remove-LockIf ([string]$holder)) -eq 'removed' -and $state -eq 'dead') {
    [Console]::Error.WriteLine("[heavy-lock] freed the slot of a dead holder: $holder")
  }
}

# Takes the free slot for this run (called only when it's this run's turn and no lock exists). Returns:
#   'taken'  - owner.txt names this run;
#   'gated'  - the load gate said no ($script:lastLoad holds the sample that decided);
#   'failed' - the folder or the owner couldn't be written ($script:takeError says why; said on stderr too): at the
#              deadline that ends with its own line and exit 1, never as "machine too loaded" (Miguel PR #40 M2);
#   'lost'   - another maker's folder or owner rename came first (quiet for the folder; a line for the rename).
function Enter-Slot {
  $script:lastLoad = Get-GateLoad
  if (-not (Test-LoadOk $script:lastLoad)) { return 'gated' }
  try { New-Item -ItemType Directory -Path $lock -ErrorAction Stop | Out-Null } catch {
    if (Test-Path -LiteralPath $lock) { return 'lost' }
    $script:takeError = Get-ErrorText $_
    [Console]::Error.WriteLine("[heavy-lock] could not take the slot: $($script:takeError)")
    return 'failed'
  }
  if ($env:HEAVY_LOCK_TEST_PAUSE_MS) { Start-Sleep -Milliseconds ([int]$env:HEAVY_LOCK_TEST_PAUSE_MS) }
  # The owner appears whole or not at all: written under a temp name inside the lock folder, then renamed.
  $tmpInfo = Join-Path $lock "owner.$PID.tmp"
  try { Set-Content -Path $tmpInfo -Value "$Owner (since $(Get-Date -Format 'HH:mm:ss'))" -Encoding utf8 -ErrorAction Stop } catch {
    $script:takeError = Get-ErrorText $_
    [Console]::Error.WriteLine("[heavy-lock] could not take the slot: $($script:takeError)")
    # This run doesn't hold the slot, so it doesn't keep an ownerless lock either; Remove-LockIf '' frees the folder
    # only while it's still ownerless, never one another maker has claimed meanwhile.
    Remove-LockIf '' | Out-Null
    return 'failed'
  }
  if ($env:HEAVY_LOCK_TEST_RENAME_PAUSE_MS) { Start-Sleep -Milliseconds ([int]$env:HEAVY_LOCK_TEST_RENAME_PAUSE_MS) }
  # The rename is the claim: it fails when owner.txt is already there, so of two makers of one folder (New-Item checks,
  # then creates) exactly one wins. The loser removes only its own temp file, never the folder.
  try { Move-Item -LiteralPath $tmpInfo -Destination $info -ErrorAction Stop; return 'taken' } catch {
    Remove-Item -LiteralPath $tmpInfo -Force -ErrorAction SilentlyContinue
    [Console]::Error.WriteLine("[heavy-lock] lost the race for the slot to: $(Get-Holder)")
    return 'lost'
  }
}

# The gate marker follows what this pass saw: first in line, the slot free, the load gate saying no.
function Update-GateMark([bool]$gatedNow) {
  if ($gatedNow -and -not $script:gatedSince) {
    $script:gatedSince = Get-Date
    Set-Content -Path $gate -Value $script:gatedSince.ToString('HH:mm:ss') -Encoding ascii -ErrorAction SilentlyContinue
  } elseif (-not $gatedNow -and $script:gatedSince) {
    $script:gatedSince = $null
    Remove-Item -LiteralPath $gate -Force -ErrorAction SilentlyContinue
  }
}

# The give-up lines at the deadline, by what the last pass saw ($result: Enter-Slot's answer, or 'none'). Sets
# $script:giveUpCode: 2 busy, 1 the slot couldn't be taken, 3 the load gate.
function Write-GiveUp([bool]$myTurn, [string]$result) {
  if (Test-Path -LiteralPath $lock) { "busy: $(Get-Holder)"; $script:giveUpCode = 2; return }
  if (-not $myTurn) {
    # Two lines: claude-custom reads "busy: n ahead in the queue" to the end of its line, so the gate gets its own.
    $q = @(Get-Queue)
    "busy: $(Get-AheadCount $q) ahead in the queue"
    $since = if ($q.Count) { try { (Get-Content -LiteralPath (Get-GateFile $q[0].FullName) -TotalCount 1 -ErrorAction Stop).Trim() } catch { $null } }
    if ($since) { "first in line: held back by the load gate since $since" } else { 'first in line: not held back by the load gate' }
    $script:giveUpCode = 2
    return
  }
  if ($result -eq 'failed') { "could not take the slot: $($script:takeError)"; $script:giveUpCode = 1; return }
  # The sample that refused it, not a fresh one that could read calm and contradict the exit.
  $l = if ($script:lastLoad) { $script:lastLoad } else { Get-Load }
  $free = if ($script:gatedSince) { " (slot free since $($script:gatedSince.ToString('HH:mm:ss')))" } else { '' }
  "machine too loaded: $($l.FreeGB) GB free, $($l.Cpu)% CPU$free"
  $script:giveUpCode = 3
}

# Once a minute, on stderr (stdout's lines are the contract): who or what it waits for, and for how long.
function Write-WaitProgress([bool]$myTurn, [int]$ahead) {
  if ((Get-Date) -lt $script:nextProgress) { return }
  $w = (Get-Date) - $started
  $span = '{0}:{1:D2}' -f [int][math]::Floor($w.TotalMinutes), $w.Seconds
  $why = if (Test-Path -LiteralPath $lock) { ", held by $(Get-Holder)" }
    elseif (-not $myTurn) { ": $ahead ahead in the queue" }
    elseif ($script:lastLoad) { ": the slot is free, but the load gate holds it ($($script:lastLoad.FreeGB) GB free, $($script:lastLoad.Cpu)% CPU)" }
    else { ': the slot is free' }
  [Console]::Error.WriteLine("[heavy-lock] waited $span for the slot$why")
  $script:nextProgress = (Get-Date).AddSeconds($progressSeconds)
}

$started = Get-Date
$deadline = $started.AddMinutes($WaitMinutes)
$script:nextProgress = $started.AddSeconds($progressSeconds)
$script:lastLoad = $null
$script:takeError = $null
$script:gatedSince = $null
$script:giveUpCode = 2
$gate = Get-GateFile $ticket
try {
  while ($true) {
    Invoke-Reclaim
    # A ticket another reader dropped (read empty mid-write, say) is written back under its own name: same place.
    if (-not (Test-Path -LiteralPath $ticket)) {
      Set-Content -Path $ticket -Value $ticketLines -Encoding utf8 -ErrorAction SilentlyContinue
      [Console]::Error.WriteLine('[heavy-lock] this run''s queue ticket was gone: written back in its place')
    }
    $ahead = Get-AheadCount @(Get-Queue)
    $myTurn = $ahead -eq 0 -and (Test-Path -LiteralPath $ticket)
    $result = 'none'
    if ($myTurn -and -not (Test-Path -LiteralPath $lock)) { $result = Enter-Slot }
    if ($result -eq 'taken') { "acquired: $Owner"; exit 0 }
    Update-GateMark ($result -eq 'gated')
    if ((Get-Date) -gt $deadline) { Write-GiveUp $myTurn $result; exit $script:giveUpCode }
    Write-WaitProgress $myTurn $ahead
    # Never past the deadline: a give-up used to overshoot it by up to a whole poll. The last pass then runs just after it.
    $left = ($deadline - (Get-Date)).TotalMilliseconds + 50
    Start-Sleep -Milliseconds ([int][math]::Max(0, [math]::Min($pollSeconds * 1000, $left)))
  }
} finally {
  Remove-Item -LiteralPath $ticket -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $gate -Force -ErrorAction SilentlyContinue
}
