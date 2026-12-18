# Pester 3.4 tests for skills/sync-docs/scripts/SyncDocs.ps1
# Run: Invoke-Pester -Script .\tests\sync-docs.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.

$here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$scripts = Join-Path $here '..\skills\sync-docs\scripts'
$lib     = Join-Path $scripts 'SyncDocs.ps1'
if (Test-Path $lib) { . $lib }

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Dash      = [string][char]0x2014
$G         = $SyncDocsGlyph

function New-TestProject {
    param([string]$Name = 'alien-tv', [switch]$NoDocs)
    $root = Join-Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))) $Name
    New-Item -ItemType Directory -Force $root | Out-Null
    if (-not $NoDocs) { New-Item -ItemType Directory -Force (Join-Path $root 'documentation\handoffs') | Out-Null }
    return $root
}

function New-Vault {
    $v = Join-Path $TestDrive ('vault-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force $v | Out-Null
    return $v
}

function Set-Doc {
    param([string]$Root, [string]$Relative, [string]$Text)
    $path = Join-Path (Join-Path $Root 'documentation') $Relative
    $dir = Split-Path $path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    [IO.File]::WriteAllText($path, $Text, $Utf8NoBom)
    return $path
}

function Get-Fm([string]$Text) {
    # Test-side reader: tags / related items, raw frontmatter, body.
    $m = [regex]::Match($Text, '(?s)^---\r?\n(.*?)\r?\n---\r?\n(.*)$')
    $fm = $m.Groups[1].Value
    $tags = @(); $rel = @(); $cur = $null
    foreach ($l in ($fm -split '\r?\n')) {
        if ($l -match '^(\w[\w-]*):') { $cur = $Matches[1]; continue }
        if ($l -match '^\s*-\s*"?(.+?)"?\s*$') { if ($cur -eq 'tags') { $tags += $Matches[1] } elseif ($cur -eq 'related') { $rel += $Matches[1] } }
    }
    return @{ tags = $tags; related = $rel; raw = $fm; body = $m.Groups[2].Value }
}

function Get-NotePath([string]$Vault, [string]$Project, [string]$Doc) { Join-Path $Vault "$Project\$Project $Dash $Doc.md" }

# ---------------------------------------------------------------- naming

Describe 'Get-DocsName' {
    It 'falls back to the folder name, uppercased, separators stripped' {
        Get-DocsName -ProjectRoot (New-TestProject 'alien-tv') | Should BeExactly 'ALIENTV'
        Get-DocsName -ProjectRoot (New-TestProject 'sound_lib v2') | Should BeExactly 'SOUNDLIBV2'
    }
    It 'uses the existing build log name when it differs from the folder (audio-project -> MELODY)' {
        $root = New-TestProject 'audio-project'
        Set-Doc $root 'MELODY_BUILD_LOG.md' 'x' | Out-Null
        Get-DocsName -ProjectRoot $root | Should BeExactly 'MELODY'
    }
    It 'keeps underscores that are part of the existing name (sfx-linux -> SOUND_LIB)' {
        $root = New-TestProject 'sfx-linux'
        Set-Doc $root 'SOUND_LIB_BUILD_LOG.md' 'x' | Out-Null
        Get-DocsName -ProjectRoot $root | Should BeExactly 'SOUND_LIB'
    }
    It 'refuses to guess between two build logs' {
        $root = New-TestProject
        Set-Doc $root 'A_BUILD_LOG.md' 'x' | Out-Null; Set-Doc $root 'B_BUILD_LOG.md' 'x' | Out-Null
        { Get-DocsName -ProjectRoot $root } | Should Throw
    }
}

Describe 'Resolve-ProjectRoot' {
    It 'maps a git worktree without docs to the main checkout that has them' {
        $base = Join-Path $TestDrive ('git-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $base 'proj'
        New-Item -ItemType Directory -Force (Join-Path $main 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'documentation\PROJ_BUILD_LOG.md'), 'x')
        [IO.File]::WriteAllText((Join-Path $main 'readme.txt'), 'x')
        git -C $main init -q 2>$null | Out-Null
        git -C $main add readme.txt 2>$null | Out-Null
        git -C $main -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        $wt = Join-Path $base 'proj-wt'
        git -C $main worktree add -q $wt -b wt 2>$null | Out-Null
        Test-Path (Join-Path $wt 'documentation') | Should Be $false
        Resolve-ProjectRoot -Path $wt | Should Be ([IO.Path]::GetFullPath($main))
    }
    It 'maps a worktree whose documentation/ holds only tracked files (README) to the main checkout' {
        $base = Join-Path $TestDrive ('git-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $base 'proj\dev'
        New-Item -ItemType Directory -Force (Join-Path $main 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'documentation\README.md'), 'tracked index')
        [IO.File]::WriteAllText((Join-Path $main '.gitignore'), "documentation/*`n!documentation/README.md`n")
        git -C $main init -q 2>$null | Out-Null
        git -C $main add -A 2>$null | Out-Null
        git -C $main -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'documentation\PROJ_BUILD_LOG.md'), 'living, gitignored')
        $wt = Join-Path $base 'proj\feat-a'
        git -C $main worktree add -q $wt -b feat/a 2>$null | Out-Null
        Test-Path (Join-Path $wt 'documentation\README.md') | Should Be $true    # the worktree HAS a documentation/ folder
        Resolve-ProjectRoot -Path $wt | Should Be ([IO.Path]::GetFullPath($main))
    }
    It 'keeps a sub-project inside a bigger (non-worktree) repo as its own root (Dexter F1)' {
        $mono = Join-Path $TestDrive ('mono-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Force (Join-Path $mono 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $mono 'documentation\README.md'), 'repo docs')
        $sub = Join-Path $mono 'tools\newproj'
        New-Item -ItemType Directory -Force (Join-Path $sub 'documentation') | Out-Null
        git -C $mono init -q 2>$null | Out-Null
        git -C $mono add -A 2>$null | Out-Null
        git -C $mono -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        Resolve-ProjectRoot -Path $sub | Should Be $sub
    }
    It 'sees a worktree''s own build log from a subfolder of it (Dexter F2)' {
        $base = Join-Path $TestDrive ('git-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $base 'p\dev'
        New-Item -ItemType Directory -Force (Join-Path $main 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'readme.txt'), 'x')
        git -C $main init -q 2>$null | Out-Null
        git -C $main add readme.txt 2>$null | Out-Null
        git -C $main -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        $wt = Join-Path $base 'p\feat-a'
        git -C $main worktree add -q $wt -b feat/a 2>$null | Out-Null
        New-Item -ItemType Directory -Force (Join-Path $wt 'documentation'), (Join-Path $wt 'src') | Out-Null
        [IO.File]::WriteAllText((Join-Path $wt 'documentation\FEAT_BUILD_LOG.md'), 'own log')
        Resolve-ProjectRoot -Path (Join-Path $wt 'src') | Should Be ([IO.Path]::GetFullPath($wt))
    }
    It 'keeps a sub-project with its own build log inside a worktree as its own root' {
        $base = Join-Path $TestDrive ('git-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $base 'p\dev'
        New-Item -ItemType Directory -Force (Join-Path $main 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'documentation\P_BUILD_LOG.md'), 'main log')
        [IO.File]::WriteAllText((Join-Path $main 'readme.txt'), 'x')
        git -C $main init -q 2>$null | Out-Null
        git -C $main add readme.txt 2>$null | Out-Null
        git -C $main -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        $wt = Join-Path $base 'p\feat-a'
        git -C $main worktree add -q $wt -b feat/a 2>$null | Out-Null
        $sub = Join-Path $wt 'tools\sub'
        New-Item -ItemType Directory -Force (Join-Path $sub 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $sub 'documentation\SUB_BUILD_LOG.md'), 'sub log')
        Resolve-ProjectRoot -Path $sub | Should Be $sub
    }
    It 'maps a worktree to a main checkout whose docs have no build log yet (Dexter F3)' {
        $base = Join-Path $TestDrive ('git-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $base 'p\dev'
        New-Item -ItemType Directory -Force (Join-Path $main 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'documentation\README.md'), 'tracked index')
        git -C $main init -q 2>$null | Out-Null
        git -C $main add -A 2>$null | Out-Null
        git -C $main -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        $wt = Join-Path $base 'p\feat-a'
        git -C $main worktree add -q $wt -b feat/a 2>$null | Out-Null
        Resolve-ProjectRoot -Path $wt | Should Be ([IO.Path]::GetFullPath($main))
    }
    It 'returns a folder that has its own docs unchanged' {
        $root = New-TestProject
        Resolve-ProjectRoot -Path $root | Should Be $root
    }
}

