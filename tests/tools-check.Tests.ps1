# Pester 3.4 tests for /tools: the catalog note's index-row grammar and the
# once-a-day check (tools-check.ps1). Offline: git and HTTP are injected.
# Run: Import-Module Pester -RequiredVersion 3.4.0; Invoke-Pester -Script .\tests\tools-check.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here '..\skills\tools\scripts\tools-check.ps1')

$dot   = [string][char]0xB7      # the middle dot between capability and project tags
$arrow = [string][char]0x2192    # the arrow in 'absorbed -> /x'
$dash  = [string][char]0x2014    # the em dash for an empty Local / project cell

function Row([string]$Tool, [string]$Status, [string]$Local = '-', [string]$Checked = '2026-10-10', [string]$News = '', [string]$Tags = "ui $dot -") {
    "| $Tool | does | $Tags | $Status | use | $Local | $Checked | $News |"
}

function New-ToolsNote {
    # A catalog note under $TestDrive: frontmatter, a Proposed block, the Index
    # with three rows (a clone, a GitHub tool, a web tool), then prose holding
    # an unrelated table. UTF-8 without BOM, LF line ends, like Obsidian writes.
    # reviewed defaults to five days before the fixture's "today" (2026-10-15), so a full run is not review-due unless a test says so.
    param([string]$Checked = '2026-10-01', [string]$Reviewed = '2026-10-10', [switch]$BadRow, [switch]$UnknownTag, [string[]]$ExtraRows = @(),
          [switch]$BlockLists, [switch]$SwappedHeader, [switch]$NoCheckedKey, [string]$CheckedSuffix = '')
    $p = Join-Path $TestDrive ('note-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.md')
    $shadcnTags = if ($UnknownTag) { "ui, zzz $dot $dash" } else { "ui $dot $dash" }
    $lists = if ($BlockLists) {
        @('capabilities:', '  - ui', '  - audio', '  - midi', '  - mcp', '  - reverse-eng', '  - image-gen', '  - skills', 'projects:', '  - reaper', '  - alien-tv', '  - claude-custom', '  - agent-creator')
    } else {
        @('capabilities: [ui, audio, midi, mcp, reverse-eng, image-gen, skills]', 'projects: [reaper, alien-tv, claude-custom, agent-creator]')
    }
    $header = if ($SwappedHeader) { '| Tool | Does | Tags | Status | Use | Local | News | Checked |' } else { '| Tool | Does | Tags | Status | Use | Local | Checked | News |' }
    $lines = @('---', 'tags: [ai, resources]', 'created: 2026-07-09')
    if (-not $NoCheckedKey) { $lines += "checked: $Checked$CheckedSuffix" }
    $lines += @("reviewed: $Reviewed") + $lists + @('---', '',
        '# Curated AI Resources', '', '## Proposed integrations (2026-10-01)', '1. nothing yet', '',
        '## Index', '', $header, '|---|---|---|---|---|---|---|---|',
        "| [NeuralNote](https://github.com/DamRsn/NeuralNote) | audio to MIDI | audio, midi $dot reaper | cloned | build it | NeuralNote | 2026-09-16 | |",
        "| [banana-claude](https://github.com/AgriciDaniel/banana-claude) | image gen | image-gen $dot alien-tv | noted | /absorb | $dash | 2026-10-01 | |",
        "|  [shadcn](https://ui.shadcn.com/)  |   components | $shadcnTags | noted | copy in | $dash | 2026-10-01 |  |"   # odd padding on purpose: untouched rows stay byte-identical
    )
    if ($BadRow) { $lines += "| [bad](https://github.com/x/bad) | d | ui $dot $dash | maybe | u | $dash | 2026-10-01 | |" }
    $lines += $ExtraRows
    $lines += @('', '## 1 . Prose', '', 'Some prose with an unrelated table:', '', '| a | b |', '|---|---|', '| 1 | 2 |', '')
    [IO.File]::WriteAllText($p, ($lines -join "`n"), (New-Object Text.UTF8Encoding $false))
    return $p
}

