# Pester 3.4 tests for hotfix worktrees (new-worktree.ps1 -Base main) and
# Contract E (setup-worktree.ps1), 2026-09-29.
# Run: Invoke-Pester -Script .\tests\worktree-contract-e.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$lib  = Join-Path $here '..\skills\worktree\scripts\Worktree.ps1'
if (Test-Path $lib) { . $lib }
. (Join-Path $here '_fixtures.ps1')

function Push-UpstreamCommit($F, [string]$Branch, [string]$File) {
    # Someone else pushed to $Branch on GitHub: advance origin behind dev's back.
    $other = Join-Path $F.Box ('up-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    & git clone -q -b $Branch $F.Origin $other 2>$null | Out-Null
    Add-Commit $other $File "upstream $Branch"
    G $other push -q origin $Branch
}

Describe 'New-ProjectWorktree -Base main (hotfixes)' {
    It 'branches from the latest origin/main, not develop, and does not track main' {
        $f = New-Layout
        Add-Commit $f.Repo 'dev-only.txt' 'develop work'
        G $f.Repo push -q origin develop
        Push-UpstreamCommit $f 'main' 'main-fix.txt'
        $r = New-ProjectWorktree -Project $f.Container -Branch 'fix/hot' -Base main
        $r.path | Should Be (Join-Path $f.Container 'fix-hot')
        (Invoke-Git $r.path rev-parse HEAD) | Should Be (Invoke-Git $f.Repo rev-parse origin/main)
        Test-Path (Join-Path $r.path 'main-fix.txt') | Should Be $true
        Test-Path (Join-Path $r.path 'dev-only.txt') | Should Be $false
        Test-Git $r.path config --get branch.fix/hot.merge | Should Be $false
    }
    It 'is not blocked by a diverged develop or by dev being off develop' {
        $f = New-Layout
        Add-Commit $f.Repo 'local.txt' 'local-only'
        Push-UpstreamCommit $f 'develop' 'up.txt'
        G $f.Repo switch -q -c feat/stray
        (New-ProjectWorktree -Project $f.Container -Branch 'fix/hot' -Base main).branch | Should Be 'fix/hot'
        (Invoke-Git $f.Repo branch --show-current) | Should Be 'feat/stray'
    }
    It 'still defaults to develop' {
        $f = New-Layout
        Add-Commit $f.Repo 'dev-only.txt' 'develop work'
        $r = New-ProjectWorktree -Project $f.Container -Branch 'feat/x'
        Test-Path (Join-Path $r.path 'dev-only.txt') | Should Be $true
    }
    It 'refuses any other base, and a repo with no main' {
        $f = New-Layout
        { New-ProjectWorktree -Project $f.Container -Branch 'fix/x' -Base release } | Should Throw
        $n = New-Layout
        G $n.Repo remote remove origin          # no origin/main either
        G $n.Repo branch -D main
        { New-ProjectWorktree -Project $n.Container -Branch 'fix/y' -Base main } | Should Throw 'main'
    }
    It 'new-worktree.ps1 passes -Base through (contract A)' {
        $f = New-Layout
        Add-Commit $f.Repo 'dev-only.txt' 'develop work'
        $script = Join-Path $here '..\skills\worktree\scripts\new-worktree.ps1'
        $out = & powershell -NoProfile -File $script -Project $f.Container -Branch 'fix/cli' -Base main 2>$null
        $LASTEXITCODE | Should Be 0
        $o = $out | ConvertFrom-Json
        Test-Path (Join-Path $o.path 'dev-only.txt') | Should Be $false
    }
}

Describe 'setup-worktree.ps1 (contract E)' {
    $script = Join-Path $here '..\skills\worktree\scripts\setup-worktree.ps1'
    function Invoke-Setup([string]$Path, [string]$Box, [string]$Extra = '') {
        # Raw process streams, as claude-custom (a Node process) sees them.
        $id = [guid]::NewGuid().ToString('N').Substring(0, 6)
        $err = Join-Path $Box "err-$id.txt"; $out = Join-Path $Box "out-$id.txt"
        # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
        # WaitForExit, not -Wait: PS 5.1's -Wait also waits for every process the
        # script started (a background child a manifest leaves running).
        $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -File `"$script`" -Path `"$Path`" $Extra" `
            -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -PassThru
        $null = $p.Handle      # keeps ExitCode readable after exit
        $p.WaitForExit()
        [pscustomobject]@{
            exit = $p.ExitCode
            out  = @(Get-Content $out | Where-Object { $_.Trim() })
            err  = @(Get-Content $err | Where-Object { $_.Trim() })
        }
    }
    function New-SetupLane([string]$Manifest, [string]$Name = 'proj') {
        $f = New-Layout -Name $Name
        if ($Manifest) {
            New-Item -ItemType Directory -Force (Join-Path $f.Repo '.claude-custom') | Out-Null
            [IO.File]::WriteAllText((Join-Path $f.Repo '.claude-custom\worktree-setup.json'), $Manifest)
        }
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/s').path
        [pscustomobject]@{ F = $f; Wt = $wt; Log = (Join-Path $f.Repo '.git\worktrees\feat-s\claude-setup.log') }
    }

    It 'with no manifest, does nothing and exits 0 with one JSON line' {
        $x = New-SetupLane $null
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 0
        $r.out.Count | Should Be 1
        $o = $r.out[0] | ConvertFrom-Json
        $o.manifest | Should Be $false
        $o.path | Should Be $x.Wt
        @($o.copied).Count | Should Be 0
    }
    It 'copies files and folders from dev as real copies, and keeps what the worktree already has' {
        $x = New-SetupLane '{"copy": [".env", "config/local.json", "certs/"]}' 'my proj'
        [IO.File]::WriteAllText((Join-Path $x.F.Repo '.env'), 'SECRET=1')
        New-Item -ItemType Directory -Force (Join-Path $x.F.Repo 'config'), (Join-Path $x.F.Repo 'certs\sub') | Out-Null
        [IO.File]::WriteAllText((Join-Path $x.F.Repo 'config\local.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $x.F.Repo 'certs\sub\a.pem'), 'pem')
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 0
        $o = $r.out[0] | ConvertFrom-Json
        @($o.copied) -join ',' | Should Be '.env,config/local.json,certs/'
        [IO.File]::ReadAllText((Join-Path $x.Wt '.env')) | Should Be 'SECRET=1'
        [IO.File]::ReadAllText((Join-Path $x.Wt 'certs\sub\a.pem')) | Should Be 'pem'
        ((Get-Item (Join-Path $x.Wt 'certs')).Attributes -band [IO.FileAttributes]::ReparsePoint) | Should Be 0
        [IO.File]::WriteAllText((Join-Path $x.Wt '.env'), 'CHANGED')          # a copy, not a link
        [IO.File]::ReadAllText((Join-Path $x.F.Repo '.env')) | Should Be 'SECRET=1'
        $again = (Invoke-Setup $x.Wt $x.F.Box).out[0] | ConvertFrom-Json          # safe to re-run
        @($again.kept) -join ',' | Should Be '.env,config/local.json,certs/'
        [IO.File]::ReadAllText((Join-Path $x.Wt '.env')) | Should Be 'CHANGED'
    }
    It 'runs the commands in order, in the worktree, with their output in the log, not on stdout' {
        $x = New-SetupLane '{"run": ["echo one> order.txt", "echo two>> order.txt", "echo chatty output"]}'
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 0
        $r.out.Count | Should Be 1
        $o = $r.out[0] | ConvertFrom-Json
        @($o.ran).Count | Should Be 3
        $o.log | Should Be $x.Log
        (@(Get-Content (Join-Path $x.Wt 'order.txt')) | ForEach-Object { $_.Trim() }) -join ',' | Should Be 'one,two'
        [IO.File]::ReadAllText($x.Log) | Should Match 'chatty output'
    }
    It 'stops at the first failing command: exit 1, one stderr line naming it' {
        $x = New-SetupLane '{"run": ["exit /b 3", "echo never> never.txt"]}'
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 1
        $r.out.Count | Should Be 0
        $r.err.Count | Should Be 1
        $r.err[0] | Should Match 'exit /b 3'
        Test-Path (Join-Path $x.Wt 'never.txt') | Should Be $false
    }
    It 'fails on a copy source missing from dev, before running anything' {
        $x = New-SetupLane '{"copy": [".env"], "run": ["echo ran> ran.txt"]}'
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 1
        $r.err[0] | Should Match '\.env'
        Test-Path (Join-Path $x.Wt 'ran.txt') | Should Be $false
    }
    It 'refuses copy paths that leave dev or the worktree' {
        foreach ($bad in '"../outside.txt"', '"C:/Windows/win.ini"', '"a/../../b"', '""') {
            $x = New-SetupLane ('{"copy": [' + $bad + ']}')
            $r = Invoke-Setup $x.Wt $x.F.Box
            $r.exit | Should Be 1
            $r.err.Count | Should Be 1
        }
    }
    It 'never copies a junction or symlink: a source containing one fails' {
        $x = New-SetupLane '{"copy": ["tools/"]}'
        $target = Join-Path $x.F.Box 'elsewhere'; New-Item -ItemType Directory -Force $target | Out-Null
        New-Item -ItemType Directory -Force (Join-Path $x.F.Repo 'tools') | Out-Null
        & cmd /c mklink /J (Join-Path $x.F.Repo 'tools\linked') $target | Out-Null
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 1
        $r.err[0] | Should Match 'link'
        Test-Path (Join-Path $x.Wt 'tools\linked') | Should Be $false
    }
    It 'rejects a manifest that is not valid JSON, or has an unknown key (a typo)' {
        foreach ($m in '{"copy": [".env"', '{"copies": [".env"]}', '{"run": "npm ci"}') {
            $x = New-SetupLane $m
            $r = Invoke-Setup $x.Wt $x.F.Box
            $r.exit | Should Be 1
            $r.err.Count | Should Be 1
        }
    }
    It 'refuses dev itself, a flat repo, and a folder that is not a worktree top' {
        $x = New-SetupLane '{"copy": []}'
        (Invoke-Setup $x.F.Repo $x.F.Box).exit | Should Be 1
        $sub = Join-Path $x.Wt 'src'; New-Item -ItemType Directory $sub | Out-Null
        (Invoke-Setup $sub $x.F.Box).exit | Should Be 1
        $flat = New-Layout -Flat
        (Invoke-Setup $flat.Repo $flat.Box).exit | Should Be 1
    }

    # --- Review round 1 (Dexter F1-F7, Miguel I1-I5, S2-S5, 2026-09-30) ---

    It 'a folder copy that failed partway is completed by the next run, not kept half empty (Dexter F1, Miguel I2)' {
        $x = New-SetupLane '{"copy": ["data/"]}'
        New-Item -ItemType Directory -Force (Join-Path $x.F.Repo 'data') | Out-Null
        foreach ($n in 'a-first.txt', 'b-locked.txt', 'c-last.txt') { [IO.File]::WriteAllText((Join-Path $x.F.Repo "data\$n"), $n) }
        $fs = [IO.File]::Open((Join-Path $x.F.Repo 'data\b-locked.txt'), 'Open', 'ReadWrite', 'None')
        try { $r1 = Invoke-Setup $x.Wt $x.F.Box } finally { $fs.Dispose() }
        $r1.exit | Should Be 1
        $r1.err[0] | Should Match 'data/'                       # names the entry (Dexter F5)
        $r1.err[0] | Should Match 'claude-setup\.log'           # and the log
        $r2 = Invoke-Setup $x.Wt $x.F.Box
        $r2.exit | Should Be 0
        foreach ($n in 'a-first.txt', 'b-locked.txt', 'c-last.txt') { [IO.File]::ReadAllText((Join-Path $x.Wt "data\$n")) | Should Be $n }
        @(Get-ChildItem (Join-Path $x.Wt 'data') -Filter '*setup-tmp*').Count | Should Be 0
    }
    It 'a folder entry fills a folder the worktree already has, never overwriting (Dexter F2)' {
        $f = New-Layout
        New-Item -ItemType Directory -Force (Join-Path $f.Repo 'certs') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'certs\.gitkeep'), '')
        G $f.Repo add -f certs/.gitkeep
        G $f.Repo commit -q -m 'track certs'
        [IO.File]::WriteAllText((Join-Path $f.Repo 'certs\dev.pem'), 'pem')
        New-Item -ItemType Directory -Force (Join-Path $f.Repo 'config'), (Join-Path $f.Repo '.claude-custom') | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Repo 'config\local.json'), 'local')
        [IO.File]::WriteAllText((Join-Path $f.Repo 'config\secrets.json'), 'secrets')
        [IO.File]::WriteAllText((Join-Path $f.Repo '.claude-custom\worktree-setup.json'), '{"copy": ["certs/", "config/local.json", "config/"]}')
        $wt = (New-ProjectWorktree -Project $f.Container -Branch 'feat/s').path
        (Invoke-Setup $wt $f.Box).exit | Should Be 0
        [IO.File]::ReadAllText((Join-Path $wt 'certs\dev.pem')) | Should Be 'pem'
        [IO.File]::ReadAllText((Join-Path $wt 'config\secrets.json')) | Should Be 'secrets'
        [IO.File]::ReadAllText((Join-Path $wt 'config\local.json')) | Should Be 'local'
    }
    It 'refuses a link above the entry in dev, and a link already at the destination (Dexter F4, Miguel I4)' {
        $x = New-SetupLane '{"copy": ["shared/api.key"]}'
        $outside = Join-Path $x.F.Box 'outside'; New-Item -ItemType Directory -Force $outside | Out-Null
        [IO.File]::WriteAllText((Join-Path $outside 'api.key'), 'not in dev')
        & cmd /c mklink /J (Join-Path $x.F.Repo 'shared') $outside | Out-Null
        $r = Invoke-Setup $x.Wt $x.F.Box
        $r.exit | Should Be 1
        $r.err[0] | Should Match 'link'
        Test-Path (Join-Path $x.Wt 'shared') | Should Be $false

        $y = New-SetupLane '{"copy": [".venv/"]}'
        New-Item -ItemType Directory -Force (Join-Path $y.F.Repo '.venv') | Out-Null
        [IO.File]::WriteAllText((Join-Path $y.F.Repo '.venv\a.txt'), 'a')
        $elsewhere = Join-Path $y.F.Box 'elsewhere'; New-Item -ItemType Directory -Force $elsewhere | Out-Null
        & cmd /c mklink /J (Join-Path $y.Wt '.venv') $elsewhere | Out-Null
        $r = Invoke-Setup $y.Wt $y.F.Box
        $r.exit | Should Be 1
        $r.err[0] | Should Match 'link'
        Test-Path (Join-Path $elsewhere 'a.txt') | Should Be $false        # never wrote through the link
    }
    It 'refuses every way out of dev, even when the target exists (Miguel I3, I4)' {
        foreach ($bad in '../outside.txt', '.. /outside.txt', 'a/../../outside.txt', 'x:stream', '\\\\server\\share\\f') {
            $x = New-SetupLane ('{"copy": [' + (ConvertTo-Json $bad) + ']}')
            [IO.File]::WriteAllText((Join-Path $x.F.Container 'outside.txt'), 'outside')   # exists, so only the guard can refuse
            $r = Invoke-Setup $x.Wt $x.F.Box
            $r.exit | Should Be 1
            $r.err.Count | Should Be 1
            Test-Path (Join-Path $x.Wt 'outside.txt') | Should Be $false
        }
    }
    It 'a command that leaves a background child holding its output does not hold setup (Dexter F3)' {
        $x = New-SetupLane '{"run": ["start \"\" /b ping -n 21 127.0.0.1", "echo after> after.txt"]}'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $r = Invoke-Setup $x.Wt $x.F.Box
            $sw.ElapsedMilliseconds | Should BeLessThan 12000
            $r.exit | Should Be 0
            Test-Path (Join-Path $x.Wt 'after.txt') | Should Be $true
        } finally {
            Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" | Where-Object { $_.CommandLine -match '-n 21 127\.0\.0\.1' } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        }
    }
    It 'a command that runs too long is killed with its children, and setup fails (Dexter F3, Miguel I1)' {
        $x = New-SetupLane '{"run": ["ping -n 31 127.0.0.1"]}'
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-Setup $x.Wt $x.F.Box '-CommandTimeoutSeconds 2'
        $sw.ElapsedMilliseconds | Should BeLessThan 15000
        $r.exit | Should Be 1
        $r.err[0] | Should Match 'timed out'
        @(Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" | Where-Object { $_.CommandLine -match '-n 31 127\.0\.0\.1' }).Count | Should Be 0
    }
    It 'a command reading stdin gets end of input, not a hang (Miguel I5)' {
        $x = New-SetupLane '{"run": ["sort", "echo done> done.txt"]}'     # sort reads stdin to its end
        $r = Invoke-Setup $x.Wt $x.F.Box '-CommandTimeoutSeconds 20'
        $r.exit | Should Be 0
        Test-Path (Join-Path $x.Wt 'done.txt') | Should Be $true
    }
    It 'the log keeps a failing command''s stderr and a FAILED line (Miguel I5, S2)' {
        $x = New-SetupLane '{"run": ["echo boom-on-stderr 1>&2 & exit /b 4"]}'
        (Invoke-Setup $x.Wt $x.F.Box).exit | Should Be 1
        $log = [IO.File]::ReadAllText($x.Log)
        $log | Should Match 'boom-on-stderr'
        $log | Should Match 'FAILED'
    }

    # --- claude-custom #238 (2026-12-06): on Node 26, electron's postinstall
    # stops after the zip's first entry and exits 0, so `npm ci` "succeeds"
    # with node_modules\electron\dist holding only LICENSES.chromium.html.

    function New-ElectronCache([string]$Box, [string]$Version = '33.4.11', [string]$Arch = 'x64') {
        # electron's download cache, as @electron/get lays it out: <root>\<hash>\electron-v<version>-win32-<arch>.zip
        # (the test machine's node is x64; another arch comes from npm_config_arch).
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $src = Join-Path $Box ('zip-src-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Force $src | Out-Null
        foreach ($n in 'LICENSES.chromium.html', 'electron.exe', 'resources.pak', 'electron.d.ts') { [IO.File]::WriteAllText((Join-Path $src $n), $n) }
        [IO.File]::WriteAllText((Join-Path $src 'version'), $Version)
        $root = Join-Path $Box 'electron cache'; $hashDir = Join-Path $root '4b092cc6'
        New-Item -ItemType Directory -Force $hashDir | Out-Null
        $zip = Join-Path $hashDir "electron-v$Version-win32-$Arch.zip"
        [IO.Compression.ZipFile]::CreateFromDirectory($src, $zip)
        [pscustomobject]@{ Root = $root; Zip = $zip }
    }
    function Invoke-SetupWithCache([string]$Path, [string]$Box, [string]$CacheRoot, [hashtable]$Env = @{}) {
        # electron_config_cache is electron's own cache override; the child
        # inherits it and any -Env (electron's and npm's switches), all restored after.
        $all = @{ electron_config_cache = $CacheRoot } + $Env
        $old = @{}
        foreach ($k in $all.Keys) { $old[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $all[$k]) }
        try { Invoke-Setup $Path $Box } finally { foreach ($k in $old.Keys) { [Environment]::SetEnvironmentVariable($k, $old[$k]) } }
    }
    function Write-WtFile([string]$Wt, [string]$Rel, [string]$Text) {
        # An exact file in the worktree (no newline added), for electron states cmd's echo can't write.
        $p = Join-Path $Wt $Rel
        New-Item -ItemType Directory -Force (Split-Path $p -Parent) | Out-Null
        [IO.File]::WriteAllText($p, $Text)
    }
    function Set-ElectronState([string]$Wt, [string]$Version = '33.4.11', [string]$DistVersion, [string]$PathTxt, [switch]$Exe) {
        Write-WtFile $Wt 'node_modules\electron\package.json' ('{"name":"electron","version":"' + $Version + '"}')
        Write-WtFile $Wt 'node_modules\electron\dist\LICENSES.chromium.html' 'partial'
        if ($Exe) { Write-WtFile $Wt 'node_modules\electron\dist\electron.exe' 'real' }
        if ($DistVersion) { Write-WtFile $Wt 'node_modules\electron\dist\version' $DistVersion }
        if ($PathTxt) { Write-WtFile $Wt 'node_modules\electron\path.txt' $PathTxt }
    }
    # What `npm ci` leaves on Node 26: the package, and dist\ with only the zip's first entry.
    $brokenNpmCi = '{"run": ["mkdir node_modules\\electron\\dist", "echo {\"version\":\"33.4.11\"}> node_modules\\electron\\package.json", "echo partial> node_modules\\electron\\dist\\LICENSES.chromium.html"]}'

    It 'after the run commands, unpacks electron''s cached zip with tar.exe when dist\ has no electron.exe (claude-custom #238)' {
        $x = New-SetupLane $brokenNpmCi
        $c = New-ElectronCache $x.F.Box
        $r = Invoke-SetupWithCache $x.Wt $x.F.Box $c.Root
        $r.exit | Should Be 0
        $o = $r.out[0] | ConvertFrom-Json
        $o.electronUnpacked | Should Be $c.Zip
        $pkg = Join-Path $x.Wt 'node_modules\electron'
        [IO.File]::ReadAllText((Join-Path $pkg 'dist\electron.exe')) | Should Be 'electron.exe'
        [IO.File]::ReadAllText((Join-Path $pkg 'dist\version')) | Should Be '33.4.11'
        [IO.File]::ReadAllText((Join-Path $pkg 'dist\LICENSES.chromium.html')) | Should Be 'LICENSES.chromium.html'
        [IO.File]::ReadAllText((Join-Path $pkg 'path.txt')) | Should BeExactly 'electron.exe'     # install.js compares it exactly
        [IO.File]::ReadAllText((Join-Path $pkg 'electron.d.ts')) | Should Be 'electron.d.ts'      # moved up, as install.js does (Miguel S1)
        Test-Path (Join-Path $pkg 'dist\electron.d.ts') | Should Be $false
        [IO.File]::ReadAllText($x.Log) | Should Match 'electron-v33\.4\.11-win32-x64\.zip'
    }
    It 'fails, naming electron.exe and the zip it looked for, when the cache has no matching zip (claude-custom #238)' {
        $x = New-SetupLane $brokenNpmCi
        $c = New-ElectronCache $x.F.Box -Version '32.0.0'
        $r = Invoke-SetupWithCache $x.Wt $x.F.Box $c.Root
        $r.exit | Should Be 1
        $r.err.Count | Should Be 1
        $r.err[0] | Should Match 'electron\.exe'
        $r.err[0] | Should Match 'electron-v33\.4\.11-win32-x64\.zip'
        Test-Path (Join-Path $x.Wt 'node_modules\electron\dist\electron.exe') | Should Be $false
    }
    It 'leaves a working electron, and a project without electron, alone (claude-custom #238)' {
        # "Working" is install.js's own isInstalled(): dist\version, path.txt and the exe.
        $x = New-SetupLane '{"run": ["echo npm ci"]}'
        Set-ElectronState $x.Wt -DistVersion 'v33.4.11' -PathTxt 'electron.exe' -Exe
        $c = New-ElectronCache $x.F.Box
        $r = Invoke-SetupWithCache $x.Wt $x.F.Box $c.Root
        $r.exit | Should Be 0
        ($r.out[0] | ConvertFrom-Json).electronUnpacked | Should BeNullOrEmpty
        [IO.File]::ReadAllText((Join-Path $x.Wt 'node_modules\electron\dist\electron.exe')) | Should Be 'real'
        $y = New-SetupLane '{"run": ["echo npm ci"]}'
        $r = Invoke-SetupWithCache $y.Wt $y.F.Box $c.Root
        $r.exit | Should Be 0
        ($r.out[0] | ConvertFrom-Json).electronUnpacked | Should BeNullOrEmpty
    }

    # --- PR #56 round 1 (Dexter F1, F4, F5) ---

    It 'repairs an install that has electron.exe but no path.txt, or a dist\version of another version (Dexter F1)' {
        # A tar cut off mid-way leaves electron.exe; install.js would call that broken, so setup must too.
        foreach ($state in @{ Exe = $true }, @{ Exe = $true; DistVersion = '32.0.0'; PathTxt = 'electron.exe' }) {
            $x = New-SetupLane '{"run": ["echo npm ci"]}'
            Set-ElectronState $x.Wt @state
            $c = New-ElectronCache $x.F.Box
            $r = Invoke-SetupWithCache $x.Wt $x.F.Box $c.Root
            $r.exit | Should Be 0
            ($r.out[0] | ConvertFrom-Json).electronUnpacked | Should Be $c.Zip
            $pkg = Join-Path $x.Wt 'node_modules\electron'
            [IO.File]::ReadAllText((Join-Path $pkg 'dist\version')) | Should Be '33.4.11'
            [IO.File]::ReadAllText((Join-Path $pkg 'dist\electron.exe')) | Should Be 'electron.exe'
            [IO.File]::ReadAllText((Join-Path $pkg 'path.txt')) | Should BeExactly 'electron.exe'
        }
    }
    It 'a zip tar cannot unpack leaves no state the next run calls installed, and no unpack folder (Dexter F1)' {
        $x = New-SetupLane '{"run": ["echo npm ci"]}'
        Set-ElectronState $x.Wt -PathTxt 'electron.exe'
        $bad = New-ElectronCache $x.F.Box
        [IO.File]::WriteAllText($bad.Zip, 'not a zip')
        $r = Invoke-SetupWithCache $x.Wt $x.F.Box $bad.Root
        $r.exit | Should Be 1
        $r.err.Count | Should Be 1                                  # Miguel S1: one line, naming tar and the log
        $r.err[0] | Should Match 'tar'
        $r.err[0] | Should Match 'claude-setup\.log'
        $pkg = Join-Path $x.Wt 'node_modules\electron'
        Test-Path (Join-Path $pkg 'path.txt') | Should Be $false
        Test-Path (Join-Path $pkg 'dist\electron.exe') | Should Be $false
        @(Get-ChildItem $pkg -Directory | Where-Object { $_.Name -ne 'dist' }).Count | Should Be 0
        Remove-Item -Recurse -Force $bad.Root
        $c = New-ElectronCache $x.F.Box
        (Invoke-SetupWithCache $x.Wt $x.F.Box $c.Root).exit | Should Be 0
        [IO.File]::ReadAllText((Join-Path $pkg 'path.txt')) | Should BeExactly 'electron.exe'
    }
    It 'ELECTRON_SKIP_BINARY_DOWNLOAD or ELECTRON_OVERRIDE_DIST_PATH means no binary here on purpose: no repair, exit 0, and the JSON says so (Dexter F4, Miguel M2)' {
        $x = New-SetupLane $brokenNpmCi
        $r = Invoke-SetupWithCache $x.Wt $x.F.Box (Join-Path $x.F.Box 'empty cache') @{ ELECTRON_SKIP_BINARY_DOWNLOAD = '1' }
        $r.exit | Should Be 0
        $o = $r.out[0] | ConvertFrom-Json
        $o.electronUnpacked | Should BeNullOrEmpty
        $o.electronSkipped | Should Be $true
        $z = New-SetupLane $brokenNpmCi                        # Miguel M2: a binary kept elsewhere on purpose
        $r = Invoke-SetupWithCache $z.Wt $z.F.Box (Join-Path $z.F.Box 'empty cache') @{ ELECTRON_OVERRIDE_DIST_PATH = (Join-Path $z.F.Box 'my electron') }
        $r.exit | Should Be 0
        $o = $r.out[0] | ConvertFrom-Json
        $o.electronUnpacked | Should BeNullOrEmpty
        $o.electronSkipped | Should Be $true
        $y = New-SetupLane '{"run": ["echo npm ci"]}'          # no electron at all: nothing skipped
        ((Invoke-SetupWithCache $y.Wt $y.F.Box (Join-Path $y.F.Box 'empty cache') @{ ELECTRON_SKIP_BINARY_DOWNLOAD = '1' }).out[0] | ConvertFrom-Json).electronSkipped | Should Be $false
    }
    It 'takes the zip''s arch the way install.js does: npm_config_arch, else node''s process.arch (Dexter F5)' {
        $x = New-SetupLane $brokenNpmCi
        $c = New-ElectronCache $x.F.Box -Arch 'ia32'
        $r = Invoke-SetupWithCache $x.Wt $x.F.Box $c.Root @{ npm_config_arch = 'ia32' }
        $r.exit | Should Be 0
        ($r.out[0] | ConvertFrom-Json).electronUnpacked | Should Be $c.Zip
    }
}

Describe 'Stop-ProcessTree under ErrorActionPreference Stop (setup-worktree.ps1 sets it)' {
    It 'does not throw when taskkill writes to stderr, so the caller''s "timed out" is what gets reported' {
        # taskkill says "ERROR: ... could not be terminated" when a child (e.g. conhost) goes
        # first; PS 5.1 turned that stderr line into a terminating error that hid "timed out".
        $ErrorActionPreference = 'Stop'
        { Stop-ProcessTree 999999 } | Should Not Throw
    }
}

Describe 'Read-SetupManifest (Dexter F6, Miguel S5, S8)' {
    function Write-Manifest([string]$Text, [switch]$Bom) {
        $p = Join-Path $TestDrive ('m-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.json')
        [IO.File]::WriteAllText($p, $Text, (New-Object System.Text.UTF8Encoding($Bom.IsPresent)))
        $p
    }
    It 'reads copy and run lists, a single-element list, and a file with a BOM' {
        $m = Read-SetupManifest (Write-Manifest '{"copy": [".env"], "run": ["npm ci", "npm test"]}' -Bom)
        @($m.copy) -join ',' | Should Be '.env'
        @($m.run).Count | Should Be 2
        @((Read-SetupManifest (Write-Manifest '{}')).run).Count | Should Be 0
    }
    It 'rejects anything but an object of string lists, and blank entries' {
        foreach ($t in 'true', '5', '[1]', '"s"', 'null', '{"run": ["  "]}', '{"copy": [""]}', '{"copy": [[".env"]]}', '{"run": [3]}', '{"copies": []}') {
            $p = Write-Manifest $t
            { Read-SetupManifest $p } | Should Throw (Split-Path $p -Leaf)     # a refusal that names the manifest
        }
    }
}

Describe 'New-ProjectWorktree -Base main: which main (Dexter F7)' {
    It 'uses the remote main even when a local branch is called origin/main' {
        $f = New-Layout
        Add-Commit $f.Repo 'dev-only.txt' 'develop work'
        G $f.Repo branch origin/main develop                    # a stray local branch with that name
        $r = New-ProjectWorktree -Project $f.Container -Branch 'fix/amb' -Base main
        (Invoke-Git $r.path rev-parse HEAD) | Should Be (Invoke-Git $f.Repo rev-parse refs/remotes/origin/main)
    }
    It 'refuses to fall back to a stale local main when the remote has none' {
        $f = New-Layout
        & git -C $f.Origin symbolic-ref HEAD refs/heads/develop 2>$null | Out-Null
        G $f.Repo push -q origin --delete main
        { New-ProjectWorktree -Project $f.Container -Branch 'fix/stale' -Base main } | Should Throw 'origin'
    }
}