Describe 'Get-DocType' {
    $cases = @{
        'FOO_BUILD_LOG.md' = 'build-log'; 'FOO_HISTORY.md' = 'build-history'; 'FOO_PLAN.md' = 'project-plan'
        'FOO_VISUAL_STYLE.md' = 'visual-style'; 'FOO_UI_DESIGN.md' = 'ui-design'; 'FOO_API.md' = 'api'
        'README.md' = 'index'; 'handoffs\HANDOFF-B.md' = 'handoff'; 'handoffs\CURRENT.md' = 'handoff'
        'NOTES.md' = 'doc'; 'adr\0003-sqlite.md' = 'doc'
    }
    foreach ($k in $cases.Keys) {
        It "classifies $k as $($cases[$k])" { Get-DocType -RelativePath $k | Should BeExactly $cases[$k] }
    }
}

# ---------------------------------------------------------------- encoding

Describe 'Read-DocText' {
    It 'refuses a file that is not valid UTF-8 instead of corrupting it' {
        $root = New-TestProject
        $path = Join-Path $root 'documentation\ALIENTV_BUILD_LOG.md'
        $bytes = [byte[]](0x23, 0x20, 0x63, 0x61, 0x66, 0xE9, 0x0A)   # "# caf" + cp1252 e-acute
        [IO.File]::WriteAllBytes($path, $bytes)
        { Move-BuildLogBlocks -ProjectRoot $root -Auto } | Should Throw
        [IO.File]::ReadAllBytes($path).Length | Should Be $bytes.Length
        [IO.File]::ReadAllBytes($path)[5] | Should Be 0xE9
    }
}

# ---------------------------------------------------------------- history

Describe 'Add-HistoryEntry' {
    $hist = { param($r) Join-Path $r 'documentation\ALIENTV_HISTORY.md' }
    It 'creates the history file with a header and the first entry, without a BOM' {
        $root = New-TestProject
        Add-HistoryEntry -ProjectRoot $root -Kind decision -Text 'Use SQLite' -Date '2026-09-25'
        $text = [IO.File]::ReadAllText((& $hist $root))
        $text | Should Match '^# alien-tv'
        $text | Should Match '(?m)^- 2026-09-25 \[decision\] Use SQLite$'
        [IO.File]::ReadAllBytes((& $hist $root))[0] | Should Be ([byte][char]'#')
    }
    It 'writes one entry per text item' {
        $root = New-TestProject
        Add-HistoryEntry -ProjectRoot $root -Kind learning -Text 'one', 'two' -Date '2026-09-25'
        $lines = [IO.File]::ReadAllLines((& $hist $root))
        $lines -contains '- 2026-09-25 [learning] one' | Should Be $true
        $lines -contains '- 2026-09-25 [learning] two' | Should Be $true
    }
    It 'indents continuation lines of a multi-line entry' {
        $root = New-TestProject
        Add-HistoryEntry -ProjectRoot $root -Kind learning -Text "line one`nline two" -Date '2026-09-25'
        [IO.File]::ReadAllLines((& $hist $root)) -contains '  line two' | Should Be $true
    }
    It 'rejects an unknown kind with a message naming the valid ones' {
        $root = New-TestProject
        try { Add-HistoryEntry -ProjectRoot $root -Kind gossip -Text 'x'; $msg = '' } catch { $msg = $_.Exception.Message }
        $msg | Should Match 'decision'
    }
    It 'is append-only: the old bytes are always a prefix of the new ones (randomized, 25 rounds)' {
        $rng = New-Object System.Random 77
        $root = New-TestProject
        $log = Set-Doc $root 'ALIENTV_BUILD_LOG.md' "# log`n## Build State`n"
        Add-HistoryEntry -ProjectRoot $root -Kind note -Text 'seed' -Date '2026-09-25'
        for ($i = 0; $i -lt 25; $i++) {
            $before = [IO.File]::ReadAllBytes((& $hist $root))
            if ($rng.Next(3) -eq 0) {
                # exercise the other writer: archive a finished step
                [IO.File]::AppendAllText($log, "### S${i}: step $Dash $($G.Done) Done`ndetail $i`n", $Utf8NoBom)
                Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
            } else {
                $kind = @('decision', 'problem', 'learning', 'note')[$rng.Next(4)]
                $text = (1..($rng.Next(1, 4)) | ForEach-Object { "entry $i part $_" }) -join "`n"
                Add-HistoryEntry -ProjectRoot $root -Kind $kind -Text $text -Date '2026-09-25'
            }
            $after = [IO.File]::ReadAllBytes((& $hist $root))
            ($after.Length -gt $before.Length) | Should Be $true
            for ($b = 0; $b -lt $before.Length; $b++) { if ($after[$b] -ne $before[$b]) { $b | Should Be 'prefix intact' } }
        }
    }
}

# ---------------------------------------------------------------- status

Describe 'Set-StepStatus' {
    It 'swaps the status in one step heading without the model reading the log' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' ("# log`n## Build State`n### A1: api $Dash $($G.InProgress) In Progress`nbody`n### A2: ui $Dash $($G.Planned) Planned`n") | Out-Null
        Set-StepStatus -ProjectRoot $root -Step A1 -Status done | Out-Null
        $lines = [IO.File]::ReadAllLines((Join-Path $root 'documentation\ALIENTV_BUILD_LOG.md'), $Utf8NoBom)
        $lines -contains "### A1: api $Dash $($G.Done) Done" | Should Be $true
        $lines -contains "### A2: ui $Dash $($G.Planned) Planned" | Should Be $true
    }
    It 'appends a status when the heading has none' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' "## Build State`n### B1: thing`n" | Out-Null
        Set-StepStatus -ProjectRoot $root -Step B1 -Status testing | Out-Null
        [IO.File]::ReadAllLines((Join-Path $root 'documentation\ALIENTV_BUILD_LOG.md'), $Utf8NoBom) -contains "### B1: thing $Dash $($G.Testing) Testing" | Should Be $true
    }
    It 'refuses an unknown step' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' "## Build State`n### B1: thing`n" | Out-Null
        { Set-StepStatus -ProjectRoot $root -Step Z9 -Status done } | Should Throw
    }
}

# ---------------------------------------------------------------- hook

