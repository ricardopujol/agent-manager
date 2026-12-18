# Pester 3.4 tests for skills/worktree/scripts/Migration.ps1 (Phase 0 backup, Phase 1 migration)
# Run: Invoke-Pester -Script .\tests\migration.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here '..\skills\worktree\scripts\Migration.ps1'
if (Test-Path $lib) { . $lib } else { . (Join-Path $here '..\skills\worktree\scripts\Worktree.ps1') }
. (Join-Path $here '_fixtures.ps1')

Describe 'Find-Secrets' {
    It 'flags a token anywhere in history, even if deleted later' {
        $f = New-Layout -Flat
        $tok = 'ghp_' + ('a' * 36)           # built at runtime so this file itself carries no token
        [IO.File]::WriteAllText((Join-Path $f.Repo 'cfg.txt'), "token=$tok")
        G $f.Repo add -A; G $f.Repo commit -q -m leak
        Remove-Item (Join-Path $f.Repo 'cfg.txt'); G $f.Repo add -A; G $f.Repo commit -q -m cleanup
        @(Find-Secrets $f.Repo).Count | Should BeGreaterThan 0
    }
    It 'flags a secret that only appears in a merge commit''s conflict resolution (Miguel F3)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'c.txt'), "base`n"); G $f.Repo add -A; G $f.Repo commit -q -m base
        G $f.Repo switch -q -c side
        [IO.File]::WriteAllText((Join-Path $f.Repo 'c.txt'), "side`n"); G $f.Repo commit -q -am side
        G $f.Repo switch -q develop
        [IO.File]::WriteAllText((Join-Path $f.Repo 'c.txt'), "mine`n"); G $f.Repo commit -q -am mine
        G $f.Repo merge -q side
        [IO.File]::WriteAllText((Join-Path $f.Repo 'c.txt'), ('key=' + 'AKIA' + ('B' * 16) + "`n"))
        G $f.Repo add -A; G $f.Repo commit -q --no-edit
        @(Find-Secrets $f.Repo).Count | Should BeGreaterThan 0
    }
    It 'flags an OpenAI project key with dashes (Miguel F4)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'k.txt'), ('sk-proj-' + ('Ab1_-' * 8)))
        G $f.Repo add -A; G $f.Repo commit -q -m k
        @(Find-Secrets $f.Repo).Count | Should BeGreaterThan 0
    }
    It 'skips only an exact allowed token, and still flags a different key in the same commit' {
        $f = New-Layout -Flat
        $fake = 'sk-ant-' + 'should-not-reach-the-child'
        [IO.File]::WriteAllText((Join-Path $f.Repo 't.py'), "KEY = '$fake'`n")
        G $f.Repo add -A; G $f.Repo commit -q -m fake
        @(Find-Secrets $f.Repo -AllowedValues @($fake)).Count | Should Be 0
        [IO.File]::WriteAllText((Join-Path $f.Repo 'u.py'), "KEY = '$fake'`nREAL = 'AKIA$('C' * 16)'`n")
        G $f.Repo add -A; G $f.Repo commit -q -m both
        (@(Find-Secrets $f.Repo -AllowedValues @($fake)) -join ' ') | Should Match 'AKIA'
    }
    It 'refuses to clear a generic private-key header, a short value, or a different-case value (Dexter r2 H2/L4)' {
        $f = New-Layout -Flat
        $pem = '-----' + 'BEGIN RSA PRIVATE KEY' + '-----'
        [IO.File]::WriteAllText((Join-Path $f.Repo 'k.pem.txt'), "$pem`nMIIEfake`n")
        G $f.Repo add -A; G $f.Repo commit -q -m pem
        { Find-Secrets $f.Repo -AllowedValues @('BEGIN RSA PRIVATE KEY marker text') } | Should Throw 'private-key marker'
        (@(Find-Secrets $f.Repo) -join ' ') | Should Match 'PRIVATE KEY'
        $fake = 'sk-ant-' + 'should-not-reach-the-child'
        [IO.File]::WriteAllText((Join-Path $f.Repo 't.py'), "K = '$fake'`n"); G $f.Repo add -A; G $f.Repo commit -q -m fake
        (@(Find-Secrets $f.Repo -AllowedValues @($fake.ToUpper())) -join ' ') | Should Match 'sk-ant-'
        { Find-Secrets $f.Repo -AllowedValues @('sk-ant-short') } | Should Throw 'too short'
    }
    It 'never prints a flagged value in full' {
        $f = New-Layout -Flat
        $tok = 'ghp_' + ('Q' * 36)
        [IO.File]::WriteAllText((Join-Path $f.Repo 'c.txt'), $tok); G $f.Repo add -A; G $f.Repo commit -q -m c
        (@(Find-Secrets $f.Repo) -join ' ') | Should Not Match ([regex]::Escape($tok))
    }
    It 'flags a committed .env but not .env.example' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo '.env.example'), 'KEY=')
        G $f.Repo add -A; G $f.Repo commit -q -m ex
        @(Find-Secrets $f.Repo).Count | Should Be 0
        [IO.File]::WriteAllText((Join-Path $f.Repo '.env'), 'KEY=1')
        G $f.Repo add -f .env; G $f.Repo commit -q -m env
        (@(Find-Secrets $f.Repo) -join ' ') | Should Match '\.env'
    }
}