Describe 'ConvertFrom-ToolsRow' {
    It 'parses a linked row with capability and project tags' {
        $r = ConvertFrom-ToolsRow "| [banana-claude](https://github.com/AgriciDaniel/banana-claude) | Claude directs Gemini image models | image-gen $dot alien-tv, fluxlatam | noted | /absorb it | $dash | 2026-10-15 | |"
        $r.Name | Should Be 'banana-claude'
        $r.Url | Should Be 'https://github.com/AgriciDaniel/banana-claude'
        ($r.Caps -join ',') | Should Be 'image-gen'
        ($r.Projects -join ',') | Should Be 'alien-tv,fluxlatam'
        $r.StatusKind | Should Be 'noted'
        $r.Use | Should Be '/absorb it'
        $r.Local | Should Be ''
        $r.Checked | Should Be '2026-10-15'
        $r.News | Should Be ''
    }
    It 'parses a wikilinked row, a nested Local path and a url elsewhere in the row' {
        $r = ConvertFrom-ToolsRow "| [[Tools/External/NeuralNote\|NeuralNote]] | audio to MIDI, https://github.com/DamRsn/NeuralNote | audio, midi $dot reaper | cloned | build from source | game-dev-agents\Claude-Code-Game-Studios | 2026-09-16 | +12 commits since 2026-09-16 |"
        $r.Name | Should Be 'NeuralNote'
        $r.Url | Should Be 'https://github.com/DamRsn/NeuralNote'
        $r.Local | Should Be 'game-dev-agents\Claude-Code-Game-Studios'
        $r.News | Should Be '+12 commits since 2026-09-16'
    }
    It 'parses a bare name and an empty project side' {
        $r = ConvertFrom-ToolsRow (Row 'Getpoppy' 'noted' $dash '2026-10-15' '' "video $dot $dash")
        $r.Name | Should Be 'Getpoppy'
        $r.Url | Should Be ''
        @($r.Projects).Count | Should Be 0
    }
    It 'strips a backtick, dot or bracket glued to a url in the Use or Does cell' {
        (ConvertFrom-ToolsRow "| a | see https://github.com/o/r. | ui $dot - | noted | ``/absorb https://github.com/o/r`` | - | 2026-10-10 | |").Url | Should Be 'https://github.com/o/r'
        (ConvertFrom-ToolsRow "| a | <https://github.com/o/r> | ui $dot - | noted | u | - | 2026-10-10 | |").Url | Should Be 'https://github.com/o/r'
    }
    It 'parses every status form' {
        (ConvertFrom-ToolsRow (Row 'a' "absorbed $arrow /gordo")).StatusKind | Should Be 'absorbed'
        (ConvertFrom-ToolsRow (Row 'a' "absorbed $arrow /gordo")).StatusTarget | Should Be '/gordo'
        (ConvertFrom-ToolsRow (Row 'a' 'absorbed -> el-gordo')).StatusTarget | Should Be 'el-gordo'
        $p = ConvertFrom-ToolsRow (Row 'a' 'parked until 2026-12-01 (needs GPU)')
        $p.StatusKind | Should Be 'parked'
        $p.StatusUntil | Should Be '2026-12-01'
        (ConvertFrom-ToolsRow (Row 'a' 'dropped (too heavy)')).StatusKind | Should Be 'dropped'
        (ConvertFrom-ToolsRow (Row 'a' 'dropped')).StatusKind | Should Be 'dropped'
        (ConvertFrom-ToolsRow (Row 'a' 'in use')).StatusKind | Should Be 'in use'
        (ConvertFrom-ToolsRow (Row 'a' 'trialled')).StatusKind | Should Be 'trialled'
    }
    It 'returns null for a line that is not a table row' {
        ConvertFrom-ToolsRow 'plain prose' | Should Be $null
        ConvertFrom-ToolsRow '' | Should Be $null
    }
    It 'returns an error for the wrong cell count' {
        (ConvertFrom-ToolsRow '| only | three | cells |').Error | Should Match 'cells'
    }
    It 'returns an error for a status outside the grammar' {
        (ConvertFrom-ToolsRow (Row 'a' 'maybe')).Error | Should Match 'status'
    }
    It 'returns an error for a malformed Checked date' {
        (ConvertFrom-ToolsRow (Row 'a' 'noted' '-' 'yesterday')).Error | Should Match 'Checked'
    }
}

Describe 'ConvertTo-ToolsRow' {
    It 'round-trips a parsed row byte for byte' {
        $line = "| [rea](https://github.com/morluto/rea) | reverse-engineering MCP | mcp, reverse-eng $dot claude-custom | cloned | add the MCP entry | rea | 2026-10-15 | |"
        ConvertTo-ToolsRow (ConvertFrom-ToolsRow $line) | Should Be $line
    }
    It 'keeps text after the final pipe' {
        $line = "| a | does | ui $dot - | noted | use | - | 2026-10-10 | |  <!-- keep -->"
        ConvertTo-ToolsRow (ConvertFrom-ToolsRow $line) | Should Be $line
    }
    It 'writes a changed Checked and News back into their cells' {
        $r = ConvertFrom-ToolsRow (Row 'a' 'cloned' 'a' '2026-10-01')
        $r.Checked = '2026-10-15'; $r.News = '+3 commits since 2026-10-01'
        ConvertTo-ToolsRow $r | Should Be (Row 'a' 'cloned' 'a' '2026-10-15' '+3 commits since 2026-10-01')
    }
}

