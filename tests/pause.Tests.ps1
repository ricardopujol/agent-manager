# Pester 3.4 tests for /pause and /unpause (2026-10-03): the inventory of every
# worktree of a repo, and the wip commit that parks a lane's uncommitted work.
# Run: Invoke-Pester -Script .\tests\pause.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here '..\skills\pause\scripts\Pause.ps1'
if (Test-Path $lib) { . $lib }
else { . (Join-Path $here '..\skills\worktree\scripts\Worktree.ps1') }    # the fixtures still need New-ProjectWorktree
. (Join-Path $here '_fixtures.ps1')

function New-PauseLayout([switch]$Docs) {
    # A worktree-layout project with one lane (feat/a), whose commits use a repo identity
    # (the wip commit is made by the script, not by the test-side G).
    $f = New-Layout
    G $f.Repo config user.email t@t
    G $f.Repo config user.name t
    if ($Docs) { New-Item -ItemType Directory -Force (Join-Path $f.Repo 'documentation\handoffs') | Out-Null }
    $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/a').path
    [pscustomobject]@{ F = $f; Wt = $wt }
}

function Lane($Status, [string]$Branch) { $Status.lanes | Where-Object { $_.branch -eq $Branch } }

function Start-ConflictingMerge([string]$Repo, [string]$Wt, [switch]$Squash) {
    # Leaves $Wt in the middle of a merge that stopped on a conflict.
    # -Squash: the same conflict from `merge --squash`, which writes no MERGE_HEAD.
    Add-Commit $Wt 'c.txt' 'lane side'
    G $Repo switch -q -c feat/other develop
    Add-Commit $Repo 'c.txt' 'other side'
    G $Repo switch -q develop
    if ($Squash) { G $Wt merge --squash feat/other } else { G $Wt merge feat/other }
}

function Set-Hook([string]$Repo, [string]$Name, [string]$Body) {
    # A git hook for the repo and all its worktrees (sh script, LF line ends).
    [IO.File]::WriteAllText((Join-Path $Repo ".git\hooks\$Name"), "#!/bin/sh`n$Body`n")
}

Describe 'Get-GitInProgress' {
    It 'is empty for a worktree with nothing half-done' {
        $x = New-PauseLayout
        @(Get-GitInProgress $x.Wt).Count | Should Be 0
    }
    It 'names a merge that stopped on a conflict' {
        $x = New-PauseLayout
        Start-ConflictingMerge $x.F.Repo $x.Wt
        @(Get-GitInProgress $x.Wt) -contains 'merge' | Should Be $true
    }
    It 'names conflicts that no MERGE_HEAD announces (merge --squash) (Dexter 2)' {
        $x = New-PauseLayout
        Start-ConflictingMerge $x.F.Repo $x.Wt -Squash
        Test-Path (Join-Path (Get-WorktreeGitDir $x.Wt) 'MERGE_HEAD') | Should Be $false
        @(Get-GitInProgress $x.Wt) -contains 'conflict' | Should Be $true
    }
    It 'names a sequence left behind, and a stopped git am as am, not rebase (Dexter 9)' {
        $x = New-PauseLayout
        $gitDir = Get-WorktreeGitDir $x.Wt
        New-Item -ItemType Directory (Join-Path $gitDir 'sequencer') | Out-Null
        [IO.File]::WriteAllText((Join-Path $gitDir 'sequencer\todo'), 'pick abc')
        @(Get-GitInProgress $x.Wt) -contains 'sequencer' | Should Be $true
        Remove-Item -LiteralPath (Join-Path $gitDir 'sequencer') -Recurse -Force
        New-Item -ItemType Directory (Join-Path $gitDir 'rebase-apply') | Out-Null
        [IO.File]::WriteAllText((Join-Path $gitDir 'rebase-apply\applying'), '')
        $now = @(Get-GitInProgress $x.Wt)
        $now -contains 'am' | Should Be $true
        $now -contains 'rebase' | Should Be $false
    }
    It 'names a held index lock, in that worktree only' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path (Get-WorktreeGitDir $x.Wt) 'index.lock'), '')
        @(Get-GitInProgress $x.Wt) -contains 'index.lock' | Should Be $true
        @(Get-GitInProgress $x.F.Repo).Count | Should Be 0
    }
}

