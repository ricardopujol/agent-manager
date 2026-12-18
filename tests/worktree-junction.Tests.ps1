# Pester 3.4 tests: one folder, two spellings (lane fix/worktree-junction-paths, 2026-11-25).
# On the main laptop C:\Users\you is a directory junction to C:\Users\Your Name.
# git prints the REAL path (links followed, long names); a caller passes the
# spelling it started with. Every comparison of the two must see one folder,
# and what a function shows or returns keeps the caller's spelling.
# Each test reaches its layout through a junction made in TestDrive, and
# removes only the LINK afterwards (cmd /c rmdir, never recursive).
# Run: Invoke-Pester -Script .\tests\worktree-junction.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here '..\skills\worktree\scripts\Migration.ps1'
if (Test-Path $lib) { . $lib } else { . (Join-Path $here '..\skills\worktree\scripts\Worktree.ps1') }
. (Join-Path $here '_fixtures.ps1')

$script:JLinks = New-Object System.Collections.ArrayList

function New-Junction([string]$Target) {
    $link = Join-Path $TestDrive ('j-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    & cmd /c mklink /J $link $Target 2>$null | Out-Null
    if (-not (Test-Path -LiteralPath $link)) { throw "mklink /J $link -> $Target failed" }
    [void]$script:JLinks.Add($link)
    $link
}

function Remove-Junctions {
    # The link only: rmdir without /s never touches the target's files.
    foreach ($l in @($script:JLinks)) { & cmd /c rmdir $l 2>$null | Out-Null }
    $script:JLinks.Clear()
}

function New-JunctionLayout {
    # New-Layout, plus the same box reached through a junction (J.*).
    $f = New-Layout
    $j = New-Junction $f.Box
    [pscustomobject]@{ F = $f; Box = $j; Container = (Join-Path $j 'proj'); Dev = (Join-Path $j 'proj\dev') }
}

function New-JunctionFinishedLane([string]$Branch = 'feat/m', [switch]$RelativeGitdir) {
    # A lane merged into develop and marked by /merged; .claude ignored, as in many projects.
    # -RelativeGitdir: git writes the lane's gitdir file relative (worktree.useRelativePaths),
    # so Get-MarkedWorktrees spells the lane the way the caller spelled dev\ (the junction),
    # while git rev-parse prints the real path: the case where string compares really differ.
    $x = New-JunctionLayout
    if ($RelativeGitdir) { G $x.F.Repo config worktree.useRelativePaths true }
    $real = (New-ProjectWorktree -Project $x.F.Container -Branch $Branch).path
    Add-Commit $real 'm.txt' 'work'
    G $x.F.Repo merge -q --no-ff $Branch -m 'Merge PR #7'
    G $x.F.Repo push -q origin develop
    Write-MergedMarker -Worktree $real -Branch $Branch -Pr 7
    [IO.File]::AppendAllText((Join-Path $x.F.Repo '.git\info\exclude'), "`n.claude/`n")
    $x | Add-Member -NotePropertyName Real -NotePropertyValue $real
    $x | Add-Member -NotePropertyName Wt -NotePropertyValue (Join-Path $x.Container (Split-Path $real -Leaf))
    $x
}

function Add-NodeModulesJunction($x) {
    # The normal lane setup: <lane>\node_modules is a junction to dev\node_modules
    # (ignored). Returns <lane>\node_modules\left-pad in the real spelling.
    $target = Join-Path $x.F.Repo 'node_modules'
    New-Item -ItemType Directory -Force (Join-Path $target 'left-pad') | Out-Null
    $link = Join-Path $x.Real 'node_modules'
    & cmd /c mklink /J $link $target 2>$null | Out-Null
    if (-not (Test-Path -LiteralPath $link)) { throw "mklink /J $link -> $target failed" }
    [void]$script:JLinks.Add($link)
    [IO.File]::AppendAllText((Join-Path $x.F.Repo '.git\info\exclude'), "`nnode_modules/`n")
    Join-Path $link 'left-pad'
}

Describe 'Get-PathKey, Test-SamePath, Test-PathInside: one folder, two spellings' {
    AfterEach { Remove-Junctions }
    It 'a junction spelling and the real spelling are the same folder; a sibling is not' {
        $x = New-JunctionLayout
        Test-SamePath $x.Dev $x.F.Repo | Should Be $true
        Test-SamePath ($x.Dev + '\') $x.F.Repo | Should Be $true
        Test-SamePath $x.Dev (Join-Path $x.F.Container 'feat-x') | Should Be $false
        (Get-PathKey $x.Dev) | Should Be (Get-PathKey $x.F.Repo)
    }
    It 'matches a folder not made yet, through its deepest existing parent' {
        $x = New-JunctionLayout
        Test-SamePath (Join-Path $x.Container 'nope\deeper') (Join-Path $x.F.Container 'nope\deeper') | Should Be $true
    }
    It 'matches the path git prints for the folder' {
        $x = New-JunctionLayout
        $top = ((Invoke-Git $x.Dev rev-parse --show-toplevel) -join '') -replace '/', '\'
        Test-SamePath $x.Dev $top | Should Be $true
    }
    It 'sees inside across spellings, and a prefix is not inside' {
        $x = New-JunctionLayout
        Test-PathInside (Join-Path $x.Dev 'src\a') $x.F.Repo | Should Be $true
        Test-PathInside (Join-Path $x.F.Repo 'src\a') $x.Dev | Should Be $true
        Test-PathInside $x.Dev $x.F.Repo | Should Be $true
        Test-PathInside (Join-Path $x.F.Container 'dev-other') $x.Dev | Should Be $false
        Test-PathInside $null $x.Dev | Should Be $false
    }
    It 'leaves a path with no link and no short name as it is (Laptop-B: nothing changes)' {
        $x = New-JunctionLayout
        $real = Get-PathKey $x.F.Repo
        Get-PathKey $real | Should BeExactly $real
        Get-PathKey $env:SystemRoot | Should Be $env:SystemRoot
    }
    It 'returns a network path as given, without asking the disk' {
        Get-PathKey '\\nohost.invalid\share\x' | Should BeExactly '\\nohost.invalid\share\x'
    }
    It 'keeps a drive root a root' {
        Get-PathKey 'C:\' | Should Be 'C:\'
        Test-PathInside 'C:\Windows' 'C:\' | Should Be $true
    }
}

Describe 'Invoke-WorktreeSetup through a junction (the bug as seen)' {
    AfterEach { Remove-Junctions }
    It 'accepts the top folder of a worktree named through a junction, and reports it in that spelling' {
        $x = New-JunctionLayout
        $real = (New-ProjectWorktree -Project $x.F.Container -Branch 'feat/s').path
        $wt = Join-Path $x.Container (Split-Path $real -Leaf)
        $r = Invoke-WorktreeSetup -Path $wt
        $r.path | Should Be $wt
    }
    It 'still refuses a subfolder of a worktree, and dev itself' {
        $x = New-JunctionLayout
        $real = (New-ProjectWorktree -Project $x.F.Container -Branch 'feat/s').path
        $sub = Join-Path (Join-Path $x.Container (Split-Path $real -Leaf)) 'src'
        New-Item -ItemType Directory -Force $sub | Out-Null
        { Invoke-WorktreeSetup -Path $sub } | Should Throw "isn't the top folder"
        { Invoke-WorktreeSetup -Path $x.Dev } | Should Throw 'dev itself'
    }
}

Describe 'Get-ReapLaunch through a junction (the session hook)' {
    AfterEach { Remove-Junctions }
    function HookIn($evt, $cwd, $extra = @{}) {
        $h = @{ hook_event_name = $evt; cwd = $cwd; session_id = 's' }
        foreach ($k in $extra.Keys) { $h[$k] = $extra[$k] }
        [pscustomobject]$h
    }
    It 'a session starting in dev through a junction excludes nothing (dev is never removed)' {
        $x = New-JunctionFinishedLane
        ((Get-ReapLaunch -HookInput (HookIn 'SessionStart' $x.Dev @{ source = 'startup' })).arguments -join ' ') | Should Be "-Project $($x.Container)"
    }
    # Both with a relative gitdir: the marked path then carries the junction
    # spelling and git's top folder the real one, so develop's string compare
    # really misses (Dexter 6, PR #54).
    It 'a session ending in a finished worktree through a junction waits for that folder' {
        $x = New-JunctionFinishedLane -RelativeGitdir
        $l = Get-ReapLaunch -HookInput (HookIn 'SessionEnd' $x.Wt @{ reason = 'prompt_input_exit' })
        $l.arguments[2] | Should Be '-WaitFor'
        Test-SamePath $l.arguments[3] $x.Real | Should Be $true
    }
    It 'a session starting in a finished worktree through a junction leaves that one alone' {
        $x = New-JunctionFinishedLane -RelativeGitdir
        $l = Get-ReapLaunch -HookInput (HookIn 'SessionStart' $x.Wt @{ source = 'startup' })
        $l.arguments[2] | Should Be '-Exclude'
        $rows = @(Invoke-WorktreeReap -Project $x.Container -Exclude $l.arguments[3])
        $rows[0].result | Should Be 'current-session'
        Test-Path -LiteralPath $x.Real | Should Be $true
    }
}

Describe 'Removal checks through a junction' {
    AfterEach { Remove-Junctions }
    It 'refuses to remove a lane with another worktree inside it, named through a junction' {
        $x = New-JunctionFinishedLane
        $nested = Join-Path $x.Real '.claude\worktrees\agent-x'
        G $x.F.Repo worktree add -q $nested -b worktree-agent-x
        [IO.File]::WriteAllText((Join-Path $nested 'wip.txt'), 'uncommitted work in the nested worktree')
        @(Get-NestedWorktrees $x.Dev $x.Wt).Count | Should Be 1
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'agent-x'
        Test-Path -LiteralPath (Join-Path $nested 'wip.txt') | Should Be $true
    }
    It 'does not count the lane itself as nested in itself' {
        $x = New-JunctionFinishedLane
        @(Get-NestedWorktrees $x.Dev $x.Wt).Count | Should Be 0
        @(Get-NestedWorktrees $x.F.Repo $x.Wt).Count | Should Be 0
    }
    It 'does not count a worktree nested inside as uncommitted changes' {
        $x = New-JunctionLayout
        $real = (New-ProjectWorktree -Project $x.F.Container -Branch 'feat/n').path
        G $x.F.Repo worktree add -q (Join-Path $real '.claude\worktrees\agent-1') -b worktree-agent-1
        @(Get-WorktreeChanges (Join-Path $x.Container (Split-Path $real -Leaf))).Count | Should Be 0
    }
    It 'sees a git worktree lock through a junction' {
        $x = New-JunctionFinishedLane
        G $x.F.Repo worktree lock $x.Real
        Test-WorktreeLocked $x.Dev $x.Wt | Should Be $true
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'locked'
    }
    It 'takes one removal lock for both spellings' {
        $x = New-JunctionFinishedLane
        Get-RemoveLockName $x.Wt | Should Be (Get-RemoveLockName $x.Real)
    }
    It 'removes a finished lane named through a junction, and says so in that spelling' {
        $x = New-JunctionFinishedLane
        Remove-FinishedWorktree -Path $x.Wt | Should Be 'removed'
        Test-Path -LiteralPath $x.Real | Should Be $false
    }
    It 'does not call a folder deleted behind git''s back removed' {
        $x = New-JunctionFinishedLane
        Remove-Item -Recurse -Force -LiteralPath $x.Real
        { Remove-FinishedWorktree -Path $x.Wt } | Should Throw 'prune'
    }
    It 'a sweep run from inside a lane through a junction skips that lane' {
        $x = New-JunctionFinishedLane
        $plan = @(Get-SweepPlan -Project $x.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m') -CurrentPath $x.Wt)
        ($plan | Where-Object { $_.branch -eq 'feat/m' }).action | Should Be 'skip-current-session'
    }
}

Describe 'Get-MigrationPlan through a junction' {
    AfterEach { Remove-Junctions }
    It 'keeps a nested worktree nested, landing under dev in the caller''s spelling' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q (Join-Path $f.Repo '.claude\worktrees\agent-1') -b worktree-agent-1
        $j = New-Junction $f.Box
        $path = Join-Path $j 'proj'
        $p = Get-MigrationPlan -Path $path -ClaudeHome (Join-Path $f.Box 'claudehome') -PathFiles @()
        $a = $p.actions | Where-Object { $_.branch -eq 'worktree-agent-1' }
        $a.kind | Should Be 'keep-nested'
        $a.to | Should Be (Join-Path $path 'dev\.claude\worktrees\agent-1')
    }
    It 'rewrites a path file inside the repo where it lands, whatever spelling named it' {
        $f = New-Layout -Flat
        $j = New-Junction $f.Box
        $path = Join-Path $j 'proj'
        $file = Join-Path $f.Repo 'registry.json'
        [IO.File]::WriteAllText($file, ('{"p": "' + ($path -replace '\\', '\\') + '"}'))
        $p = Get-MigrationPlan -Path $path -ClaudeHome (Join-Path $f.Box 'claudehome') -PathFiles @($file)
        ($p.actions | Where-Object { $_.kind -eq 'rewrite-paths' }).after | Should Be (Join-Path $path 'dev\registry.json')
    }
}

Describe 'Inside a lane is about the path: a link BELOW the lane is not followed (Dexter 1, PR #54)' {
    AfterEach { Remove-Junctions }
    It 'a folder under the lane''s node_modules junction is inside the lane, not inside dev (no link above: Laptop-B)' {
        $x = New-JunctionFinishedLane
        $sub = Add-NodeModulesJunction $x
        Test-PathInside $sub $x.Real | Should Be $true
        Test-PathInside (Split-Path $sub -Parent) $x.Real | Should Be $true
        Test-PathInside $sub $x.F.Repo | Should Be $false
    }
    It 'the same with a junction above the lane: that one is followed' {
        $x = New-JunctionFinishedLane
        $sub = Add-NodeModulesJunction $x
        $jsub = Join-Path $x.Wt 'node_modules\left-pad'
        Test-PathInside $jsub $x.Real | Should Be $true
        Test-PathInside $jsub $x.Wt | Should Be $true
        Test-PathInside $sub $x.Wt | Should Be $true
        Test-PathInside $jsub $x.Dev | Should Be $false
        Test-PathInside $jsub $x.F.Repo | Should Be $false
    }
    It 'a sweep planned from the lane''s node_modules skips that lane' {
        $x = New-JunctionFinishedLane
        $sub = Add-NodeModulesJunction $x
        foreach ($cwd in @($sub, (Join-Path $x.Wt 'node_modules\left-pad'))) {
            $plan = @(Get-SweepPlan -Project $x.Container -MergedPrs @(PrOf $x.F.Repo 'feat/m') -CurrentPath $cwd)
            ($plan | Where-Object { $_.branch -eq 'feat/m' }).action | Should Be 'skip-current-session'
        }
    }
    It 'the sweep checks the current session again under the lock, so a stale plan keeps the lane' {
        $x = New-JunctionFinishedLane
        Add-NodeModulesJunction $x | Out-Null
        $plan = @([pscustomobject]@{ branch = 'feat/m'; worktree = $x.Wt; action = 'remove' })
        (@(Invoke-SweepPlan -Project $x.Container -Plan $plan -CurrentPath (Join-Path $x.Wt 'node_modules\left-pad'))[0]).result | Should Be 'skip-current-session'
        Test-Path -LiteralPath $x.Real | Should Be $true
    }
    It 'the reaper leaves alone the lane a session started from its node_modules' {
        $x = New-JunctionFinishedLane
        Add-NodeModulesJunction $x | Out-Null
        $rows = @(Invoke-WorktreeReap -Project $x.Container -Exclude (Join-Path $x.Wt 'node_modules\left-pad'))
        $rows[0].result | Should Be 'current-session'
        Test-Path -LiteralPath $x.Real | Should Be $true
    }
}

# Last in the file: it turns the P/Invoke off for this process while it runs.
Describe 'Get-PathKey when the P/Invoke cannot compile (Dexter 3, Miguel Y1, PR #54)' {
    AfterEach { Remove-Junctions; $script:WtFinalPathBroken = $false }
    Mock Test-WtFinalPathType { $false }
    Mock Add-WtFinalPathType { throw 'csc blocked' }
    It 'tries the compile once per process, then gives every path back as given' {
        $script:WtFinalPathBroken = $false
        $x = New-JunctionLayout
        Get-PathKey $x.Dev | Should BeExactly ([IO.Path]::GetFullPath($x.Dev))
        Get-PathKey $x.Container | Should BeExactly ([IO.Path]::GetFullPath($x.Container))
        Test-SamePath $x.Dev ($x.Dev + '\') | Should Be $true
        Assert-MockCalled Add-WtFinalPathType -Exactly 1 -Scope It
    }
}