Describe 'Read-ToolsNote' {
    It 'reads the frontmatter dates and flow-style lists' {
        $n = Read-ToolsNote (New-ToolsNote)
        $n.Checked | Should Be '2026-10-01'
        $n.Reviewed | Should Be '2026-10-10'
        ($n.Capabilities -join ',') | Should Be 'ui,audio,midi,mcp,reverse-eng,image-gen,skills'
        ($n.Projects -contains 'reaper') | Should Be $true
    }
    It 'reads block-style lists as Obsidian Properties writes them' {
        $n = Read-ToolsNote (New-ToolsNote -BlockLists)
        ($n.Capabilities -join ',') | Should Be 'ui,audio,midi,mcp,reverse-eng,image-gen,skills'
        ($n.Projects -join ',') | Should Be 'reaper,alien-tv,claude-custom,agent-creator'
        @($n.Warnings).Count | Should Be 0
    }
    It 'reads the date in front of a trailing comment' {
        (Read-ToolsNote (New-ToolsNote -CheckedSuffix '   # the guard')).Checked | Should Be '2026-10-01'
    }
    It 'reads only the Index rows, not the header or the unrelated table' {
        $n = Read-ToolsNote (New-ToolsNote)
        @($n.Rows).Count | Should Be 3
        ($n.Rows | ForEach-Object { $_.Name }) -join ',' | Should Be 'NeuralNote,banana-claude,shadcn'
    }
    It 'refuses a header whose columns are not in the expected order' {
        $n = Read-ToolsNote (New-ToolsNote -SwappedHeader)
        @($n.Rows).Count | Should Be 0
        ($n.Errors -join ';') | Should Match 'header'
    }
    It 'reports a row that does not parse and keeps the others' {
        $n = Read-ToolsNote (New-ToolsNote -BadRow)
        @($n.Errors).Count | Should Be 1
        $n.Errors[0] | Should Match 'bad'
        @($n.Rows).Count | Should Be 3
    }
    It 'reports a tag outside the closed lists as a warning, not an error' {
        $n = Read-ToolsNote (New-ToolsNote -UnknownTag)
        @($n.Errors).Count | Should Be 0
        ($n.Warnings -join ';') | Should Match 'zzz'
        @($n.Rows).Count | Should Be 3
    }
    It 'returns null for a missing note' {
        Read-ToolsNote (Join-Path $TestDrive 'nope.md') | Should Be $null
    }
}

Describe 'Update-ToolsNote' {
    It 'applies the changes by name and moves checked:, leaving every other line byte-identical' {
        $p = New-ToolsNote
        $before = [IO.File]::ReadAllText($p)
        Update-ToolsNote -Path $p -Changes @{ 'NeuralNote' = @{ Checked = '2026-10-15'; News = 'upstream 2026-10-14, +12 commits since 2026-09-16' } } -Checked '2026-10-15'
        $after = [IO.File]::ReadAllText($p)
        $after.Contains('| NeuralNote | 2026-10-15 | upstream 2026-10-14, +12 commits since 2026-09-16 |') | Should Be $true
        $after.Contains("`nchecked: 2026-10-15`n") | Should Be $true
        $after.Contains("|  [shadcn](https://ui.shadcn.com/)  |   components |") | Should Be $true
        $after.Contains("| 1 | 2 |") | Should Be $true
        $after.Contains("`r") | Should Be $false
        ($after -split "`n").Count | Should Be (($before -split "`n").Count)
        [IO.File]::ReadAllBytes($p)[0] | Should Be 0x2D    # '-': no BOM
    }
    It 'applies onto the note as it is now, not as it was read: an edit saved meanwhile survives' {
        $p = New-ToolsNote
        $stale = Read-ToolsNote $p
        $t = [IO.File]::ReadAllText($p)
        $t = $t.Replace('1. nothing yet', '1. banana-claude first').Replace('| /absorb |', '| /absorb now |')
        [IO.File]::WriteAllText($p, $t, (New-Object Text.UTF8Encoding $false))
        Update-ToolsNote -Path $p -Changes @{ 'NeuralNote' = @{ Checked = '2026-10-15'; News = 'x' } } -Checked '2026-10-15'
        $after = [IO.File]::ReadAllText($p)
        $after.Contains('1. banana-claude first') | Should Be $true
        $after.Contains('| /absorb now |') | Should Be $true
        $after.Contains('| NeuralNote | 2026-10-15 | x |') | Should Be $true
        $stale.Rows[0].Checked | Should Be '2026-09-16'    # the stale object was never the source
    }
    It 'keeps a comment after the checked: date' {
        $p = New-ToolsNote -CheckedSuffix '   # the guard'
        Update-ToolsNote -Path $p -Changes @{} -Checked '2026-10-15'
        ([IO.File]::ReadAllText($p)).Contains("checked: 2026-10-15   # the guard") | Should Be $true
    }
    It 'inserts checked: when the frontmatter has none' {
        $p = New-ToolsNote -NoCheckedKey
        Update-ToolsNote -Path $p -Changes @{} -Checked '2026-10-15'
        $t = [IO.File]::ReadAllText($p)
        $t.Contains("`nchecked: 2026-10-15`n") | Should Be $true
        (Read-ToolsNote $p).Rows.Count | Should Be 3
    }
    It 'keeps CRLF line ends and a BOM when the note has them' {
        $p = New-ToolsNote
        [IO.File]::WriteAllText($p, ([IO.File]::ReadAllText($p) -replace "`n", "`r`n"), (New-Object Text.UTF8Encoding $true))
        Update-ToolsNote -Path $p -Changes @{ 'NeuralNote' = @{ Checked = '2026-10-15'; News = '' } } -Checked '2026-10-15'
        $bytes = [IO.File]::ReadAllBytes($p)
        $bytes[0] | Should Be 0xEF
        $t = [IO.File]::ReadAllText($p)
        $t.Contains("checked: 2026-10-15`r`n") | Should Be $true
        ($t -split "`r`n").Count | Should Be (($t -split "`n").Count)
    }
    It 'returns false and removes its temp file when the note is locked by another program' {
        $p = New-ToolsNote
        $before = [IO.File]::ReadAllText($p)
        $lock = [IO.File]::Open($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)   # readers allowed, writers and deleters blocked, as a sync client holds it
        try { Update-ToolsNote -Path $p -Changes @{} -Checked '2026-10-15' | Should Be $false }
        finally { $lock.Dispose() }
        @(Get-ChildItem (Split-Path $p) -Filter '*.tmp').Count | Should Be 0
        [IO.File]::ReadAllText($p) | Should Be $before
    }
    It 'leaves no temp file behind and returns false when the note vanished' {
        $p = New-ToolsNote
        Update-ToolsNote -Path $p -Changes @{} -Checked '2026-10-15' | Should Be $true
        @(Get-ChildItem (Split-Path $p) -Filter '*.tmp').Count | Should Be 0
        Remove-Item $p
        Update-ToolsNote -Path $p -Changes @{} -Checked '2026-10-15' | Should Be $false
    }
}