Describe 'Test-ShouldNudge' {
    $now = [datetime]'2026-09-25T12:00:00Z'
    function New-State { $s = Join-Path $TestDrive ([guid]::NewGuid()); New-Item -ItemType Directory $s | Out-Null; $s }

    It 'nudges on the first edit of a satellite doc, including one in a subfolder' {
        $root = New-TestProject; $state = New-State
        Test-ShouldNudge -FilePath (Set-Doc $root 'ALIENTV_API.md' 'x') -StateDir $state -Now $now | Should Be $true
        $root2 = New-TestProject
        Test-ShouldNudge -FilePath (Set-Doc $root2 'adr\0001.md' 'x') -StateDir $state -Now $now | Should Be $true
    }
    It 'ignores docs that sync-docs owns, handoffs, and non-doc paths' {
        $root = New-TestProject; $state = New-State
        $ignored = @(
            (Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x'), (Set-Doc $root 'ALIENTV_HISTORY.md' 'x'),
            (Set-Doc $root 'README.md' 'x'), (Set-Doc $root 'handoffs\CURRENT.md' 'x'), (Set-Doc $root 'notes.txt' 'x')
        )
        $outside = Join-Path $root 'README.md'; [IO.File]::WriteAllText($outside, 'x'); $ignored += $outside
        foreach ($f in $ignored) { Test-ShouldNudge -FilePath $f -StateDir $state -Now $now | Should Be $false }
    }
    It 'ignores the Obsidian vault mirror' {
        $d = Join-Path $TestDrive 'Obsidian-Vault\documentation'
        New-Item -ItemType Directory -Force $d | Out-Null
        $f = Join-Path $d 'X_API.md'; [IO.File]::WriteAllText($f, 'x')
        Test-ShouldNudge -FilePath $f -StateDir (New-State) -Now $now | Should Be $false
    }
    It 'throttles per project, not globally' {
        $state = New-State
        $fa = Set-Doc (New-TestProject 'proj-a') 'PROJA_API.md' 'x'; $fb = Set-Doc (New-TestProject 'proj-b') 'PROJB_API.md' 'x'
        Test-ShouldNudge -FilePath $fa -StateDir $state -Now $now | Should Be $true
        Test-ShouldNudge -FilePath $fa -StateDir $state -Now $now.AddSeconds(10) | Should Be $false
        Test-ShouldNudge -FilePath $fb -StateDir $state -Now $now.AddSeconds(10) | Should Be $true
        Test-ShouldNudge -FilePath $fa -StateDir $state -Now $now.AddSeconds(46) | Should Be $true
    }
    It 'stays quiet while a sync is running, but not behind a marker older than an hour' {
        $state = New-State; $root = New-TestProject
        $f = Set-Doc $root 'ALIENTV_API.md' 'x'
        $marker = Set-Doc $root '.sync-docs-running' 'x'
        (Get-Item $marker).LastWriteTimeUtc = $now.ToUniversalTime().AddMinutes(-45)
        Test-ShouldNudge -FilePath $f -StateDir $state -Now $now | Should Be $false
        (Get-Item $marker).LastWriteTimeUtc = $now.ToUniversalTime().AddMinutes(-65)
        Test-ShouldNudge -FilePath $f -StateDir $state -Now $now | Should Be $true
    }
}

Describe 'sync-docs-trigger.ps1 (end to end, as the hook runs it)' {
    $trigger = Join-Path $scripts 'sync-docs-trigger.ps1'
    function Invoke-Hook([string]$Stdin) {
        $out = $Stdin | powershell -NoProfile -NonInteractive -File $trigger
        return @{ Out = ($out -join ''); Code = $LASTEXITCODE }
    }
    It 'emits a PostToolUse additionalContext payload for a satellite doc' {
        $f = Set-Doc (New-TestProject ('hook-' + [guid]::NewGuid().ToString('N').Substring(0, 6))) 'X_API.md' 'x'
        $r = Invoke-Hook ('{"tool_input":{"file_path":"' + ($f -replace '\\', '\\') + '"}}')
        $r.Code | Should Be 0
        $payload = $r.Out | ConvertFrom-Json
        $payload.hookSpecificOutput.hookEventName | Should Be 'PostToolUse'
        $payload.hookSpecificOutput.additionalContext | Should Match 'SYNC_DOCS_TRIGGER'
    }
    It 'is silent and exits 0 on empty stdin, invalid JSON, and non-doc paths' {
        foreach ($s in @('', 'not json', '{"tool_input":{"file_path":"C:\\x\\src\\a.ts"}}')) {
            $r = Invoke-Hook $s
            $r.Code | Should Be 0
            $r.Out | Should BeNullOrEmpty
        }
    }
}

# ---------------------------------------------------------------- vault mirror

Describe 'Sync-VaultMirror' {
    It 'creates one note per doc, handoff and subfolder doc, with the required frontmatter' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' "# log`nbody" | Out-Null
        Set-Doc $root 'ALIENTV_PLAN.md' '# plan' | Out-Null
        Set-Doc $root 'handoffs\CURRENT.md' '# current' | Out-Null
        Set-Doc $root 'adr\0001-db.md' '# adr' | Out-Null
        Set-Doc $root '.hidden\skip.md' 'no' | Out-Null
        $out = Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25'
        @($out | Where-Object { $_ -like 'created*' }).Count | Should Be 4
        (Get-NotePath $vault 'alien-tv' '0001-db') | Should Exist
        $fm = Get-Fm ([IO.File]::ReadAllText((Get-NotePath $vault 'alien-tv' 'ALIENTV_PLAN')))
        foreach ($tag in 'vibecode', 'project/alien-tv', 'documentation', 'project-plan', 'status/active') { $fm.tags -contains $tag | Should Be $true }
        $fm.related -contains '[[VibeCode]]' | Should Be $true
        $fm.related -contains "[[alien-tv $Dash ALIENTV_BUILD_LOG]]" | Should Be $true
        $fm.raw | Should Match 'source: .*ALIENTV_PLAN\.md'
        $fm.raw | Should Match 'updated: 2026-09-25'
        $fm.body.TrimEnd() | Should BeExactly '# plan'
    }
    It 'refuses a missing vault root instead of inventing one' {
        $root = New-TestProject; Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        { Sync-VaultMirror -ProjectRoot $root -VaultRoot (Join-Path $TestDrive 'no-such-vault') } | Should Throw
    }
    It 'links the build log note to the plan instead of to itself' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null; Set-Doc $root 'ALIENTV_PLAN.md' 'y' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        $fm = Get-Fm ([IO.File]::ReadAllText((Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG')))
        $fm.related -contains "[[alien-tv $Dash ALIENTV_BUILD_LOG]]" | Should Be $false
        $fm.related -contains "[[alien-tv $Dash ALIENTV_PLAN]]" | Should Be $true
    }
    It 'uses the real doc name in links (MELODY, not PROJECTMELODY)' {
        $root = New-TestProject 'audio-project'; $vault = New-Vault
        Set-Doc $root 'MELODY_BUILD_LOG.md' 'x' | Out-Null; Set-Doc $root 'MELODY_API.md' 'y' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        $fm = Get-Fm ([IO.File]::ReadAllText((Get-NotePath $vault 'audio-project' 'MELODY_API')))
        $fm.related -contains "[[audio-project $Dash MELODY_BUILD_LOG]]" | Should Be $true
    }
    It 'is idempotent: a second run changes nothing' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null; Set-Doc $root 'README.md' 'r' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        $note = Get-NotePath $vault 'alien-tv' 'README'
        $before = [IO.File]::ReadAllText($note)
        $out = Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-30'
        @($out | Where-Object { $_ -notlike 'unchanged*' }).Count | Should Be 0
        [IO.File]::ReadAllText($note) | Should BeExactly $before
    }
    It 'keeps every non-managed frontmatter line: spaced keys, quoted keys, comments, nested lists' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'v1' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        $note = Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG'
        $keepers = @('last reviewed: 2026-09-26', '"my key": keep-me', '# a comment', 'aliases: [thing]', 'my list:', '  - x')
        $txt = [IO.File]::ReadAllText($note)
        $txt = $txt -replace '(?m)^tags:\r?\n', (($keepers[0..1] -join "`n") + "`ntags:`n  - my-own-tag`n")
        $txt = $txt -replace '(?m)^updated: .*$', ('$0' + "`n" + ($keepers[2..5] -join "`n"))
        [IO.File]::WriteAllText($note, $txt)
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'v2' | Out-Null
        (Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-26') -join ';' | Should Match 'updated'
        $new = [IO.File]::ReadAllText($note); $fm = Get-Fm $new
        foreach ($k in $keepers) { ($fm.raw -split '\r?\n') -contains $k | Should Be $true }
        $fm.tags -contains 'my-own-tag' | Should Be $true
        $fm.tags -contains 'x' | Should Be $false
        $fm.body.TrimEnd() | Should BeExactly 'v2'
    }
    It 'keeps random non-managed frontmatter lines through a body change (randomized, 25 rounds)' {
        $rng = New-Object System.Random 99
        $pool = @('created at: 2026-01-01', '"quoted key": v', '# comment line', 'cssclasses: [wide]', 'nested:', '  child: 1',
                  'publish: true', 'a.b: dotted', "ta${Dash}g: unicode", 'empty:')
        for ($round = 0; $round -lt 25; $round++) {
            $root = New-TestProject; $vault = New-Vault
            Set-Doc $root 'ALIENTV_BUILD_LOG.md' "v$round" | Out-Null
            Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
            $note = Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG'
            $picked = @($pool | Where-Object { $rng.Next(2) -eq 1 })
            if ($picked -contains '  child: 1' -and $picked -notcontains 'nested:') { $picked = @($picked | Where-Object { $_ -ne '  child: 1' }) }
            $txt = [IO.File]::ReadAllText($note, $Utf8NoBom)
            # Insert between keys (before a managed key, or after the last one), the way Obsidian writes properties.
            $anchor = @('tags:', 'related:', 'source:', 'updated:')[$rng.Next(4)]
            if ($anchor -eq 'updated:') { $txt = $txt -replace '(?m)^updated:.*$', ('$0' + "`n" + ($picked -join "`n")) }
            else { $txt = $txt -replace "(?m)^$anchor", (($picked -join "`n") + "`n$anchor") }
            [IO.File]::WriteAllText($note, $txt, $Utf8NoBom)
            Set-Doc $root 'ALIENTV_BUILD_LOG.md' "changed $round" | Out-Null
            Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-26' | Out-Null
            $raw = (Get-Fm ([IO.File]::ReadAllText($note, $Utf8NoBom))).raw -split '\r?\n'
            foreach ($p in $picked) { $raw -contains $p | Should Be $true }
        }
    }
    It 'quotes tags that plain YAML would mangle' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -ExtraTags '#idea', 'a: b' -Date '2026-09-25' | Out-Null
        $raw = (Get-Fm ([IO.File]::ReadAllText((Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG')))).raw -split '\r?\n'
        $raw -contains '  - "#idea"' | Should Be $true
        $raw -contains '  - "a: b"' | Should Be $true
    }
    It 'replaces only its own status tags and keeps user status tags' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        $note = Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG'
        [IO.File]::WriteAllText($note, ([IO.File]::ReadAllText($note) -replace '(?m)^tags:\r?\n', "tags:`n  - status/needs-review`n"))
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Status shipped -Date '2026-09-26' | Out-Null
        $tags = (Get-Fm ([IO.File]::ReadAllText($note))).tags
        $tags -contains 'status/shipped' | Should Be $true
        $tags -contains 'status/active' | Should Be $false
        $tags -contains 'status/needs-review' | Should Be $true
    }
    It 'keeps the current status when none is given, and adds extra tags' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Status paused -Date '2026-09-25' | Out-Null
        Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -ExtraTags python -Date '2026-09-26' | Out-Null
        $tags = (Get-Fm ([IO.File]::ReadAllText((Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG')))).tags
        $tags -contains 'status/paused' | Should Be $true
        $tags -contains 'python' | Should Be $true
    }
    It 'never drops a tag that was already on the note (randomized, 30 rounds)' {
        $rng = New-Object System.Random 1234
        $pool = 'alpha', 'beta', 'tech/x', 'ns/deep/tag', 'k8s', 'a-b', 'status/needs-review', 'status/active'
        for ($round = 0; $round -lt 30; $round++) {
            $root = New-TestProject; $vault = New-Vault
            Set-Doc $root 'ALIENTV_BUILD_LOG.md' "v$round" | Out-Null
            Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
            $note = Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG'
            $txt = [IO.File]::ReadAllText($note)
            foreach ($p in ($pool | Where-Object { $rng.Next(2) -eq 1 })) { $txt = $txt -replace '(?m)^tags:\r?\n', "tags:`n  - $p`n" }
            [IO.File]::WriteAllText($note, $txt)
            $before = @((Get-Fm $txt).tags | Where-Object { $_ -notmatch '^status/(active|paused|shipped|blocked)$' })
            Set-Doc $root 'ALIENTV_BUILD_LOG.md' "changed $round" | Out-Null
            $status = @('', 'paused', 'shipped')[$rng.Next(3)]
            Sync-VaultMirror -ProjectRoot $root -VaultRoot $vault -Status $status -ExtraTags ($pool | Where-Object { $rng.Next(3) -eq 0 }) -Date '2026-09-26' | Out-Null
            $after = @((Get-Fm ([IO.File]::ReadAllText($note))).tags)
            foreach ($b in $before) { $after -contains $b | Should Be $true }
            @($after | Select-Object -Unique).Count | Should Be $after.Count
        }
    }
    It 'will not overwrite a note that belongs to another project with the same folder name' {
        $vault = New-Vault
        $a = New-TestProject 'foo'; Set-Doc $a 'FOO_BUILD_LOG.md' 'from a' | Out-Null
        $b = New-TestProject 'foo'; Set-Doc $b 'FOO_BUILD_LOG.md' 'from b' | Out-Null
        Sync-VaultMirror -ProjectRoot $a -VaultRoot $vault -Date '2026-09-25' | Out-Null
        (Sync-VaultMirror -ProjectRoot $b -VaultRoot $vault -Date '2026-09-25') -join ';' | Should Match 'skipped'
        (Get-Fm ([IO.File]::ReadAllText((Get-NotePath $vault 'foo' 'FOO_BUILD_LOG')))).body.TrimEnd() | Should BeExactly 'from a'
    }
}

# ---------------------------------------------------------------- sync bookends

Describe 'Start-DocsSync and Complete-DocsSync' {
    function Set-Mtime([string]$Path, [datetime]$Utc) { (Get-Item $Path).LastWriteTimeUtc = $Utc }
    function Get-StartTime([string]$Root) { [datetime]::Parse([IO.File]::ReadAllText((Join-Path $Root 'documentation\.sync-docs-running'))).ToUniversalTime() }

    It 'reports the name and build-log size, and marks the sync as running' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' ((1..10 | ForEach-Object { "line $_" }) -join "`n") | Out-Null
        $report = (Start-DocsSync -ProjectRoot $root -MaxLines 400) -join "`n"
        $report | Should Match 'ALIENTV'
        $report | Should Match 'BUILD_LOG: 10 lines'
        $report | Should Not Match 'OVER CAP'
        (Join-Path $root 'documentation\.sync-docs-running') | Should Exist
    }
    It 'counts lines exactly: 400 newline-terminated lines are not over a 400 cap' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' (((1..400 | ForEach-Object { "l$_" }) -join "`n") + "`n") | Out-Null
        (Start-DocsSync -ProjectRoot $root -MaxLines 400) -join "`n" | Should Not Match 'OVER CAP'
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' (((1..401 | ForEach-Object { "l$_" }) -join "`n") + "`n") | Out-Null
        (Start-DocsSync -ProjectRoot $root -MaxLines 400) -join "`n" | Should Match 'OVER CAP'
    }
    It 'flags an old-format log that still carries history sections' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' "# log`n## Build State`nx`n## Decision Log`n- d" | Out-Null
        (Start-DocsSync -ProjectRoot $root) -join "`n" | Should Match 'MIGRATION'
    }
    It 'asks for confirmation instead of ordering a scaffold when there are no docs' {
        $root = New-TestProject -NoDocs
        $r = (Start-DocsSync -ProjectRoot $root) -join "`n"
        $r | Should Match 'Ask the user'
    }
    It 'records a baseline on the first tracked sync instead of listing every doc' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null; Set-Doc $root 'ALIENTV_API.md' 'y' | Out-Null
        $r = (Start-DocsSync -ProjectRoot $root) -join "`n"
        $r | Should Match 'baseline'
        $r | Should Not Match 'changed: '
    }
    It 'never lists the docs it owns or grep-only docs, and flags a hand-edited plan separately' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null; Set-Doc $root 'ALIENTV_PLAN.md' 'p' | Out-Null
        Start-DocsSync -ProjectRoot $root | Out-Null
        Complete-DocsSync -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        Add-HistoryEntry -ProjectRoot $root -Kind note -Text 'x'
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x2' | Out-Null
        Set-Doc $root 'handoffs\CURRENT.md' 'c' | Out-Null
        Set-Doc $root 'ALIENTV_PLAN.md' 'p2' | Out-Null
        $r = (Start-DocsSync -ProjectRoot $root) -join "`n"
        $r | Should Not Match 'changed: .*HISTORY'
        $r | Should Not Match 'changed: .*BUILD_LOG'
        $r | Should Not Match 'changed: .*CURRENT'
        $r | Should Not Match 'changed: .*PLAN'
        $r | Should Match 'PLAN edited'
    }
    It 'lists satellite docs changed after the last sync, including subfolders' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        $api = Set-Doc $root 'ALIENTV_API.md' 'y'; $adr = Set-Doc $root 'adr\0001.md' 'z'; $ui = Set-Doc $root 'ALIENTV_UI_DESIGN.md' 'u'
        Start-DocsSync -ProjectRoot $root | Out-Null
        Complete-DocsSync -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        Set-Mtime $api ([datetime]::UtcNow.AddMinutes(5)); Set-Mtime $adr ([datetime]::UtcNow.AddMinutes(5))
        $r = (Start-DocsSync -ProjectRoot $root) -join "`n"
        $r | Should Match 'changed: ALIENTV_API\.md'
        $r | Should Match 'changed: adr\\0001\.md'
        $r | Should Not Match 'ALIENTV_UI_DESIGN'
    }
    It 'lists a doc edited while the sync was running (the window between start and finish)' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        $api = Set-Doc $root 'ALIENTV_API.md' 'y'
        Start-DocsSync -ProjectRoot $root | Out-Null
        Complete-DocsSync -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        Set-Mtime $api ([datetime]::UtcNow.AddDays(-1))
        Start-DocsSync -ProjectRoot $root | Out-Null
        $start = Get-StartTime $root
        Set-Mtime $api $start.AddMilliseconds(1)
        Complete-DocsSync -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        (Start-DocsSync -ProjectRoot $root) -join "`n" | Should Match 'changed: ALIENTV_API\.md'
    }
    It 'lists new, deleted and renamed docs, and copies that kept an old mtime' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        $gone = Set-Doc $root 'ALIENTV_UI_DESIGN.md' 'u'; $ren = Set-Doc $root 'ALIENTV_API.md' 'y'
        Start-DocsSync -ProjectRoot $root | Out-Null
        Complete-DocsSync -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        [IO.File]::Delete($gone)
        Rename-Item $ren 'ALIENTV_API_V1.md'
        $old = Set-Doc $root 'imported.md' 'i'; Set-Mtime $old ([datetime]::UtcNow.AddDays(-7))
        $r = (Start-DocsSync -ProjectRoot $root) -join "`n"
        $r | Should Match 'deleted: ALIENTV_UI_DESIGN\.md'
        $r | Should Match 'deleted: ALIENTV_API\.md'
        $r | Should Match 'new: ALIENTV_API_V1\.md'
        $r | Should Match 'new: imported\.md'
    }
    It 'mirrors to the vault on completion and clears the running marker' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        Start-DocsSync -ProjectRoot $root | Out-Null
        Complete-DocsSync -ProjectRoot $root -VaultRoot $vault -Date '2026-09-25' | Out-Null
        (Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG') | Should Exist
        (Join-Path $root 'documentation\.sync-docs-running') | Should Not Exist
    }
}

