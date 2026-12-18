# Pester 3.4 tests for scripts/sync-pull.ps1's global-scripts step (H4, Dexter PR #40 finding 4, Miguel S4).
# Run: Invoke-Pester -Script .\tests\sync-pull.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
# Every run points -Root and -Claude at two temp folders: the real repo and ~\.claude are never touched.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SyncPull = (Resolve-Path (Join-Path $here '..\scripts\sync-pull.ps1')).Path
$script:Ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function New-PullBox {
    # <box>\repo\scripts-global\heavy-lock.ps1 (the repo's copy) and <box>\claude\scripts\ (the installed copies).
    $box = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $repo = Join-Path $box 'repo'
    $claude = Join-Path $box 'claude'
    New-Item -ItemType Directory -Force (Join-Path $repo 'scripts-global'), (Join-Path $claude 'scripts') | Out-Null
    [pscustomobject]@{
        Repo = $repo; Claude = $claude
        RepoScript = (Join-Path $repo 'scripts-global\heavy-lock.ps1'); Installed = (Join-Path $claude 'scripts\heavy-lock.ps1')
    }
}

function Set-File([string]$Path, [string]$Text, [double]$AgeHours) {
    [IO.File]::WriteAllText($Path, $Text)
    (Get-Item -LiteralPath $Path).LastWriteTime = (Get-Date).AddHours(-$AgeHours)
}

function Invoke-Pull($x, [switch]$Force) {
    if (-not $x.Repo -or -not $x.Claude) { throw 'refusing to run sync-pull without temp roots' }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:SyncPull, '-Root', $x.Repo, '-Claude', $x.Claude)
    if ($Force) { $a += '-Force' }
    $out = & $script:Ps @a 2>&1 | Out-String
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = $out }
}

Describe 'sync-pull.ps1 global scripts' {
    It 'keeps the repo''s newer heavy-lock.ps1 when the installed copy is older (push before pull), and says so' {
        $x = New-PullBox
        Set-File $x.RepoScript 'new' 0
        Set-File $x.Installed 'old' 24
        $r = Invoke-Pull $x
        $r.Code | Should Be 0
        [IO.File]::ReadAllText($x.RepoScript) | Should Be 'new'
        $r.Out | Should Match 'older'
    }
    It 'pulls an installed copy that is newer than the repo''s (an edit made in place)' {
        $x = New-PullBox
        Set-File $x.RepoScript 'repo' 24
        Set-File $x.Installed 'edited in place' 0
        Invoke-Pull $x | Out-Null
        [IO.File]::ReadAllText($x.RepoScript) | Should Be 'edited in place'
    }
    It 'pulls an older installed copy only with -Force' {
        $x = New-PullBox
        Set-File $x.RepoScript 'new' 0
        Set-File $x.Installed 'old' 24
        Invoke-Pull $x -Force | Out-Null
        [IO.File]::ReadAllText($x.RepoScript) | Should Be 'old'
    }
    It 'never brings in a script the repo does not track' {
        $x = New-PullBox
        Set-File $x.RepoScript 'new' 0
        Set-File (Join-Path $x.Claude 'scripts\apikey.cmd') 'secret' 0
        Invoke-Pull $x | Out-Null
        Test-Path (Join-Path $x.Repo 'scripts-global\apikey.cmd') | Should Be $false
    }
}