function New-FakeGit {
    # A stand-in for git: records every call in $global:gitCalls, answers
    # rev-parse (sha 'aaa' before the fetch, 'bbb' after it unless -Unchanged),
    # fetch, log and rev-list from the parameters. Stdout and stderr are separate.
    param([string]$RevListOut = '0', [int]$FetchExit = 0, [int]$RevParseExit = 0, [int]$RevListExit = 0, [string]$FetchErr = '',
          [string]$LastCommit = '2026-10-14T10:00:00+00:00', [string]$RevListErr = '', [switch]$Unchanged)
    $global:gitCalls = @()
    $state = @{ fetched = $false }
    return {
        param([string[]]$GitArgs)
        $global:gitCalls += ,($GitArgs -join ' ')
        if ($GitArgs -contains 'rev-parse') {
            if ($RevParseExit -ne 0) { return @{ out = ''; err = 'fatal: ambiguous argument'; exit = $RevParseExit } }
            return @{ out = $(if ($state.fetched -and -not $Unchanged) { 'bbb' } else { 'aaa' }); err = ''; exit = 0 }
        }
        if ($GitArgs -contains 'fetch') { $state.fetched = $true; return @{ out = ''; err = $FetchErr; exit = $FetchExit } }
        if ($GitArgs -contains 'log') { return @{ out = $LastCommit; err = ''; exit = 0 } }
        if ($GitArgs -contains 'rev-list') { return @{ out = $RevListOut; err = $RevListErr; exit = $RevListExit } }
        return @{ out = ''; err = ''; exit = 0 }
    }.GetNewClosure()
}

