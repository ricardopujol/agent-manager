# Pester 3.4 tests for skills/worktree/scripts/Worktree.ps1
# Run: Invoke-Pester -Script .\tests\worktree.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here '..\skills\worktree\scripts\Worktree.ps1'
if (Test-Path $lib) { . $lib }
. (Join-Path $here '_fixtures.ps1')

Describe 'Invoke-Git' {
    It 'passes dash arguments through and returns stdout lines' {
        $f = New-Layout
        (Invoke-Git $f.Repo branch --show-current) | Should Be 'develop'
    }
    It 'throws with git''s message on failure' {
        $f = New-Layout
        { Invoke-Git $f.Repo switch no-such-branch } | Should Throw 'no-such-branch'
    }
    It 'round-trips a non-ASCII repo path and a message with quotes and accents (Miguel I4/I5)' {
        $enye = [string][char]0x00F1
        $repo = Join-Path $TestDrive ("Campa${enye}a " + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Force $repo | Out-Null
        Invoke-Git $repo init -q -b main | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo "a${enye}.txt"), 'x')
        Invoke-Git $repo add -A | Out-Null
        $msg = "say `"hola`" to Espa${enye}a, path C:\dir\"
        Invoke-Git $repo -c user.email=t@t -c user.name=t commit -q -m $msg | Out-Null
        (Invoke-Git $repo log -1 '--format=%s') | Should Be $msg
        (Invoke-Git $repo -c core.quotepath=off ls-files) | Should Be "a${enye}.txt"
        (Get-Worktrees $repo)[0].path | Should Be ([IO.Path]::GetFullPath($repo))
    }
    It 'passes an empty argument and an argument with only spaces intact' {
        $f = New-Layout
        Invoke-Git $f.Repo -c user.email=t@t -c user.name=t commit -q --allow-empty --allow-empty-message -m '' | Out-Null
        (Invoke-Git $f.Repo log -1 '--format=%s') | Should BeNullOrEmpty
        Invoke-Git $f.Repo -c user.email=t@t -c user.name=t commit -q --allow-empty -m 'two  spaces' | Out-Null
        (Invoke-Git $f.Repo log -1 '--format=%s') | Should Be 'two  spaces'
    }
    It 'does not throw on git progress written to stderr' {
        $f = New-Layout
        { Invoke-Git $f.Repo fetch origin } | Should Not Throw
    }
}

Describe 'Get-WorktreeDirName' {
    It 'turns slashes into dashes' { Get-WorktreeDirName 'feat/music' | Should Be 'feat-music' }
    It 'handles nested names' { Get-WorktreeDirName 'feat/ui/top-bar' | Should Be 'feat-ui-top-bar' }
    It 'maps backslashes and other path-illegal characters too' { Get-WorktreeDirName 'feat\a:b c' | Should Be 'feat-a-b-c' }
}
Describe 'Test-BranchName' {
    It 'accepts the standard prefixes' {
        foreach ($b in 'feat/a', 'fix/b-2', 'spike/x.y', 'chore/c', 'docs/d', 'refactor/e', 'test/f', 'feat/ui/top') { Test-BranchName $b | Should Be $true }
    }
    It 'rejects anything else' {
        foreach ($b in 'demo', 'develop', 'main', 'feature/a', 'feat/', 'feat/a..b', 'feat/a.lock', 'feat/a b', 'Feat/a', 'feat//a', 'feat/a.') { Test-BranchName $b | Should Be $false }
    }
}
Describe 'Get-ProjectContainer' {
    It 'finds the container from dev, from deep inside dev, and from a worktree' {
        $f = New-Layout
        $sub = Join-Path $f.Repo 'src\deep'; New-Item -ItemType Directory -Force $sub | Out-Null
        G $f.Repo worktree add -q (Join-Path $f.Container 'feat-a') -b feat/a
        Get-ProjectContainer $f.Repo | Should Be $f.Container
        Get-ProjectContainer $sub | Should Be $f.Container
        Get-ProjectContainer (Join-Path $f.Container 'feat-a') | Should Be $f.Container
    }
    It 'returns null for a flat repo' {
        $f = New-Layout -Flat
        Get-ProjectContainer $f.Repo | Should BeNullOrEmpty
    }
}
Describe 'Get-Worktrees' {
    It 'lists main first, then linked worktrees with branch or detached' {
        $f = New-Layout
        G $f.Repo worktree add -q (Join-Path $f.Container 'feat-a') -b feat/a
        G $f.Repo worktree add -q --detach (Join-Path $f.Container 'gate') develop
        $w = @(Get-Worktrees $f.Repo)
        $w.Count | Should Be 3
        $w[0].path | Should Be $f.Repo
        $w[0].branch | Should Be 'develop'
        ($w | Where-Object { $_.branch -eq 'feat/a' }).path | Should Be (Join-Path $f.Container 'feat-a')
        ($w | Where-Object { $_.detached }).path | Should Be (Join-Path $f.Container 'gate')
    }
}

Describe 'Get-WorktreeChanges' {
    It 'does not count another worktree nested inside this one as a change' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q (Join-Path $f.Repo '.claude\worktrees\agent-1') -b worktree-agent-1
        @(Get-WorktreeChanges $f.Repo).Count | Should Be 0
        [IO.File]::WriteAllText((Join-Path $f.Repo 'new.txt'), 'x')
        @(Get-WorktreeChanges $f.Repo) | Should Match 'new\.txt'
    }
    It 'a prunable nested worktree folder does not hide real files (Dexter r2 L2)' {
        $f = New-Layout -Flat
        $tmp = Join-Path $f.Repo '.claude\worktrees\tmp'
        G $f.Repo worktree add -q $tmp -b worktree-tmp
        Remove-Item -Force (Join-Path $tmp '.git')
        [IO.File]::WriteAllText((Join-Path $tmp 'draft.md'), 'leftover')
        (@(Get-WorktreeChanges $f.Repo) -join ' ') | Should Match 'draft\.md'
    }
    It 'a nested worktree still reports its own untracked files (Dexter r2 note A)' {
        $f = New-Layout -Flat
        $nested = Join-Path $f.Repo '.claude\worktrees\agent-1'
        G $f.Repo worktree add -q $nested -b worktree-agent-1
        [IO.File]::WriteAllText((Join-Path $nested 'x.txt'), 'work in the nested worktree')
        (@(Get-WorktreeChanges $nested) -join ' ') | Should Match 'x\.txt'
    }
    It 'still sees a real file that shares a folder with a nested worktree (Dexter F2)' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q (Join-Path $f.Repo '.claude\worktrees\agent-1') -b worktree-agent-1
        [IO.File]::WriteAllText((Join-Path $f.Repo '.claude\notes.md'), 'real work')
        (@(Get-WorktreeChanges $f.Repo) -join ' ') | Should Match 'notes\.md'
    }
}

Describe 'New-ProjectWorktree' {
    It 'creates <container>\feat-x on feat/x from the latest origin/develop' {
        $f = New-Layout
        # someone else merged into develop on GitHub: advance origin/develop behind dev's back
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        Add-Commit $other 'g.txt' 'upstream'
        G $other push -q origin develop
        $r = New-ProjectWorktree -Project $f.Container -Branch 'feat/x'
        $r.path | Should Be (Join-Path $f.Container 'feat-x')
        $r.branch | Should Be 'feat/x'
        (Invoke-Git $r.path branch --show-current) | Should Be 'feat/x'
        Test-Path (Join-Path $r.path 'g.txt') | Should Be $true
        (Invoke-Git $f.Repo rev-parse develop) | Should Be (Invoke-Git $f.Repo rev-parse origin/develop)
    }
    It 'refuses a bad prefix, an existing folder, an existing branch, and a flat repo' {
        $f = New-Layout
        { New-ProjectWorktree -Project $f.Container -Branch 'demo' } | Should Throw 'must start with'
        New-Item -ItemType Directory (Join-Path $f.Container 'feat-y') | Out-Null
        { New-ProjectWorktree -Project $f.Container -Branch 'feat/y' } | Should Throw 'already exists'
        G $f.Repo branch feat/z
        { New-ProjectWorktree -Project $f.Container -Branch 'feat/z' } | Should Throw 'already exists'
        $flat = New-Layout -Flat
        { New-ProjectWorktree -Project $flat.Repo -Branch 'feat/q' } | Should Throw 'not a worktree-layout project'
    }
    It 'refuses when dev is not on develop, and never moves dev' {
        $f = New-Layout
        G $f.Repo switch -q -c feat/stray
        { New-ProjectWorktree -Project $f.Container -Branch 'feat/x' } | Should Throw 'not develop'
        (Invoke-Git $f.Repo branch --show-current) | Should Be 'feat/stray'
    }
    It 'refuses when develop has diverged from origin instead of merging' {
        $f = New-Layout
        Add-Commit $f.Repo 'local.txt' 'local-only'
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        Add-Commit $other 'g.txt' 'upstream'
        G $other push -q origin develop
        { New-ProjectWorktree -Project $f.Container -Branch 'feat/x' } | Should Throw
        Test-Path (Join-Path $f.Container 'feat-x') | Should Be $false
    }
    It 'works offline for a repo with no origin' {
        $f = New-Layout
        G $f.Repo remote remove origin
        (New-ProjectWorktree -Project $f.Container -Branch 'feat/o').branch | Should Be 'feat/o'
    }
}
Describe 'new-worktree.ps1 (contract A)' {
    $script = Join-Path $here '..\skills\worktree\scripts\new-worktree.ps1'
    It 'prints one JSON line and exits 0' {
        $f = New-Layout
        $out = & powershell -NoProfile -File $script -Project $f.Container -Branch 'feat/json' 2>$null
        $LASTEXITCODE | Should Be 0
        @($out).Count | Should Be 1
        $o = $out | ConvertFrom-Json
        $o.path | Should Be (Join-Path $f.Container 'feat-json')
        $o.branch | Should Be 'feat/json'
    }
    It 'exits non-zero with one stderr line on refusal' {
        $f = New-Layout
        # Raw process streams, as claude-custom (a Node process) sees them. PS 5.1's
        # own 2> redirection would wrap stderr into multi-line error records.
        $err = Join-Path $f.Box 'err.txt'; $out = Join-Path $f.Box 'out.txt'
        # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
        $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -File `"$script`" -Project `"$($f.Container)`" -Branch demo" `
            -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
        $p.ExitCode | Should Not Be 0
        (Get-Content $out) | Should BeNullOrEmpty
        @(Get-Content $err | Where-Object { $_.Trim() }).Count | Should Be 1
    }
    It 'reports a lane failure as a JSON warning instead of swallowing it (Miguel F1)' {
        $f = New-Layout
        New-Item -ItemType Directory (Join-Path $f.Repo 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\A_BUILD_LOG.md'), "# A`n")
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\B_BUILD_LOG.md'), "# B`n")   # two logs: Get-DocsName throws
        $out = & powershell -NoProfile -File $script -Project $f.Container -Branch 'feat/warn' 2>$null
        $LASTEXITCODE | Should Be 0
        ($out | ConvertFrom-Json).warning | Should Match 'Active Lanes'
    }
    It 'adds the Active Lanes row when the project has docs' {
        $f = New-Layout
        New-Item -ItemType Directory (Join-Path $f.Repo 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md'), "# P`n`n## Now`n- x`n`n## Build State`n")
        & powershell -NoProfile -File $script -Project $f.Container -Branch 'feat/lane' 2>$null | Out-Null
        [IO.File]::ReadAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md')) | Should Match '\| feat/lane \| feat-lane \| active \|'
    }
}