Describe 'Get-PauseStatus' {
    It 'lists every worktree, main checkout first, and marks develop as protected' {
        $x = New-PauseLayout
        $s = Get-PauseStatus -Path $x.Wt
        $s.main | Should Be $x.F.Repo
        $s.project | Should Be 'proj'
        @($s.lanes).Count | Should Be 2
        $s.lanes[0].branch | Should Be 'develop'
        $s.lanes[0].protected | Should Be $true
        (Lane $s 'feat/a').path | Should Be $x.Wt
        (Lane $s 'feat/a').protected | Should Be $false
    }
    It 'reports a lane''s uncommitted changes, tracked and untracked' {
        $x = New-PauseLayout
        [IO.File]::AppendAllText((Join-Path $x.Wt 'readme.txt'), 'edit')
        [IO.File]::WriteAllText((Join-Path $x.Wt 'new.txt'), 'n')
        $lane = Lane (Get-PauseStatus -Path $x.F.Repo) 'feat/a'
        @($lane.changes).Count | Should Be 2
        @($lane.changes | Where-Object { $_.StartsWith('?? ') }).Count | Should Be 1    # not -like: ? is a wildcard
        @((Lane (Get-PauseStatus -Path $x.F.Repo) 'develop').changes).Count | Should Be 0
    }
    It 'counts the commits that are not on origin yet, pushed branch or not' {
        $x = New-PauseLayout
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').unpushed | Should Be 0    # nothing of its own yet
        Add-Commit $x.Wt 'a.txt' 'one'
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').unpushed | Should Be 1    # never pushed
        G $x.Wt push -q origin feat/a
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').unpushed | Should Be 0
        Add-Commit $x.Wt 'a.txt' 'two'
        Add-Commit $x.Wt 'a.txt' 'three'
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').unpushed | Should Be 2
    }
    It 'has no unpushed count in a repo without an origin' {
        $x = New-PauseLayout
        G $x.F.Repo remote remove origin
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').unpushed | Should BeNullOrEmpty
    }
    It 'finds each lane''s brief and says when the branch has moved on since it was written' {
        $x = New-PauseLayout -Docs
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').brief | Should BeNullOrEmpty
        $brief = Join-Path $x.F.Repo 'documentation\handoffs\CURRENT-feat-a.md'
        Add-Commit $x.Wt 'a.txt' 'one'
        [IO.File]::WriteAllText($brief, 'brief')
        $lane = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        $lane.brief | Should Be $brief
        $lane.briefStale | Should Be $false
        (Get-Item $brief).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddHours(-1)
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').briefStale | Should Be $true
    }
    It 'marks a lane /merged has finished' {
        $x = New-PauseLayout
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').merged | Should Be $false
        Write-MergedMarker -Worktree $x.Wt -Branch 'feat/a' -Pr 7
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').merged | Should Be $true
    }
    It 'names what is half-done in a lane' {
        $x = New-PauseLayout
        Start-ConflictingMerge $x.F.Repo $x.Wt
        @((Lane (Get-PauseStatus -Path $x.F.Repo) 'feat/a').inProgress) -contains 'merge' | Should Be $true
    }
    It 'puts the manifest with the briefs, or in %TEMP% for a project without docs' {
        $x = New-PauseLayout -Docs
        (Get-PauseStatus -Path $x.Wt).manifest | Should Be (Join-Path $x.F.Repo 'documentation\handoffs\PAUSED.md')
        $y = New-PauseLayout
        $tmp = Join-Path $y.F.Box 'tmp'; New-Item -ItemType Directory $tmp | Out-Null
        (Get-PauseStatus -Path $y.Wt -TempDir $tmp).manifest | Should Be (Join-Path $tmp 'PAUSED-proj.md')
    }
    It 'works in a flat repo, from a subfolder' {
        $f = New-Layout -Flat
        $sub = Join-Path $f.Repo 'sub'; New-Item -ItemType Directory $sub | Out-Null
        $s = Get-PauseStatus -Path $sub
        $s.main | Should Be $f.Repo
        $s.project | Should Be 'proj'
        @($s.lanes).Count | Should Be 1
        $s.lanes[0].branch | Should Be 'develop'
    }
    It 'reports a worktree whose folder is gone as missing instead of failing' {
        $x = New-PauseLayout
        Remove-Item -LiteralPath $x.Wt -Recurse -Force
        $lane = Lane (Get-PauseStatus -Path $x.F.Repo) 'feat/a'
        $lane.missing | Should Be $true
    }
    It 'reports a worktree git cannot read in its own row and still lists the others (Miguel 6)' {
        $x = New-PauseLayout
        Remove-Item -LiteralPath (Join-Path $x.Wt '.git') -Force    # hidden: it can't be overwritten in place
        [IO.File]::WriteAllText((Join-Path $x.Wt '.git'), 'not a gitdir pointer')
        $s = Get-PauseStatus -Path $x.F.Repo
        @($s.lanes).Count | Should Be 2
        (Lane $s 'feat/a').error | Should Not BeNullOrEmpty
        (Lane $s 'develop').error | Should BeNullOrEmpty
    }
    It 'treats a detached HEAD as protected' {
        $x = New-PauseLayout
        G $x.Wt switch -q --detach
        $lane = (Get-PauseStatus -Path $x.F.Repo).lanes | Where-Object { $_.path -eq $x.Wt }
        $lane.branch | Should BeNullOrEmpty
        $lane.protected | Should Be $true
    }
}

