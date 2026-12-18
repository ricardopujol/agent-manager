# Pester 3.4 tests for scripts/hook-sync-agent.ps1 (the PostToolUse sync hook).
# Runs the real script in a child process with a fake USERPROFILE and a temp
# repo (AGENT_SYNC_REPO_BASE), feeding it the hook JSON on stdin.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$hook = Join-Path $here '..\scripts\hook-sync-agent.ps1'

function New-HookSandbox {
    $box = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
    $home_ = Join-Path $box 'home'
    $repo = Join-Path $box 'agent-creator'
    foreach ($d in "$home_\.claude\agents", "$home_\.claude\skills", "$repo\agents", "$repo\agents-for-review", "$repo\skills-for-review") {
        New-Item -ItemType Directory -Force $d | Out-Null
    }
    & git init -q $repo 2>$null | Out-Null
    [IO.File]::WriteAllText((Join-Path $repo 'seed.txt'), 'x')
    & git -C $repo add -A 2>$null | Out-Null
    & git -C $repo -c user.email=t@t -c user.name=t commit -q -m seed 2>$null | Out-Null
    & git -C $repo config user.email t@t
    & git -C $repo config user.name t
    [pscustomobject]@{ Box = $box; Home = $home_; Repo = $repo }
}

function Invoke-Hook($Sandbox, [string]$FilePath) {
    $json = @{ tool_name = 'Write'; tool_input = @{ file_path = $FilePath } } | ConvertTo-Json -Compress
    $in = Join-Path $Sandbox.Box 'stdin.json'; [IO.File]::WriteAllText($in, $json)
    $out = Join-Path $Sandbox.Box 'stdout.txt'
    $oldProfile = $env:USERPROFILE; $oldBase = $env:AGENT_SYNC_REPO_BASE
    try {
        $env:USERPROFILE = $Sandbox.Home; $env:AGENT_SYNC_REPO_BASE = $Sandbox.Repo
        # One quoted string: PS 5.1's Start-Process doesn't quote array arguments, so a path with a space would split.
        $p = Start-Process -FilePath powershell -ArgumentList "-NoProfile -NonInteractive -File `"$hook`"" `
            -RedirectStandardInput $in -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
    } finally { $env:USERPROFILE = $oldProfile; $env:AGENT_SYNC_REPO_BASE = $oldBase }
    [pscustomobject]@{ Exit = $p.ExitCode; Out = ((Get-Content $out -ErrorAction SilentlyContinue) -join "`n") }
}

Describe 'hook-sync-agent path matching' {
    It 'does not treat agents-for-review\ as agents\ (Dexter F1 / Miguel F1)' {
        $s = New-HookSandbox
        $f = Join-Path $s.Repo 'agents-for-review\README.md'; [IO.File]::WriteAllText($f, 'staging')
        $r = Invoke-Hook $s $f
        $r.Out | Should Not Match 'AGENT_SYNC'
        @(Get-ChildItem -Recurse -Force (Join-Path $s.Home '.claude')).Where({ -not $_.PSIsContainer }).Count | Should Be 0
        @(Get-ChildItem (Join-Path $s.Home '.claude\agents') -Force).Count | Should Be 0
    }
    It 'does not treat skills-for-review\ as skills\' {
        $s = New-HookSandbox
        $f = Join-Path $s.Repo 'skills-for-review\x.md'; [IO.File]::WriteAllText($f, 'staging')
        (Invoke-Hook $s $f).Out | Should Not Match 'AGENT_SYNC'
        @(Get-ChildItem (Join-Path $s.Home '.claude\skills') -Force).Count | Should Be 0
    }
    It 'mirrors a real agent edit to ~/.claude and commits only that file' {
        $s = New-HookSandbox
        [IO.File]::WriteAllText((Join-Path $s.Repo 'untracked-wip.txt'), 'wip')
        $f = Join-Path $s.Repo 'agents\nova.md'; [IO.File]::WriteAllText($f, 'agent')
        $r = Invoke-Hook $s $f
        $r.Out | Should Match 'AGENT_SYNCED: nova\.md'
        [IO.File]::ReadAllText((Join-Path $s.Home '.claude\agents\nova.md')) | Should Be 'agent'
        (& git -C $s.Repo log -1 --format=%s) | Should Be 'sync: nova.md (repo->claude)'
        (& git -C $s.Repo status --porcelain) -join ' ' | Should Match 'untracked-wip\.txt'
    }
    It 'handles bracketed folder names literally (no wildcard)' {
        $s = New-HookSandbox
        $d = Join-Path $s.Repo 'agents\v[2]'; New-Item -ItemType Directory -Force $d | Out-Null
        $f = Join-Path $d 'a.md'; [IO.File]::WriteAllText($f, 'bracket')
        (Invoke-Hook $s $f).Out | Should Match 'AGENT_SYNCED'
        [IO.File]::ReadAllText((Join-Path $s.Home '.claude\agents\v[2]\a.md')) | Should Be 'bracket'
    }
}

Describe 'hook-sync-agent git reporting' {
    It 'says so instead of AGENT_SYNCED when the repo is mid-merge (nothing committed)' {
        $s = New-HookSandbox
        [IO.File]::WriteAllText((Join-Path $s.Repo '.git\MERGE_HEAD'), ((& git -C $s.Repo rev-parse HEAD) -join ''))
        $f = Join-Path $s.Repo 'agents\a.md'; [IO.File]::WriteAllText($f, 'x')
        $r = Invoke-Hook $s $f
        $r.Out | Should Match 'AGENT_SYNC_NOT_COMMITTED'
        (& git -C $s.Repo log -1 --format=%s) | Should Be 'seed'
    }
    It 'reports a failed push (no upstream) instead of claiming success' {
        $s = New-HookSandbox
        $f = Join-Path $s.Repo 'agents\a.md'; [IO.File]::WriteAllText($f, 'x')
        $r = Invoke-Hook $s $f
        $r.Out | Should Match 'push failed'
        $r.Exit | Should Be 0
    }
}