Describe 'Invoke-Backup' {
    It 'dry run changes nothing and lists the unpushed branches' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/local
        Add-Commit $f.Repo 'l.txt' 'local'
        $r = Invoke-Backup -Repo $f.Repo -BackupRoot (Join-Path $f.Box 'bk')
        $r.status | Should Be 'planned'
        @($r.unpushed) | Should Be @('feat/local')
        Test-Git $f.Repo show-ref --verify --quiet refs/remotes/origin/feat/local | Should Be $false
    }
    It 'apply pushes every branch and verifies against ls-remote' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/local; Add-Commit $f.Repo 'l.txt' 'local'
        $r = Invoke-Backup -Repo $f.Repo -Apply -BackupRoot (Join-Path $f.Box 'bk')
        $r.status | Should Be 'verified'
        @((Get-BackupReport $f.Repo).unpushed).Count | Should Be 0
    }
    It 'snapshots a dirty worktree to a zip and still pushes its committed branches' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q (Join-Path $f.Box 'wt') -b feat/w
        [IO.File]::WriteAllText((Join-Path $f.Box 'wt\readme.txt'), 'edited')
        $bk = Join-Path $f.Box 'bk'
        $dry = Invoke-Backup -Repo $f.Repo -BackupRoot $bk
        $dry.status | Should Be 'planned'
        ($dry.detail -join ' ') | Should Match 'snapshot 1 uncommitted file'
        $r = Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk
        $r.status | Should Be 'verified'
        Test-Git $f.Repo show-ref --verify --quiet refs/remotes/origin/feat/w | Should Be $true
        @(Get-ChildItem $bk -Filter '*-worktrees-*.zip').Count | Should Be 1
        [IO.File]::ReadAllText((Join-Path $f.Box 'wt\readme.txt')) | Should Be 'edited'   # the worktree itself untouched
    }
    It 'creates the remote through the injected creator only when asked, and blocks on secrets' {
        $f = New-Layout -Flat
        G $f.Repo remote remove origin
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot (Join-Path $f.Box 'bk')).status | Should Be 'skipped-no-remote'
        $bare = Join-Path $f.Box 'new.git'
        $creator = { param($Owner, $Name, $Repo) & git init -q --bare $bare 2>$null | Out-Null; & git -C $Repo remote add origin $bare }
        (Invoke-Backup -Repo $f.Repo -Apply -CreateRemote -RemoteCreator $creator -BackupRoot (Join-Path $f.Box 'bk')).status | Should Be 'verified'

        $g = New-Layout -Flat
        G $g.Repo remote remove origin
        [IO.File]::WriteAllText((Join-Path $g.Repo 'k.txt'), ('AKIA' + ('A' * 16)))
        G $g.Repo add -A; G $g.Repo commit -q -m key
        $script:called = $false
        $spy = { param($Owner, $Name, $Repo) $script:called = $true }
        (Invoke-Backup -Repo $g.Repo -Apply -CreateRemote -RemoteCreator $spy -BackupRoot (Join-Path $g.Box 'bk')).status | Should Be 'blocked-secrets'
        $script:called | Should Be $false
    }
    It 'leaves a branch that is only behind origin alone (already safe) and still verifies' {
        $f = New-Layout -Flat
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        Add-Commit $other 'g.txt' 'upstream'
        G $other push -q origin develop
        $r = Invoke-Backup -Repo $f.Repo -BackupRoot (Join-Path $f.Box 'bk')
        @($r.unpushed) -contains 'develop' | Should Be $false
        @($r.behind) -contains 'develop' | Should Be $true
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot (Join-Path $f.Box 'bk')).status | Should Be 'verified'
    }
    It 'stops on a diverged branch and pushes nothing' {
        $f = New-Layout -Flat
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        Add-Commit $other 'g.txt' 'upstream'
        G $other push -q origin develop
        Add-Commit $f.Repo 'l.txt' 'local'
        G $f.Repo switch -q -c feat/new
        $r = Invoke-Backup -Repo $f.Repo -Apply -BackupRoot (Join-Path $f.Box 'bk')
        $r.status | Should Be 'needs-decision'
        @($r.diverged) | Should Be @('develop')
        Test-Git $f.Repo show-ref --verify --quiet refs/remotes/origin/feat/new | Should Be $false
    }
    It 'does not call it verified while a stash or a detached-only commit is local (Dexter F10)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'readme.txt'), 'stashed'); G $f.Repo stash -q
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot (Join-Path $f.Box 'bk')).status | Should Not Be 'verified'

        $g = New-Layout -Flat
        G $g.Repo worktree add -q --detach (Join-Path $g.Box 'det') develop
        Add-Commit (Join-Path $g.Box 'det') 'd.txt' 'detached-only'
        $r = Invoke-Backup -Repo $g.Repo -Apply -BackupRoot (Join-Path $g.Box 'bk')
        $r.status | Should Be 'needs-decision'
        ($r.detail -join ' ') | Should Match 'detached'
    }
    It 'accepts only the named diverged branch: not pushed, kept in the bundle, others still block' {
        $f = New-Layout -Flat
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        Add-Commit $other 'g.txt' 'upstream'
        G $other push -q origin develop
        Add-Commit $f.Repo 'l.txt' 'local-only'
        $bk = Join-Path $f.Box 'bk'
        $tip = ((& git -C $f.Repo rev-parse --short develop) -join '')
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk -AcceptDiverged @("proj:feat/other@$tip")).status | Should Be 'needs-decision'
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk -AcceptDiverged @('develop')).status | Should Be 'needs-decision'            # bare name: never
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk -AcceptDiverged @("otherrepo:develop@$tip")).status | Should Be 'needs-decision'  # other repo
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk -AcceptDiverged @('proj:develop@0000000')).status | Should Be 'needs-decision'   # stale tip
        $r = Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk -AcceptDiverged @("proj:develop@$tip")
        $r.status | Should Be 'verified'
        ($r.detail -join ' ') | Should Match 'diverged develop kept in the bundle only'
        (& git -C $f.Origin log -1 --format=%s develop) | Should Be 'upstream'          # GitHub's side untouched
        $bundle = @(Get-ChildItem $bk -Filter '*.bundle')[-1].FullName
        (& git -C $f.Repo bundle list-heads $bundle 2>$null) -join ' ' | Should Match ((& git -C $f.Repo rev-parse develop) -join '')
    }
    It 'writes a git bundle of every ref on apply' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/b; Add-Commit $f.Repo 'b.txt' 'b'
        $bk = Join-Path $f.Box 'bk'
        Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk | Out-Null
        $bundle = @(Get-ChildItem $bk -Filter '*.bundle')
        $bundle.Count | Should Be 1
        (& git -C $f.Repo bundle list-heads $bundle[0].FullName 2>$null) -join ' ' | Should Match 'refs/heads/feat/b'
    }
    It 'zips documentation to the backup root' {
        $f = New-Layout -Flat
        New-Item -ItemType Directory (Join-Path $f.Repo 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'documentation\PROJ_BUILD_LOG.md'), 'log')
        $bk = Join-Path $f.Box 'bk'
        Invoke-Backup -Repo $f.Repo -Apply -BackupRoot $bk | Out-Null
        @(Get-ChildItem $bk -Filter '*-documentation-*.zip').Count | Should Be 1
    }
}