Describe 'sync-finish.ps1 -MirrorOnly' {
    It 'mirrors without recording a completed sync' {
        $root = New-TestProject; $vault = New-Vault
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' 'x' | Out-Null
        & (Join-Path $scripts 'sync-finish.ps1') -ProjectRoot $root -VaultRoot $vault -MirrorOnly | Out-Null
        (Get-NotePath $vault 'alien-tv' 'ALIENTV_BUILD_LOG') | Should Exist
        (Join-Path $root 'documentation\.sync-docs-state.json') | Should Not Exist
        & (Join-Path $scripts 'sync-finish.ps1') -ProjectRoot $root -VaultRoot $vault | Out-Null
        (Join-Path $root 'documentation\.sync-docs-state.json') | Should Exist
    }
}

# ---------------------------------------------------------------- brief after /clear

Describe 'Get-ClearBrief' {
    $now = [datetime]::UtcNow
    function New-Temp { $t = Join-Path $TestDrive ('tmp-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $t | Out-Null; $t }

    It 'returns the fresh CURRENT.md with instructions to resume or ignore it' {
        $root = New-TestProject
        $body = "# CURRENT $Dash alien-tv`n**Step:** A2 $Dash $($G.InProgress) In Progress"
        Set-Doc $root 'handoffs\CURRENT.md' $body | Out-Null
        $brief = Get-ClearBrief -Cwd $root -Now $now -TempDir (New-Temp)
        $brief | Should Match 'handoffs\\CURRENT\.md'
        $brief | Should Match 'ignore this brief'
        $brief.Contains($body) | Should Be $true
    }
    It 'returns nothing when the brief is older than the limit' {
        $root = New-TestProject
        $p = Set-Doc $root 'handoffs\CURRENT.md' 'old'
        (Get-Item $p).LastWriteTimeUtc = $now.AddHours(-13)
        Get-ClearBrief -Cwd $root -Now $now -TempDir (New-Temp) | Should BeNullOrEmpty
    }
    It 'returns nothing when there is no brief' {
        Get-ClearBrief -Cwd (New-TestProject) -Now $now -TempDir (New-Temp) | Should BeNullOrEmpty
    }
    It 'falls back to this project''s Temp brief when the project has no docs, never another project''s' {
        $root = New-TestProject 'scratchy' -NoDocs; $tmp = New-Temp
        [IO.File]::WriteAllText((Join-Path $tmp 'CURRENT-other.md'), 'not mine')
        Get-ClearBrief -Cwd $root -Now $now -TempDir $tmp | Should BeNullOrEmpty
        [IO.File]::WriteAllText((Join-Path $tmp 'CURRENT-scratchy.md'), 'mine')
        Get-ClearBrief -Cwd $root -Now $now -TempDir $tmp | Should Match 'mine'
    }
    It 'points at an oversized brief instead of pasting it' {
        $root = New-TestProject
        Set-Doc $root 'handoffs\CURRENT.md' ('x' * 20000) | Out-Null
        $brief = Get-ClearBrief -Cwd $root -Now $now -TempDir (New-Temp) -MaxBytes 12000
        $brief | Should Match 'handoffs\\CURRENT\.md'
        $brief.Length -lt 2000 | Should Be $true
    }
    It 'returns nothing for a folder that does not exist' {
        Get-ClearBrief -Cwd (Join-Path $TestDrive 'nope') -Now $now -TempDir (New-Temp) | Should BeNullOrEmpty
    }
}

Describe 'One brief per branch' {
    function New-Temp { $t = Join-Path $TestDrive ('tmp-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $t | Out-Null; $t }
    function New-RepoWithWorktree {
        $base = Join-Path $TestDrive ('br-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $main = Join-Path $base 'proj'
        New-Item -ItemType Directory -Force (Join-Path $main 'documentation\handoffs') | Out-Null
        [IO.File]::WriteAllText((Join-Path $main 'readme.txt'), 'x')
        git -C $main init -q 2>$null | Out-Null
        git -C $main add readme.txt 2>$null | Out-Null
        git -C $main -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        git -C $main checkout -q -b feat/ui 2>$null | Out-Null
        $wt = Join-Path $base 'proj-api'
        git -C $main worktree add -q $wt -b feat/api 2>$null | Out-Null
        return @{ Main = $main; Wt = $wt }
    }
    It 'names the brief after the branch, so parallel lanes never share one' {
        $r = New-RepoWithWorktree
        Get-BriefPath -Cwd $r.Main | Should Be (Join-Path $r.Main 'documentation\handoffs\CURRENT-feat-ui.md')
        Get-BriefPath -Cwd $r.Wt   | Should Be (Join-Path $r.Main 'documentation\handoffs\CURRENT-feat-api.md')
    }
    It 'keeps the plain name outside git, and a per-project name in Temp when there are no docs' {
        $root = New-TestProject
        Get-BriefPath -Cwd $root | Should Be (Join-Path $root 'documentation\handoffs\CURRENT.md')
        $tmp = New-Temp
        Get-BriefPath -Cwd (New-TestProject 'scratchy' -NoDocs) -TempDir $tmp | Should Be (Join-Path $tmp 'CURRENT-scratchy.md')
    }
    It 'auto-loads only the brief of the branch the session is on' {
        $r = New-RepoWithWorktree
        [IO.File]::WriteAllText((Join-Path $r.Main 'documentation\handoffs\CURRENT-feat-ui.md'), 'UI lane brief')
        [IO.File]::WriteAllText((Join-Path $r.Main 'documentation\handoffs\CURRENT-feat-api.md'), 'API lane brief')
        $ui = Get-ClearBrief -Cwd $r.Main -TempDir (New-Temp)
        $api = Get-ClearBrief -Cwd $r.Wt -TempDir (New-Temp)
        $ui | Should Match 'UI lane brief'
        $ui | Should Not Match 'API lane brief'
        $api | Should Match 'API lane brief'
        $api | Should Not Match 'UI lane brief'
    }
    It 'loads nothing rather than another lane''s brief' {
        $r = New-RepoWithWorktree
        [IO.File]::WriteAllText((Join-Path $r.Main 'documentation\handoffs\CURRENT-feat-ui.md'), 'UI lane brief')
        Get-ClearBrief -Cwd $r.Wt -TempDir (New-Temp) | Should BeNullOrEmpty
    }
}

Describe 'Concurrent edits to the build log' {
    It 'split-build-log refuses when another session changed the log after it was read' {
        $root = New-TestProject
        $log = Set-Doc $root 'ALIENTV_BUILD_LOG.md' ("## Build State`n### A1: x $Dash $($G.Done) Done`ndetail`n")
        $other = { [IO.File]::WriteAllText($log, "## Build State`n### A1: x $Dash $($G.Done) Done`ndetail`n### A9: added by the other session`n", $Utf8NoBom) }
        { Move-BuildLogBlocks -ProjectRoot $root -Auto -BeforeWrite $other } | Should Throw
        [IO.File]::ReadAllText($log) | Should Match 'added by the other session'
        (Join-Path $root 'documentation\ALIENTV_HISTORY.md') | Should Not Exist
    }
    It 'set-status refuses when another session changed the log after it was read' {
        $root = New-TestProject
        $log = Set-Doc $root 'ALIENTV_BUILD_LOG.md' ("## Build State`n### A1: x $Dash $($G.InProgress) In Progress`n")
        $other = { [IO.File]::AppendAllText($log, "### A9: added by the other session`n", $Utf8NoBom) }
        { Set-StepStatus -ProjectRoot $root -Step A1 -Status done -BeforeWrite $other } | Should Throw
        [IO.File]::ReadAllText($log) | Should Match 'added by the other session'
        [IO.File]::ReadAllText($log) | Should Match 'In Progress'
    }
}

Describe 'session-clear-brief.ps1 (end to end, as the SessionStart hook runs it)' {
    $hook = Join-Path $scripts 'session-clear-brief.ps1'
    function Invoke-Hook([string]$Stdin) {
        $out = $Stdin | powershell -NoProfile -NonInteractive -File $hook
        return @{ Out = ($out -join ''); Code = $LASTEXITCODE }
    }
    It 'injects the brief after /clear as ASCII-safe JSON that round-trips emoji' {
        $root = New-TestProject ('clr-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        Set-Doc $root 'handoffs\CURRENT.md' "Step A2 $($G.InProgress) $Dash next: wire the CLI" | Out-Null
        $r = Invoke-Hook ('{"source":"clear","cwd":"' + ($root -replace '\\', '\\') + '","hook_event_name":"SessionStart"}')
        $r.Code | Should Be 0
        @([Text.Encoding]::UTF8.GetBytes($r.Out) | Where-Object { $_ -gt 127 }).Count | Should Be 0
        $payload = $r.Out | ConvertFrom-Json
        $payload.hookSpecificOutput.hookEventName | Should Be 'SessionStart'
        $payload.hookSpecificOutput.additionalContext.Contains("Step A2 $($G.InProgress) $Dash next: wire the CLI") | Should Be $true
    }
    It 'stays silent for other session sources, bad input, and projects without a brief' {
        $root = New-TestProject ('clr-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        Set-Doc $root 'handoffs\CURRENT.md' 'brief' | Out-Null
        $cwd = $root -replace '\\', '\\'
        foreach ($s in @(('{"source":"startup","cwd":"' + $cwd + '"}'), '', 'not json', '{"source":"clear","cwd":"C:\\no\\such\\dir"}')) {
            $r = Invoke-Hook $s
            $r.Code | Should Be 0
            $r.Out | Should BeNullOrEmpty
        }
    }
}

# ---------------------------------------------------------------- stale brief at Stop

function New-StaleTemp { $t = Join-Path $TestDrive ('tmp-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $t | Out-Null; $t }

function Add-DatedCommit {
    # Commits $File (created if missing) with explicit author / committer times,
    # so tests can tell a rebase (old author, new committer) from new work.
    param([string]$Root, [string]$File = 'readme.txt', [string]$Msg = 'feat: the menu',
          [datetime]$AuthorUtc = [datetime]::UtcNow, [datetime]$CommitterUtc = [datetime]::UtcNow)
    $full = Join-Path $Root $File
    $dir = Split-Path $full -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    [IO.File]::AppendAllText($full, [guid]::NewGuid().ToString())
    $at = [DateTimeOffset]::new($AuthorUtc.ToUniversalTime()).ToUnixTimeSeconds()
    $ct = [DateTimeOffset]::new($CommitterUtc.ToUniversalTime()).ToUnixTimeSeconds()
    $env:GIT_AUTHOR_DATE = "@$at +0000"; $env:GIT_COMMITTER_DATE = "@$ct +0000"
    try {
        git -C $Root add -A 2>$null | Out-Null
        git -C $Root -c user.email=t@t -c user.name=t commit -q -m $Msg 2>$null | Out-Null
    } finally { Remove-Item Env:GIT_AUTHOR_DATE, Env:GIT_COMMITTER_DATE -ErrorAction SilentlyContinue }
}

function New-BranchRepo {
    # A repo on feat/menu with one commit, authored and committed $AgeMinutes ago.
    param([int]$AgeMinutes = 60)
    $root = New-TestProject ('stale-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    git -C $root init -q 2>$null | Out-Null
    git -C $root checkout -q -b feat/menu 2>$null | Out-Null
    [IO.File]::WriteAllText((Join-Path $root '.gitignore'), "documentation/`n")
    $when = [datetime]::UtcNow.AddMinutes(-$AgeMinutes)
    Add-DatedCommit $root -AuthorUtc $when -CommitterUtc $when
    return $root
}

function Get-AuthorUtc($Root) { [DateTimeOffset]::FromUnixTimeSeconds([long]((git -C $Root log -1 --format=%at) -join '')).UtcDateTime }

function Set-Brief($Root, [datetime]$WrittenUtc, [string]$Name = 'CURRENT-feat-menu.md') {
    $p = Set-Doc $Root "handoffs\$Name" "**Step:** menu, not started"
    (Get-Item $p).LastWriteTimeUtc = $WrittenUtc
    return $p
}

Describe 'Get-StaleBrief' {
    It 'names the brief and the newer commit when the brief predates the branch''s newest commit' {
        $root = New-BranchRepo
        $p = Set-Brief $root (Get-AuthorUtc $root).AddMinutes(-30)
        $s = Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp)
        $s.Path | Should Be $p
        $s.Summary | Should Match 'CURRENT-feat-menu\.md'
        $s.Summary | Should Match 'feat: the menu'
    }
    It 'returns nothing when the brief was written after the newest commit' {
        $root = New-BranchRepo
        Set-Brief $root (Get-AuthorUtc $root).AddMinutes(5) | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'returns nothing when the brief was written in the same second as the commit' {
        $root = New-BranchRepo
        Set-Brief $root (Get-AuthorUtc $root).AddMilliseconds(400) | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'returns nothing when the branch has no brief' {
        Get-StaleBrief -Cwd (New-BranchRepo) -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'returns nothing outside git, and for a folder that does not exist' {
        $root = New-TestProject
        Set-Doc $root 'handoffs\CURRENT.md' 'brief' | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
        Get-StaleBrief -Cwd (Join-Path $TestDrive 'nope') -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'returns nothing on a branch with no commits yet' {
        $root = New-TestProject ('stale-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        git -C $root init -q 2>$null | Out-Null
        git -C $root checkout -q -b feat/menu 2>$null | Out-Null
        Set-Brief $root ([datetime]::UtcNow.AddDays(-1)) | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'returns nothing on a detached HEAD' {
        $root = New-BranchRepo
        Set-Brief $root ([datetime]::UtcNow.AddDays(-1)) 'CURRENT.md' | Out-Null
        git -C $root checkout -q --detach 2>$null | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'finds the stale brief from a subfolder of the checkout' {
        $root = New-BranchRepo
        Add-DatedCommit $root 'src\app.txt'
        Set-Brief $root ([datetime]::UtcNow.AddDays(-1)) | Out-Null
        (Get-StaleBrief -Cwd (Join-Path $root 'src') -TempDir (New-StaleTemp)).Summary | Should Match 'CURRENT-feat-menu\.md'
    }
    It 'treats a rebased or amended commit by its author time, so an unchanged lane stays current (Dexter 2)' {
        $root = New-BranchRepo -AgeMinutes 120
        Set-Brief $root ([datetime]::UtcNow.AddMinutes(-60)) | Out-Null
        git -C $root -c user.email=t@t -c user.name=t commit -q --amend --no-edit 2>$null | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'ignores a merge of develop into the branch: only the branch''s own commits count (Dexter 2)' {
        $root = New-BranchRepo -AgeMinutes 120
        git -C $root branch develop 2>$null | Out-Null
        Set-Brief $root ([datetime]::UtcNow.AddMinutes(-60)) | Out-Null
        git -C $root checkout -q develop 2>$null | Out-Null
        Add-DatedCommit $root 'other.txt' 'feat: someone else''s work'
        git -C $root checkout -q feat/menu 2>$null | Out-Null
        git -C $root -c user.email=t@t -c user.name=t merge -q --no-ff --no-edit develop 2>$null | Out-Null
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'counts only commits inside a sub-project that has its own docs (Dexter 1)' {
        $repo = New-TestProject ('mono-' + [guid]::NewGuid().ToString('N').Substring(0, 6)) -NoDocs
        git -C $repo init -q 2>$null | Out-Null
        git -C $repo checkout -q -b feat/menu 2>$null | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "documentation/`n")
        $old = [datetime]::UtcNow.AddMinutes(-120)
        Add-DatedCommit $repo 'A\a.txt' -AuthorUtc $old -CommitterUtc $old
        $a = Join-Path $repo 'A'
        Set-Brief $a ([datetime]::UtcNow.AddMinutes(-60)) | Out-Null
        Add-DatedCommit $repo 'B\b.txt' 'feat: only B'
        Get-StaleBrief -Cwd $a -TempDir (New-StaleTemp) | Should BeNullOrEmpty
        Add-DatedCommit $repo 'A\a.txt' 'feat: A moved on'
        (Get-StaleBrief -Cwd $a -TempDir (New-StaleTemp)).Summary | Should Match 'A moved on'
    }
    It 'counts a brief committed with the work as current (Dexter 3)' {
        $root = New-BranchRepo -AgeMinutes 120
        [IO.File]::WriteAllText((Join-Path $root '.gitignore'), '')
        $p = Set-Brief $root ([datetime]::UtcNow.AddMinutes(-1))
        Add-DatedCommit $root 'src\app.txt' 'feat: work and its brief'
        (Get-Item $p).LastWriteTimeUtc = [datetime]::UtcNow.AddMinutes(-1)
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'ignores a commit dated in the future, which no brief write could ever clear (Dexter 6)' {
        $root = New-BranchRepo
        Set-Brief $root ([datetime]::UtcNow.AddMinutes(-5)) | Out-Null
        $future = [datetime]::UtcNow.AddHours(2)
        Add-DatedCommit $root 'src\app.txt' 'feat: from a fast clock' -AuthorUtc $future -CommitterUtc $future
        Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp) | Should BeNullOrEmpty
    }
    It 'keeps an accented commit subject intact (Miguel S3)' {
        $root = New-BranchRepo
        $subject = 'feat: el men' + [char]0xFA
        Add-DatedCommit $root 'src\app.txt' $subject
        Set-Brief $root ([datetime]::UtcNow.AddDays(-1)) | Out-Null
        (Get-StaleBrief -Cwd $root -TempDir (New-StaleTemp)).Summary.Contains($subject) | Should Be $true
    }
}

Describe 'Get-ClearBrief on a stale brief' {
    It 'warns that the brief predates the branch''s newest commit, so it isn''t trusted blindly' {
        $root = New-BranchRepo -AgeMinutes 30
        Set-Brief $root ([datetime]::UtcNow.AddMinutes(-90)) | Out-Null
        $brief = Get-ClearBrief -Cwd $root -TempDir (New-StaleTemp)
        $brief | Should Match 'BRIEF_STALE'
        $brief | Should Match 'feat: the menu'
        $brief | Should Match 'not started'
    }
    It 'adds no warning to a current brief' {
        $root = New-BranchRepo -AgeMinutes 30
        Set-Brief $root ([datetime]::UtcNow.AddMinutes(-1)) | Out-Null
        Get-ClearBrief -Cwd $root -TempDir (New-StaleTemp) | Should Not Match 'BRIEF_STALE'
    }
}

Describe 'brief-stale-stop.ps1 (end to end, as the Stop hook runs it)' {
    $hook = Join-Path $scripts 'brief-stale-stop.ps1'
    function Invoke-Hook([string]$Stdin) {
        $out = $Stdin | powershell -NoProfile -NonInteractive -File $hook
        return @{ Out = ($out -join ''); Code = $LASTEXITCODE }
    }
    function New-StaleRepo {
        $root = New-BranchRepo -AgeMinutes 30
        Set-Brief $root ([datetime]::UtcNow.AddDays(-1)) | Out-Null
        return $root
    }
    It 'blocks the stop with a reason when the brief is stale' {
        $root = New-StaleRepo
        $r = Invoke-Hook ('{"hook_event_name":"Stop","stop_hook_active":false,"cwd":"' + ($root -replace '\\', '\\') + '"}')
        $r.Code | Should Be 0
        $payload = $r.Out | ConvertFrom-Json
        $payload.decision | Should Be 'block'
        $payload.reason | Should Match 'BRIEF_STALE'
        $payload.reason | Should Match 'CURRENT-feat-menu\.md'
    }
    It 'lets the stop through once it has already blocked this turn, and on bad input' {
        $cwd = (New-StaleRepo) -replace '\\', '\\'
        foreach ($s in @(('{"hook_event_name":"Stop","stop_hook_active":true,"cwd":"' + $cwd + '"}'), '', 'not json', '{"stop_hook_active":false,"cwd":"C:\\no\\such\\dir"}')) {
            $r = Invoke-Hook $s
            $r.Code | Should Be 0
            $r.Out | Should BeNullOrEmpty
        }
    }
}

# ---------------------------------------------------------------- build-log splitter

Describe 'Move-BuildLogBlocks' {
    function New-Log([string]$Root, [string[]]$Lines) {
        Set-Doc $Root 'ALIENTV_BUILD_LOG.md' (($Lines -join "`n") + "`n") | Out-Null
        return (Join-Path $Root 'documentation\ALIENTV_BUILD_LOG.md')
    }
    function Read-Lines([string]$Path) { return [IO.File]::ReadAllLines($Path, $Utf8NoBom) }
    $histPath = { param($r) Join-Path $r 'documentation\ALIENTV_HISTORY.md' }

    $sample = @(
        '# alien-tv - Build Log', '**Last synced:** 2026-09-01', '',
        '## Build State', '',
        "### A1: scaffold $Dash $($G.Done) Done", 'done detail 1', 'done detail 2', '',
        "### A2: api $Dash $($G.InProgress) In Progress", 'active detail', '',
        "### A3: old idea $Dash $($G.Parked) Parked", 'parked detail', '',
        '## Decision Log', '- 2026-09-01 decided X', '',
        '## Document Changes', "### J1: intent layer $Dash $($G.Testing) Testing", 'misplaced active', '',
        "## 2026-09-11 $Dash a dated incident", 'incident detail'
    )

    It 'moves history sections and finished steps out, leaving stubs and a pointer' {
        $root = New-TestProject; $log = New-Log $root $sample
        $report = (Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25') -join "`n"
        $new = Read-Lines $log
        $hist = [IO.File]::ReadAllText((& $histPath $root))
        $new -contains 'active detail' | Should Be $true
        $new -contains 'done detail 1' | Should Be $false
        $new -contains 'parked detail' | Should Be $false
        $new -contains '## Decision Log' | Should Be $false
        @($new | Where-Object { $_ -like '*A1: scaffold*' -and $_ -like '*HISTORY*' }).Count | Should Be 1
        @($new | Where-Object { $_ -like '*ALIENTV_HISTORY.md*grep*' }).Count | Should Be 1
        $hist | Should Match 'done detail 1'
        $hist | Should Match 'incident detail'
        $report | Should Match 'J1'
    }
    It 'is idempotent: a second run moves nothing and changes nothing' {
        $root = New-TestProject; $log = New-Log $root $sample
        Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
        $logBefore = [IO.File]::ReadAllText($log); $histBefore = [IO.File]::ReadAllText((& $histPath $root))
        (Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-26') -join "`n" | Should Match 'nothing to move'
        [IO.File]::ReadAllText($log) | Should BeExactly $logBefore
        [IO.File]::ReadAllText((& $histPath $root)) | Should BeExactly $histBefore
    }
    It 'does not treat a heading-looking line inside a code fence as a heading' {
        $root = New-TestProject
        $log = New-Log $root @('# log', '## Build State', "### A2: api $Dash $($G.InProgress) In Progress", '```', '## Decision Log', "### fake $($G.Done)", '```', 'after fence')
        Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
        (Read-Lines $log) -contains '## Decision Log' | Should Be $true
    }
    It 'closes a tilde fence only with tildes, so a backtick line inside it is content' {
        $root = New-TestProject
        $log = New-Log $root @('# log', '## Build State',
            "### A1: fence parser $Dash $($G.Done) Done", 'Regression fixture:', '~~~text', '```', '~~~',
            "### A2: api $Dash $($G.InProgress) In Progress", '- active detail', '## Open Problems', '- flaky test')
        Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
        $new = Read-Lines $log
        $new -contains "### A2: api $Dash $($G.InProgress) In Progress" | Should Be $true
        $new -contains '- active detail' | Should Be $true
        $new -contains '## Open Problems' | Should Be $true
        $new -contains 'Regression fixture:' | Should Be $false
    }
    It 'keeps a heading inside nested fences of mixed kinds as content' {
        $root = New-TestProject
        $log = New-Log $root @('## Build State', "### A1: parser $Dash $($G.InProgress) In Progress", 'Fixture:',
            '~~~markdown', '```md', '## Changelog', '```', '~~~', 'Still to do: wire the CLI.',
            "### A2: cli $Dash $($G.Planned) Planned", '- planned detail', '## Open Problems')
        (Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25') -join ';' | Should Match 'nothing to move'
        (Read-Lines $log) -contains 'Still to do: wire the CLI.' | Should Be $true
    }
    It 'refuses to touch a log with an unclosed code fence' {
        $root = New-TestProject
        $log = New-Log $root @('## Build State', "### A1: x $Dash $($G.Done) Done", '```', 'never closed',
            "### A2: y $Dash $($G.InProgress) In Progress", 'active')
        $before = [IO.File]::ReadAllText($log)
        { Move-BuildLogBlocks -ProjectRoot $root -Auto } | Should Throw
        [IO.File]::ReadAllText($log) | Should BeExactly $before
        (& $histPath $root) | Should Not Exist
    }
    It 'warns about an active sub-step inside a finished step it archives' {
        $root = New-TestProject
        New-Log $root @('## Build State', "### A1: x $Dash $($G.Done) Done", "#### A1.1: tail $Dash $($G.InProgress) In Progress", 'still going') | Out-Null
        (Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25') -join "`n" | Should Match 'WARNING.*A1\.1'
    }
    It 'warns when a journal-style log is left with no current-state section' {
        $root = New-TestProject
        New-Log $root @('# log', 'intro', "## 2026-06-30 $Dash kickoff", 'k', "## 2026-07-02 $Dash Phase 1 = GO (authoritative)", 'scope') | Out-Null
        (Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25') -join "`n" | Should Match 'WARNING.*no current-state'
    }
    It 'archives finished steps that sit before the first section' {
        $root = New-TestProject
        $log = New-Log $root @('# log', "### A0: early $Dash $($G.Done) Done", 'early detail', '## Build State', 'x')
        Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
        (Read-Lines $log) -contains 'early detail' | Should Be $false
    }
    It 'moves a named active step with -Heading, but never a whole section' {
        $root = New-TestProject; $log = New-Log $root $sample
        Move-BuildLogBlocks -ProjectRoot $root -Heading 'A2: api' -Date '2026-09-25' | Out-Null
        $new = Read-Lines $log
        $new -contains 'active detail' | Should Be $false
        @($new | Where-Object { $_ -like '*A2: api*' -and $_ -like '*HISTORY*' }).Count | Should Be 1
        $root2 = New-TestProject; $log2 = New-Log $root2 $sample
        Move-BuildLogBlocks -ProjectRoot $root2 -Heading 'Build' -Date '2026-09-25' | Out-Null
        (Read-Lines $log2) -contains '## Build State' | Should Be $true
        (Read-Lines $log2) -contains 'active detail' | Should Be $true
    }
    It 'requires -Auto or -Heading' {
        $root = New-TestProject; New-Log $root $sample | Out-Null
        { Move-BuildLogBlocks -ProjectRoot $root } | Should Throw
    }
    It 'keeps CRLF logs CRLF' {
        $root = New-TestProject
        Set-Doc $root 'ALIENTV_BUILD_LOG.md' (($sample -join "`r`n") + "`r`n") | Out-Null
        Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
        $t = [IO.File]::ReadAllText((Join-Path $root 'documentation\ALIENTV_BUILD_LOG.md'))
        ($t -replace "`r`n", '') -match "`n" | Should Be $false
    }
    It 'never loses a line, and never moves a line of an active step outside history sections (randomized, 40 logs)' {
        $rng = New-Object System.Random 4242
        $glyphs = @($G.Done, $G.Parked, $G.InProgress, $G.Testing, $G.Planned, $G.Blocked)
        $activeSet = @($G.InProgress, $G.Testing, $G.Planned, $G.Blocked)
        $sections = @('Status Legend', 'Build State', 'Deploy', 'Decision Log', 'Changelog', 'Learnings', "2026-09-11 $Dash dated", 'Spike verdicts')
        $historyNames = @('Decision Log', 'Changelog', 'Learnings', "2026-09-11 $Dash dated")
        for ($round = 0; $round -lt 40; $round++) {
            $lines = @("# log $round", "preamble $round", '')
            $mustStay = @(); $uid = 0
            foreach ($s in ($sections | Sort-Object { $rng.Next() })) {
                if ($rng.Next(4) -eq 0) { continue }
                $lines += "## $s"; $lines += "sec-line $round-$($uid++)"
                for ($b = 0; $b -lt $rng.Next(4); $b++) {
                    $gl = $glyphs[$rng.Next($glyphs.Count)]
                    $block = @("### X$($uid++): step $Dash $gl status")
                    for ($c = 0; $c -lt $rng.Next(1, 4); $c++) { $block += "content $round-$($uid++)" }
                    if ($rng.Next(5) -eq 0) { $fc = @('```', '~~~')[$rng.Next(2)]; $block += $fc; $block += "## fenced $round-$($uid++)"; $block += $fc }
                    if (($historyNames -notcontains $s) -and ($activeSet -contains $gl)) { $mustStay += $block }
                    $lines += $block; $lines += ''
                }
            }
            $root = New-TestProject; $log = New-Log $root $lines
            Move-BuildLogBlocks -ProjectRoot $root -Auto -Date '2026-09-25' | Out-Null
            $kept = @(Read-Lines $log)
            $after = $kept
            $histFile = & $histPath $root
            if (Test-Path $histFile) { $after += Read-Lines $histFile }
            $pool = @{}
            foreach ($l in $after) { if ($pool.ContainsKey($l)) { $pool[$l]++ } else { $pool[$l] = 1 } }
            foreach ($l in ($lines | Where-Object { $_.Trim() })) {
                ($pool.ContainsKey($l) -and $pool[$l] -gt 0) | Should Be $true
                $pool[$l]--
            }
            foreach ($l in $mustStay) { $kept -contains $l | Should Be $true }
        }
    }
}

Describe 'Get-ProjectLeaf (worktree layout)' {
    It 'names the project after the container when the root is dev' {
        Get-ProjectLeaf 'C:\VibeCode\music-pipeline\dev' | Should Be 'music-pipeline'
        Get-ProjectLeaf 'C:\VibeCode\music-pipeline\dev\' | Should Be 'music-pipeline'
    }
    It 'leaves a flat repo name alone' {
        Get-ProjectLeaf 'C:\VibeCode\music-pipeline' | Should Be 'music-pipeline'
    }
    It 'maps a feature worktree in the layout to dev, named after the container' {
        $box = Join-Path $TestDrive ('lay-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $dev = Join-Path $box 'music-pipeline\dev'
        New-Item -ItemType Directory -Force (Join-Path $dev 'documentation') | Out-Null
        [IO.File]::WriteAllText((Join-Path $dev 'readme.txt'), 'x')
        git -C $dev init -q 2>$null | Out-Null
        git -C $dev add readme.txt 2>$null | Out-Null
        git -C $dev -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        $wt = Join-Path $box 'music-pipeline\feat-music'
        git -C $dev worktree add -q $wt -b feat/music 2>$null | Out-Null
        $root = Resolve-ProjectRoot -Path $wt
        $root | Should Be ([IO.Path]::GetFullPath($dev))
        Get-ProjectLeaf $root | Should Be 'music-pipeline'
        Get-DocsName -ProjectRoot $root | Should Be 'MUSICPIPELINE'
    }
    It 'names a no-docs layout worktree''s %TEMP% brief after the project, from the top or a subfolder (Dexter F2)' {
        # CURRENT-<project>-<branch>.md is the name the worktree tooling checks
        # before removing a finished worktree.
        $box = Join-Path $TestDrive ('lay-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $dev = Join-Path $box 'music-pipeline\dev'
        New-Item -ItemType Directory -Force $dev | Out-Null
        [IO.File]::WriteAllText((Join-Path $dev 'readme.txt'), 'x')
        git -C $dev init -q 2>$null | Out-Null
        git -C $dev add readme.txt 2>$null | Out-Null
        git -C $dev -c user.email=t@t -c user.name=t commit -q -m init 2>$null | Out-Null
        $wt = Join-Path $box 'music-pipeline\feat-music'
        git -C $dev worktree add -q $wt -b feat/music 2>$null | Out-Null
        Get-BriefPath -Cwd $wt -TempDir 'C:\T' | Should Be 'C:\T\CURRENT-music-pipeline-feat-music.md'
        $src = Join-Path $wt 'src'; New-Item -ItemType Directory $src | Out-Null
        Get-BriefPath -Cwd $src -TempDir 'C:\T' | Should Be 'C:\T\CURRENT-music-pipeline-feat-music.md'
    }
}

Describe 'Set-ActiveLane' {
    $log = @('# P - Build Log', '', '## Now', '- x', '', '## Build State', '### A1: t', '') -join "`n"
    function New-LaneProject { $r = New-TestProject -Name 'lanes'; Set-Doc $r 'LANES_BUILD_LOG.md' $log | Out-Null; $r }
    function Read-Log($r) { [IO.File]::ReadAllText((Join-Path $r 'documentation\LANES_BUILD_LOG.md')) }

    It 'creates the section before Build State on first use' {
        $r = New-LaneProject
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/music' -Folder 'feat-music' -Status 'active'
        $t = Read-Log $r
        $t | Should Match '## Active Lanes\n\| Branch \| Folder \| Status \| PR \|\n\|---\|---\|---\|---\|\n\| feat/music \| feat-music \| active \|  \|'
        $t.IndexOf('## Active Lanes') -lt $t.IndexOf('## Build State') | Should Be $true
        $t.EndsWith("`n") | Should Be $true
    }
    It 'updates a row and keeps fields that were not passed' {
        $r = New-LaneProject
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/music' -Folder 'feat-music' -Status 'active'
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/music' -Pr '#12'
        Read-Log $r | Should Match '\| feat/music \| feat-music \| active \| #12 \|'
    }
    It 'is idempotent: the same set twice gives the same bytes' {
        $r = New-LaneProject
        Set-ActiveLane -ProjectRoot $r -Branch 'fix/a' -Folder 'fix-a' -Status 'active'
        $once = Read-Log $r
        Set-ActiveLane -ProjectRoot $r -Branch 'fix/a' -Folder 'fix-a' -Status 'active'
        Read-Log $r | Should Be $once
    }
    It 'removes only the named row' {
        $r = New-LaneProject
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/a' -Folder 'feat-a' -Status 'active'
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/b' -Folder 'feat-b' -Status 'active'
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/a' -Remove
        $t = Read-Log $r
        $t | Should Not Match 'feat/a \|'
        $t | Should Match '\| feat/b \| feat-b \| active \|'
    }
    It 'does not write at all when removing a lane that is not there' {
        $r = New-LaneProject
        $p = Join-Path $r 'documentation\LANES_BUILD_LOG.md'
        $before = (Get-Item $p).LastWriteTimeUtc
        Start-Sleep -Milliseconds 20
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/zzz' -Remove
        (Get-Item $p).LastWriteTimeUtc | Should Be $before
        Read-Log $r | Should Be $log
    }
    It 'keeps CRLF files CRLF' {
        $r = New-TestProject -Name 'lanes'
        Set-Doc $r 'LANES_BUILD_LOG.md' ($log -replace "`n", "`r`n") | Out-Null
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/a' -Folder 'feat-a' -Status 'active'
        (Read-Log $r) -replace "`r`n", '' | Should Not Match "`n"
    }
    It 'rebuilds the table under an Active Lanes heading that lost it (Dexter F13)' {
        $r = New-TestProject -Name 'lanes'
        Set-Doc $r 'LANES_BUILD_LOG.md' (@('# P', '', '## Active Lanes', '', '## Build State', '### A1: t', '') -join "`n") | Out-Null
        Set-ActiveLane -ProjectRoot $r -Branch 'feat/a' -Folder 'feat-a' -Status 'active'
        $t = Read-Log $r
        $t | Should Match '## Active Lanes\n\| Branch \| Folder \| Status \| PR \|\n\|---\|---\|---\|---\|\n\| feat/a \| feat-a \| active \|  \|'
        $t.IndexOf('feat/a') -lt $t.IndexOf('## Build State') | Should Be $true
    }
    It 'refuses a cell value containing a pipe' {
        $r = New-LaneProject
        { Set-ActiveLane -ProjectRoot $r -Branch 'feat/a' -Status 'a|b' } | Should Throw
    }
}
