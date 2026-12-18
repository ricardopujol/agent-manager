# Pester 3.4 tests for the brief <-> worktree lifecycle (2026-09-29):
# a branch with a handoff brief always has a worktree, and a worktree is
# removed only once it's merged AND its branch has no brief left.
# Run: Invoke-Pester -Script .\tests\worktree-lifecycle.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here '..\skills\worktree\scripts\Worktree.ps1'
if (Test-Path $lib) { . $lib }
. (Join-Path $here '_fixtures.ps1')

function New-FinishedLane([string]$Branch = 'feat/m', [switch]$NoDocs) {
    # A worktree whose branch is merged into develop (and origin/develop) and marked by /merged.
    $f = New-Layout
    if (-not $NoDocs) { New-Item -ItemType Directory -Force (Join-Path $f.Repo 'documentation\handoffs') | Out-Null }
    $wt = (New-ProjectWorktree -Project $f.Container -Branch $Branch).path
    Add-Commit $wt 'm.txt' 'work'
    G $f.Repo merge -q --no-ff $Branch -m 'Merge PR #7'
    G $f.Repo push -q origin develop
    Write-MergedMarker -Worktree $wt -Branch $Branch -Pr 7
    [pscustomobject]@{ F = $f; Wt = $wt; Brief = (Join-Path $f.Repo "documentation\handoffs\CURRENT-$(Get-WorktreeDirName $Branch).md") }
}

function Start-Holder([string]$Dir, [int]$Seconds = 30) {
    # Another process sitting in $Dir (its working folder), like a Claude session or a terminal.
    # ping.exe itself, not cmd /c ping: killing cmd would leave ping holding the folder.
    $p = Start-Process ping.exe -ArgumentList '-n', ($Seconds + 1), '127.0.0.1' -WorkingDirectory $Dir -WindowStyle Hidden -PassThru
    Start-Sleep -Milliseconds 700
    $p
}

function Stop-Holder($p) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; $p.WaitForExit() }

function Start-LockHolder([string]$Path, [int]$Seconds = 30) {
    # Another process holding the per-folder removal lock, i.e. a removal in
    # progress. Returns once it really holds it (a ready file, not a fixed sleep: Miguel 13).
    $ready = Join-Path $TestDrive ('ready-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $cmd = "`$m = New-Object System.Threading.Mutex(`$false, '$(Get-RemoveLockName $Path)'); [void]`$m.WaitOne(); Set-Content -LiteralPath '$ready' -Value x; Start-Sleep $Seconds"
    $p = Start-Process powershell -ArgumentList '-NoProfile', '-Command', $cmd -WindowStyle Hidden -PassThru
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-Path $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path $ready)) { throw 'lock holder never took the lock' }
    $p
}

function Wait-LogMatch([string]$Log, [string]$Pattern, [int]$Seconds = 20) {
    # The reaper writes its log after removing; poll instead of a fixed sleep (Miguel 14).
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        # A read that lands while the reaper is writing gets a sharing violation:
        # that's "not yet", not a failure (it flaked once in a full-suite run).
        $text = $null
        try { if (Test-Path $Log) { $text = [IO.File]::ReadAllText($Log) } }
        catch [IO.IOException] { $text = $null }
        catch [UnauthorizedAccessException] { $text = $null }    # Miguel 8
        if ($text -and $text -match $Pattern) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

Describe 'Get-LiveBrief' {
    It 'finds the branch''s brief in dev\documentation\handoffs, and only that branch''s' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText($x.Brief, 'brief')
        Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/m' | Should Be $x.Brief
        Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/m-extra' | Should BeNullOrEmpty
    }
    It 'returns nothing when the branch has no brief' {
        $x = New-FinishedLane
        Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/m' | Should BeNullOrEmpty
    }
    It 'finds the %TEMP% brief of a project without docs, named after the project' {
        $x = New-FinishedLane -NoDocs
        $tmp = Join-Path $x.F.Box 'tmp'; New-Item -ItemType Directory $tmp | Out-Null
        $b = Join-Path $tmp 'CURRENT-proj-feat-m.md'; [IO.File]::WriteAllText($b, 'brief')
        Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/m' -TempDir $tmp | Should Be $b
    }
    It 'ignores a %TEMP% brief when the project has docs (Get-BriefPath never writes one there)' {
        $x = New-FinishedLane
        $tmp = Join-Path $x.F.Box 'tmp'; New-Item -ItemType Directory $tmp | Out-Null
        [IO.File]::WriteAllText((Join-Path $tmp 'CURRENT-proj-feat-m.md'), 'stale')
        Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/m' -TempDir $tmp | Should BeNullOrEmpty
    }
}