Describe 'Write-MergedMarker / Remove-FinishedWorktree (contracts B, C)' {
    It 'writes the marker into the worktree git-dir, not the working tree' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/m').path
        Write-MergedMarker -Worktree $wt -Branch 'feat/m' -Pr 7 -MergedAt '2026-09-28T00:00:00Z'
        $m = Get-Content -Raw (Join-Path $f.Repo '.git\worktrees\feat-m\claude-merged.json') | ConvertFrom-Json
        $m.branch | Should Be 'feat/m'
        $m.pr | Should Be 7
        $m.mergedAt | Should Be '2026-09-28T00:00:00Z'
        (Invoke-Git $wt status --porcelain) | Should BeNullOrEmpty
    }
    It 'refuses to mark the main checkout' {
        $f = New-Layout
        { Write-MergedMarker -Worktree $f.Repo -Branch 'develop' -Pr 1 } | Should Throw 'main checkout'
    }
    It 'removes a marked, clean, merged worktree and deletes its branch' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/m').path
        Add-Commit $wt 'm.txt' 'work'
        G $wt push -q -u origin feat/m
        G $f.Repo merge -q --no-ff feat/m -m 'Merge PR #7'
        G $f.Repo push -q origin develop
        Write-MergedMarker -Worktree $wt -Branch 'feat/m' -Pr 7
        Remove-FinishedWorktree -Path $wt
        Test-Path $wt | Should Be $false
        Test-Git $f.Repo show-ref --verify --quiet refs/heads/feat/m | Should Be $false
    }
    It 'refuses an unmarked worktree and a dirty one, never forcing' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/d').path
        { Remove-FinishedWorktree -Path $wt } | Should Throw 'not marked'
        Write-MergedMarker -Worktree $wt -Branch 'feat/d' -Pr 8
        [IO.File]::WriteAllText((Join-Path $wt 'readme.txt'), 'dirty')
        { Remove-FinishedWorktree -Path $wt } | Should Throw
        [IO.File]::ReadAllText((Join-Path $wt 'readme.txt')) | Should Be 'dirty'
    }
    It 'leaves the folder in place when a commit was added after /merged (Dexter F12)' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/late').path
        Add-Commit $wt 'm.txt' 'work'
        G $f.Repo merge -q --no-ff feat/late -m 'Merge PR #7'
        G $f.Repo push -q origin develop
        Write-MergedMarker -Worktree $wt -Branch 'feat/late' -Pr 7
        Add-Commit $wt 'extra.txt' 'after merge'
        { Remove-FinishedWorktree -Path $wt } | Should Throw 'not in develop'
        Test-Path (Join-Path $wt 'extra.txt') | Should Be $true
    }
}
Describe 'Get-SweepPlan' {
    It 'removes only branches with a merged PR whose tip is in origin/develop' {
        $f = New-Layout
        foreach ($b in 'feat/done', 'feat/fresh', 'feat/open') {
            $wt = (New-ProjectWorktree -Project $f.Container -Branch $b).path
            if ($b -ne 'feat/fresh') { Add-Commit $wt "$($b -replace '/','-').txt" $b }
        }
        G $f.Repo merge -q --no-ff feat/done -m 'Merge PR'
        G $f.Repo push -q origin develop
        $plan = @(Get-SweepPlan -Project $f.Container -MergedPrs @(PrOf $f.Repo 'feat/done'))
        ($plan | Where-Object { $_.branch -eq 'feat/done' }).action | Should Be 'remove'
        # feat/fresh has no commits, so it IS an ancestor of develop, but it has no merged PR: never swept
        $plan | Where-Object { $_.branch -eq 'feat/fresh' } | Should BeNullOrEmpty
        $plan | Where-Object { $_.branch -eq 'feat/open' } | Should BeNullOrEmpty
    }
    It 'skips a merged branch that got new commits after the merge' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/late').path
        Add-Commit $wt 'a.txt' 'a'
        $pr = PrOf $f.Repo 'feat/late'
        G $f.Repo merge -q --no-ff feat/late -m 'Merge PR'
        G $f.Repo push -q origin develop
        Add-Commit $wt 'b.txt' 'after-merge'
        @(Get-SweepPlan -Project $f.Container -MergedPrs @($pr)) | Where-Object { $_.action -eq 'remove' } | Should BeNullOrEmpty
    }
    It 'never sweeps a fresh branch that reuses the name of an old merged PR (Dexter F4)' {
        $f = New-Layout
        $old = (New-ProjectWorktree -Project $f.Container -Branch 'fix/typo').path
        Add-Commit $old 't.txt' 'typo'
        $pr = PrOf $f.Repo 'fix/typo'
        G $f.Repo merge -q --no-ff fix/typo -m 'Merge PR #1'
        G $f.Repo worktree remove $old
        G $f.Repo branch -D fix/typo
        Add-Commit $f.Repo 'later.txt' 'develop moves on'
        G $f.Repo push -q origin develop
        (New-ProjectWorktree -Project $f.Container -Branch 'fix/typo').path | Out-Null   # fresh, same name, no commits
        @(Get-SweepPlan -Project $f.Container -MergedPrs @($pr)) | Should BeNullOrEmpty
    }
    It 'never treats develop, main or master as merged, even as the head of a release PR' {
        $f = New-Layout
        $plan = @(Get-SweepPlan -Project $f.Container -MergedPrs @((PrOf $f.Repo 'develop'), (PrOf $f.Repo 'main')))
        $plan | Should BeNullOrEmpty
    }
    It 'skips a merged branch whose worktree folder is gone, instead of throwing (Dexter F5)' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/gone').path
        Add-Commit $wt 'g.txt' 'g'
        $pr = PrOf $f.Repo 'feat/gone'
        G $f.Repo merge -q --no-ff feat/gone -m 'Merge PR'
        G $f.Repo push -q origin develop
        Remove-Item -Recurse -Force $wt
        (@(Get-SweepPlan -Project $f.Container -MergedPrs @($pr)) | Where-Object { $_.branch -eq 'feat/gone' }).action | Should Be 'skip-missing-folder'
    }
    It 'skips dirty worktrees and the worktree the caller is standing in' {
        $f = New-Layout
        $prs = foreach ($b in 'feat/dirty', 'feat/here') {
            $wt = (New-ProjectWorktree -Project $f.Container -Branch $b).path
            Add-Commit $wt 'x.txt' $b
            PrOf $f.Repo $b
            G $f.Repo merge -q --no-ff $b -m 'Merge PR'
        }
        G $f.Repo push -q origin develop
        [IO.File]::WriteAllText((Join-Path $f.Container 'feat-dirty\x.txt'), 'edit')
        $plan = @(Get-SweepPlan -Project $f.Container -MergedPrs @($prs) -CurrentPath (Join-Path $f.Container 'feat-here'))
        ($plan | Where-Object { $_.branch -eq 'feat/dirty' }).action | Should Be 'skip-dirty'
        ($plan | Where-Object { $_.branch -eq 'feat/here' }).action | Should Be 'skip-current-session'
    }
    It 'Invoke-SweepPlan removes exactly the remove rows' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/done').path
        Add-Commit $wt 'd.txt' 'd'
        G $f.Repo merge -q --no-ff feat/done -m 'Merge PR'
        G $f.Repo push -q origin develop
        G $f.Repo branch feat/nowt feat/done
        $keep = (New-ProjectWorktree -Project $f.Container -Branch 'feat/keep').path
        $res = @(Invoke-SweepPlan -Project $f.Container -Plan @(Get-SweepPlan -Project $f.Container -MergedPrs @((PrOf $f.Repo 'feat/done'), (PrOf $f.Repo 'feat/nowt'))))
        @($res | Where-Object { $_.result -eq 'removed' }).Count | Should Be 2
        Test-Path $wt | Should Be $false
        Test-Path $keep | Should Be $true
        Test-Git $f.Repo show-ref --verify --quiet refs/heads/feat/nowt | Should Be $false
    }
}