Describe 'lane fingerprint' {
    # Dexter R2-1: two inventories with the same HEAD and the same change lines must still
    # differ when something rewrote a file in between, or /pause saves a lane mid-write.
    It 'stays the same while nothing in the lane changes' {
        $x = New-PauseLayout
        [IO.File]::AppendAllText((Join-Path $x.Wt 'readme.txt'), 'edit')
        [IO.File]::WriteAllText((Join-Path $x.Wt 'new.txt'), 'n')
        $a = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        $b = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        $a.fingerprint | Should Not BeNullOrEmpty
        $b.fingerprint | Should Be $a.fingerprint
    }
    It 'changes when an already-modified tracked file is edited again' {
        $x = New-PauseLayout
        [IO.File]::AppendAllText((Join-Path $x.Wt 'readme.txt'), 'edit')
        $a = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        [IO.File]::AppendAllText((Join-Path $x.Wt 'readme.txt'), 'more')
        $b = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        ($b.changes -join '|') | Should Be ($a.changes -join '|')    # the change lines can't tell
        $b.fingerprint | Should Not Be $a.fingerprint
    }
    It 'changes when an untracked file is rewritten with the same size' {
        $x = New-PauseLayout
        $f = Join-Path $x.Wt 'odd name [1].txt'
        [IO.File]::WriteAllText($f, 'aaaa')
        $a = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        [IO.File]::WriteAllText($f, 'bbbb')
        (Get-Item -LiteralPath $f).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddSeconds(5)
        $b = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        $b.fingerprint | Should Not Be $a.fingerprint
    }
    It 'changes when a staged file is edited again, and when HEAD moves' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.Wt 's.txt'), 'one')
        G $x.Wt add s.txt
        $a = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        [IO.File]::WriteAllText((Join-Path $x.Wt 's.txt'), 'one and more')
        G $x.Wt add s.txt
        $b = Lane (Get-PauseStatus -Path $x.Wt) 'feat/a'
        $b.fingerprint | Should Not Be $a.fingerprint
        G $x.Wt commit -q -m 'staged'
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').fingerprint | Should Not Be $b.fingerprint
    }
    It 'differs between two clean lanes on different commits, and is printed by pause-status' {
        $x = New-PauseLayout
        Add-Commit $x.Wt 'a.txt' 'one'
        $s = Get-PauseStatus -Path $x.Wt
        (Lane $s 'feat/a').fingerprint | Should Not Be (Lane $s 'develop').fingerprint
        $out = & powershell -NoProfile -NonInteractive -File (Join-Path $here '..\skills\pause\scripts\pause-status.ps1') -Path $x.Wt
        ((($out -join '') | ConvertFrom-Json).lanes | Where-Object { $_.branch -eq 'feat/a' }).fingerprint | Should Be (Lane $s 'feat/a').fingerprint
    }
}