Describe 'Test-FolderFree' {
    It 'is true for a folder nothing is using, and leaves it where it was' {
        $d = Join-Path $TestDrive ('free-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $d | Out-Null
        [IO.File]::WriteAllText((Join-Path $d 'a.txt'), 'x')
        Test-FolderFree $d | Should Be $true
        Test-Path (Join-Path $d 'a.txt') | Should Be $true
        @(Get-ChildItem (Split-Path $d -Parent) -Filter '*free-probe*').Count | Should Be 0
    }
    It 'is false while another process has it as its working folder' {
        $d = Join-Path $TestDrive ('busy-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $d | Out-Null
        $p = Start-Holder $d
        try { Test-FolderFree $d | Should Be $false } finally { Stop-Holder $p }
        Test-FolderFree $d | Should Be $true
    }
    It 'rides out a handle released within the grace period (a virus scan, an editor''s git status)' {
        $d = Join-Path $TestDrive ('blip-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $d | Out-Null
        $p = Start-Holder $d -Seconds 1
        try { Test-FolderFree $d -GraceSeconds 8 | Should Be $true } finally { Stop-Holder $p }
    }
    It 'is false while a file inside it is open' {
        $d = Join-Path $TestDrive ('open-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $d | Out-Null
        $fs = [IO.File]::Open((Join-Path $d 'lock.txt'), 'Create', 'ReadWrite', 'None')
        try { Test-FolderFree $d | Should Be $false } finally { $fs.Dispose() }
    }
}

Describe 'Remove-FinishedWorktree: briefs, busy folders, repeats' {
    It 'refuses while the branch still has a handoff brief, and removes nothing' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText($x.Brief, 'more work')
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'brief'
        Test-Path $x.Wt | Should Be $true
        Test-Git $x.F.Repo show-ref --verify --quiet refs/heads/feat/m | Should Be $true
    }
    It 'refuses while another process is using the folder, deleting nothing' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt
        try { { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'in use' } finally { Stop-Holder $p }
        Test-Path (Join-Path $x.Wt 'm.txt') | Should Be $true
        (Invoke-Git $x.Wt status --porcelain) | Should BeNullOrEmpty
    }
    It 'reports already-removed on a second call instead of failing' {
        $x = New-FinishedLane
        Remove-FinishedWorktree -Path $x.Wt | Should Be 'removed'
        Remove-FinishedWorktree -Path $x.Wt | Should Be 'already-removed'
    }
    It 'does not call a folder deleted behind git''s back removed' {
        $x = New-FinishedLane
        Remove-Item -Recurse -Force $x.Wt
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'prune'
    }
    It 'waits its turn behind another removal of the same folder' {
        $x = New-FinishedLane
        $p = Start-LockHolder $x.Wt
        try { { Remove-FinishedWorktree -Path $x.Wt -LockTimeoutSeconds 1 } | Should Throw 'another removal' } finally { Stop-Holder $p }
        Test-Path $x.Wt | Should Be $true
    }
}

Describe 'Invoke-WorktreeReap' {
    It 'removes finished free worktrees and leaves unmarked, briefed and excluded ones' {
        $x = New-FinishedLane -Branch 'feat/done'
        $f = $x.F
        $open = (New-ProjectWorktree -Project $f.Container -Branch 'feat/open').path
        $briefed = (New-ProjectWorktree -Project $f.Container -Branch 'feat/more').path
        $cur = (New-ProjectWorktree -Project $f.Container -Branch 'feat/here').path
        foreach ($wt in $briefed, $cur) {
            $b = (Invoke-Git $wt branch --show-current) -join ''
            Add-Commit $wt 'x.txt' $b
            G $f.Repo merge -q --no-ff $b -m 'Merge PR'
            Write-MergedMarker -Worktree $wt -Branch $b -Pr 8
        }
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\handoffs\CURRENT-feat-more.md'), 'next step')
        $rows = @(Invoke-WorktreeReap -Project $f.Container -Exclude $cur)
        ($rows | Where-Object { $_.branch -eq 'feat/done' }).result | Should Be 'removed'
        ($rows | Where-Object { $_.branch -eq 'feat/more' }).result | Should Be 'has-brief'
        ($rows | Where-Object { $_.branch -eq 'feat/here' }).result | Should Be 'current-session'
        $rows | Where-Object { $_.branch -eq 'feat/open' } | Should BeNullOrEmpty
        Test-Path $x.Wt | Should Be $false
        foreach ($d in $open, $briefed, $cur) { Test-Path $d | Should Be $true }
    }
    It 'reports a busy folder and leaves it' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt
        try { (@(Invoke-WorktreeReap -Project $x.F.Container)[0]).result | Should Be 'busy' } finally { Stop-Holder $p }
        Test-Path $x.Wt | Should Be $true
    }
    It 'reports a failure (uncommitted changes) without throwing' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText((Join-Path $x.Wt 'm.txt'), 'edited after merge')
        $r = @(Invoke-WorktreeReap -Project $x.F.Container)[0]
        $r.result | Should Be 'failed'
        $r.error | Should Not BeNullOrEmpty
        [IO.File]::ReadAllText((Join-Path $x.Wt 'm.txt')) | Should Be 'edited after merge'
    }
}

Describe 'reap-worktrees.ps1' {
    $script = Join-Path $here '..\skills\worktree\scripts\reap-worktrees.ps1'
    It 'waits for the folder to be freed, then removes it and logs it' {
        $x = New-FinishedLane
        $log = Join-Path $x.F.Box 'reap.log'
        $p = Start-Holder $x.Wt -Seconds 3
        & powershell -NoProfile -File $script -Project $x.F.Container -WaitFor $x.Wt -IntervalSeconds 1 -TimeoutSeconds 60 -Log $log 2>$null | Out-Null
        $LASTEXITCODE | Should Be 0
        $p.WaitForExit()
        Test-Path $x.Wt | Should Be $false
        [IO.File]::ReadAllText($log) | Should Match 'removed .*feat-m'
    }
    It 'gives up after the timeout, leaves the folder, and logs it as busy' {
        $x = New-FinishedLane
        $log = Join-Path $x.F.Box 'reap.log'
        $p = Start-Holder $x.Wt
        try {
            & powershell -NoProfile -File $script -Project $x.F.Container -WaitFor $x.Wt -IntervalSeconds 1 -TimeoutSeconds 2 -Log $log 2>$null | Out-Null
        } finally { Stop-Holder $p }
        Test-Path $x.Wt | Should Be $true
        [IO.File]::ReadAllText($log) | Should Match 'busy .*feat-m'
    }
}

Describe 'Get-ReapLaunch (the SessionStart/SessionEnd hook)' {
    function HookIn($evt, $cwd, $extra = @{}) {
        $h = @{ hook_event_name = $evt; cwd = $cwd; session_id = 's' }
        foreach ($k in $extra.Keys) { $h[$k] = $extra[$k] }
        [pscustomobject]$h
    }
    It 'at session end in a finished worktree, waits for that folder' {
        $x = New-FinishedLane
        $l = Get-ReapLaunch -HookInput (HookIn 'SessionEnd' $x.Wt @{ reason = 'prompt_input_exit' })
        $l.workingDirectory | Should Be $x.F.Repo
        ($l.arguments -join ' ') | Should Be "-Project $($x.F.Container) -WaitFor $($x.Wt)"
    }
    It 'at session end in dev, reaps without waiting (dev is never removed)' {
        $x = New-FinishedLane
        ((Get-ReapLaunch -HookInput (HookIn 'SessionEnd' $x.F.Repo @{ reason = 'other' })).arguments -join ' ') | Should Be "-Project $($x.F.Container)"
    }
    It 'at session start, leaves the folder the session runs in alone' {
        $x = New-FinishedLane
        $sub = Join-Path $x.Wt 'src'; New-Item -ItemType Directory $sub | Out-Null
        ((Get-ReapLaunch -HookInput (HookIn 'SessionStart' $sub @{ source = 'startup' })).arguments -join ' ') | Should Be "-Project $($x.F.Container) -Exclude $($x.Wt)"
    }
    It 'does nothing on /clear, on compact, with nothing marked, or outside the layout' {
        $x = New-FinishedLane
        Get-ReapLaunch -HookInput (HookIn 'SessionEnd' $x.Wt @{ reason = 'clear' }) | Should BeNullOrEmpty
        Get-ReapLaunch -HookInput (HookIn 'SessionStart' $x.Wt @{ source = 'compact' }) | Should BeNullOrEmpty
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/open').path
        Get-ReapLaunch -HookInput (HookIn 'SessionEnd' $wt @{ reason = 'other' }) | Should BeNullOrEmpty
        $flat = New-Layout -Flat
        Get-ReapLaunch -HookInput (HookIn 'SessionStart' $flat.Repo @{ source = 'startup' }) | Should BeNullOrEmpty
        Get-ReapLaunch -HookInput (HookIn 'SessionStart' (Join-Path $TestDrive 'nope') @{ source = 'startup' }) | Should BeNullOrEmpty
    }
}

Describe 'Get-SweepPlan: briefs and busy folders' {
    It 'skips a merged branch that still has a brief, with or without a worktree' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText($x.Brief, 'more work')
        G $x.F.Repo branch feat/nowt feat/m
        [IO.File]::WriteAllText((Join-Path $x.F.Repo 'documentation\handoffs\CURRENT-feat-nowt.md'), 'more work')
        $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @((PrOf $x.F.Repo 'feat/m'), (PrOf $x.F.Repo 'feat/nowt')))
        ($plan | Where-Object { $_.branch -eq 'feat/m' }).action | Should Be 'skip-has-brief'
        ($plan | Where-Object { $_.branch -eq 'feat/nowt' }).action | Should Be 'skip-has-brief'
    }
    It 'checks for a busy folder when applying, not in the dry run (which renames nothing)' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt
        try {
            $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m'))
            $plan[0].action | Should Be 'remove'
            (@(Invoke-SweepPlan -Project $x.F.Container -Plan $plan)[0]).result | Should Be 'skip-busy'
        } finally { Stop-Holder $p }
        Test-Path (Join-Path $x.Wt 'm.txt') | Should Be $true
        Test-Git $x.F.Repo show-ref --verify --quiet refs/heads/feat/m | Should Be $true
    }
}