function New-FlatScenario {
    # VibeCode-like box: flat repo 'proj' on develop, plus
    #   sibling worktree proj-wt  on feat/b (unmerged)
    #   sibling worktree proj-old on feat/c (merged PR)
    #   nested  worktree proj\.claude\worktrees\agent-1 on worktree-agent-1
    $f = New-Layout -Flat
    G $f.Repo worktree add -q (Join-Path $f.Box 'proj-wt') -b feat/b
    Add-Commit (Join-Path $f.Box 'proj-wt') 'b.txt' 'b'
    G $f.Repo worktree add -q (Join-Path $f.Box 'proj-old') -b feat/c
    Add-Commit (Join-Path $f.Box 'proj-old') 'c.txt' 'c'
    G (Join-Path $f.Box 'proj-old') push -q -u origin feat/c
    G $f.Repo merge -q --no-ff feat/c -m 'Merge PR #3'
    G $f.Repo push -q origin develop
    G $f.Repo worktree add -q (Join-Path $f.Repo '.claude\worktrees\agent-1') -b worktree-agent-1
    $f
}
function Get-TreeSignature($Dir) {
    # Every file outside git's own bookkeeping: git status refreshes the index
    # stat cache under .git, and its transient files bump folder timestamps.
    # Neither is a change to anyone's files.
    (Get-ChildItem -Recurse -Force -File $Dir | Where-Object { $_.FullName -notmatch '\\(origin)?\.git(\\|$)' } |
        ForEach-Object { $_.FullName + '|' + $_.LastWriteTimeUtc.Ticks + '|' + $_.Length }) -join "`n"
}