Describe 'remove-worktree.ps1 (contract C)' {
    $script = Join-Path $here '..\skills\worktree\scripts\remove-worktree.ps1'
    It 'exits 1 with one stderr line and leaves an unmarked worktree in place' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/c').path
        $err = Join-Path $f.Box 'err.txt'; $out = Join-Path $f.Box 'out.txt'
        # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
        $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -File `"$script`" -Path `"$wt`"" `
            -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
        $p.ExitCode | Should Be 1
        @(Get-Content $err | Where-Object { $_.Trim() }).Count | Should Be 1
        Test-Path $wt | Should Be $true
    }
}
Describe 'Get-ReviewStatus' {
    function New-Reviews {
        $root = Join-Path $TestDrive ('rev-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $dir = Join-Path $root 'music-pipeline'; New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-25-feat-music-dexter.md'), "# D`n`n## Verdict: **DEFECTIVE**`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-26-feat-music-dexter-r2.md'), "# D2`n`n## Verdict`n`n**SOUND**`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-25-feat-music-miguel.md'), "# M`n## Verdict: APPROVED`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-25-feat-music-extra-miguel.md'), "## Verdict: X`n")
        $root
    }
    It 'returns the latest round per reviewer with its verdict' {
        $s = @(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot (New-Reviews))
        ($s | Where-Object { $_.reviewer -eq 'dexter' }).round | Should Be 2
        ($s | Where-Object { $_.reviewer -eq 'dexter' }).verdict | Should Be 'SOUND'
        ($s | Where-Object { $_.reviewer -eq 'miguel' }).verdict | Should Be 'APPROVED'
    }
    It 'does not confuse feat/music with feat/music-extra' {
        $s = @(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot (New-Reviews))
        ($s | Where-Object { $_.reviewer -eq 'miguel' }).file | Should Match 'feat-music-miguel\.md$'
    }
    It 'finds El Gordo and Vladimir reports too (cast of 2026-10-10), rounds included' {
        $root = New-Reviews
        $dir = Join-Path $root 'music-pipeline'
        [IO.File]::WriteAllText((Join-Path $dir '2026-10-10-feat-music-gordo.md'), "## Verdict: Ship.`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-10-10-feat-music-gordo-r2.md'), "## Verdict: fix 1 first.`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-10-10-feat-music-vladimir.md'), "## Verdict: NOT APPROVED`n")
        $s = @(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot $root)
        ($s | Where-Object { $_.reviewer -eq 'gordo' }).round | Should Be 2
        ($s | Where-Object { $_.reviewer -eq 'gordo' }).verdict | Should Be 'fix 1 first.'
        ($s | Where-Object { $_.reviewer -eq 'vladimir' }).verdict | Should Be 'NOT APPROVED'
        @($s | Where-Object { $_.reviewer -eq 'gordo' }).Count | Should Be 1
    }
    It 'picks round 10 over round 9 (numeric, not text, order)' {
        $root = New-Reviews
        $dir = Join-Path $root 'music-pipeline'
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-28-feat-music-miguel-r9.md'), "## Verdict: NINE`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-28-feat-music-miguel-r10.md'), "## Verdict: TEN`n")
        (@(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot $root) | Where-Object { $_.reviewer -eq 'miguel' }).verdict | Should Be 'TEN'
    }
    It 'orders by date first: a newer day beats an older day even at a lower round' {
        $root = New-Reviews
        $dir = Join-Path $root 'music-pipeline'
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-27-feat-music-miguel-r2.md'), "## Verdict: YESTERDAY-R2`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-28-feat-music-miguel.md'), "## Verdict: TODAY-R1`n")
        $m = @(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot $root) | Where-Object { $_.reviewer -eq 'miguel' }
        $m.verdict | Should Be 'TODAY-R1'
        $m.file | Should Match '2026-09-28-feat-music-miguel\.md$'
    }
    It 'breaks a same-day tie by round, and a newer day beats an older higher round for the same reviewer' {
        $root = New-Reviews
        $dir = Join-Path $root 'music-pipeline'
        # New-Reviews already holds dexter 09-25 (r1) and 09-26 (r2). Add a same-day pair on 09-28:
        # then a 09-29 r1 to prove a newer date still outranks an older, higher round.
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-28-feat-music-dexter.md'), "## Verdict: D28-R1`n")
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-28-feat-music-dexter-r2.md'), "## Verdict: D28-R2`n")
        (@(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot $root) | Where-Object { $_.reviewer -eq 'dexter' }).verdict | Should Be 'D28-R2'
        [IO.File]::WriteAllText((Join-Path $dir '2026-09-29-feat-music-dexter.md'), "## Verdict: D29-R1`n")
        (@(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/music' -ReviewsRoot $root) | Where-Object { $_.reviewer -eq 'dexter' }).verdict | Should Be 'D29-R1'
    }
    It 'reads a bold verdict line and a Spanish heading, and flags a report with no verdict' {
        $dir = Join-Path $TestDrive ('rv-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Force $dir | Out-Null
        $a = Join-Path $dir 'a.md'; [IO.File]::WriteAllText($a, "intro`n**Verdict: #1 CLOSED.** No new Critical/High.`n")
        $b = Join-Path $dir 'b.md'; [IO.File]::WriteAllText($b, "## Veredicto: **CAMBIOS REQUERIDOS**`n")
        $c = Join-Path $dir 'c.md'; [IO.File]::WriteAllText($c, "## Findings`n- none`n")
        Get-ReportVerdict $a | Should Be '#1 CLOSED. No new Critical/High.'
        Get-ReportVerdict $b | Should Be 'CAMBIOS REQUERIDOS'
        Get-ReportVerdict $c | Should Be '(no verdict line: read the report)'
    }
    It 'returns nothing for an unreviewed branch or a missing repo folder' {
        @(Get-ReviewStatus -Repo 'music-pipeline' -Branch 'feat/none' -ReviewsRoot (New-Reviews)).Count | Should Be 0
        @(Get-ReviewStatus -Repo 'nope' -Branch 'feat/music' -ReviewsRoot (New-Reviews)).Count | Should Be 0
    }
}

Describe 'Complete-Merge' {
    $sd = Join-Path $here '..\skills\sync-docs\scripts\SyncDocs.ps1'; if (Test-Path $sd) { . $sd }
    function New-MergedLane {
        $f = New-Layout
        $docs = Join-Path $f.Repo 'documentation\handoffs'; New-Item -ItemType Directory -Force $docs | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md'), "# P`n`n## Now`n- x`n`n## Build State`n")
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/m').path
        Set-ActiveLane -ProjectRoot $f.Repo -Branch 'feat/m' -Folder 'feat-m' -Status 'active'
        [IO.File]::WriteAllText((Join-Path $docs 'CURRENT-feat-m.md'), 'brief')
        Add-Commit $wt 'm.txt' 'work'
        G $wt push -q -u origin feat/m
        # simulate the GitHub merge: merge into develop on origin via a second clone
        $gh = Join-Path $f.Box 'gh'; & git clone -q -b develop $f.Origin $gh 2>$null | Out-Null
        G $gh fetch -q origin feat/m
        G $gh merge -q --no-ff origin/feat/m -m 'Merge pull request #9'
        G $gh push -q origin develop
        [pscustomobject]@{ F = $f; Wt = $wt }
    }
    It 'fast-forwards dev, marks the worktree, archives the brief, drops the lane, logs history' {
        $x = New-MergedLane
        $r = Complete-Merge -Path $x.Wt -Pr 9
        (Invoke-Git $x.F.Repo rev-parse develop) | Should Be (Invoke-Git $x.F.Repo rev-parse origin/develop)
        Test-Path (Join-Path $x.F.Repo '.git\worktrees\feat-m\claude-merged.json') | Should Be $true
        Test-Path (Join-Path $x.F.Repo 'documentation\handoffs\CURRENT-feat-m.md') | Should Be $false
        @(Get-ChildItem (Join-Path $x.F.Repo 'documentation\handoffs\archive') -Filter '*CURRENT-feat-m.md').Count | Should Be 1
        [IO.File]::ReadAllText((Join-Path $x.F.Repo 'documentation\PROJ_BUILD_LOG.md')) | Should Not Match 'feat/m'
        [IO.File]::ReadAllText((Join-Path $x.F.Repo 'documentation\PROJ_HISTORY.md')) | Should Match 'merged PR #9 \(feat/m\)'
        $r.removeCommand | Should Match 'remove-worktree\.ps1'
    }
    It 'refuses when develop does not contain the branch tip, and marks nothing' {
        $f = New-Layout
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/u').path
        Add-Commit $wt 'u.txt' 'unmerged'
        { Complete-Merge -Path $wt -Pr 10 } | Should Throw 'does not contain'
        Test-Path (Join-Path $f.Repo '.git\worktrees\feat-u\claude-merged.json') | Should Be $false
    }
    It 'works for a project without docs' {
        $x = New-MergedLane
        Remove-Item -Recurse -Force (Join-Path $x.F.Repo 'documentation')
        (Complete-Merge -Path $x.Wt -Pr 9).branch | Should Be 'feat/m'
    }
}