function New-RepoDir([switch]$NoGit) {
    $d = Join-Path $TestDrive ('repo-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    New-Item -ItemType Directory -Force $d | Out-Null
    if (-not $NoGit) { New-Item -ItemType Directory -Force (Join-Path $d '.git') | Out-Null }
    return $d
}

Describe 'Get-RepoNews' {
    It 'is moved when the remote pointer changed during the fetch: before..after counted, latest commit named' {
        $d = New-RepoDir
        $r = Get-RepoNews -Path $d -Git (New-FakeGit -RevListOut '12')
        $r.News | Should Be '+12 commits, latest 2026-10-14'
        $r.Moved | Should Be $true
        $r.Checked | Should Be $true
        $global:gitCalls[0] | Should Be "-C $d rev-parse origin/HEAD"
        $global:gitCalls[1] | Should Be "-C $d -c core.fsmonitor=false fetch --quiet --no-recurse-submodules origin"
        $global:gitCalls[2] | Should Be "-C $d rev-parse origin/HEAD"
        $global:gitCalls[3] | Should Be "-C $d rev-list --count aaa..bbb"
        $global:gitCalls[4] | Should Match 'log -1 --format=%cI origin/HEAD$'
        ($global:gitCalls | Where-Object { $_ -match 'pull|checkout|merge|reset|--since' }).Count | Should Be 0
    }
    It 'is not moved when the pointer did not change, whatever the tip is dated (the two-night replay)' {
        $r = Get-RepoNews -Path (New-RepoDir) -Git (New-FakeGit -Unchanged -RevListOut '12' -LastCommit '2026-10-15T23:00:00+00:00')
        $r.Moved | Should Be $false
        $r.News | Should Be ''
        ($global:gitCalls | Where-Object { $_ -match 'rev-list|log' }).Count | Should Be 0
    }
    It 'is moved on a delayed push: a commit dated before the last check that arrived after it (Dexter R2-1)' {
        $r = Get-RepoNews -Path (New-RepoDir) -Git (New-FakeGit -RevListOut '1' -LastCommit '2026-10-15T23:30:00-04:00')
        $r.Moved | Should Be $true
        $r.News | Should Be '+1 commits, latest 2026-10-15'
    }
    It 'counts from stdout alone even when git also warns on stderr' {
        (Get-RepoNews -Path (New-RepoDir) -Git (New-FakeGit -RevListOut '12' -RevListErr 'warning: refname is ambiguous')).News | Should Match '^\+12 commits'
    }
    It 'reports a fetch failure as a problem and does not count the row as checked' {
        $r = Get-RepoNews -Path (New-RepoDir) -Git (New-FakeGit -FetchExit 128 -FetchErr "fatal: could not read from remote`nsecond line")
        $r.News | Should Be 'fetch failed: fatal: could not read from remote'
        $r.Checked | Should Be $false
        $r.Problem | Should Be $true
    }
    It 'says so for a folder that is not a git repo, without calling git' {
        $r = Get-RepoNews -Path (New-RepoDir -NoGit) -Git (New-FakeGit)
        $r.News | Should Be 'not a git repo'
        $r.Checked | Should Be $true
        $r.Problem | Should Be $true
        @($global:gitCalls).Count | Should Be 0
    }
    It 'says so for a missing folder' {
        (Get-RepoNews -Path (Join-Path $TestDrive 'gone') -Git (New-FakeGit)).News | Should Be 'folder missing'
    }
    It 'reports no upstream when origin/HEAD and @{u} both fail, without fetching' {
        $r = Get-RepoNews -Path (New-RepoDir) -Git (New-FakeGit -RevParseExit 128)
        $r.News | Should Be 'no upstream branch'
        $r.Checked | Should Be $true
        ($global:gitCalls | Where-Object { $_ -match 'rev-parse @\{u\}' }).Count | Should Be 1
        ($global:gitCalls | Where-Object { $_ -match 'fetch' }).Count | Should Be 0
    }
}

Describe 'Invoke-ToolsGit (the real wrapper)' {
    It 'runs git and returns stdout and the exit code' {
        $r = Invoke-ToolsGit @('--version')
        $r.exit | Should Be 0
        $r.out | Should Match '^git version'
    }
    It 'suppresses credential prompts through the environment' {
        $r = Invoke-ToolsGit -Exe 'powershell' -GitArgs @('-NoProfile', '-Command', 'Write-Output ($env:GIT_TERMINAL_PROMPT + $env:GCM_INTERACTIVE)')
        $r.out.Trim() | Should Be '0never'
    }
    It 'kills a hung process after the timeout and reports it' {
        $r = Invoke-ToolsGit -Exe 'powershell' -GitArgs @('-NoProfile', '-Command', 'Start-Sleep 10') -TimeoutSec 1
        $r.exit | Should Be 124
        $r.err | Should Match 'timed out after 1 s'
    }
}

function New-FakeHttp([int]$Status = 200, [string]$Body = '') {
    $global:httpCalls = @()
    return { param([string]$Url) $global:httpCalls += $Url; return @{ status = $Status; body = $Body } }.GetNewClosure()
}

function LocalDate([string]$Iso) { [DateTimeOffset]::Parse($Iso, [Globalization.CultureInfo]::InvariantCulture).ToLocalTime().ToString('yyyy-MM-dd') }

Describe 'Get-GitHubNews' {
    It 'asks the repos endpoint and reports a push on or after the last check, in local time' {
        $r = Get-GitHubNews -Url 'https://github.com/DamRsn/NeuralNote' -Since '2026-10-01' -Http (New-FakeHttp -Body '{"pushed_at":"2026-10-12T10:00:00Z"}')
        $r.News | Should Be ('pushed ' + (LocalDate '2026-10-12T10:00:00Z'))
        $r.Moved | Should Be $true
        $r.Checked | Should Be $true
        $r.RateLimited | Should Be $false
        $global:httpCalls[0] | Should Be 'https://api.github.com/repos/DamRsn/NeuralNote'
    }
    It 'counts a push on the same day as the last check (a push after that night''s check is never lost)' {
        $local = LocalDate '2026-10-12T12:00:00Z'
        $r = Get-GitHubNews -Url 'https://github.com/o/r' -Since $local -Http (New-FakeHttp -Body '{"pushed_at":"2026-10-12T12:00:00Z"}')
        $r.Moved | Should Be $true
        $r.News | Should Be "pushed $local"
    }
    It 'is not moved when the push is before the last check' {
        $r = Get-GitHubNews -Url 'https://github.com/o/r' -Since '2026-10-14' -Http (New-FakeHttp -Body '{"pushed_at":"2026-10-12T12:00:00Z"}')
        $r.Moved | Should Be $false
        $r.News | Should Be ''
    }
    It 'strips .git and anything after the repo name from the url' {
        Get-GitHubNews -Url 'https://github.com/o/r.git' -Since '' -Http (New-FakeHttp -Body '{"pushed_at":"2026-10-12T10:00:00Z"}') | Out-Null
        $global:httpCalls[0] | Should Be 'https://api.github.com/repos/o/r'
        Get-GitHubNews -Url 'https://github.com/o/r/tree/main/x' -Since '' -Http (New-FakeHttp -Body '{"pushed_at":"2026-10-12T10:00:00Z"}') | Out-Null
        $global:httpCalls[0] | Should Be 'https://api.github.com/repos/o/r'
    }
    It 'refuses an owner or repo with characters GitHub does not allow, without calling' {
        Get-GitHubNews -Url 'https://github.com/o/r%60' -Since '' -Http (New-FakeHttp) | Should Be $null
        @($global:httpCalls).Count | Should Be 0
    }
    It 'signals the rate limit only on a 403 that says so' {
        $r = Get-GitHubNews -Url 'https://github.com/o/r' -Since '' -Http (New-FakeHttp -Status 403 -Body '{"message":"API rate limit exceeded for 1.2.3.4"}')
        $r.RateLimited | Should Be $true
        $r.Checked | Should Be $false
        $b = Get-GitHubNews -Url 'https://github.com/o/r' -Since '' -Http (New-FakeHttp -Status 403 -Body '{"message":"Repository access blocked"}')
        $b.RateLimited | Should Be $false
        $b.News | Should Be 'blocked on GitHub (403)'
        $b.Checked | Should Be $true
        $b.Problem | Should Be $true
    }
    It 'signals a transient failure (network down, 5xx) so the caller stops asking' {
        foreach ($s in 0, 500, 503) {
            $r = Get-GitHubNews -Url 'https://github.com/o/r' -Since '' -Http (New-FakeHttp -Status $s)
            $r.Transient | Should Be $true
            $r.Checked | Should Be $false
        }
    }
    It 'reports a 404 as a problem and counts the row as checked' {
        $r = Get-GitHubNews -Url 'https://github.com/o/r' -Since '' -Http (New-FakeHttp -Status 404)
        $r.News | Should Be 'not found on GitHub (404)'
        $r.Checked | Should Be $true
        $r.Problem | Should Be $true
    }
    It 'ignores a url that is not a GitHub repo' {
        Get-GitHubNews -Url 'https://ui.shadcn.com/' -Since '' -Http (New-FakeHttp) | Should Be $null
        Get-GitHubNews -Url '' -Since '' -Http (New-FakeHttp) | Should Be $null
    }
}

function New-ReposRoot([string[]]$Clones = @('NeuralNote')) {
    # A Repos folder with one git-looking clone per name.
    $root = Join-Path $TestDrive ('repos-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    New-Item -ItemType Directory -Force $root | Out-Null
    foreach ($c in $Clones) { New-Item -ItemType Directory -Force (Join-Path $root "$c\.git") | Out-Null }
    return $root
}

function Check($Note, [hashtable]$More = @{}) {
    # Invoke-ToolsCheck with the fixture defaults: today 2026-10-15, NeuralNote last upstream commit 2026-10-14 and 12 since, GitHub pushed 2026-10-12.
    $p = @{ Note = $Note; ReposRoot = (New-ReposRoot); Today = '2026-10-15'; Git = (New-FakeGit -RevListOut '12'); Http = (New-FakeHttp -Body '{"pushed_at":"2026-10-12T10:00:00Z"}') }
    foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
    return Invoke-ToolsCheck @p
}
$pushedLocal = LocalDate '2026-10-12T10:00:00Z'

Describe 'Invoke-ToolsCheck' {
    It 'is a no-op when the note was checked today' {
        $r = Check (New-ToolsNote -Checked '2026-10-15')
        $r.Exit | Should Be 0
        $r.Skipped | Should Match 'already checked today'
        $r.Looked | Should Be 0
        @($global:gitCalls).Count | Should Be 0
    }
    It 'checks the clone and the GitHub row, skips the web row, and writes the note' {
        $p = New-ToolsNote
        $r = Check $p
        $r.Exit | Should Be 0
        $r.Looked | Should Be 2
        @($r.Moved).Count | Should Be 2
        $t = [IO.File]::ReadAllText($p)
        $t.Contains('| NeuralNote | 2026-10-15 | +12 commits, latest 2026-10-14 |') | Should Be $true
        $t.Contains("| 2026-10-15 | pushed $pushedLocal |") | Should Be $true
        $t.Contains("|  [shadcn](https://ui.shadcn.com/)  |   components |") | Should Be $true
        $t.Contains("`nchecked: 2026-10-15`n") | Should Be $true
        $global:gitCalls[1] | Should Match 'NeuralNote -c core.fsmonitor=false fetch --quiet --no-recurse-submodules origin$'
    }
    It 'does not report a News line identical to the one already on the row' {
        $extra = "| [two](https://github.com/o/two) | d | ui $dot $dash | noted | u | $dash | 2026-10-01 | pushed $pushedLocal |"
        $r = Check (New-ToolsNote -ExtraRows @($extra))
        ($r.Moved | Where-Object { $_ -match '^two:' }).Count | Should Be 0
        ($r.Moved | Where-Object { $_ -match '^banana-claude:' }).Count | Should Be 1
        $r.Looked | Should Be 3
    }
    It 'runs with -Force on the same day' {
        (Check (New-ToolsNote -Checked '2026-10-15') @{ Force = $true }).Looked | Should Be 2
    }
    It 'refreshes one row with -Row, case-insensitive, and leaves checked: alone' {
        $p = New-ToolsNote
        $r = Check $p @{ Row = 'neuralnote' }
        $r.Looked | Should Be 1
        @($global:httpCalls).Count | Should Be 0
        $t = [IO.File]::ReadAllText($p)
        $t.Contains('| NeuralNote | 2026-10-15 |') | Should Be $true
        $t.Contains("checked: 2026-10-01") | Should Be $true
    }
    It 'exits 1 when -Row names no row' {
        $r = Check (New-ToolsNote) @{ Row = 'nope' }
        $r.Exit | Should Be 1
        ($r.Errors -join ';') | Should Match "row 'nope' not found"
    }
    It 'exits 3 when the note is missing and writes nothing' {
        $r = Check (Join-Path $TestDrive 'nope.md')
        $r.Exit | Should Be 3
        $r.Report | Should Match 'not on this machine'
    }
    It 'exits 2 when the review is seven or more days old, 0 before that' {
        (Check (New-ToolsNote -Reviewed '2026-10-08')).Exit | Should Be 2
        (Check (New-ToolsNote -Reviewed '2026-10-09')).Exit | Should Be 0
        (Check (New-ToolsNote -Reviewed '')).Exit | Should Be 2
    }
    It 'does not flag the review on a -Row run' {
        (Check (New-ToolsNote -Reviewed '2026-09-01') @{ Row = 'NeuralNote' }).Exit | Should Be 0
    }
    It 'exits 1 for a row that does not parse, after checking the others' {
        $r = Check (New-ToolsNote -BadRow)
        $r.Exit | Should Be 1
        $r.Looked | Should Be 2
        $r.Report | Should Match 'did not parse'
    }
    It 'lets a due review win over a parse error, so /bedtime still reviews' {
        $r = Check (New-ToolsNote -BadRow -Reviewed '2026-09-01')
        $r.Exit | Should Be 2
        $r.Report | Should Match 'did not parse'
        $r.Report | Should Match 'weekly review due'
    }
    It 'refuses the whole run when the header is wrong, writing nothing' {
        $p = New-ToolsNote -SwappedHeader
        $before = [IO.File]::ReadAllText($p)
        $r = Check $p
        $r.Exit | Should Be 1
        $r.Looked | Should Be 0
        [IO.File]::ReadAllText($p) | Should Be $before
    }
    It 'stops asking GitHub after a rate limit and leaves those rows unchanged' {
        $extra = "| [two](https://github.com/o/two) | d | ui $dot $dash | noted | u | $dash | 2026-10-01 | |"
        $p = New-ToolsNote -ExtraRows @($extra)
        $r = Check $p @{ Http = (New-FakeHttp -Status 403 -Body '{"message":"API rate limit exceeded"}') }
        $r.Exit | Should Be 0
        $r.ApiSkipped | Should Be 2
        $r.Looked | Should Be 1
        @($global:httpCalls).Count | Should Be 1
        $t = [IO.File]::ReadAllText($p)
        $t.Contains('| /absorb | ' + $dash + ' | 2026-10-01 | |') | Should Be $true
        $r.Report | Should Match 'rate limit'
    }
    It 'stops asking GitHub when the network is down and leaves those rows unchanged' {
        $extra = "| [two](https://github.com/o/two) | d | ui $dot $dash | noted | u | $dash | 2026-10-01 | real news |"
        $p = New-ToolsNote -ExtraRows @($extra)
        $r = Check $p @{ Http = (New-FakeHttp -Status 0) }
        $r.ApiSkipped | Should Be 2
        @($global:httpCalls).Count | Should Be 1
        ([IO.File]::ReadAllText($p)).Contains('| 2026-10-01 | real news |') | Should Be $true
        $r.Report | Should Match 'GitHub unreachable'
    }
    It 'skips absorbed, parked and dropped rows even when they have a Local' {
        $extra = @(
            "| [a](https://github.com/o/a) | d | ui $dot $dash | absorbed $arrow /a | u | NeuralNote | 2026-10-01 | |",
            "| [b](https://github.com/o/b) | d | ui $dot $dash | parked until 2026-12-01 (later) | u | NeuralNote | 2026-10-01 | |",
            "| [c](https://github.com/o/c) | d | ui $dot $dash | dropped (no) | u | NeuralNote | 2026-10-01 | |"
        )
        $r = Check (New-ToolsNote -ExtraRows $extra)
        $r.Looked | Should Be 2
        @($global:gitCalls).Count | Should Be 5    # rev-parse, fetch, rev-parse, rev-list, log: NeuralNote only
        @($global:httpCalls).Count | Should Be 1
    }
    It 'reports a missing clone folder as a problem, not as moved' {
        $p = New-ToolsNote
        $r = Check $p @{ ReposRoot = (New-ReposRoot -Clones @()) }
        $r.Looked | Should Be 2
        @($r.Moved).Count | Should Be 1
        @($r.Problems).Count | Should Be 1
        ([IO.File]::ReadAllText($p)).Contains('| NeuralNote | 2026-10-15 | folder missing |') | Should Be $true
        $r.Report | Should Match '1 problem'
    }
    It 'refuses a Local that escapes the Repos folder, without calling git' {
        $extra = "| [esc](https://github.com/o/esc) | d | ui $dot $dash | cloned | u | ..\outside | 2026-10-01 | |"
        $r = Check (New-ToolsNote -ExtraRows @($extra))
        ($r.Problems -join ';') | Should Match 'esc: Local escapes'
        ($global:gitCalls | Where-Object { $_ -match 'outside' }).Count | Should Be 0
    }
    It 'leaves a row untouched on a fetch failure and lists it as unchecked' {
        $p = New-ToolsNote
        $r = Check $p @{ Git = (New-FakeGit -FetchExit 128 -FetchErr 'fatal: no') }
        $r.Looked | Should Be 1
        $r.Unchecked | Should Be 1
        ([IO.File]::ReadAllText($p)).Contains('| NeuralNote | 2026-09-16 | |') | Should Be $true
        $r.Report | Should Match '- NeuralNote: fetch failed: fatal: no'
    }
    It '-WhatIf writes nothing and still reports' {
        $p = New-ToolsNote
        $before = [IO.File]::ReadAllText($p)
        $r = Check $p @{ WhatIf = $true }
        [IO.File]::ReadAllText($p) | Should Be $before
        $r.Report | Should Match 'NeuralNote: \+12 commits, latest 2026-10-14'
    }
    It 'formats the report block' {
        $r = Check (New-ToolsNote -Reviewed '2026-10-01')
        $r.Report | Should Match '^## Tools \(2026-10-15\)'
        $r.Report | Should Match 'checked 2 rows, 2 moved'
        $r.Report | Should Match '- NeuralNote: \+12 commits, latest 2026-10-14'
        $r.Report | Should Match "- banana-claude: pushed $pushedLocal"
        $r.Report | Should Match 'weekly review due \(last 2026-10-01\)'
    }
    It 'reports the no-op in the block too' {
        (Check (New-ToolsNote -Checked '2026-10-15')).Report | Should Match 'already checked today \(2026-10-15\)'
    }
}

Describe 'tools-check.ps1 as a script' {
    It 'exits 3 for a missing note' {
        $script = Join-Path $here '..\skills\tools\scripts\tools-check.ps1'
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script -Note (Join-Path $TestDrive 'nope.md') -Report 2>&1 | ForEach-Object { "$_" }
        $LASTEXITCODE | Should Be 3
        ($out -join "`n") | Should Match 'not on this machine'
    }
}

Remove-Variable -Name gitCalls, httpCalls -Scope Global -ErrorAction SilentlyContinue