Describe 'Get-MigrationPlan' {
    It 'plans the move, the fold-in and the renames without touching anything' {
        $f = New-FlatScenario
        $before = Get-TreeSignature $f.Box
        $p = Get-MigrationPlan -Path $f.Repo -MergedPrs @(PrOf $f.Repo 'feat/c') -ClaudeHome (Join-Path $f.Box 'claudehome') -PathFiles @()
        ((Get-TreeSignature $f.Box) -eq $before) | Should Be $true
        @($p.blocked).Count | Should Be 0
        ($p.actions | Where-Object { $_.kind -eq 'move-worktree' -and $_.branch -eq 'feat/b' }).to | Should Be (Join-Path $f.Repo 'feat-b')
        ($p.actions | Where-Object { $_.kind -eq 'remove-worktree' }).branch | Should Be 'feat/c'
        ($p.actions | Where-Object { $_.branch -eq 'worktree-agent-1' }).kind | Should Be 'keep-nested'
    }
    It 'does not treat a branch without a merged PR as merged, even when it is an ancestor of develop' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q (Join-Path $f.Box 'proj-fresh') -b feat/fresh
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @()
        ($p.actions | Where-Object { $_.branch -eq 'feat/fresh' }).kind | Should Be 'move-worktree'
    }
    It 'removes a clean detached worktree whose commit any branch (even a remote one) contains' {
        $f = New-Layout -Flat
        $other = Join-Path $f.Box 'other'
        & git clone -q -b develop $f.Origin $other 2>$null | Out-Null
        Add-Commit $other 'g.txt' 'upstream'
        G $other push -q origin develop
        G $f.Repo fetch -q origin
        G $f.Repo worktree add -q --detach (Join-Path $f.Box 'proj-gate') origin/develop
        G $f.Repo switch -q -c feat/cur
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @()
        ($p.actions | Where-Object { $_.from -eq (Join-Path $f.Box 'proj-gate') }).kind | Should Be 'remove-worktree'
    }
    It 'keeps (moves) a detached worktree holding commits no ref contains' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q --detach (Join-Path $f.Box 'proj-orphan') develop
        Add-Commit (Join-Path $f.Box 'proj-orphan') 'o.txt' 'orphan-commit'
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @()
        ($p.actions | Where-Object { $_.from -eq (Join-Path $f.Box 'proj-orphan') }).kind | Should Be 'move-worktree'
    }
    It 'blocks when develop is checked out in another worktree, even with develop/main as merged PR heads (Dexter F1)' {
        $f = New-Layout -Flat
        G $f.Repo switch -q main
        G $f.Repo worktree add -q (Join-Path $f.Box 'proj-dev') develop
        $p = Get-MigrationPlan -Path $f.Repo -MergedPrs @((PrOf $f.Repo 'develop'), (PrOf $f.Repo 'main')) -PathFiles @()
        (@($p.blocked) -join ' ') | Should Match 'develop is checked out'
        $p.actions | Where-Object { $_.kind -eq 'remove-worktree' } | Should BeNullOrEmpty
    }
    It 'moves, never removes, a worktree on main even when main heads a merged PR (Dexter F1)' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q (Join-Path $f.Box 'proj-main') main
        $p = Get-MigrationPlan -Path $f.Repo -MergedPrs @(PrOf $f.Repo 'main') -PathFiles @()
        ($p.actions | Where-Object { $_.branch -eq 'main' }).kind | Should Be 'move-worktree'
    }
    It 'does not trust a stale remote-tracking ref when deciding a detached worktree is spent (Dexter F9)' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/old
        Add-Commit $f.Repo 'o.txt' 'only-on-old'
        G $f.Repo push -q -u origin feat/old
        $sha = (& git -C $f.Repo rev-parse HEAD) -join ''
        G $f.Repo switch -q develop
        G $f.Repo worktree add -q --detach (Join-Path $f.Box 'proj-det') $sha
        G $f.Repo branch -D feat/old
        & git -C $f.Origin branch -D feat/old 2>$null | Out-Null     # deleted on "GitHub"; local origin/feat/old is now stale
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @()
        ($p.actions | Where-Object { $_.from -eq (Join-Path $f.Box 'proj-det') }).kind | Should Be 'move-worktree'
    }
    It 'blocks an in-progress merge' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo '.git\MERGE_HEAD'), ((Invoke-Git $f.Repo rev-parse HEAD) -join ''))
        (@((Get-MigrationPlan -Path $f.Repo -PathFiles @()).blocked) -join ' ') | Should Match 'merge'
    }
    It 'blocks untracked files when the main checkout must change branch' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/cur
        [IO.File]::WriteAllText((Join-Path $f.Repo 'new.txt'), 'untracked')
        (@((Get-MigrationPlan -Path $f.Repo -PathFiles @()).blocked) -join ' ') | Should Match 'uncommitted'
    }
    It 'plans develop from main when the repo has none, and does not move main into a worktree' {
        $f = New-Layout -Flat -NoDevelop
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @()
        ($p.actions | Where-Object { $_.kind -eq 'create-develop' }).from | Should Be 'main'
        $p.actions | Where-Object { $_.kind -eq 'switch-dev' } | Should BeNullOrEmpty
    }
    It 'refuses a folder that is already in the layout' {
        $f = New-Layout
        (@((Get-MigrationPlan -Path $f.Container -PathFiles @()).blocked) -join ' ') | Should Match 'already'
    }
    It 'plans the history-folder rename for the repo and each moved worktree' {
        $f = New-FlatScenario
        $ch = Join-Path $f.Box 'claudehome'
        foreach ($p in @($f.Repo, (Join-Path $f.Box 'proj-wt'))) { New-Item -ItemType Directory -Force (Join-Path $ch ('projects\' + (ConvertTo-ClaudeProjectDirName $p))) | Out-Null }
        $plan = Get-MigrationPlan -Path $f.Repo -MergedPrs @(PrOf $f.Repo 'feat/c') -ClaudeHome $ch -PathFiles @()
        $ren = @($plan.actions | Where-Object { $_.kind -eq 'rename-history' })
        $ren.Count | Should Be 2
        @($ren | ForEach-Object { Split-Path $_.to -Leaf }) -contains (ConvertTo-ClaudeProjectDirName (Join-Path $f.Repo 'dev')) | Should Be $true
    }
}

Describe 'Update-PathReferences' {
    $moves = @(, @('C:\V\proj', 'C:\V\proj\dev'))
    It 'rewrites the repo root and subpaths in all three spellings, leaves longer sibling names alone' {
        $f = Join-Path $TestDrive 'settings.json'
        [IO.File]::WriteAllText($f, '{"a":"C:\\V\\proj\\src","b":"C:/V/proj","c":"C:\\V\\proj-other\\x","d":"C:\V\proj"}')
        Get-PathReferenceCount -File $f -Moves $moves | Should Be 3
        Update-PathReferences -File $f -Moves $moves
        [IO.File]::ReadAllText($f) | Should Be '{"a":"C:\\V\\proj\\dev\\src","b":"C:/V/proj/dev","c":"C:\\V\\proj-other\\x","d":"C:\V\proj\dev"}'
        Test-Path "$f.pre-migration" | Should Be $true
    }
    It 'is idempotent: a second run finds nothing and changes nothing' {
        $f = Join-Path $TestDrive 's2.json'
        [IO.File]::WriteAllText($f, '{"a":"C:\\V\\proj\\src","b":"c:\\v\\PROJ"}')
        Update-PathReferences -File $f -Moves $moves
        $once = [IO.File]::ReadAllText($f)
        Get-PathReferenceCount -File $f -Moves $moves | Should Be 0
        Update-PathReferences -File $f -Moves $moves
        [IO.File]::ReadAllText($f) | Should Be $once
    }
    It 'moves a sibling worktree path to its new home' {
        $f = Join-Path $TestDrive 's3.md'
        [IO.File]::WriteAllText($f, 'see C:\V\proj-wt\notes and C:\V\proj\x')
        Update-PathReferences -File $f -Moves @(@('C:\V\proj', 'C:\V\proj\dev'), @('C:\V\proj-wt', 'C:\V\proj\feat-b'))
        [IO.File]::ReadAllText($f) | Should Be 'see C:\V\proj\feat-b\notes and C:\V\proj\dev\x'
    }
    It 'rewrites paths wrapped in backticks, bold, or ending a sentence, but not a longer name (Dexter F8)' {
        $f = Join-Path $TestDrive 's5.md'
        [IO.File]::WriteAllText($f, 'a `C:\V\proj` b **C:\V\proj** c C:\V\proj. d C:\V\proj.git')
        Update-PathReferences -File $f -Moves $moves
        [IO.File]::ReadAllText($f) | Should Be 'a `C:\V\proj\dev` b **C:\V\proj\dev** c C:\V\proj\dev. d C:\V\proj.git'
    }
    It 'keeps a UTF-8 BOM if the file had one (Miguel F6)' {
        $f = Join-Path $TestDrive 's6.md'
        [IO.File]::WriteAllText($f, 'see C:\V\proj', (New-Object System.Text.UTF8Encoding($true)))
        Update-PathReferences -File $f -Moves $moves
        $b = [IO.File]::ReadAllBytes($f)
        ($b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) | Should Be $true
        [IO.File]::ReadAllText($f) | Should Be 'see C:\V\proj\dev'
    }
    It 'leaves a file with no references untouched (no backup either)' {
        $f = Join-Path $TestDrive 's4.json'
        [IO.File]::WriteAllText($f, '{"a":"C:\\other"}')
        Update-PathReferences -File $f -Moves $moves
        Test-Path "$f.pre-migration" | Should Be $false
    }
}

Describe 'Invoke-MigrationPlan' {
    It 'produces the layout, keeps every branch''s working state, and passes fsck' {
        $f = New-FlatScenario
        [IO.File]::WriteAllText((Join-Path $f.Box 'proj-wt\wip.txt'), 'uncommitted work')   # dirty, unmerged: must survive the move
        $ch = Join-Path $f.Box 'claudehome'
        New-Item -ItemType Directory -Force (Join-Path $ch ('projects\' + (ConvertTo-ClaudeProjectDirName $f.Repo))) | Out-Null
        $settings = Join-Path $f.Box 'settings.json'
        [IO.File]::WriteAllText($settings, ('{"trusted":"' + ($f.Repo -replace '\\', '\\') + '"}'))
        $p = Get-MigrationPlan -Path $f.Repo -MergedPrs @(PrOf $f.Repo 'feat/c') -ClaudeHome $ch -PathFiles @($settings)
        $r = Invoke-MigrationPlan -Plan $p
        $r.ok | Should Be $true
        $dev = Join-Path $f.Repo 'dev'
        Test-Path (Join-Path $dev '.git') -PathType Container | Should Be $true
        (Invoke-Git $dev branch --show-current) | Should Be 'develop'
        (Invoke-Git (Join-Path $f.Repo 'feat-b') branch --show-current) | Should Be 'feat/b'
        [IO.File]::ReadAllText((Join-Path $f.Repo 'feat-b\wip.txt')) | Should Be 'uncommitted work'
        Test-Path (Join-Path $f.Box 'proj-wt') | Should Be $false
        Test-Path (Join-Path $f.Box 'proj-old') | Should Be $false
        Test-Git $dev show-ref --verify --quiet refs/heads/feat/c | Should Be $false
        (Invoke-Git (Join-Path $dev '.claude\worktrees\agent-1') branch --show-current) | Should Be 'worktree-agent-1'
        Test-Git $dev fsck --no-dangling | Should Be $true
        Test-Path (Join-Path $ch ('projects\' + (ConvertTo-ClaudeProjectDirName $dev))) | Should Be $true
        [IO.File]::ReadAllText($settings) | Should Be ('{"trusted":"' + ($dev -replace '\\', '\\') + '"}')
    }
    It 'moves a checked-out feature branch into its own folder' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/cur
        Add-Commit $f.Repo 'cur.txt' 'cur'
        $r = Invoke-MigrationPlan -Plan (Get-MigrationPlan -Path $f.Repo -PathFiles @() -ClaudeHome (Join-Path $f.Box 'ch'))
        $r.ok | Should Be $true
        (Invoke-Git (Join-Path $f.Repo 'dev') branch --show-current) | Should Be 'develop'
        (Invoke-Git (Join-Path $f.Repo 'feat-cur') branch --show-current) | Should Be 'feat/cur'
    }
    It 'creates develop from main when missing, keeps main''s edits, and pushes develop' {
        $f = New-Layout -Flat -NoDevelop
        [IO.File]::WriteAllText((Join-Path $f.Repo 'readme.txt'), 'edited on main')
        $r = Invoke-MigrationPlan -Plan (Get-MigrationPlan -Path $f.Repo -PathFiles @() -ClaudeHome (Join-Path $f.Box 'ch'))
        $r.ok | Should Be $true
        $dev = Join-Path $f.Repo 'dev'
        (Invoke-Git $dev branch --show-current) | Should Be 'develop'
        [IO.File]::ReadAllText((Join-Path $dev 'readme.txt')) | Should Be 'edited on main'
        Test-Git $dev show-ref --verify --quiet refs/remotes/origin/develop | Should Be $true
    }
    It 'reports ok after removing a clean detached worktree (Dexter F6)' {
        $f = New-Layout -Flat
        G $f.Repo worktree add -q --detach (Join-Path $f.Box 'proj-gate') develop
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @() -ClaudeHome (Join-Path $f.Box 'ch')
        ($p.actions | Where-Object { $_.kind -eq 'remove-worktree' }).from | Should Be (Join-Path $f.Box 'proj-gate')
        (Invoke-MigrationPlan -Plan $p).ok | Should Be $true
    }
    It 'rewrites a path file that lives inside the repo being moved (Dexter F7)' {
        $f = New-Layout -Flat
        $reg = Join-Path $f.Repo 'registry'; New-Item -ItemType Directory $reg | Out-Null
        $file = Join-Path $reg 'projects.json'
        [IO.File]::WriteAllText($file, ('{"p":"' + ($f.Repo -replace '\\', '\\') + '"}'))
        G $f.Repo add -A; G $f.Repo commit -q -m reg
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @($file) -ClaudeHome (Join-Path $f.Box 'ch')
        $r = Invoke-MigrationPlan -Plan $p
        $moved = Join-Path $f.Repo 'dev\registry\projects.json'
        [IO.File]::ReadAllText($moved) | Should Be ('{"p":"' + ((Join-Path $f.Repo 'dev') -replace '\\', '\\') + '"}')
        # it's a tracked file, so the rewrite shows up as a change: that is the one expected difference
        $r.log -join ' ' | Should Match 'rewrote 1 path'
    }
    It 'says INCOMPLETE (not blocked) when a step fails after the move (Dexter F3)' {
        $f = New-FlatScenario
        $p = Get-MigrationPlan -Path $f.Repo -MergedPrs @(PrOf $f.Repo 'feat/c') -PathFiles @() -ClaudeHome (Join-Path $f.Box 'ch')
        $h = [IO.File]::Open((Join-Path $f.Box 'proj-wt\b.txt'), 'Open', 'Read', 'None')   # blocks 'git worktree move'
        $msg = $null
        try { Invoke-MigrationPlan -Plan $p } catch { $msg = $_.Exception.Message } finally { $h.Close() }
        $msg | Should Match 'INCOMPLETE'
        $msg | Should Match 'moved .* -> '
        Test-Path (Join-Path $f.Repo 'dev\.git') | Should Be $true
    }
    It 'refuses to run a blocked plan and changes nothing' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo '.git\MERGE_HEAD'), ((Invoke-Git $f.Repo rev-parse HEAD) -join ''))
        { Invoke-MigrationPlan -Plan (Get-MigrationPlan -Path $f.Repo -PathFiles @()) } | Should Throw 'blocked'
        Test-Path (Join-Path $f.Repo 'dev') | Should Be $false
    }
    It 'aborts cleanly when a process holds a file in the folder (the rename fails first)' {
        $f = New-Layout -Flat
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @() -ClaudeHome (Join-Path $f.Box 'ch')
        $h = [IO.File]::Open((Join-Path $f.Repo 'readme.txt'), 'Open', 'Read', 'None')
        # The caller's EAP must not matter: stop AT the rename, not by luck further down.
        $ErrorActionPreference = 'Continue'
        $msg = $null
        try { Invoke-MigrationPlan -Plan $p } catch { $msg = $_.Exception.Message } finally { $h.Close() }
        $msg | Should Not BeNullOrEmpty
        $msg | Should Not Match 'git '
        Test-Path (Join-Path $f.Repo 'readme.txt') | Should Be $true
        Test-Path (Join-Path $f.Repo '.git') -PathType Container | Should Be $true
        Test-Path "$($f.Repo).__migrating" | Should Be $false
        Test-Path (Join-Path $f.Repo 'dev') | Should Be $false
    }
}

Describe 'New-WorktreeSnapshot' {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    function Get-ZipEntries($Zip) { $z = [IO.Compression.ZipFile]::OpenRead($Zip); try { @($z.Entries | ForEach-Object { $_.FullName -replace '\\', '/' }) } finally { $z.Dispose() } }
    function Read-ZipText($Zip, $Name) {
        $z = [IO.Compression.ZipFile]::OpenRead($Zip)
        try { $e = $z.Entries | Where-Object { ($_.FullName -replace '\\', '/') -eq $Name }; $r = New-Object IO.StreamReader($e.Open()); try { $r.ReadToEnd() } finally { $r.Dispose() } } finally { $z.Dispose() }
    }
    It 'captures edits, untracked files (spaces, accents), a deletion and a sibling worktree, but no ignored or nested-worktree files' {
        $f = New-Layout -Flat
        $enye = [string][char]0x00F1
        [IO.File]::WriteAllText((Join-Path $f.Repo 'readme.txt'), 'edited main')
        [IO.File]::WriteAllText((Join-Path $f.Repo "brief a$enye o.pdf"), 'pdf bytes')
        G $f.Repo rm -q --cached .gitignore; Remove-Item (Join-Path $f.Repo '.gitignore')
        [IO.File]::WriteAllText((Join-Path $f.Repo '.gitignore'), ".venv/`n")        # re-created untracked; .venv stays ignored
        New-Item -ItemType Directory (Join-Path $f.Repo '.venv') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo '.venv\big.bin'), 'ignored')
        G $f.Repo worktree add -q (Join-Path $f.Repo '.claude\worktrees\agent-1') -b worktree-agent-1   # nested, not ignored
        G $f.Repo worktree add -q (Join-Path $f.Box 'wt') -b feat/w
        [IO.File]::WriteAllText((Join-Path $f.Box 'wt\new.txt'), 'sibling work')
        $zip = Join-Path $f.Box 'snap.zip'
        $r = New-WorktreeSnapshot -Repo $f.Repo -Zip $zip
        $r.worktrees | Should Be 2
        $names = Get-ZipEntries $zip
        $main = @($names | Where-Object { $_ -like '*/STATUS.txt' } | ForEach-Object { $_.Split('/')[0] })
        $main.Count | Should Be 2
        ($names -join ' ') | Should Match "files/brief a$enye o\.pdf"
        ($names -join ' ') | Should Match 'files/readme\.txt'
        ($names -join ' ') | Should Match 'files/new\.txt'
        ($names -join ' ') | Should Not Match '\.venv'
        ($names -join ' ') | Should Not Match 'agent-1'
        $status = ($names | Where-Object { $_ -like '*/STATUS.txt' } | ForEach-Object { Read-ZipText $zip $_ }) -join "`n"
        $status | Should Match '(?m)^ ?D \.gitignore|^DU? \.gitignore|D  \.gitignore'
        $status | Should Match "brief a$enye o\.pdf"
        @($names | Where-Object { $_ -like '*/staged.patch' -or $_ -like '*/unstaged.patch' }).Count | Should BeGreaterThan 0
        [IO.File]::ReadAllText((Join-Path $f.Repo 'readme.txt')) | Should Be 'edited main'
    }
    It 'lists an untracked nested clone as a gap, and the backup is not "verified" (Dexter F3)' {
        $f = New-Layout -Flat
        $clone = Join-Path $f.Repo 'tools\helper'
        & git init -q $clone 2>$null | Out-Null
        [IO.File]::WriteAllText((Join-Path $clone 'x.txt'), 'inner')
        $r = New-WorktreeSnapshot -Repo $f.Repo -Zip (Join-Path $f.Box 'snap.zip')
        (@($r.gaps) -join ' ') | Should Match 'tools/helper/'
        $statusName = @(@(Get-ZipEntries (Join-Path $f.Box 'snap.zip')) | Where-Object { $_ -like '*/STATUS.txt' })[0]
        (Read-ZipText (Join-Path $f.Box 'snap.zip') $statusName) | Should Match 'NOT CAPTURED'
        (Invoke-Backup -Repo $f.Repo -Apply -BackupRoot (Join-Path $f.Box 'bk')).status | Should Be 'verified-with-gaps'
    }
    It 'keeps content that exists only in the index (staged, then deleted; Dexter F5)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'notes.md'), 'v1-staged-only')
        G $f.Repo add notes.md
        Remove-Item (Join-Path $f.Repo 'notes.md')
        $zip = Join-Path $f.Box 'snap.zip'
        New-WorktreeSnapshot -Repo $f.Repo -Zip $zip | Out-Null
        $patch = @(Get-ZipEntries $zip) | Where-Object { $_ -like '*/staged.patch' }
        (Read-ZipText $zip $patch) | Should Match 'v1-staged-only'
    }
    It 'parses a worktree-side rename without garbling the next path (Dexter F7)' {
        $f = New-Layout -Flat
        New-Item -ItemType Directory (Join-Path $f.Repo 'docs') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'docs\old.md'), ("same content`n" * 20))
        G $f.Repo add -A; G $f.Repo commit -q -m docs
        Move-Item (Join-Path $f.Repo 'docs\old.md') (Join-Path $f.Repo 'docs\guide.md')
        G $f.Repo add -N docs/guide.md
        $paths = @(Get-WorktreeChangeEntries $f.Repo | ForEach-Object { $_.path; if ($_.orig) { $_.orig } })
        @($paths | Where-Object { @('docs/guide.md', 'docs/old.md') -notcontains $_ }).Count | Should Be 0
        $paths -contains 'docs/guide.md' | Should Be $true
    }
    It 'does not let a prunable worktree folder hide real files (Dexter F8)' {
        $f = New-Layout -Flat
        $tmp = Join-Path $f.Repo '.claude\worktrees\tmp'
        G $f.Repo worktree add -q $tmp -b worktree-tmp
        Remove-Item -Force (Join-Path $tmp '.git')               # now prunable, folder still there
        [IO.File]::WriteAllText((Join-Path $tmp 'draft.md'), 'leftover draft')
        $zip = Join-Path $f.Box 'snap.zip'
        New-WorktreeSnapshot -Repo $f.Repo -Zip $zip | Out-Null
        (@(Get-ZipEntries $zip) -join ' ') | Should Match 'files/\.claude/worktrees/tmp/draft\.md'
    }
    It 'handles a repo with no commits yet (unborn HEAD; Dexter F10)' {
        $repo = Join-Path $TestDrive ('unborn-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Force $repo | Out-Null
        & git init -q -b main $repo 2>$null | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo 'a.txt'), 'staged'); G $repo add a.txt
        [IO.File]::WriteAllText((Join-Path $repo 'b.txt'), 'untracked')
        $r = New-WorktreeSnapshot -Repo $repo -Zip (Join-Path $TestDrive "$([guid]::NewGuid().ToString('N')).zip")
        $r.files | Should Be 2
        @($r.gaps).Count | Should Be 0
    }
    It 'lists a locked file as a gap instead of failing the snapshot (Miguel S3)' {
        $f = New-Layout -Flat
        $p = Join-Path $f.Repo 'locked.db'; [IO.File]::WriteAllText($p, 'db')
        [IO.File]::WriteAllText((Join-Path $f.Repo 'ok.txt'), 'fine')
        $h = [IO.File]::Open($p, 'Open', 'ReadWrite', 'None')
        try { $r = New-WorktreeSnapshot -Repo $f.Repo -Zip (Join-Path $f.Box 'snap.zip') } finally { $h.Close() }
        (@($r.gaps) -join ' ') | Should Match 'locked\.db'
        $r.files | Should Be 1
    }
    It 'writes real patches even when the repo configures an external diff tool (Dexter r2 M1)' {
        $f = New-Layout -Flat
        G $f.Repo config diff.external 'cmd /c exit 0'
        [IO.File]::WriteAllText((Join-Path $f.Repo 'notes.md'), 'staged-only-v1'); G $f.Repo add notes.md
        Remove-Item (Join-Path $f.Repo 'notes.md')
        $zip = Join-Path $f.Box 'snap.zip'
        New-WorktreeSnapshot -Repo $f.Repo -Zip $zip | Out-Null
        $patch = @(@(Get-ZipEntries $zip) | Where-Object { $_ -like '*/staged.patch' })[0]
        (Read-ZipText $zip $patch) | Should Match 'staged-only-v1'
    }
    It 'never deletes a zip it did not create (Dexter r2 L1)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'a.txt'), 'x')
        $zip = Join-Path $f.Box 'snap.zip'; [IO.File]::WriteAllText($zip, 'an older backup')
        { New-WorktreeSnapshot -Repo $f.Repo -Zip $zip } | Should Throw 'already exists'
        [IO.File]::ReadAllText($zip) | Should Be 'an older backup'
    }
    It 'deletes a half-written zip when something fails (Miguel I2)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'a.txt'), 'x')
        $zip = Join-Path $f.Box 'snap.zip'
        { New-WorktreeSnapshot -Repo $f.Repo -Zip $zip -TestHook { throw 'boom' } } | Should Throw 'no zip kept'
        Test-Path $zip | Should Be $false
    }
    It 'refuses up front when the backup drive lacks room (Miguel I1)' {
        $f = New-Layout -Flat
        [IO.File]::WriteAllText((Join-Path $f.Repo 'a.txt'), 'x')
        $zip = Join-Path $f.Box 'snap.zip'
        { New-WorktreeSnapshot -Repo $f.Repo -Zip $zip -ReserveBytes 1PB } | Should Throw 'not enough free space'
        Test-Path $zip | Should Be $false
    }
    It 'writes nothing for a clean repo' {
        $f = New-Layout -Flat
        $zip = Join-Path $f.Box 'snap.zip'
        (New-WorktreeSnapshot -Repo $f.Repo -Zip $zip).files | Should Be 0
        Test-Path $zip | Should Be $false
    }
}

Describe 'Dirty feature branch before the move' {
    It 'blocks (never auto-commits) when the checked-out feature branch has uncommitted work' {
        $f = New-Layout -Flat
        G $f.Repo switch -q -c feat/cur
        [IO.File]::WriteAllText((Join-Path $f.Repo 'notes.txt'), 'wip new')
        $p = Get-MigrationPlan -Path $f.Repo -PathFiles @()
        (@($p.blocked) -join ' ') | Should Match 'uncommitted'
        $p.actions | Where-Object { $_.kind -eq 'wip-commit' } | Should BeNullOrEmpty
    }
}