Describe 'Test-LooksLikeSecret' {
    It 'is true for the names secrets usually have (Miguel 1, r2 note)' {
        $names = '.env', '.env.local', 'prod.env', 'server.pem', 'tls.key', 'cert.pfx', 'store.p12', 'release.jks', 'app.keystore',
            'vault.kdbx', 'id_rsa', 'id_rsa.pub', 'id_ed25519', 'deploy_rsa', 'putty.ppk', 'AuthKey_ABC.p8', 'backup.gpg',
            'credentials', 'credentials.json', 'client_secret_123.json', 'secrets.yaml', 'secret.json', 'db.secret',
            'service-account-prod.json', '.npmrc', '.pypirc', '.netrc', '.git-credentials', '.htpasswd',
            'terraform.tfstate', 'terraform.tfstate.backup', 'prod.tfvars', 'ID_RSA', 'Prod.ENV'
        foreach ($n in $names) { "$n=$(Test-LooksLikeSecret $n)" | Should Be "$n=True" }
    }
    It 'is false for ordinary work and for the example env files' {
        $names = '.env.example', '.env.sample', '.env.template', '.env.dist', 'secret_santa.py', 'test_secrets.py', 'keyboard.py',
            'environment.ts', 'readme.md', 'credentials_form.tsx', 'monkey.txt', 'tfstate_notes.md'
        foreach ($n in $names) { "$n=$(Test-LooksLikeSecret $n)" | Should Be "$n=False" }
    }
}

Describe 'pause scripts' {
    $scripts = Join-Path $here '..\skills\pause\scripts'
    function Invoke-Script([string]$Name, [string[]]$Arguments) {
        # -> @{ exit; out; err } of `powershell -File <script> <args>`, the way the skills call it.
        $err = Join-Path $TestDrive ('err-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $out = & powershell -NoProfile -NonInteractive -File (Join-Path $scripts $Name) @Arguments 2>$err
        [pscustomobject]@{ exit = $LASTEXITCODE; out = ($out -join "`n"); err = ([IO.File]::ReadAllText($err)).Trim() }
    }
    It 'pause-status prints the inventory as JSON, lanes as a list even when there is only one' {
        $f = New-Layout -Flat
        $r = Invoke-Script 'pause-status.ps1' @('-Path', $f.Repo)
        $r.exit | Should Be 0
        $r.out | Should Not Match "`n"    # one line (Miguel 8)
        $s = $r.out | ConvertFrom-Json
        $s.project | Should Be 'proj'
        $s.lanes -is [array] | Should Be $true
        $s.lanes[0].branch | Should Be 'develop'
    }
    It 'pause-status prints at most 40 change lines per lane, with the real count beside them' {
        $f = New-Layout -Flat
        1..45 | ForEach-Object { [IO.File]::WriteAllText((Join-Path $f.Repo "u$_.txt"), 'u') }
        $lane = ((Invoke-Script 'pause-status.ps1' @('-Path', $f.Repo)).out | ConvertFrom-Json).lanes[0]
        @($lane.changes).Count | Should Be 40
        $lane.changeCount | Should Be 45
        @((Get-PauseStatus -Path $f.Repo).lanes[0].changes).Count | Should Be 45    # the function keeps them all
    }
    It 'pause-status exits 1 with one line outside a git repo' {
        $d = Join-Path $TestDrive ('nogit-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $d | Out-Null
        $r = Invoke-Script 'pause-status.ps1' @('-Path', $d)
        $r.exit | Should Be 1
        $r.err | Should Match '(?s)pause-status: .*not a git repository'    # PS 5.1 wraps redirected stderr in an error record
    }
    It 'pause-save prints the result as one JSON line' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.Wt 'new.txt'), 'n')
        $r = Invoke-Script 'pause-save.ps1' @('-Path', $x.Wt)
        $r.exit | Should Be 0
        $j = $r.out | ConvertFrom-Json
        $j.branch | Should Be 'feat/a'
        $j.committed | Should Be $true
        $j.pushed | Should Be $true
    }
    It 'pause-save passes -Exclude and -NoPush through, and prints what it left out' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.Wt 'new.txt'), 'n')
        [IO.File]::AppendAllText((Join-Path $x.Wt 'readme.txt'), 'edit')
        $j = (Invoke-Script 'pause-save.ps1' @('-Path', $x.Wt, '-Exclude', 'new.txt', '-NoPush')).out | ConvertFrom-Json
        $j.committed | Should Be $true
        $j.pushed | Should BeNullOrEmpty
        $j.skipped -is [array] | Should Be $true
        $j.skipped[0].path | Should Be 'new.txt'
        @(Get-WorktreeChanges $x.Wt)[0] | Should Be '?? new.txt'
    }
    It 'pause-archive archives a %TEMP% manifest of a project without docs (Miguel 7)' {
        $x = New-PauseLayout
        $tmp = Join-Path $x.F.Box 'tmp'; New-Item -ItemType Directory $tmp | Out-Null
        $manifest = Join-Path $tmp 'PAUSED-proj.md'
        [IO.File]::WriteAllText($manifest, 'paused')
        $old = $env:TEMP; $env:TEMP = $tmp
        try { $r = Invoke-Script 'pause-archive.ps1' @('-Path', $x.Wt) } finally { $env:TEMP = $old }
        $r.exit | Should Be 0
        Test-Path $manifest | Should Be $false
        $r.out | Should Match '\\claude-handoffs-archive\\\d{4}-\d{2}-\d{2}-PAUSED-proj\.md$'
    }
    It 'pause-save exits 1 with the refusal on stderr and commits nothing' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.F.Repo 'new.txt'), 'n')
        $r = Invoke-Script 'pause-save.ps1' @('-Path', $x.F.Repo)
        $r.exit | Should Be 1
        $r.err | Should Match '(?s)pause-save: .*develop'
        $r.out | Should BeNullOrEmpty
        @(Get-WorktreeChanges $x.F.Repo).Count | Should Be 1
    }
    It 'pause-archive moves the manifest into the archive, and does nothing without one' {
        $x = New-PauseLayout -Docs
        $r = Invoke-Script 'pause-archive.ps1' @('-Path', $x.Wt)
        $r.exit | Should Be 0
        $r.out | Should BeNullOrEmpty
        $manifest = Join-Path $x.F.Repo 'documentation\handoffs\PAUSED.md'
        [IO.File]::WriteAllText($manifest, 'paused')
        $r = Invoke-Script 'pause-archive.ps1' @('-Path', $x.Wt)
        $r.exit | Should Be 0
        Test-Path $manifest | Should Be $false
        $r.out | Should Match '\\handoffs\\archive\\\d{4}-\d{2}-\d{2}-PAUSED\.md$'
        Test-Path $r.out.Trim() | Should Be $true
    }
}