Describe 'Complete-Merge: keeping or archiving the brief' {
    $sd = Join-Path $here '..\skills\sync-docs\scripts\SyncDocs.ps1'; if (Test-Path $sd) { . $sd }
    function New-GhMergedLane([switch]$NoDocs) {
        $f = New-Layout
        if (-not $NoDocs) {
            New-Item -ItemType Directory -Force (Join-Path $f.Repo 'documentation\handoffs') | Out-Null
            [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md'), "# P`n`n## Now`n- x`n`n## Build State`n")
        }
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/k').path
        if (-not $NoDocs) {
            Set-ActiveLane -ProjectRoot $f.Repo -Branch 'feat/k' -Folder 'feat-k' -Status 'active'
            [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\handoffs\CURRENT-feat-k.md'), 'brief')
        }
        Add-Commit $wt 'k.txt' 'work'
        G $wt push -q -u origin feat/k
        $gh = Join-Path $f.Box 'gh'; & git clone -q -b develop $f.Origin $gh 2>$null | Out-Null
        G $gh fetch -q origin feat/k
        G $gh merge -q --no-ff origin/feat/k -m 'Merge pull request #9'
        G $gh push -q origin develop
        [pscustomobject]@{ F = $f; Wt = $wt }
    }
    It '-KeepBrief keeps the brief and the Active Lanes row, logs the merge, and writes no merged marker (claude-custom #220)' {
        # The marker means "finished": claude-custom's merged close stops the
        # lane's session and hands its folder to removal when it sees one.
        $x = New-GhMergedLane
        $r = Complete-Merge -Path $x.Wt -Pr 9 -KeepBrief
        $r.briefKept | Should Be $true
        $r.marked | Should Be $false
        Test-Path (Join-Path $x.F.Repo 'documentation\handoffs\CURRENT-feat-k.md') | Should Be $true
        [IO.File]::ReadAllText((Join-Path $x.F.Repo 'documentation\PROJ_BUILD_LOG.md')) | Should Match 'feat/k'
        Test-Path (Join-Path $x.F.Repo '.git\worktrees\feat-k\claude-merged.json') | Should Be $false
        [IO.File]::ReadAllText((Join-Path $x.F.Repo 'documentation\PROJ_HISTORY.md')) | Should Match 'merged PR #9 \(feat/k\)'
    }
    It '-KeepBrief takes back a merged marker an earlier /merged left (claude-custom #220)' {
        $x = New-GhMergedLane
        Write-MergedMarker -Worktree $x.Wt -Branch 'feat/k' -Pr 8
        (Complete-Merge -Path $x.Wt -Pr 9 -KeepBrief).marked | Should Be $false
        Test-Path (Join-Path $x.F.Repo '.git\worktrees\feat-k\claude-merged.json') | Should Be $false
    }
    It '-KeepBrief with no brief keeps the Active Lanes row too: the worktree stays, so its row does (PR #56 Dexter F2)' {
        $x = New-GhMergedLane
        Remove-Item -LiteralPath (Join-Path $x.F.Repo 'documentation\handoffs\CURRENT-feat-k.md')
        $r = Complete-Merge -Path $x.Wt -Pr 9 -KeepBrief
        $r.marked | Should Be $false
        $r.briefKept | Should Be $false
        [IO.File]::ReadAllText((Join-Path $x.F.Repo 'documentation\PROJ_BUILD_LOG.md')) | Should Match 'feat/k'
    }
    It '-KeepBrief takes back an old marker only under the removal lock (PR #56 Dexter F3)' {
        $x = New-GhMergedLane
        Write-MergedMarker -Worktree $x.Wt -Branch 'feat/k' -Pr 8
        $holder = Start-LockHolder $x.Wt 15
        try {
            (Complete-Merge -Path $x.Wt -Pr 9 -KeepBrief).marked | Should Be $false
            $holder.WaitForExit(3000) | Should Be $true      # it returned only once the remover let go
        } finally { Stop-Holder $holder }
        Test-Path (Join-Path $x.F.Repo '.git\worktrees\feat-k\claude-merged.json') | Should Be $false
    }
    It '-KeepBrief still refuses the main checkout, before any brief, lane or history change (PR #56 Miguel M1)' {
        $x = New-GhMergedLane
        $history = Join-Path $x.F.Repo 'documentation\PROJ_HISTORY.md'
        { Complete-Merge -Path $x.F.Repo -Pr 9 -KeepBrief } | Should Throw 'main checkout'
        (Test-Path $history) -and ([IO.File]::ReadAllText($history) -match 'merged PR #9') | Should Be $false
        [IO.File]::ReadAllText((Join-Path $x.F.Repo 'documentation\PROJ_BUILD_LOG.md')) | Should Match 'feat/k'
    }
    It 'without -KeepBrief, still marks the worktree finished' {
        $x = New-GhMergedLane
        (Complete-Merge -Path $x.Wt -Pr 9).marked | Should Be $true
        Test-Path (Join-Path $x.F.Repo '.git\worktrees\feat-k\claude-merged.json') | Should Be $true
    }
    It 'merged-finish.ps1 -KeepBrief says the worktree was not marked finished' {
        $x = New-GhMergedLane
        $script = Join-Path $here '..\skills\worktree\scripts\merged-finish.ps1'
        $out = (& powershell -NoProfile -File $script -Pr 9 -Path $x.Wt -KeepBrief 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 0
        $out | Should Not Match 'worktree marked finished'
        $out | Should Match 'not marked finished'
    }
    It 'archives a second brief the same day under a new name instead of failing' {
        $x = New-GhMergedLane
        $arch = Join-Path $x.F.Repo 'documentation\handoffs\archive'; New-Item -ItemType Directory $arch | Out-Null
        [IO.File]::WriteAllText((Join-Path $arch ((Get-Date -Format 'yyyy-MM-dd') + '-CURRENT-feat-k.md')), 'earlier')
        (Complete-Merge -Path $x.Wt -Pr 9).briefKept | Should Be $false
        @(Get-ChildItem $arch -Filter '*CURRENT-feat-k*.md').Count | Should Be 2
    }
    It 'archives the %TEMP% brief of a project without docs' {
        $x = New-GhMergedLane -NoDocs
        $tmp = Join-Path $x.F.Box 'tmp'; New-Item -ItemType Directory $tmp | Out-Null
        [IO.File]::WriteAllText((Join-Path $tmp 'CURRENT-proj-feat-k.md'), 'brief')
        Complete-Merge -Path $x.Wt -Pr 9 -TempDir $tmp | Out-Null
        Test-Path (Join-Path $tmp 'CURRENT-proj-feat-k.md') | Should Be $false
        Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/k' -TempDir $tmp | Should BeNullOrEmpty
    }
}

Describe 'Resolve-LaneBrief (a brief for a lane creates its worktree)' {
    $sd = Join-Path $here '..\skills\sync-docs\scripts\SyncDocs.ps1'; if (Test-Path $sd) { . $sd }
    function New-DocsLayout {
        $f = New-Layout
        New-Item -ItemType Directory -Force (Join-Path $f.Repo 'documentation\handoffs') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md'), "# P`n`n## Now`n- x`n`n## Build State`n")
        $f
    }
    It 'creates the worktree for a new lane and returns its brief path in dev''s docs' {
        $f = New-DocsLayout
        $r = Resolve-LaneBrief -Path $f.Repo -Branch 'feat/next'
        $r.created | Should Be $true
        $r.worktree | Should Be (Join-Path $f.Container 'feat-next')
        (Invoke-Git $r.worktree branch --show-current) | Should Be 'feat/next'
        $r.brief | Should Be (Join-Path $f.Repo 'documentation\handoffs\CURRENT-feat-next.md')
        [IO.File]::ReadAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md')) | Should Match '\| feat/next \| feat-next \| active \|'
    }
    It 'reuses a lane''s existing worktree and creates nothing' {
        $f = New-DocsLayout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/have').path
        $r = Resolve-LaneBrief -Path $f.Repo -Branch 'feat/have'
        $r.created | Should Be $false
        $r.worktree | Should Be $wt
        $r.brief | Should Be (Join-Path $f.Repo 'documentation\handoffs\CURRENT-feat-have.md')
        @(Get-Worktrees $f.Repo).Count | Should Be 2
    }
    It 'opens a worktree for a branch that exists without one' {
        $f = New-DocsLayout
        G $f.Repo branch feat/parked
        $r = Resolve-LaneBrief -Path $f.Repo -Branch 'feat/parked'
        $r.created | Should Be $true
        (Invoke-Git $r.worktree branch --show-current) | Should Be 'feat/parked'
    }
    It 'opens a worktree tracking a branch that only exists on origin' {
        $f = New-DocsLayout
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        G $other switch -q -c feat/remote
        Add-Commit $other 'r.txt' 'remote work'
        G $other push -q -u origin feat/remote
        $r = Resolve-LaneBrief -Path $f.Repo -Branch 'feat/remote'
        $r.created | Should Be $true
        Test-Path (Join-Path $r.worktree 'r.txt') | Should Be $true
    }
    It 'refuses in a flat repo' {
        $flat = New-Layout -Flat
        { Resolve-LaneBrief -Path $flat.Repo -Branch 'feat/x' } | Should Throw 'worktree layout'
    }
}

Describe 'brief-path.ps1 -Branch' {
    $script = Join-Path $here '..\skills\sync-docs\scripts\brief-path.ps1'
    It 'prints one JSON line with the brief and the worktree it created' {
        $f = New-Layout
        New-Item -ItemType Directory -Force (Join-Path $f.Repo 'documentation\handoffs') | Out-Null
        $out = & powershell -NoProfile -File $script -Path $f.Repo -Branch 'feat/lane' 2>$null
        $LASTEXITCODE | Should Be 0
        @($out).Count | Should Be 1
        $o = $out | ConvertFrom-Json
        $o.brief | Should Be (Join-Path $f.Repo 'documentation\handoffs\CURRENT-feat-lane.md')
        $o.worktree | Should Be (Join-Path $f.Container 'feat-lane')
        $o.created | Should Be $true
    }
    It 'without -Branch still prints just this checkout''s brief path' {
        $f = New-Layout
        New-Item -ItemType Directory -Force (Join-Path $f.Repo 'documentation\handoffs') | Out-Null
        (& powershell -NoProfile -File $script -Path $f.Repo 2>$null) | Should Be (Join-Path $f.Repo 'documentation\handoffs\CURRENT-develop.md')
    }
    It 'exits 1 with one stderr line in a flat repo' {
        $flat = New-Layout -Flat
        $err = Join-Path $flat.Box 'err.txt'; $out = Join-Path $flat.Box 'out.txt'
        # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
        $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -File `"$script`" -Path `"$($flat.Repo)`" -Branch feat/x" `
            -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
        $p.ExitCode | Should Be 1
        @(Get-Content $err | Where-Object { $_.Trim() }).Count | Should Be 1
    }
}

Describe 'worktree-hook.ps1' {
    $script = Join-Path $here '..\skills\worktree\scripts\worktree-hook.ps1'
    It 'exits 0 with no output on empty or broken input (never fails a session)' {
        $env:CLAUDE_WORKTREE_REAP_LOG = Join-Path $TestDrive 'broken-input.log'    # not the real log
        try {
            $a = '' | & powershell -NoProfile -File $script
            $LASTEXITCODE | Should Be 0
            $a | Should BeNullOrEmpty
            $b = 'not json' | & powershell -NoProfile -File $script
            $LASTEXITCODE | Should Be 0
            $b | Should BeNullOrEmpty
        } finally { [Environment]::SetEnvironmentVariable('CLAUDE_WORKTREE_REAP_LOG', $null, 'Process') }
    }
    It 'starts the helper in the background, which removes a free finished worktree (paths with spaces)' {
        $f = New-Layout -Name 'my proj'
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/sp').path
        Add-Commit $wt 's.txt' 'work'
        G $f.Repo merge -q --no-ff feat/sp -m 'Merge PR'
        Write-MergedMarker -Worktree $wt -Branch 'feat/sp' -Pr 3
        $log = Join-Path $f.Box 'reap log.txt'
        $env:CLAUDE_WORKTREE_REAP_LOG = $log
        try {
            $json = @{ hook_event_name = 'SessionStart'; source = 'startup'; cwd = $f.Repo; session_id = 's' } | ConvertTo-Json -Compress
            $out = $json | & powershell -NoProfile -File $script
            $LASTEXITCODE | Should Be 0
            $out | Should BeNullOrEmpty
        } finally { Remove-Item Env:\CLAUDE_WORKTREE_REAP_LOG }
        $deadline = (Get-Date).AddSeconds(30)
        while ((Test-Path $wt) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
        if (Test-Path $wt) { throw "not removed. Reap log: $(if (Test-Path $log) { Get-Content -Raw $log } else { '(none)' })" }
        Wait-LogMatch $log 'removed .*feat-sp' | Should Be $true
    }
}

Describe 'remove-worktree.ps1 (contract C): exit codes' {
    $script = Join-Path $here '..\skills\worktree\scripts\remove-worktree.ps1'
    function Invoke-Remove($Path, $Box) {
        $err = Join-Path $Box 'err.txt'; $out = Join-Path $Box 'out.txt'
        # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
        $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -File `"$script`" -Path `"$Path`"" `
            -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
        [pscustomobject]@{ exit = $p.ExitCode; out = @(Get-Content $out | Where-Object { $_.Trim() }); err = @(Get-Content $err | Where-Object { $_.Trim() }) }
    }
    It 'exits 2 (kept on purpose, not an error) while the branch still has a brief' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText($x.Brief, 'more work')
        $r = Invoke-Remove $x.Wt $x.F.Box
        $r.exit | Should Be 2
        $r.err.Count | Should Be 1
        Test-Path $x.Wt | Should Be $true
    }
    It 'exits 0 and says so when another remover already took the folder away' {
        $x = New-FinishedLane
        Remove-FinishedWorktree -Path $x.Wt | Out-Null
        $r = Invoke-Remove $x.Wt $x.F.Box
        $r.exit | Should Be 0
        $r.out | Should Match '^already removed: '
    }
}

# --- Review round 1 (Dexter F1-F10, Miguel 1-15, 2026-09-29) -------------------

function Invoke-RemoveScript($Path, $Box) {
    $script = Join-Path $here '..\skills\worktree\scripts\remove-worktree.ps1'
    $err = Join-Path $Box ('err-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.txt'); $out = "$err.out"
    # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
    $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -File `"$script`" -Path `"$Path`"" `
        -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
    [pscustomobject]@{ exit = $p.ExitCode; out = @(Get-Content $out | Where-Object { $_.Trim() }); err = @(Get-Content $err | Where-Object { $_.Trim() }) }
}

Describe 'Removal trusts the folder, not the marker (Dexter F1, F5, F8)' {
    It 'refuses a folder that now holds another branch than the one /merged marked (F1)' {
        $x = New-FinishedLane
        G $x.Wt switch -q -c feat/b
        Add-Commit $x.Wt 'b.txt' 'new lane'
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'feat/b'
        Test-Path (Join-Path $x.Wt 'b.txt') | Should Be $true
        (@(Invoke-WorktreeReap -Project $x.F.Container)[0]).result | Should Be 'failed'
        Test-Path (Join-Path $x.Wt 'b.txt') | Should Be $true
    }
    It 'refuses a detached HEAD, whose commits would become unreachable (F1)' {
        $x = New-FinishedLane
        G $x.Wt switch -q --detach
        Add-Commit $x.Wt 'd.txt' 'detached work'
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw
        Test-Path (Join-Path $x.Wt 'd.txt') | Should Be $true
    }
    It 'exits 2, not 1, for a briefed branch that got new commits after -KeepBrief (F5)' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText($x.Brief, 'more work')
        Add-Commit $x.Wt 'more.txt' 'the remaining work'
        (Invoke-RemoveScript $x.Wt $x.F.Box).exit | Should Be 2
    }
    It 'the sweep re-checks the brief when applying (F8)' {
        $x = New-FinishedLane
        $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m'))
        $plan[0].action | Should Be 'remove'
        [IO.File]::WriteAllText($x.Brief, 'written after the dry run')
        (@(Invoke-SweepPlan -Project $x.F.Container -Plan $plan)[0]).result | Should Be 'skip-has-brief'
        Test-Path $x.Wt | Should Be $true
    }
}

Describe 'Resolve-LaneBrief round 1 (Dexter F8, F9)' {
    $sd = Join-Path $here '..\skills\sync-docs\scripts\SyncDocs.ps1'; if (Test-Path $sd) { . $sd }
    It 'a new brief for a finished worktree takes back its merged mark, so nothing removes it (F8)' {
        $x = New-FinishedLane
        $r = Resolve-LaneBrief -Path $x.F.Repo -Branch 'feat/m'
        $r.created | Should Be $false
        $r.worktree | Should Be $x.Wt
        Test-Path (Join-Path $x.F.Repo '.git\worktrees\feat-m\claude-merged.json') | Should Be $false
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'not marked'
    }
    It 'says how to fix a lane whose worktree folder was deleted by hand (F9)' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/gone').path
        [IO.Directory]::Delete($wt, $true)
        { Resolve-LaneBrief -Path $f.Repo -Branch 'feat/gone' } | Should Throw 'worktree prune'
    }
}

Describe 'Get-LiveBrief finds every brief Get-BriefPath writes (Dexter F2)' {
    $sd = Join-Path $here '..\skills\sync-docs\scripts\SyncDocs.ps1'; if (Test-Path $sd) { . $sd }
    # Exhaustive over what changes where Get-BriefPath writes: docs in dev or
    # not, living docs in the worktree or not, session at the top or in a subfolder.
    foreach ($devDocs in $true, $false) { foreach ($wtDocs in $true, $false) { foreach ($sub in $true, $false) {
        It "agrees with Get-BriefPath (dev docs: $devDocs, worktree docs: $wtDocs, subfolder: $sub), and removal keeps the worktree" {
            $x = New-FinishedLane -NoDocs:(-not $devDocs)
            if ($wtDocs) {
                New-Item -ItemType Directory -Force (Join-Path $x.Wt 'documentation\handoffs') | Out-Null
                [IO.File]::WriteAllText((Join-Path $x.Wt 'documentation\LANE_BUILD_LOG.md'), "# L`n")
            }
            $cwd = $x.Wt; if ($sub) { $cwd = Join-Path $x.Wt 'src'; New-Item -ItemType Directory -Force $cwd | Out-Null }
            $tmp = Join-Path $x.F.Box 'tmp'; New-Item -ItemType Directory -Force $tmp | Out-Null
            $brief = Get-BriefPath -Cwd $cwd -TempDir $tmp
            New-Item -ItemType Directory -Force (Split-Path $brief -Parent) | Out-Null
            [IO.File]::WriteAllText($brief, 'more work')
            Get-LiveBrief -Dev $x.F.Repo -Branch 'feat/m' -Worktree $x.Wt -TempDir $tmp | Should Be $brief
            { Remove-FinishedWorktree -Path $x.Wt -TempDir $tmp } | Should Throw
            Test-Path $brief | Should Be $true
        }
    } } }
    It 'refuses to delete a worktree holding gitignored documentation (a sub-project''s living docs)' {
        $x = New-FinishedLane
        New-Item -ItemType Directory -Force (Join-Path $x.Wt 'sub\documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $x.Wt 'sub\documentation\SUB_BUILD_LOG.md'), "# S`n")
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'documentation'
        Test-Path (Join-Path $x.Wt 'sub\documentation\SUB_BUILD_LOG.md') | Should Be $true
    }
    It '-KeepBrief finds a brief kept in the worktree''s own docs' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/own').path
        New-Item -ItemType Directory -Force (Join-Path $wt 'documentation\handoffs') | Out-Null
        [IO.File]::WriteAllText((Join-Path $wt 'documentation\OWN_BUILD_LOG.md'), "# O`n")
        [IO.File]::WriteAllText((Join-Path $wt 'documentation\handoffs\CURRENT-feat-own.md'), 'brief')
        Add-Commit $wt 'o.txt' 'work'
        G $f.Repo merge -q --no-ff feat/own -m 'Merge PR'
        (Complete-Merge -Path $wt -Pr 5 -KeepBrief).briefKept | Should Be $true
    }
}

Describe 'Junctions and symlinks survive removal (Dexter F3)' {
    function New-JunctionLane {
        $x = New-FinishedLane
        $target = Join-Path $x.F.Repo '.venv'
        New-Item -ItemType Directory -Force $target | Out-Null
        [IO.File]::WriteAllText((Join-Path $target 'sentinel.txt'), 'dev must keep this')
        & cmd /c mklink /J (Join-Path $x.Wt '.venv') $target | Out-Null
        if (-not (Test-Path (Join-Path $x.Wt '.venv\sentinel.txt'))) { throw 'junction was not created' }
        [pscustomobject]@{ X = $x; Sentinel = (Join-Path $target 'sentinel.txt') }
    }
    It 'Remove-FinishedWorktree unlinks a junction instead of emptying what it points at' {
        $j = New-JunctionLane
        Remove-FinishedWorktree -Path $j.X.Wt | Should Be 'removed'
        Test-Path $j.X.Wt | Should Be $false
        Test-Path $j.Sentinel | Should Be $true
    }
    It 'the sweep does too' {
        $j = New-JunctionLane
        $plan = @(Get-SweepPlan -Project $j.X.F.Container -MergedPrs @(PrOf $j.X.F.Repo 'feat/m'))
        (@(Invoke-SweepPlan -Project $j.X.F.Container -Plan $plan)[0]).result | Should Be 'removed'
        Test-Path $j.Sentinel | Should Be $true
    }
}

Describe 'Locks and prune (Dexter F4, F7; Miguel 1, 5, 6, 15)' {
    It 'removing one worktree leaves another one''s registration alone, even mid-probe (F4: no prune)' {
        $x = New-FinishedLane
        $other = (New-ProjectWorktree -Project $x.F.Container -Branch 'feat/other').path
        Rename-Item -LiteralPath $other -NewName 'feat-other.away'      # what a probe looks like from outside
        try { Remove-FinishedWorktree -Path $x.Wt | Should Be 'removed' }
        finally { Rename-Item -LiteralPath "$other.away" -NewName 'feat-other' }
        (Invoke-Git $other branch --show-current) | Should Be 'feat/other'
    }
    Context 'with a probe that cannot rename back' {
        # Own Context: Pester 3.4 scopes a Mock to its Describe/Context, not the It.
        It 'a folder stuck at its probe name stops the whole reap (F4)' {
            $x = New-FinishedLane -Branch 'feat/a'
            $b = (New-ProjectWorktree -Project $x.F.Container -Branch 'feat/b').path
            Add-Commit $b 'b.txt' 'b'
            G $x.F.Repo merge -q --no-ff feat/b -m 'Merge PR'
            Write-MergedMarker -Worktree $b -Branch 'feat/b' -Pr 8
            Mock Test-FolderFree { throw (New-WorktreeError 'renamed and could not be renamed back' 'probe-stuck') }
            { Invoke-WorktreeReap -Project $x.F.Container } | Should Throw 'renamed back'
            Test-Path $x.Wt | Should Be $true
            Test-Path $b | Should Be $true
        }
    }
    It 'the busy check yields to a removal in progress instead of renaming under it (F7, Miguel 1)' {
        $x = New-FinishedLane
        $p = Start-LockHolder $x.Wt
        try { Test-FolderFree $x.Wt -GraceSeconds 1 | Should Be $false } finally { Stop-Holder $p }
        @(Get-ChildItem $x.F.Container -Filter '*free-probe*').Count | Should Be 0
    }
    It 'a missing folder is not busy-waited on (Miguel 6)' {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Test-FolderFree (Join-Path $TestDrive 'no-such-folder') -GraceSeconds 5 | Should Be $false
        $sw.ElapsedMilliseconds | Should BeLessThan 2000
    }
    It 'two reapers at once remove the worktree once, and neither fails (Miguel 15)' {
        $x = New-FinishedLane
        $script = Join-Path $here '..\skills\worktree\scripts\reap-worktrees.ps1'
        $log = Join-Path $x.F.Box 'reap.log'
        $ps = foreach ($i in 1, 2) {
            # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
            Start-Process powershell -ArgumentList "-NoProfile -File `"$script`" -Project `"$($x.F.Container)`" -Log `"$log`"" -WindowStyle Hidden -PassThru
        }
        foreach ($p in $ps) { $p.WaitForExit(); $p.ExitCode | Should Be 0 }
        Test-Path $x.Wt | Should Be $false
        $text = [IO.File]::ReadAllText($log)
        ([regex]::Matches($text, 'removed ')).Count | Should Be 1
        $text | Should Not Match 'failed'
    }
}

Describe 'Reaper and hook robustness (Dexter F10; Miguel 2, 3, 4, 8)' {
    $hook = Join-Path $here '..\skills\worktree\scripts\worktree-hook.ps1'
    $reaper = Join-Path $here '..\skills\worktree\scripts\reap-worktrees.ps1'
    It 'reads a relative gitdir (worktree.useRelativePaths) against its admin folder (F10)' {
        $f = New-Layout
        $wt = Join-Path $f.Container 'feat-rel'
        G $f.Repo -c worktree.useRelativePaths=true worktree add -q $wt -b feat/rel
        [IO.Path]::IsPathRooted(([IO.File]::ReadAllText((Join-Path $f.Repo '.git\worktrees\feat-rel\gitdir'))).Trim()) | Should Be $false
        Write-MergedMarker -Worktree $wt -Branch 'feat/rel' -Pr 4
        (@(Get-MarkedWorktrees $f.Repo)[0]).path | Should Be $wt
    }
    It 'a log it can''t write doesn''t turn a removal into a failure (Miguel 2)' {
        $x = New-FinishedLane
        $log = Join-Path $x.F.Box 'reap.log'
        $fs = [IO.File]::Open($log, 'Create', 'ReadWrite', 'None')
        try {
            & powershell -NoProfile -File $reaper -Project $x.F.Container -Log $log 2>$null | Out-Null
            $LASTEXITCODE | Should Be 0
        } finally { $fs.Dispose() }
        Test-Path $x.Wt | Should Be $false
    }
    It 'the hook logs what went wrong instead of failing silently (Miguel 3)' {
        $log = Join-Path $TestDrive ('hook-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
        $env:CLAUDE_WORKTREE_REAP_LOG = $log
        try { $out = 'not json' | & powershell -NoProfile -File $hook } finally { [Environment]::SetEnvironmentVariable('CLAUDE_WORKTREE_REAP_LOG', $null, 'Process') }
        $LASTEXITCODE | Should Be 0
        $out | Should BeNullOrEmpty
        [IO.File]::ReadAllText($log) | Should Match 'hook'
    }
    It 'at session end, returns at once and removes the worktree once the session lets go (Miguel 4)' {
        $x = New-FinishedLane
        $log = Join-Path $x.F.Box 'reap.log'
        $p = Start-Holder $x.Wt -Seconds 4
        $env:CLAUDE_WORKTREE_REAP_LOG = $log
        try {
            $json = @{ hook_event_name = 'SessionEnd'; reason = 'prompt_input_exit'; cwd = $x.Wt; session_id = 's' } | ConvertTo-Json -Compress
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $json | & powershell -NoProfile -File $hook | Out-Null
            $sw.ElapsedMilliseconds | Should BeLessThan 5000
        } finally { [Environment]::SetEnvironmentVariable('CLAUDE_WORKTREE_REAP_LOG', $null, 'Process') }
        Test-Path $x.Wt | Should Be $true
        Wait-LogMatch $log 'removed .*feat-m' 60 | Should Be $true
        $p.WaitForExit()
        Test-Path $x.Wt | Should Be $false
    }
    It 'reads its input as UTF-8, so a non-ASCII project path works (Miguel 8)' {
        $enye = [string][char]0x00F1
        $f = New-Layout -Name "campa${enye}a"
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/u').path
        Add-Commit $wt 'u.txt' 'u'
        G $f.Repo merge -q --no-ff feat/u -m 'Merge PR'
        Write-MergedMarker -Worktree $wt -Branch 'feat/u' -Pr 2
        $in = Join-Path $f.Box 'in.json'
        [IO.File]::WriteAllText($in, (@{ hook_event_name = 'SessionStart'; source = 'startup'; cwd = $f.Repo; session_id = 's' } | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        $log = Join-Path $f.Box 'reap.log'
        $env:CLAUDE_WORKTREE_REAP_LOG = $log
        # chcp 850: a console on a Western code page, where PS 5.1 decodes stdin as CP850.
        # In its own hidden console: chcp changes the whole console's code page, and
        # in the shared one it broke later tests' UTF-8 output.
        try { Start-Process cmd.exe -ArgumentList "/c chcp 850 >nul & powershell -NoProfile -File `"$hook`" < `"$in`"" -WindowStyle Hidden -Wait }
        finally { [Environment]::SetEnvironmentVariable('CLAUDE_WORKTREE_REAP_LOG', $null, 'Process') }
        Wait-LogMatch $log 'removed ' 30 | Should Be $true
        Test-Path $wt | Should Be $false
    }
}

Describe 'Merged PRs from gh (the sweep never matched with 2+ PRs)' {
    It 'parses a JSON array into one row per PR' {
        $rows = @(ConvertFrom-MergedPrJson '[{"headRefName":"feat/a","headRefOid":"111"},{"headRefName":"feat/b","headRefOid":"222"}]')
        $rows.Count | Should Be 2
        $rows[1].name | Should Be 'feat/b'
        $rows[1].oid | Should Be '222'
        @(ConvertFrom-MergedPrJson '[]').Count | Should Be 0
    }
    It 'a sweep fed through the parser finds both merged branches' {
        $f = New-Layout
        foreach ($b in 'feat/one', 'feat/two') {
            $wt = (New-ProjectWorktree -Project $f.Container -Branch $b).path
            Add-Commit $wt "$($b -replace '/','-').txt" $b
            G $f.Repo merge -q --no-ff $b -m 'Merge PR'
        }
        G $f.Repo push -q origin develop
        $json = '[' + ((@('feat/one', 'feat/two') | ForEach-Object { '{"headRefName":"' + $_ + '","headRefOid":"' + ((Invoke-Git $f.Repo rev-parse $_) -join '') + '"}' }) -join ',') + ']'
        $plan = @(Get-SweepPlan -Project $f.Container -MergedPrs @(ConvertFrom-MergedPrJson $json))
        @($plan | Where-Object { $_.action -eq 'remove' }).Count | Should Be 2
    }
}

Describe 'A worktree nested inside a lane (Dexter r2 note)' {
    It 'refuses to remove a lane that has another worktree inside it, even in a gitignored folder' {
        $x = New-FinishedLane
        [IO.File]::AppendAllText((Join-Path $x.F.Repo '.git\info\exclude'), "`n.claude/`n")    # .claude ignored, as in many projects
        $nested = Join-Path $x.Wt '.claude\worktrees\agent-x'
        G $x.F.Repo worktree add -q $nested -b worktree-agent-x
        [IO.File]::WriteAllText((Join-Path $nested 'wip.txt'), 'uncommitted work in the nested worktree')
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'agent-x'
        Test-Path (Join-Path $nested 'wip.txt') | Should Be $true
    }
    It 'the sweep keeps it too' {
        $x = New-FinishedLane
        [IO.File]::AppendAllText((Join-Path $x.F.Repo '.git\info\exclude'), "`n.claude/`n")
        $nested = Join-Path $x.Wt '.claude\worktrees\agent-x'
        G $x.F.Repo worktree add -q $nested -b worktree-agent-x
        [IO.File]::WriteAllText((Join-Path $nested 'wip.txt'), 'uncommitted')
        $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m'))
        ($plan | Where-Object { $_.branch -eq 'feat/m' }).action | Should Be 'skip-nested-worktree'
        (@(Invoke-SweepPlan -Project $x.F.Container -Plan @(@{ branch = 'feat/m'; worktree = $x.Wt; action = 'remove' } | ForEach-Object { [pscustomobject]$_ }))[0]).result | Should Be 'skip-nested-worktree'
        Test-Path (Join-Path $nested 'wip.txt') | Should Be $true
    }
}

# Windowless sessions PR 3 (claude-custom): a merged worktree's background
# sessions are stopped before its folder is removed, by `claude-custom <folder>
# --stop` (exit 0 = nothing left serving it, 3 = something may be). The
# folder-free check after it stays the only gate on removal.
Describe 'Stop-WorktreeSessions' {
    It 'does nothing when the seam says none' {
        (Stop-WorktreeSessions -Path $TestDrive).ran | Should Be $false
    }
    It 'does nothing when claude-custom is not on PATH (Miguel 7)' {
        $savedPath = $env:PATH
        [Environment]::SetEnvironmentVariable('CLAUDE_WORKTREE_STOP_COMMAND', $null, 'Process')
        $env:PATH = Join-Path $env:SystemRoot 'System32'
        try { (Stop-WorktreeSessions -Path $TestDrive).ran | Should Be $false }
        finally { $env:PATH = $savedPath; $env:CLAUDE_WORKTREE_STOP_COMMAND = 'none' }
    }
    It 'runs <folder> --stop and hands back its exit code and lines' {
        $fake = New-FakeStop
        Use-FakeStop $fake -Out 'kept: C:\x (build dev, pid 5) -- has a window' -Exit 3 {
            $r = Stop-WorktreeSessions -Path 'C:\some lane\with space'
            $r.ran | Should Be $true
            $r.exit | Should Be 3
            @($r.output) -join "`n" | Should Match 'kept: C:\\x'
        }
        [IO.File]::ReadAllText($fake.Log).Trim() | Should Be 'C:\some lane\with space | --stop'
    }
    It 'never runs a build that does not know --stop (it would open a WINDOW on the folder and wait)' {
        $fake = New-FakeStop
        $env:FAKE_STOP_OLD = '1'
        try {
            Use-FakeStop $fake { (Stop-WorktreeSessions -Path 'C:\some\lane').ran | Should Be $false }
        } finally { [Environment]::SetEnvironmentVariable('FAKE_STOP_OLD', $null, 'Process') }
        Test-Path $fake.Log | Should Be $false
    }
    It 'gives up on a --stop that hangs, and says so (Miguel 1)' {
        $fake = New-FakeStop
        $env:FAKE_STOP_SLEEP = '30'
        try {
            Use-FakeStop $fake {
                $t = [Diagnostics.Stopwatch]::StartNew()
                $r = Stop-WorktreeSessions -Path 'C:\some\lane' -TimeoutSeconds 3
                $t.Elapsed.TotalSeconds | Should BeLessThan 20
                $r.ran | Should Be $true
                $r.exit | Should BeNullOrEmpty
                @($r.output) -join ' ' | Should Match 'did not finish in 3 s'
            }
        } finally { [Environment]::SetEnvironmentVariable('FAKE_STOP_SLEEP', $null, 'Process') }
    }
    It 'never throws: a command that is not there just means nothing was stopped' {
        $env:CLAUDE_WORKTREE_STOP_COMMAND = Join-Path $TestDrive 'no-such-claude-custom.ps1'
        try { (Stop-WorktreeSessions -Path $TestDrive).ran | Should Be $false }
        finally { $env:CLAUDE_WORKTREE_STOP_COMMAND = 'none' }
    }
}

Describe 'Removal stops the worktree''s sessions first (Windowless PR 3)' {
    It 'Remove-FinishedWorktree -StopSessions: a background session holding the folder is stopped, then the folder goes' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        try {
            Use-FakeStop $fake -StopPid $p.Id { Remove-FinishedWorktree -Path $x.Wt -StopSessions | Should Be 'removed' }
        } finally { Stop-Holder $p }
        Test-Path $x.Wt | Should Be $false
        [IO.File]::ReadAllText($fake.Log) | Should Match ([regex]::Escape($x.Wt) + ' \| --stop')
    }
    It 'Remove-FinishedWorktree without -StopSessions stops nothing: a session elsewhere may still be in use (Dexter, PR #11 F1)' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        try {
            Use-FakeStop $fake -StopPid $p.Id { { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'in use' }
        } finally { Stop-Holder $p }
        Test-Path $fake.Log | Should Be $false
        Test-Path $x.Wt | Should Be $true
    }
    It 'Remove-FinishedWorktree: a session claude-custom kept is named in the in-use error' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt -Seconds 60
        try {
            Use-FakeStop (New-FakeStop) -Out "kept: $($x.Wt) (build dev, pid 9) -- That session has a window open" -Exit 3 {
                { Remove-FinishedWorktree -Path $x.Wt -StopSessions } | Should Throw 'has a window open'
            }
        } finally { Stop-Holder $p }
        Test-Path (Join-Path $x.Wt 'm.txt') | Should Be $true
    }
    It 'Remove-FinishedWorktree: an exit 3 with no kept line still says why (Miguel 3)' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt -Seconds 60
        try {
            Use-FakeStop (New-FakeStop) -Out 'Not every session could be checked, so the folder may still be in use.' -Exit 3 {
                { Remove-FinishedWorktree -Path $x.Wt -StopSessions } | Should Throw 'Not every session could be checked'
            }
        } finally { Stop-Holder $p }
    }
    It 'Remove-FinishedWorktree: never stops a session in a worktree it would not remove (a brief left)' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText($x.Brief, 'more work')
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        try { Use-FakeStop $fake -StopPid $p.Id { { Remove-FinishedWorktree -Path $x.Wt -StopSessions } | Should Throw 'brief' } }
        finally { Stop-Holder $p }
        Test-Path $fake.Log | Should Be $false
    }
    It 'Remove-FinishedWorktree: never stops a session in a worktree with uncommitted changes' {
        $x = New-FinishedLane
        [IO.File]::WriteAllText((Join-Path $x.Wt 'm.txt'), 'edited after merge')
        $fake = New-FakeStop
        Use-FakeStop $fake { { Remove-FinishedWorktree -Path $x.Wt -StopSessions } | Should Throw 'uncommitted' }
        Test-Path $fake.Log | Should Be $false
    }
    It 'Remove-FinishedWorktree: never stops a session in a locked worktree git would refuse anyway (Dexter, PR #11 F2)' {
        $x = New-FinishedLane
        G $x.F.Repo worktree lock $x.Wt
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        try { Use-FakeStop $fake -StopPid $p.Id { { Remove-FinishedWorktree -Path $x.Wt -StopSessions } | Should Throw 'locked' } }
        finally { Stop-Holder $p }
        Test-Path $fake.Log | Should Be $false
        Test-Path $x.Wt | Should Be $true
    }
    It 'Remove-FinishedWorktree: a free folder needs no stop, and none is run (Miguel 4)' {
        $x = New-FinishedLane
        $fake = New-FakeStop
        Use-FakeStop $fake { Remove-FinishedWorktree -Path $x.Wt -StopSessions | Should Be 'removed' }
        Test-Path $fake.Log | Should Be $false
    }
    It 'the sweep (run by hand, its table approved) stops them, and only for a row it is about to remove' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        try {
            $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m'))
            Use-FakeStop $fake -StopPid $p.Id { (@(Invoke-SweepPlan -Project $x.F.Container -Plan $plan)[0]).result | Should Be 'removed' }
        } finally { Stop-Holder $p }
        Test-Path $x.Wt | Should Be $false
    }
    It 'the sweep names a kept session on a busy row' {
        $x = New-FinishedLane
        $p = Start-Holder $x.Wt -Seconds 60
        try {
            $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m'))
            Use-FakeStop (New-FakeStop) -Out 'kept: x -- That session has a window open' -Exit 3 {
                $r = @(Invoke-SweepPlan -Project $x.F.Container -Plan $plan)[0]
                $r.result | Should Be 'skip-busy'
                $r.error | Should Match 'has a window open'
            }
        } finally { Stop-Holder $p }
    }
    It 'the sweep skips a worktree locked since the plan was made, stopping nothing' {
        $x = New-FinishedLane
        $plan = @(Get-SweepPlan -Project $x.F.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m'))
        G $x.F.Repo worktree lock $x.Wt
        $fake = New-FakeStop
        Use-FakeStop $fake { (@(Invoke-SweepPlan -Project $x.F.Container -Plan $plan)[0]).result | Should Be 'skip-locked' }
        Test-Path $fake.Log | Should Be $false
    }
    It 'reap-worktrees.ps1 -WaitFor: stops the ended session''s own worktree, and no other marked one' {
        $x = New-FinishedLane
        $f = $x.F
        $other = (New-ProjectWorktree -Project $f.Container -Branch 'feat/other').path
        Add-Commit $other 'o.txt' 'other'
        G $f.Repo merge -q --no-ff feat/other -m 'Merge PR'
        Write-MergedMarker -Worktree $other -Branch 'feat/other' -Pr 9
        $log = Join-Path $f.Box 'reap.log'
        $p = Start-Holder $x.Wt -Seconds 120
        $q = Start-Holder $other -Seconds 120
        $fake = New-FakeStop
        $script = Join-Path $here '..\skills\worktree\scripts\reap-worktrees.ps1'
        try {
            Use-FakeStop $fake -StopPid $p.Id {
                $t = [Diagnostics.Stopwatch]::StartNew()
                & powershell -NoProfile -File $script -Project $f.Container -WaitFor $x.Wt -IntervalSeconds 1 -TimeoutSeconds 90 -StopAfterSeconds 2 -Log $log 2>$null | Out-Null
                $t.Elapsed.TotalSeconds | Should BeLessThan 60
            }
        } finally { Stop-Holder $p; Stop-Holder $q }
        Test-Path $x.Wt | Should Be $false
        Test-Path $other | Should Be $true
        [IO.File]::ReadAllText($log) | Should Match 'removed .*feat-m'
        $asked = @(Get-Content -LiteralPath $fake.Log)
        $asked.Count | Should Be 1
        $asked[0] | Should Match ([regex]::Escape($x.Wt))
    }
}

Describe 'Who may stop, and when (PR #11 round 2)' {
    It 'Invoke-WorktreeReap -StopFor names the worktree itself: a folder inside it stops nothing (Dexter R2-1)' {
        $x = New-FinishedLane
        $inner = Join-Path $x.Wt 'agents\agent-y'
        New-Item -ItemType Directory -Force $inner | Out-Null
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        try {
            Use-FakeStop $fake -StopPid $p.Id {
                (@(Invoke-WorktreeReap -Project $x.F.Container -StopFor $inner)[0]).result | Should Be 'busy'
            }
        } finally { Stop-Holder $p }
        Test-Path $fake.Log | Should Be $false
    }
    It 'reap-worktrees.ps1: only the pass a minute in may stop; the final pass never does (Ricardo, R2-2)' {
        $x = New-FinishedLane
        $log = Join-Path $x.F.Box 'reap.log'
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        $script = Join-Path $here '..\skills\worktree\scripts\reap-worktrees.ps1'
        try {
            Use-FakeStop $fake -StopPid $p.Id {
                # The wait ends (3 s) before the stop pass is due (60 s): only the final pass runs.
                & powershell -NoProfile -File $script -Project $x.F.Container -WaitFor $x.Wt -IntervalSeconds 1 -TimeoutSeconds 3 -StopAfterSeconds 60 -Log $log 2>$null | Out-Null
            }
        } finally { Stop-Holder $p }
        Test-Path $fake.Log | Should Be $false
        [IO.File]::ReadAllText($log) | Should Match 'busy .*feat-m'
    }
    It 'reap-worktrees.ps1: a failure in the mid-wait pass is logged once and fails the run (Dexter F4, R2 L2)' {
        $x = New-FinishedLane
        # Merged on origin only: the checks pass (origin/develop has it), but
        # `git branch -d` refuses once the folder is gone -- removed, then failed.
        G $x.F.Repo reset -q --hard HEAD~1
        $log = Join-Path $x.F.Box 'reap.log'
        $p = Start-Holder $x.Wt -Seconds 60
        $fake = New-FakeStop
        $script = Join-Path $here '..\skills\worktree\scripts\reap-worktrees.ps1'
        try {
            Use-FakeStop $fake -StopPid $p.Id {
                & powershell -NoProfile -File $script -Project $x.F.Container -WaitFor $x.Wt -IntervalSeconds 1 -TimeoutSeconds 60 -StopAfterSeconds 1 -Log $log 2>$null | Out-Null
                $LASTEXITCODE | Should Be 1
            }
        } finally { Stop-Holder $p }
        $text = [IO.File]::ReadAllText($log)
        $text | Should Match 'failed .*feat-m'
        # Log LINES that are failures (git's own message says "failed" too).
        @($text -split "`r?`n" | Where-Object { $_ -match '^\S+ \S+ failed ' }).Count | Should Be 1
    }
    Context 'the removal lock is free while sessions are being stopped (Dexter F5)' {
        It 'another remover can take the folder''s lock during the stop' {
            $x = New-FinishedLane
            $p = Start-Holder $x.Wt -Seconds 60
            $script:lockFreeDuringStop = $null
            $lockName = Get-RemoveLockName ([IO.Path]::GetFullPath($x.Wt).TrimEnd('\'))
            Mock Stop-WorktreeSessions {
                $probe = "`$m = New-Object System.Threading.Mutex(`$false, '$lockName'); if (`$m.WaitOne(0)) { `$m.ReleaseMutex(); exit 0 } else { exit 1 }"
                & powershell -NoProfile -Command $probe | Out-Null
                $script:lockFreeDuringStop = ($LASTEXITCODE -eq 0)
                [pscustomobject]@{ ran = $true; exit = 0; output = @() }
            }
            try { { Remove-FinishedWorktree -Path $x.Wt -StopSessions } | Should Throw 'in use' }
            finally { Stop-Holder $p }
            Assert-MockCalled Stop-WorktreeSessions -Times 1 -Exactly
            $script:lockFreeDuringStop | Should Be $true
        }
    }
}