function Rev([string]$Repo, [string]$Ref) { (& git -C $Repo rev-parse $Ref 2>$null) -join '' }
function Tree([string]$Repo) { @(& git -C $Repo -c core.quotePath=false ls-tree -r --name-only HEAD 2>$null) }
function Subject([string]$Repo) { (& git -C $Repo log -1 --format=%s 2>$null) -join '' }
function Dirty([string]$Wt) { [IO.File]::AppendAllText((Join-Path $Wt 'readme.txt'), 'edit'); [IO.File]::WriteAllText((Join-Path $Wt 'new.txt'), 'n') }

Describe 'Save-PauseLane' {
    It 'commits tracked and untracked work as one wip commit and pushes the branch' {
        $x = New-PauseLayout
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt -Now ([datetime]'2026-10-03 21:30')
        $r.branch | Should Be 'feat/a'
        $r.committed | Should Be $true
        $r.pushed | Should Be $true
        $r.head | Should Be (Rev $x.Wt 'HEAD')
        Subject $x.Wt | Should Be 'wip: pause 2026-10-03 21:30'
        @(Get-WorktreeChanges $x.Wt).Count | Should Be 0
        Rev $x.F.Origin 'feat/a' | Should Be $r.head
        (& git -C $x.Wt ls-tree --name-only HEAD) -contains 'new.txt' | Should Be $true
    }
    It 'leaves the files on disk exactly as they were' {
        $x = New-PauseLayout
        Dirty $x.Wt
        $before = [IO.File]::ReadAllText((Join-Path $x.Wt 'readme.txt'))
        Save-PauseLane -Path $x.Wt | Out-Null
        [IO.File]::ReadAllText((Join-Path $x.Wt 'readme.txt')) | Should Be $before
        Test-Path (Join-Path $x.Wt 'new.txt') | Should Be $true
    }
    It 'with -Exclude leaves just those files out and commits the rest (Dexter 6)' {
        $x = New-PauseLayout
        Dirty $x.Wt
        New-Item -ItemType Directory (Join-Path $x.Wt 'data\raw') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $x.Wt 'data\raw\dump.bin'), 'd')
        [IO.File]::WriteAllText((Join-Path $x.Wt 'database.txt'), 'd')    # shares a prefix with the folder, not inside it
        [IO.File]::WriteAllText((Join-Path $x.Wt 'notes.tmp'), 't')
        $r = Save-PauseLane -Path $x.Wt -Exclude 'data\', 'notes.tmp'    # a folder with all in it, and one file
        $r.committed | Should Be $true
        (@($r.skipped | ForEach-Object { "$($_.path)=$($_.reason)" }) | Sort-Object) -join '|' | Should Be 'data/raw/dump.bin=excluded|notes.tmp=excluded'
        (@(Get-WorktreeChanges $x.Wt) | Sort-Object) -join '|' | Should Be '?? data/raw/dump.bin|?? notes.tmp'
        (Tree $x.Wt) -contains 'database.txt' | Should Be $true
        (Tree $x.Wt) -contains 'new.txt' | Should Be $true
    }
    It 'leaves untracked files that look like secrets out of the commit, and says which (Miguel 1)' {
        $x = New-PauseLayout
        $secrets = '.env', '.env.local', 'my [prod] key.pem', 'id_rsa', 'credentials.json', 'sub/client_secret_1.json'
        New-Item -ItemType Directory (Join-Path $x.Wt 'sub') | Out-Null
        foreach ($f in $secrets + @('.env.example', 'secret_santa.py')) { [IO.File]::WriteAllText((Join-Path $x.Wt $f), 's') }
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        (@($r.skipped | ForEach-Object { $_.path }) | Sort-Object) -join '|' | Should Be (($secrets | Sort-Object) -join '|')
        @($r.skipped | Where-Object { $_.reason -ne 'looks-like-secret' }).Count | Should Be 0
        $tree = Tree $x.Wt
        $tree -contains '.env.example' | Should Be $true
        $tree -contains 'secret_santa.py' | Should Be $true
        @($tree | Where-Object { $secrets -contains $_ }).Count | Should Be 0
        foreach ($f in $secrets) { Test-Path -LiteralPath (Join-Path $x.Wt $f) | Should Be $true }
        @(& git -C $x.F.Origin ls-tree -r --name-only feat/a | Where-Object { $secrets -contains $_ }).Count | Should Be 0
    }
    It 'still commits a tracked file whose name looks like a secret: it is in history already' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.Wt 'settings.key'), 'v1')
        G $x.Wt add -A
        G $x.Wt commit -q -m 'tracked key'
        [IO.File]::WriteAllText((Join-Path $x.Wt 'settings.key'), 'v2')
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        @($r.skipped).Count | Should Be 0
        @(Get-WorktreeChanges $x.Wt).Count | Should Be 0
    }
    It 'leaves an untracked file over the size cap out of the commit (Miguel 1)' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.Wt 'big.bin'), ('x' * 2000))
        [IO.File]::WriteAllText((Join-Path $x.Wt 'small.txt'), 'x')
        $r = Save-PauseLane -Path $x.Wt -MaxFileBytes 1000
        $r.skipped[0].path | Should Be 'big.bin'
        $r.skipped[0].reason | Should Be 'too-large'
        (Tree $x.Wt) -join '|' | Should Not Match 'big\.bin'
        (Tree $x.Wt) -contains 'small.txt' | Should Be $true
    }
    It 'makes no commit when everything that changed is left out' {
        $x = New-PauseLayout
        [IO.File]::WriteAllText((Join-Path $x.Wt '.env'), 's')
        $head = Rev $x.Wt 'HEAD'
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $false
        Rev $x.Wt 'HEAD' | Should Be $head
        @($r.skipped).Count | Should Be 1
    }
    It 'never commits a gitignored file, and does not list it as skipped' {
        $x = New-PauseLayout
        New-Item -ItemType Directory (Join-Path $x.Wt '.venv') | Out-Null
        [IO.File]::WriteAllText((Join-Path $x.Wt '.venv\pyvenv.cfg'), 'v')
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt
        @($r.skipped).Count | Should Be 0
        (Tree $x.Wt) -join '|' | Should Not Match '\.venv'
    }
    It 'refuses a conflict left by merge --squash, and never stages the conflict markers (Dexter 2)' {
        $x = New-PauseLayout
        Start-ConflictingMerge $x.F.Repo $x.Wt -Squash
        $head = Rev $x.Wt 'HEAD'
        $before = @(Get-WorktreeChanges $x.Wt) -join '|'
        { Save-PauseLane -Path $x.Wt } | Should Throw 'conflict'
        Rev $x.Wt 'HEAD' | Should Be $head
        @(Get-WorktreeChanges $x.Wt) -join '|' | Should Be $before
        $before | Should Match '^(UU|AA) c\.txt'    # unmerged: both sides changed (or added) it
    }
    It 'refuses a lane /merged has finished (Miguel 12)' {
        $x = New-PauseLayout
        Write-MergedMarker -Worktree $x.Wt -Branch 'feat/a' -Pr 7
        Dirty $x.Wt
        $head = Rev $x.Wt 'HEAD'
        { Save-PauseLane -Path $x.Wt } | Should Throw '/merged'
        Rev $x.Wt 'HEAD' | Should Be $head
        @(& git -C $x.Wt diff --cached --name-only).Count | Should Be 0
    }
    It 'puts the index back exactly as it was when the commit is rejected (Dexter 4)' {
        $x = New-PauseLayout
        Add-Commit $x.Wt 'a.txt' 'one'
        [IO.File]::AppendAllText((Join-Path $x.Wt 'a.txt'), "staged`n")
        G $x.Wt add a.txt
        [IO.File]::AppendAllText((Join-Path $x.Wt 'a.txt'), "unstaged`n")    # MM: staged and unstaged parts
        [IO.File]::WriteAllText((Join-Path $x.Wt 'new.txt'), 'n')
        Set-Hook $x.F.Repo 'commit-msg' 'echo "no wip commits here" >&2; exit 1'
        $head = Rev $x.Wt 'HEAD'
        $before = @(Get-WorktreeChanges $x.Wt) -join '|'
        $staged = (& git -C $x.Wt diff --cached) -join "`n"
        { Save-PauseLane -Path $x.Wt } | Should Throw 'no wip commits here'
        Rev $x.Wt 'HEAD' | Should Be $head
        @(Get-WorktreeChanges $x.Wt) -join '|' | Should Be $before
        (& git -C $x.Wt diff --cached) -join "`n" | Should Be $staged
        $before | Should Match '^MM a\.txt'
    }
    It 'never forces a push: a branch origin has moved on stays as origin has it (Miguel 7)' {
        $x = New-PauseLayout
        Add-Commit $x.Wt 'a.txt' 'one'
        G $x.Wt push -q origin feat/a
        $theirs = Rev $x.Wt 'HEAD'
        G $x.Wt commit -q --amend -m 'rewritten locally'    # local and origin now disagree
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        $r.pushed | Should Be $false
        $r.pushError | Should Not BeNullOrEmpty
        Rev $x.F.Origin 'feat/a' | Should Be $theirs
    }
    It 'gives up on a push that hangs, with the commit made (Miguel 2)' {
        $x = New-PauseLayout
        Dirty $x.Wt
        Set-Hook $x.F.Repo 'pre-push' 'sleep 60'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Save-PauseLane -Path $x.Wt -PushTimeoutSeconds 3
        $sw.Elapsed.TotalSeconds -lt 40 | Should Be $true
        $r.committed | Should Be $true
        $r.pushed | Should Be $false
        $r.pushError | Should Match 'did not finish in 3 s'
    }
    It 'never stages a repository cloned inside the lane (Dexter 5)' {
        $x = New-PauseLayout
        $inner = Join-Path $x.Wt 'vendor\lib'
        New-Item -ItemType Directory -Force $inner | Out-Null
        & git init -q $inner 2>$null | Out-Null
        [IO.File]::WriteAllText((Join-Path $inner 'lib.txt'), 'l')
        G $inner add -A
        G $inner commit -q -m 'inner'
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        @(& git -C $x.Wt ls-tree -r HEAD | Where-Object { $_ -match '^160000 ' }).Count | Should Be 0
        $r.skipped[0].path | Should Be 'vendor/lib'
        $r.skipped[0].reason | Should Be 'nested-repo'
    }
    It 'makes no commit in a clean lane, and still pushes what was unpushed' {
        $x = New-PauseLayout
        Add-Commit $x.Wt 'a.txt' 'one'
        $head = Rev $x.Wt 'HEAD'
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $false
        $r.head | Should Be $head
        $r.pushed | Should Be $true
        Rev $x.F.Origin 'feat/a' | Should Be $head
    }
    It 'works from a subfolder and commits the whole worktree' {
        $x = New-PauseLayout
        Dirty $x.Wt
        $sub = Join-Path $x.Wt 'sub'; New-Item -ItemType Directory $sub | Out-Null
        [IO.File]::WriteAllText((Join-Path $sub 's.txt'), 's')
        (Save-PauseLane -Path $sub).committed | Should Be $true
        @(Get-WorktreeChanges $x.Wt).Count | Should Be 0
    }
    It 'refuses on develop, main and master, and leaves the changes alone' {
        $x = New-PauseLayout
        Dirty $x.F.Repo
        $head = Rev $x.F.Repo 'HEAD'
        { Save-PauseLane -Path $x.F.Repo } | Should Throw 'develop'
        Rev $x.F.Repo 'HEAD' | Should Be $head
        @(Get-WorktreeChanges $x.F.Repo).Count | Should Be 2
        @(& git -C $x.F.Repo diff --cached --name-only).Count | Should Be 0
        foreach ($b in 'main', 'master') {
            G $x.F.Repo stash -q -u    # test-side only, to switch branches
            G $x.F.Repo switch -q -C $b
            { Save-PauseLane -Path $x.F.Repo } | Should Throw $b
        }
    }
    It 'refuses on a detached HEAD' {
        $x = New-PauseLayout
        G $x.Wt switch -q --detach
        Dirty $x.Wt
        { Save-PauseLane -Path $x.Wt } | Should Throw 'detached'
    }
    It 'refuses in the middle of a merge, and does not conclude it' {
        $x = New-PauseLayout
        Start-ConflictingMerge $x.F.Repo $x.Wt
        $head = Rev $x.Wt 'HEAD'
        { Save-PauseLane -Path $x.Wt } | Should Throw 'merge'
        Rev $x.Wt 'HEAD' | Should Be $head
        Test-Path (Join-Path (Get-WorktreeGitDir $x.Wt) 'MERGE_HEAD') | Should Be $true
    }
    It 'names the rebase, not the detached HEAD it causes' {
        $x = New-PauseLayout
        Add-Commit $x.Wt 'c.txt' 'lane side'
        Add-Commit $x.F.Repo 'c.txt' 'develop side'
        G $x.Wt rebase develop    # stops on the conflict, HEAD detached
        @(Get-GitInProgress $x.Wt) -contains 'rebase' | Should Be $true
        { Save-PauseLane -Path $x.Wt } | Should Throw 'rebase'
    }
    It 'with -NoPush commits and leaves origin alone' {
        $x = New-PauseLayout
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt -NoPush
        $r.committed | Should Be $true
        $r.pushed | Should BeNullOrEmpty
        Rev $x.F.Origin 'feat/a' | Should Not Be $r.head
    }
    It 'reports a failed push without failing: the commit is what matters' {
        $x = New-PauseLayout
        Dirty $x.Wt
        Remove-Item -LiteralPath $x.F.Origin -Recurse -Force
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        $r.pushed | Should Be $false
        $r.pushError | Should Not BeNullOrEmpty
        @(Get-WorktreeChanges $x.Wt).Count | Should Be 0
    }
    It 'has nothing to push to in a repo without an origin' {
        $x = New-PauseLayout
        G $x.F.Repo remote remove origin
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        $r.pushed | Should BeNullOrEmpty
        $r.pushError | Should BeNullOrEmpty
    }
    It 'leaves nothing unpushed after a save' {
        $x = New-PauseLayout
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').unpushed | Should Be 0
        (Lane (Get-PauseStatus -Path $x.Wt) 'feat/a').head | Should Be $r.head
    }
    It 'never commits a worktree nested inside the lane' {
        $x = New-PauseLayout
        $nested = Join-Path $x.Wt '.claude\worktrees\agent-x'
        G $x.F.Repo worktree add -q $nested -b spike/x
        Dirty $x.Wt
        $r = Save-PauseLane -Path $x.Wt
        $r.committed | Should Be $true
        @(Tree $x.Wt | Where-Object { $_ -like '.claude*' }).Count | Should Be 0
        (Tree $x.Wt) -contains 'new.txt' | Should Be $true
        $r.skipped[0].path | Should Be '.claude/worktrees/agent-x'
        $r.skipped[0].reason | Should Be 'nested-repo'
    }
}
