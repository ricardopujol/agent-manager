<#
.SYNOPSIS
    Helpers for the /sync-docs skill. Dot-source this file; the thin entry
    scripts next to it (sync-start, sync-finish, add-history, set-status,
    split-build-log, sync-docs-trigger) are what the skill and the hook call.

    Everything here exists so the model never has to READ or RE-EMIT a large
    document to do mechanical work: appending history, flipping a status,
    archiving finished steps and mirroring to the vault are all done by script.

    Keep this file ASCII-only: Windows PowerShell 5.1 reads BOM-less .ps1 files
    as ANSI, so a literal em-dash or emoji here breaks parsing. Non-ASCII
    characters are built from code points instead.
#>

$script:Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$script:EmDash     = [string][char]0x2014
$script:DefaultVault = 'C:\Users\you\Obsidian-Vault\Tools\VibeCode'

$SyncDocsGlyph = @{
    Planned    = [char]::ConvertFromUtf32(0x1F535)
    InProgress = [char]::ConvertFromUtf32(0x1F7E1)
    Testing    = [char]::ConvertFromUtf32(0x1F7E3)
    Done       = [char]::ConvertFromUtf32(0x1F7E2)
    Parked     = [string][char]0x26AA
    Blocked    = [char]::ConvertFromUtf32(0x1F534)
}

$script:HistoryKinds = @('decision', 'problem', 'learning', 'change', 'doc-change', 'status', 'note')
$script:ManagedStatusPattern = '^status/(active|paused|shipped|blocked)$'
$script:HistorySectionPattern = '(?m)^## +(Changes from the Plan|Problems & Solutions|Learnings|Decision Log|Document Changes|Changelog|\d{4}-\d{2}-\d{2})'
# Doc types sync-docs maintains itself, or that are never "satellite" changes to reconcile.
$script:OwnedTypes = @('build-log', 'build-history', 'index', 'handoff')

# --- Roots and naming -------------------------------------------------------------

function Get-DocsDir {
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $d = Get-ChildItem -LiteralPath $ProjectRoot -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ieq 'documentation' } | Select-Object -First 1
    if ($d) { return $d.FullName }
    return $null
}

function Test-HasLivingDocs([string]$ProjectRoot) {
    # A documentation/ folder alone isn't enough: a worktree can hold one with
    # only tracked files (e.g. a README) while the living docs are gitignored.
    $d = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $d) { return $false }
    return [bool](Get-ChildItem -LiteralPath $d -Filter '*_BUILD_LOG.md' -File -ErrorAction SilentlyContinue |
        Select-Object -First 1)
}

function Resolve-ProjectRoot {
    # Where a path's docs live.
    # - Not a linked worktree (a plain repo, or no git at all): a folder with a
    #   documentation/ of its own is its own root, else the repo's main
    #   checkout if that has one -- the original rule, so a sub-project inside
    #   a bigger repo keeps its own root (Dexter F1).
    # - A linked worktree: its tracked documentation/ (e.g. a README) doesn't
    #   count, because the living docs are gitignored and live in the main
    #   checkout. The worktree (checked at its top folder, from any subfolder;
    #   Dexter F2) or the given folder wins only with a build log of its own.
    #   Otherwise the main checkout, as soon as it has any documentation/.
    param([string]$Path = '.')
    $full = (Resolve-Path -LiteralPath $Path).Path
    $main = $null; $top = $null; $isWorktree = $false
    try {
        $gitDir = (git -C $full rev-parse --absolute-git-dir 2>$null) -join ''
        if ($LASTEXITCODE -eq 0 -and $gitDir) {
            $common = (git -C $full rev-parse --git-common-dir 2>$null) -join ''
            if (-not [IO.Path]::IsPathRooted($common)) { $common = Join-Path $full $common }
            $common = [IO.Path]::GetFullPath($common).TrimEnd('\', '/')
            $gitDir = [IO.Path]::GetFullPath($gitDir).TrimEnd('\', '/')
            $main = Split-Path $common -Parent
            $isWorktree = $gitDir -ne $common
            $top = (git -C $full rev-parse --show-toplevel 2>$null) -join ''
            if ($top) { $top = [IO.Path]::GetFullPath($top) }
        }
    } catch { }
    if (-not $isWorktree) {
        if (Get-DocsDir -ProjectRoot $full) { return $full }
        if ($main -and (Get-DocsDir -ProjectRoot $main)) { return $main }
        return $full
    }
    if (Test-HasLivingDocs $full) { return $full }
    if ($top -and (Test-HasLivingDocs $top)) { return $top }
    if ($main -and (Get-DocsDir -ProjectRoot $main)) { return $main }
    return $full
}

function Get-ProjectLeaf([string]$ProjectRoot) {
    # In the worktree layout the repo lives at <project>\dev\, so the project is
    # named after the container folder, never 'dev' (vault mirror, history
    # header and temp brief names all come from here).
    $trimmed = $ProjectRoot.TrimEnd('\', '/')
    $leaf = Split-Path $trimmed -Leaf
    if ($leaf -ieq 'dev') {
        $parent = Split-Path $trimmed -Parent
        if ($parent) { return (Split-Path $parent -Leaf) }
    }
    return $leaf
}

function Get-GitBranch([string]$Path) {
    # Current branch of the checkout at $Path (a worktree has its own), or $null
    # outside git or on a detached HEAD.
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $b = git -C $Path branch --show-current 2>$null
        if ($LASTEXITCODE -eq 0 -and $b) { return ([string]$b).Trim() }
    } catch { } finally { $ErrorActionPreference = $prev }
    return $null
}

function Get-BriefPath {
    # Where this session's handoff brief lives. One brief per branch, so two
    # lanes of work (usually two worktrees) never overwrite each other's brief:
    #   documentation\handoffs\CURRENT-<branch>.md   (CURRENT.md outside git)
    #   %TEMP%\CURRENT-<project>[-<branch>].md        (projects without docs)
    param([Parameter(Mandatory)][string]$Cwd, [string]$TempDir = $env:TEMP)
    $root = Resolve-ProjectRoot -Path $Cwd
    $branch = Get-GitBranch -Path $Cwd
    $suffix = if ($branch) { '-' + ($branch -replace '[\\/:*?"<>|\s]+', '-') } else { '' }
    $docs = Get-DocsDir -ProjectRoot $root
    if ($docs) { return (Join-Path $docs "handoffs\CURRENT$suffix.md") }
    # In the worktree layout the name is the project's from any folder in it
    # (a worktree, a subfolder), since the worktree tooling looks for
    # CURRENT-<project>-<branch>.md before removing a finished worktree (Dexter F2).
    $name = Get-ProjectLeaf $root
    for ($dir = $root.TrimEnd('\', '/'); $dir; $dir = Split-Path $dir -Parent) {
        if (Test-Path -LiteralPath (Join-Path $dir 'dev\.git') -PathType Container) { $name = Split-Path $dir -Leaf; break }
    }
    return (Join-Path $TempDir ('CURRENT-' + $name + "$suffix.md"))
}

function Get-FileStamp([string]$Path) {
    $i = Get-Item -LiteralPath $Path
    return "$($i.LastWriteTimeUtc.Ticks)|$($i.Length)"
}

function Assert-Unchanged([string]$Path, [string]$Stamp, [string]$What) {
    if ((Get-FileStamp $Path) -ne $Stamp) {
        throw "$(Split-Path $Path -Leaf) changed while $What was working (another session?). Nothing was written; re-run it."
    }
}

function Get-DocsName {
    # The name the project's docs already use wins (MELODY_BUILD_LOG.md in
    # audio-project/ -> MELODY). Only a project with no build log yet falls back
    # to the folder name, uppercased with separators removed.
    param([Parameter(Mandatory)][string]$ProjectRoot)
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if ($docs) {
        $logs = @(Get-ChildItem -LiteralPath $docs -File -Filter '*_BUILD_LOG.md' | Where-Object { $_.Name -match '(?i)_BUILD_LOG\.md$' })
        if ($logs.Count -gt 1) { throw "More than one *_BUILD_LOG.md in ${docs}: $($logs.Name -join ', '). Keep one." }
        if ($logs.Count -eq 1) { return ($logs[0].Name -replace '(?i)_BUILD_LOG\.md$', '') }
    }
    return ((Get-ProjectLeaf $ProjectRoot) -replace '[-_\s]', '').ToUpperInvariant()
}

function Get-DocType {
    param([Parameter(Mandatory)][string]$RelativePath)
    $rel = $RelativePath.Replace('/', '\')
    if ($rel -match '(?i)(^|\\)handoffs\\') { return 'handoff' }
    $leaf = Split-Path $rel -Leaf
    switch -Regex ($leaf) {
        '(?i)_BUILD_LOG\.md$'    { return 'build-log' }
        '(?i)_HISTORY\.md$'      { return 'build-history' }
        '(?i)_PLAN\.md$'         { return 'project-plan' }
        '(?i)_VISUAL_STYLE\.md$' { return 'visual-style' }
        '(?i)_UI_DESIGN\.md$'    { return 'ui-design' }
        '(?i)_API\.md$'          { return 'api' }
        '(?i)^README\.md$'       { return 'index' }
    }
    return 'doc'
}

function Get-RelPath([string]$Docs, [string]$Full) { return $Full.Substring($Docs.Length).TrimStart('\') }

function Get-DocFiles([string]$Docs) {
    # Every .md under documentation/, recursively, skipping dot-folders and dot-files.
    return @(Get-ChildItem -LiteralPath $Docs -Recurse -File -Filter *.md | Where-Object {
        $_.Extension -ieq '.md' -and -not ((Get-RelPath $Docs $_.FullName) -split '\\' | Where-Object { $_.StartsWith('.') })
    })
}

# --- File helpers -------------------------------------------------------------------

function Read-DocText([string]$Path) {
    # Strict UTF-8: a file saved as ANSI/Windows-1252 is refused, never silently
    # rewritten with U+FFFD in place of its accented characters.
    try { return [IO.File]::ReadAllText($Path, $script:Utf8Strict) }
    catch {
        $e = $_.Exception
        while ($e) { if ($e -is [System.Text.DecoderFallbackException]) { throw "$Path is not valid UTF-8 (probably saved as ANSI / Windows-1252). Re-save it as UTF-8 and re-run. Nothing was changed." }; $e = $e.InnerException }
        throw
    }
}

function Write-DocText([string]$Path, [string]$Text) {
    # Write to a temp file, then swap it in, so a crash or a locked file never
    # leaves a truncated document behind.
    $tmp = "$Path.tmp-syncdocs"
    [IO.File]::WriteAllText($tmp, $Text, $script:Utf8NoBom)
    if ([IO.File]::Exists($Path)) {
        try { [IO.File]::Replace($tmp, $Path, $null) }
        catch { [IO.File]::Copy($tmp, $Path, $true); [IO.File]::Delete($tmp) }
    } else {
        [IO.File]::Move($tmp, $Path)
    }
}

function Get-Newline([string]$Text) {
    if ($Text -match "`r`n") { return "`r`n" }
    return "`n"
}

function Get-FileNewline([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return "`n" }
    $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        $buf = New-Object byte[] ([Math]::Min(4096, $fs.Length))
        [void]$fs.Read($buf, 0, $buf.Length)
        for ($i = 0; $i -lt $buf.Length; $i++) { if ($buf[$i] -eq 10) { if ($i -gt 0 -and $buf[$i - 1] -eq 13) { return "`r`n" }; return "`n" } }
        return "`n"
    } finally { $fs.Dispose() }
}

function Test-EndsWithNewline([string]$Path) {
    $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        if ($fs.Length -eq 0) { return $true }
        [void]$fs.Seek(-1, 'End')
        return ($fs.ReadByte() -eq 10)
    } finally { $fs.Dispose() }
}

function Split-Lines([string]$Text) {
    # Lines without the trailing empty element a final newline produces.
    if ($Text.Length -eq 0) { return ,@() }
    $lines = @($Text -split '\r?\n')
    if ($Text.EndsWith("`n")) { $lines = @($lines[0..($lines.Count - 2)]) }
    return ,$lines
}

# --- History (append-only, never read whole) ------------------------------------------

function Add-HistoryEntry {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string[]]$Text,
        [string]$Date = (Get-Date -Format 'yyyy-MM-dd')
    )
    if ($script:HistoryKinds -notcontains $Kind) {
        throw "Unknown history kind '$Kind'. Use one of: $($script:HistoryKinds -join ', ')"
    }
    $entries = foreach ($t in $Text) {
        $lines = $t.Trim() -split "\r?\n"
        $entry = "- $Date [$Kind] $($lines[0])"
        for ($i = 1; $i -lt $lines.Count; $i++) { $entry += "`n  $($lines[$i])" }
        $entry
    }
    Add-HistoryText -ProjectRoot $ProjectRoot -Text (@($entries) -join "`n")
}

function Add-HistoryText([string]$ProjectRoot, [string]$Text) {
    # Appends raw text to <NAME>_HISTORY.md, creating it with its header first.
    # Append-only by construction: the existing bytes are never rewritten.
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) { throw "No documentation/ folder under $ProjectRoot" }
    $name = Get-DocsName -ProjectRoot $ProjectRoot
    $path = Join-Path $docs "${name}_HISTORY.md"
    if (-not (Test-Path -LiteralPath $path)) {
        $nl = Get-FileNewline (Join-Path $docs "${name}_BUILD_LOG.md")
        $header = @(
            "# $(Get-ProjectLeaf $ProjectRoot) $($script:EmDash) Build History (append-only)", '',
            '> Append-only record: decisions, problems and solutions, learnings, changes from the plan,',
            '> doc changes, and build-log sections archived when their step finished. Written by',
            '> `add-history.ps1` and `split-build-log.ps1`. **Grep it; never read it whole.**', '', ''
        ) -join $nl
        Write-DocText $path $header
    }
    $nl = Get-FileNewline $path
    $prefix = if (Test-EndsWithNewline $path) { '' } else { $nl }
    [IO.File]::AppendAllText($path, $prefix + ($Text -replace "\r?\n", $nl) + $nl, $script:Utf8NoBom)
}

# --- Active lanes: one build-log row per open worktree -----------------------------

$script:LaneHeading = '## Active Lanes'
$script:LaneHeader  = '| Branch | Folder | Status | PR |'
$script:LaneRule    = '|---|---|---|---|'

function Get-LaneCells([string]$Line) { return @($Line.Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim() }) }

function Set-ActiveLane {
    # Adds or updates the row for $Branch (empty -Folder/-Status/-Pr keep the
    # current value), or deletes it with -Remove. Creates the section right
    # before '## Build State' (else at the end). Writes nothing if unchanged.
    # new-worktree.ps1 and /merged maintain it; see designs/worktree-layout.md.
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$Branch,
        [string]$Folder = '', [string]$Status = '', [string]$Pr = '',
        [switch]$Remove
    )
    foreach ($v in @($Branch, $Folder, $Status, $Pr)) { if ($v -match '\|') { throw "Lane values can't contain '|': $v" } }
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) { throw "No documentation/ folder under $ProjectRoot" }
    $path = Join-Path $docs ((Get-DocsName -ProjectRoot $ProjectRoot) + '_BUILD_LOG.md')
    if (-not (Test-Path -LiteralPath $path)) { throw "No build log at $path" }
    $stamp = Get-FileStamp $path
    $text  = Read-DocText $path
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in (Split-Lines $text)) { $lines.Add($l) }

    $h = $lines.IndexOf($script:LaneHeading)
    if ($h -lt 0) {
        if ($Remove) { return }
        $at = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^## Build State\s*$') { $at = $i; break } }
        if ($at -lt 0) {
            if ($lines.Count -and $lines[$lines.Count - 1] -ne '') { $lines.Add('') }
            $at = $lines.Count
        }
        $lines.InsertRange($at, [string[]]@($script:LaneHeading, $script:LaneHeader, $script:LaneRule, ''))
        $h = $at
    } elseif (-not ($h + 2 -lt $lines.Count -and $lines[$h + 1] -eq $script:LaneHeader -and $lines[$h + 2] -eq $script:LaneRule)) {
        # The heading survived but its table didn't (hand edit): rebuild the
        # header right under it, so rows never land in the next section (Dexter F13).
        if ($Remove) { return }
        $lines.InsertRange($h + 1, [string[]]@($script:LaneHeader, $script:LaneRule))
    }
    $first = $h + 3
    $end = $first
    while ($end -lt $lines.Count -and $lines[$end].StartsWith('|')) { $end++ }
    $row = -1
    for ($i = $first; $i -lt $end; $i++) { if ((Get-LaneCells $lines[$i])[0] -eq $Branch) { $row = $i; break } }

    if ($Remove) {
        if ($row -lt 0) { return }
        $lines.RemoveAt($row)
    } else {
        $old = if ($row -ge 0) { Get-LaneCells $lines[$row] } else { @($Branch, '', '', '') }
        $cells = @($Branch,
            $(if ($Folder) { $Folder } else { $old[1] }),
            $(if ($Status) { $Status } else { $old[2] }),
            $(if ($Pr) { $Pr } else { $old[3] }))
        $new = '| ' + ($cells -join ' | ') + ' |'
        if ($row -ge 0) {
            if ($lines[$row] -eq $new) { return }
            $lines[$row] = $new
        } else { $lines.Insert($end, $new) }
    }
    $nl = Get-Newline $text
    Assert-Unchanged $path $stamp 'set-lane'
    Write-DocText $path (($lines -join $nl) + $(if ($text.EndsWith("`n")) { $nl } else { '' }))
}

# --- Markdown structure -------------------------------------------------------------

function Get-HeadingLevels([string[]]$Lines) {
    # Heading level per line (0 = not a heading), CommonMark-style fences: a fence
    # closes only with the same character, at least as long as its opener.
    $n = $Lines.Count
    $level = New-Object int[] $n
    $fenceChar = $null; $fenceLen = 0; $openAt = -1
    for ($i = 0; $i -lt $n; $i++) {
        $l = $Lines[$i]
        if ($fenceChar) {
            if ($l -match '^ {0,3}(`{3,}|~{3,})\s*$' -and $Matches[1][0] -eq $fenceChar -and $Matches[1].Length -ge $fenceLen) { $fenceChar = $null }
            continue
        }
        if ($l -match '^ {0,3}(`{3,}|~{3,})(.*)$') {
            $run = $Matches[1]; $info = $Matches[2]
            if (-not ($run[0] -eq '`' -and $info.Contains('`'))) { $fenceChar = $run[0]; $fenceLen = $run.Length; $openAt = $i; continue }
        }
        if ($l -match '^(#{1,6})\s') { $level[$i] = $Matches[1].Length }
    }
    return @{ Level = $level; Unclosed = $(if ($fenceChar) { $openAt } else { -1 }) }
}

function Test-HasGlyph([string]$Text, [object[]]$Set) {
    foreach ($g in $Set) { if ($Text.Contains($g)) { return $true } }
    return $false
}

# --- Step status (no read needed by the model) ----------------------------------------

function Set-StepStatus {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$Step,
        [Parameter(Mandatory)][ValidateSet('planned', 'in-progress', 'testing', 'done', 'parked', 'blocked')][string]$Status,
        [scriptblock]$BeforeWrite   # test seam: simulates another session editing the log mid-run
    )
    $map = @{
        'planned' = @('Planned', 'Planned'); 'in-progress' = @('InProgress', 'In Progress'); 'testing' = @('Testing', 'Testing')
        'done' = @('Done', 'Done'); 'parked' = @('Parked', 'Parked'); 'blocked' = @('Blocked', 'Blocked')
    }
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) { throw "No documentation/ folder under $ProjectRoot" }
    $name = Get-DocsName -ProjectRoot $ProjectRoot
    $log = Join-Path $docs "${name}_BUILD_LOG.md"
    $stamp = Get-FileStamp $log
    $text = Read-DocText $log
    $nl = Get-Newline $text
    $lines = Split-Lines $text
    $scan = Get-HeadingLevels $lines
    $hits = @(for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($scan.Level[$i] -eq 3 -and $lines[$i] -match ('^###\s+' + [regex]::Escape($Step) + ':')) { $i }
    })
    if ($hits.Count -ne 1) { throw "Expected exactly one '### ${Step}:' heading in ${name}_BUILD_LOG.md, found $($hits.Count)." }
    $i = $hits[0]
    $new = "$($SyncDocsGlyph[$map[$Status][0]]) $($map[$Status][1])"
    $glyphs = ($SyncDocsGlyph.Values | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $re = New-Object System.Text.RegularExpressions.Regex("($glyphs)(\s*(Planned|In Progress|Testing|Done|Parked|Blocked))?")
    $old = $lines[$i]
    $lines[$i] = if ($re.IsMatch($old)) { $re.Replace($old, $new, 1) } else { "$old $($script:EmDash) $new" }
    if ($BeforeWrite) { & $BeforeWrite }
    Assert-Unchanged $log $stamp 'set-status'
    Write-DocText $log (($lines -join $nl) + $(if ($text.EndsWith("`n")) { $nl } else { '' }))
    return "status: $($lines[$i].Trim())"
}

# --- Build-log splitter ---------------------------------------------------------------

function Move-BuildLogBlocks {
    <#
      Moves history out of <NAME>_BUILD_LOG.md into <NAME>_HISTORY.md, verbatim,
      leaving a one-line stub for each moved step. The model never re-types the
      moved text, so archiving a 5,000-line log costs a few hundred tokens.
        -Auto     : level-2 history sections (Decision Log, Changelog, dated
                    "## YYYY-MM-DD" sections, ...) and every level-3 step whose
                    heading carries only a Done or Parked status.
        -Heading  : regex; also moves any level-3 step whose heading text
                    matches, whatever its status. Never a whole section.
      Refuses to touch a log with an unclosed code fence.
    #>
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [switch]$Auto,
        [string]$Heading = '',
        [string]$Date = (Get-Date -Format 'yyyy-MM-dd'),
        [scriptblock]$BeforeWrite   # test seam: simulates another session editing the log mid-run
    )
    if (-not $Auto -and -not $Heading) { throw 'Pass -Auto, -Heading <regex>, or both.' }
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) { throw "No documentation/ folder under $ProjectRoot" }
    $name = Get-DocsName -ProjectRoot $ProjectRoot
    $log = Join-Path $docs "${name}_BUILD_LOG.md"
    if (-not (Test-Path -LiteralPath $log)) { throw "No ${name}_BUILD_LOG.md in $docs" }

    $stamp = Get-FileStamp $log
    $text = Read-DocText $log
    $nl = Get-Newline $text
    $endsWithNewline = $text.EndsWith("`n")
    $lines = Split-Lines $text
    $count = $lines.Count
    $scan = Get-HeadingLevels $lines
    if ($scan.Unclosed -ge 0) { throw "The code fence opened at line $($scan.Unclosed + 1) of ${name}_BUILD_LOG.md is never closed. Close it and re-run. Nothing was changed." }
    $level = $scan.Level

    $active = @($SyncDocsGlyph.InProgress, $SyncDocsGlyph.Testing, $SyncDocsGlyph.Planned, $SyncDocsGlyph.Blocked)
    $finished = @($SyncDocsGlyph.Done, $SyncDocsGlyph.Parked)
    $stubFor = { param($title) "- $title $($script:EmDash) archived in ``${name}_HISTORY.md``" }

    $move = New-Object bool[] $count
    $stubAt = @{}
    $movedSections = 0; $movedBlocks = 0; $warnings = @()

    # Regions: the preamble before the first "## ", then each "## " section.
    $starts = @(for ($i = 0; $i -lt $count; $i++) { if ($level[$i] -eq 2) { $i } })
    $regions = @()
    $firstSection = if ($starts.Count) { $starts[0] } else { $count }
    if ($firstSection -gt 0) { $regions += , @(0, $firstSection, $false) }
    for ($s = 0; $s -lt $starts.Count; $s++) {
        $end = if ($s + 1 -lt $starts.Count) { $starts[$s + 1] } else { $count }
        $regions += , @($starts[$s], $end, $true)
    }

    foreach ($r in $regions) {
        $rStart = $r[0]; $rEnd = $r[1]; $isSection = $r[2]
        if ($isSection) {
            $title = $lines[$rStart].Substring(3).Trim()
            if ($Auto -and ($lines[$rStart] -match $script:HistorySectionPattern)) {
                for ($k = $rStart; $k -lt $rEnd; $k++) { $move[$k] = $true }
                $movedSections++
                for ($k = $rStart + 1; $k -lt $rEnd; $k++) {
                    if ($level[$k] -ge 3 -and (Test-HasGlyph $lines[$k] $active)) {
                        $warnings += "WARNING active step inside moved section '$title': $($lines[$k].Trim()) -- give it an entry in Build State"
                    }
                }
                continue
            }
        }
        $from = if ($isSection) { $rStart + 1 } else { $rStart }
        for ($j = $from; $j -lt $rEnd; $j++) {
            if ($level[$j] -ne 3) { continue }
            $bend = $j + 1
            while ($bend -lt $rEnd -and $level[$bend] -ne 2 -and $level[$bend] -ne 3) { $bend++ }
            $btitle = $lines[$j].Substring(4).Trim()
            $isDone = $Auto -and (Test-HasGlyph $btitle $finished) -and -not (Test-HasGlyph $btitle $active)
            $bnamed = $Heading -and ($btitle -match $Heading)
            if ($isDone -or $bnamed) {
                for ($k = $j; $k -lt $bend; $k++) { $move[$k] = $true }
                $stubAt[$j] = & $stubFor $btitle
                $movedBlocks++
                for ($k = $j + 1; $k -lt $bend; $k++) {
                    if ($level[$k] -ge 4 -and (Test-HasGlyph $lines[$k] $active)) {
                        $warnings += "WARNING active sub-step inside archived step '$btitle': $($lines[$k].Trim()) -- give it an entry in Build State"
                    }
                }
            }
        }
    }

    if ($movedSections + $movedBlocks -eq 0) { return @('nothing to move') + $warnings }

    $keep = New-Object System.Collections.Generic.List[string]
    $moved = New-Object System.Collections.Generic.List[string]
    $afterStub = $false
    for ($i = 0; $i -lt $count; $i++) {
        if ($stubAt.ContainsKey($i)) { $keep.Add($stubAt[$i]); $afterStub = $true }
        if ($move[$i]) { $moved.Add($lines[$i]); continue }
        if ($afterStub -and $lines[$i] -ne '') { $keep.Add('') }
        $afterStub = $false
        $keep.Add($lines[$i])
    }

    if (-not ($keep | Where-Object { $_ -match '^## ' })) {
        $warnings += "WARNING the build log has no current-state section left (it was a dated journal). Read the latest dated entries in ${name}_HISTORY.md once and write Now / Build State / Standing Decisions / Open Problems from them."
    }

    if (-not ($keep | Where-Object { $_ -like '*never read it whole*' })) {
        $pointer = "> **History:** decisions, problems and solutions, learnings, changes from the plan, and finished steps live in ``${name}_HISTORY.md``. Grep it by step ID or keyword; never read it whole."
        $at = 0
        while ($at -lt $keep.Count -and $keep[$at] -notmatch '^## ') { $at++ }
        $keep.Insert($at, ''); $keep.Insert($at, $pointer)
    }

    # Refuse if another session changed the log since we read it: writing our
    # version would silently drop their edit.
    if ($BeforeWrite) { & $BeforeWrite }
    Assert-Unchanged $log $stamp 'split-build-log'

    # History first, then the log: if the log write fails, nothing is lost
    # (the moved text exists twice rather than zero times).
    Add-HistoryText -ProjectRoot $ProjectRoot -Text ((@("## Archived from BUILD_LOG $($script:EmDash) $Date", '') + $moved.ToArray()) -join "`n")
    Write-DocText $log (($keep.ToArray() -join $nl) + $(if ($endsWithNewline) { $nl } else { '' }))
    return @("moved $movedSections section(s) and $movedBlocks step(s) to ${name}_HISTORY.md; BUILD_LOG $count -> $($keep.Count) lines") + $warnings
}

# --- Hook filter ------------------------------------------------------------------

function Test-ShouldNudge {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$StateDir,
        [datetime]$Now = [datetime]::UtcNow,
        [int]$ThrottleSeconds = 45,
        [int]$RunningMaxAgeMinutes = 60
    )
    $path = $FilePath.Replace('/', '\')
    if ($path -notmatch '(?i)\.md$') { return $false }
    if ($path -match '(?i)Obsidian-Vault') { return $false }
    if ($path -notmatch '(?i)^(.*\\documentation)\\(.+)$') { return $false }
    $docsDir = $Matches[1]; $rel = $Matches[2]
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    if ($script:OwnedTypes -contains (Get-DocType -RelativePath $rel)) { return $false }

    $nowUtc = $Now.ToUniversalTime()
    $running = Join-Path $docsDir '.sync-docs-running'
    if (Test-Path -LiteralPath $running) {
        $age = $nowUtc - (Get-Item -LiteralPath $running).LastWriteTimeUtc
        if ($age.TotalMinutes -lt $RunningMaxAgeMinutes) { return $false }
    }

    # One throttle marker per documentation folder, so projects don't mute each other.
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($docsDir.ToLowerInvariant()))).Replace('-', '').Substring(0, 16) }
    finally { $sha.Dispose() }
    $marker = Join-Path $StateDir "sync-docs-trigger-$hash.last"
    $nowSec = ([DateTimeOffset]$nowUtc).ToUnixTimeSeconds()
    if (Test-Path -LiteralPath $marker) {
        $last = [long]0
        [long]::TryParse((Get-Content -LiteralPath $marker -Raw).Trim(), [ref]$last) | Out-Null
        if (($nowSec - $last) -lt $ThrottleSeconds) { return $false }
    }
    Set-Content -LiteralPath $marker -Value $nowSec -Encoding ascii
    return $true
}

function ConvertTo-HookJson($Object) {
    # Hook stdout goes through the console code page on Windows PowerShell 5.1,
    # which mangles emoji. Escaping every non-ASCII UTF-16 unit as \uXXXX keeps
    # the JSON valid and intact whatever the output encoding.
    $json = $Object | ConvertTo-Json -Compress -Depth 5
    return [regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
}

# --- Brief after /clear -----------------------------------------------------------

function Get-ClearBrief {
    # What the SessionStart(clear) hook injects: the project's fresh handoff brief,
    # so nobody has to type /pickup after /clear. $null when there is none.
    param(
        [Parameter(Mandatory)][string]$Cwd,
        [datetime]$Now = [datetime]::UtcNow,
        [int]$MaxAgeHours = 12,
        [int]$MaxBytes = 12000,
        [string]$TempDir = $env:TEMP
    )
    if (-not (Test-Path -LiteralPath $Cwd -PathType Container)) { return $null }
    $path = Get-BriefPath -Cwd $Cwd -TempDir $TempDir
    if (-not (Test-Path -LiteralPath $path)) { return $null }

    $item = Get-Item -LiteralPath $path
    $age = $Now.ToUniversalTime() - $item.LastWriteTimeUtc
    if ($age.TotalHours -gt $MaxAgeHours) { return $null }
    $ago = if ($age.TotalMinutes -lt 90) { '{0:0} minutes' -f [Math]::Max(0, $age.TotalMinutes) } else { '{0:0.#} hours' -f $age.TotalHours }
    $header = "HANDOFF BRIEF, auto-loaded after /clear: $path (written $ago ago). " +
        "If the user's first message asks to continue, or just says go, resume from it the way /pickup does: " +
        "read only the build log's Now section and the named step's entry, plus the files under 'Read first', then start on the next action. " +
        "If the user's first message is about something else, ignore this brief."
    $stale = Get-StaleBrief -Cwd $Cwd -TempDir $TempDir -Now $Now
    if ($stale) {
        $header += " BRIEF_STALE: $($stale.Summary). It may describe work that has since moved on: " +
            "check it against git log before acting on it, and bring it up to date first."
    }
    if ($item.Length -gt $MaxBytes) { return "$header The brief is unusually large ($([math]::Round($item.Length / 1KB, 1)) KB), so it isn't pasted here: Read it from that path." }
    try { $body = Read-DocText $path } catch { return "$header It couldn't be read as UTF-8 here: Read it from that path." }
    return "$header`n`n$body"
}

# --- Stale brief at Stop ----------------------------------------------------------

function Get-StaleBrief {
    # What the Stop hook blocks on: this branch's brief exists but was last written
    # before the branch's newest commit, so it describes work that has since moved
    # on (claude-custom feat/background-sessions, 2026-10-01: built, reviewed and
    # fixed in 5 commits while its brief still said "not started"). $null when the
    # brief is current, missing, or there is no branch or commit to compare with.
    # Commit times have 1-second resolution, so a brief written in the same second
    # as the commit counts as current.
    #
    # "Newest commit" is the branch's own work, made rebase-proof (Dexter 2): the
    # AUTHOR time of the newest non-merge commit on the first-parent line, so a
    # rebase or amend (which keep author time) and a merge of develop into the
    # branch (a merge commit, skipped) don't count as the lane moving on. A
    # sub-project with its own documentation/ inside a bigger repo counts only
    # commits under it (Dexter 1). A commit that includes the brief itself means
    # the brief was written with that work (Dexter 3). A commit dated in the
    # future is ignored, since no brief write could ever clear it (Dexter 6).
    #
    # Returns @{ Path; Summary } or $null.
    param([Parameter(Mandatory)][string]$Cwd, [string]$TempDir = $env:TEMP, [datetime]$Now = [datetime]::UtcNow)
    if (-not (Test-Path -LiteralPath $Cwd -PathType Container)) { return $null }
    if (-not (Get-GitBranch -Path $Cwd)) { return $null }
    $path = Get-BriefPath -Cwd $Cwd -TempDir $TempDir
    if (-not (Test-Path -LiteralPath $path)) { return $null }

    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $prevEnc = $null
    try {
        # Commit subjects are UTF-8; Windows PowerShell decodes native output with the console code page.
        try { $prevEnc = [Console]::OutputEncoding; [Console]::OutputEncoding = $script:Utf8NoBom } catch { $prevEnc = $null }

        $spec = @()
        $handoffs = Split-Path $path -Parent
        $docs = Split-Path $handoffs -Parent
        if ((Split-Path $handoffs -Leaf) -ieq 'handoffs' -and (Split-Path $docs -Leaf) -ieq 'documentation') {
            $root = (Split-Path $docs -Parent).TrimEnd('\')
            $top = (git -C $Cwd rev-parse --show-toplevel 2>$null) -join ''
            if ($LASTEXITCODE -eq 0 -and $top) {
                $top = [IO.Path]::GetFullPath($top).TrimEnd('\')
                if ($root.StartsWith($top + '\', [StringComparison]::OrdinalIgnoreCase)) { $spec = @('--', $root) }
            }
        }

        $line = (git -C $Cwd -c log.showSignature=false log -1 --no-merges --first-parent '--format=%at %H %s' @spec 2>$null) -join ''
        if ($LASTEXITCODE -ne 0) { return $null }
        if ($line -notmatch '^(\d+) ([0-9a-f]+) (.*)$') { return $null }
        $authored = [long]$Matches[1]; $sha = $Matches[2]; $subject = $Matches[3]

        $written = [DateTimeOffset]::new((Get-Item -LiteralPath $path).LastWriteTimeUtc).ToUnixTimeSeconds()
        if ($written -ge $authored) { return $null }
        if ($authored -gt [DateTimeOffset]::new($Now.ToUniversalTime()).ToUnixTimeSeconds() + 300) { return $null }

        $withBrief = (git -C $Cwd diff-tree --no-commit-id --name-only -r $sha -- $path 2>$null) -join ''
        if ($LASTEXITCODE -eq 0 -and $withBrief) { return $null }
    } finally {
        if ($prevEnc) { try { [Console]::OutputEncoding = $prevEnc } catch { } }
        $ErrorActionPreference = $prev
    }

    $fmt = { param($s) [DateTimeOffset]::FromUnixTimeSeconds($s).ToLocalTime().ToString('yyyy-MM-dd HH:mm') }
    return [pscustomobject]@{
        Path    = $path
        Summary = "this branch's handoff brief $path was last written $(& $fmt $written), " +
                  "before the branch's newest commit $($sha.Substring(0, 7)) '$subject' ($(& $fmt $authored))"
    }
}

function Get-StaleBriefStopReason {
    # The Stop hook's block reason for a Get-StaleBrief result.
    param([Parameter(Mandatory)]$Stale)
    return "BRIEF_STALE: $($Stale.Summary). " +
        "Before ending this turn, bring it up to date so the next session doesn't resume from old state: " +
        "rewrite Step, Where it stands and Next action in place (no /handoff or /checkpoint needed). " +
        "If the branch's work is finished and merged, delete the brief instead."
}

# --- Frontmatter ------------------------------------------------------------------
# Only tags, related, source and updated are managed. Every other frontmatter
# line (keys with spaces or quotes, comments, nested maps, blank lines) is
# carried through verbatim, in its original order.

function Split-Frontmatter([string]$Text) {
    $m = [regex]::Match($Text, '(?s)\A---[ \t]*\r?\n(.*?)\r?\n---[ \t]*(?:\r?\n|\z)(.*)\z')
    if (-not $m.Success) { return @{ Found = $false; Lines = @(); Body = $Text } }
    return @{ Found = $true; Lines = @($m.Groups[1].Value -split '\r?\n'); Body = $m.Groups[2].Value }
}

function ConvertFrom-YamlScalar([string]$Value) {
    $v = $Value.Trim()
    if ($v.Length -ge 2 -and $v.StartsWith('"') -and $v.EndsWith('"')) { return ($v.Substring(1, $v.Length - 2) -replace '\\"', '"' -replace '\\\\', '\') }
    if ($v.Length -ge 2 -and $v.StartsWith("'") -and $v.EndsWith("'")) { return ($v.Substring(1, $v.Length - 2) -replace "''", "'") }
    return $v
}

function Format-YamlItem([string]$Value, [switch]$AlwaysQuote) {
    if (-not $AlwaysQuote -and $Value -cmatch '^[A-Za-z0-9_][A-Za-z0-9_/.\-]*$') { return $Value }
    return '"' + ($Value -replace '\\', '\\' -replace '"', '\"') + '"'
}

function Format-YamlPath([string]$Value) {
    if ($Value -match '(: )|( #)|^[''"&*!|>%@`\[\]{},?#-]|\s$') { return "'" + ($Value -replace "'", "''") + "'" }
    return $Value
}

function Read-ManagedFrontmatter([string[]]$Lines) {
    $tags = New-Object System.Collections.Generic.List[string]
    $rel = New-Object System.Collections.Generic.List[string]
    $other = New-Object System.Collections.Generic.List[string]
    $source = ''
    $mode = $null; $flow = $null
    $addFlow = {
        param([string]$Inner, $Target)
        foreach ($p in ($Inner -split ',')) { $v = ConvertFrom-YamlScalar $p; if ($v) { $Target.Add($v) } }
    }
    foreach ($l in $Lines) {
        if ($null -ne $flow) {
            $flow += ' ' + $l.Trim()
            if ($l.Contains(']')) { & $addFlow ($flow.Substring(0, $flow.LastIndexOf(']'))) $target; $flow = $null }
            continue
        }
        if ($l -cmatch '^(tags|related|source|updated)[ \t]*:[ \t]*(.*)$') {
            $mode = $Matches[1]; $val = $Matches[2].Trim()
            if ($mode -eq 'tags' -or $mode -eq 'related') {
                # Plain assignment on purpose: "$target = if (...) { $tags }" would
                # unroll an empty list to $null.
                if ($mode -eq 'tags') { $target = $tags } else { $target = $rel }
                if ($val.StartsWith('[[')) { $target.Add((ConvertFrom-YamlScalar $val)) }
                elseif ($val.StartsWith('[')) {
                    if ($val.Contains(']')) { & $addFlow ($val.Substring(1, $val.LastIndexOf(']') - 1)) $target }
                    else { $flow = $val.Substring(1) }
                }
                elseif ($val -and -not $val.StartsWith('#')) {
                    if ($mode -eq 'tags') { & $addFlow $val $target } else { $target.Add((ConvertFrom-YamlScalar $val)) }
                }
            } elseif ($mode -eq 'source') { $source = ConvertFrom-YamlScalar $val }
            continue
        }
        if (($mode -eq 'tags' -or $mode -eq 'related') -and $l -match '^\s*-\s+(.+?)\s*$') { $target.Add((ConvertFrom-YamlScalar $Matches[1])); continue }
        if (($mode -eq 'tags' -or $mode -eq 'related') -and $l -match '^\s*-\s*$') { continue }
        if (($mode -eq 'source' -or $mode -eq 'updated') -and $l -match '^\s+\S') { continue }
        $mode = $null
        $other.Add($l)
    }
    return @{ Tags = $tags.ToArray(); Related = $rel.ToArray(); Source = $source; Other = $other.ToArray() }
}

function Merge-Unique([object[]]$First, [object[]]$Then) {
    $seen = @{}; $out = New-Object System.Collections.ArrayList
    foreach ($x in (@($First) + @($Then))) {
        if ($x -and -not $seen.ContainsKey([string]$x)) { $seen[[string]$x] = 1; [void]$out.Add([string]$x) }
    }
    return ,$out.ToArray()
}

function Get-SetKey([object[]]$Items) { return ((@($Items) | Sort-Object) -join '|') }

# --- Vault mirror (one-way: documentation/ -> vault) ------------------------------

function Sync-VaultMirror {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$VaultRoot = $script:DefaultVault,
        [string]$Status = '',
        [string[]]$ExtraTags = @(),
        [string]$Date = (Get-Date -Format 'yyyy-MM-dd')
    )
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) { throw "No documentation/ folder under $ProjectRoot" }
    if (-not (Test-Path -LiteralPath $VaultRoot -PathType Container)) { throw "Vault folder not found: $VaultRoot. Is the vault drive available? Nothing was mirrored." }
    $project = Get-ProjectLeaf $ProjectRoot
    $slug = ($project.ToLowerInvariant() -replace '\s+', '-')
    $name = Get-DocsName -ProjectRoot $ProjectRoot
    $noteDir = Join-Path $VaultRoot $project
    if (-not (Test-Path -LiteralPath $noteDir)) { New-Item -ItemType Directory -Force $noteDir | Out-Null }

    $files = Get-DocFiles $docs
    $topNames = @($files | Where-Object { (Get-RelPath $docs $_.FullName) -notmatch '\\' } | ForEach-Object { $_.BaseName })
    $baseCount = @{}
    foreach ($f in $files) { $b = $f.BaseName; if ($baseCount.ContainsKey($b)) { $baseCount[$b]++ } else { $baseCount[$b] = 1 } }

    $out = @()
    foreach ($f in $files) {
        $rel = Get-RelPath $docs $f.FullName
        $type = Get-DocType -RelativePath $rel
        $noteBase = if ($baseCount[$f.BaseName] -gt 1) { ($rel -replace '(?i)\.md$', '') -replace '\\', ' - ' } else { $f.BaseName }
        $noteName = "$project $($script:EmDash) $noteBase"
        $notePath = Join-Path $noteDir "$noteName.md"

        try { $body = Read-DocText $f.FullName } catch { $out += "skipped ${noteName}: $($_.Exception.Message)"; continue }
        $existing = $null; $fm = $null
        if (Test-Path -LiteralPath $notePath) {
            try { $existing = Split-Frontmatter (Read-DocText $notePath) } catch { $out += "skipped ${noteName}: $($_.Exception.Message)"; continue }
            $fm = Read-ManagedFrontmatter $existing.Lines
            if ($fm.Source -and ($fm.Source -ne $f.FullName) -and (Test-Path -LiteralPath $fm.Source)) {
                $out += "skipped ${noteName}: that note belongs to $($fm.Source)"; continue
            }
        } else {
            $fm = @{ Tags = @(); Related = @(); Source = ''; Other = @() }
        }

        $oldManaged = @($fm.Tags | Where-Object { $_ -match $script:ManagedStatusPattern }) | Select-Object -First 1
        if ($Status) { $statusTag = "status/$Status"; $keptOld = @($fm.Tags | Where-Object { $_ -notmatch $script:ManagedStatusPattern }) }
        else { $statusTag = if ($oldManaged) { $oldManaged } else { 'status/active' }; $keptOld = $fm.Tags }
        $tags = Merge-Unique @('vibecode', "project/$slug", 'documentation', $type, $statusTag) (@($keptOld) + @($ExtraTags))

        if ($type -eq 'build-log') {
            $targets = @("${name}_PLAN", "${name}_HISTORY") | Where-Object { $topNames -contains $_ }
            if (-not $targets) { $targets = @('README') }
        } else { $targets = @("${name}_BUILD_LOG") }
        $links = @('[[VibeCode]]') + @($targets | ForEach-Object { "[[$project $($script:EmDash) $_]]" })
        $related = Merge-Unique $links $fm.Related

        if ($existing -and $existing.Found -and
            ($existing.Body.TrimEnd() -ceq $body.TrimEnd()) -and
            ((Get-SetKey $fm.Tags) -ceq (Get-SetKey $tags)) -and
            ((Get-SetKey $fm.Related) -ceq (Get-SetKey $related)) -and
            ($fm.Source -eq $f.FullName)) {
            $out += "unchanged $noteName"; continue
        }

        $lines = @('---', 'tags:') + @($tags | ForEach-Object { "  - $(Format-YamlItem $_)" }) +
                 @('related:') + @($related | ForEach-Object { "  - $(Format-YamlItem $_ -AlwaysQuote)" }) +
                 @("source: $(Format-YamlPath $f.FullName)", "updated: $Date") + @($fm.Other) + @('---')
        Write-DocText $notePath ((($lines -join "`n") + "`n") + $body)
        $out += $(if ($existing) { "updated $noteName" } else { "created $noteName" })
    }
    return $out
}

# --- Sync bookends ----------------------------------------------------------------
# .sync-docs-state.json records, at the end of each completed sync, the sync's
# START time and a signature (mtime ticks + length) of every doc. A doc is
# listed next time if it is new, deleted, has a different signature, or was
# modified after that start (i.e. while the sync was running).

function Get-DocSignature($File) { return "$($File.LastWriteTimeUtc.Ticks)|$($File.Length)" }

function Read-SyncState([string]$Docs) {
    $p = Join-Path $Docs '.sync-docs-state.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        $obj = (Read-DocText $p) | ConvertFrom-Json
        $files = @{}
        foreach ($prop in $obj.files.PSObject.Properties) { $files[$prop.Name] = [string]$prop.Value }
        return @{ Start = [datetime]::Parse($obj.start, $null, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime(); Files = $files }
    } catch { return $null }
}

function Get-LineCount([string]$Text) { return (Split-Lines $Text).Count }

function Start-DocsSync {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [int]$MaxLines = 400,
        [datetime]$Now = (Get-Date)
    )
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) {
        return @("NO documentation/ folder under $ProjectRoot. Ask the user before scaffolding a new doc set (Mode 3): this may be the wrong folder.")
    }
    $name = Get-DocsName -ProjectRoot $ProjectRoot
    Write-DocText (Join-Path $docs '.sync-docs-running') $Now.ToUniversalTime().ToString('o')

    $out = @("PROJECT: $(Get-ProjectLeaf $ProjectRoot)   NAME: $name   DOCS: $docs")
    $log = Join-Path $docs "${name}_BUILD_LOG.md"
    $hist = Join-Path $docs "${name}_HISTORY.md"
    if (Test-Path -LiteralPath $log) {
        $text = Read-DocText $log
        $n = Get-LineCount $text
        $line = "BUILD_LOG: $n lines ($([math]::Round((Get-Item -LiteralPath $log).Length / 1KB, 1)) KB)"
        if ($n -gt $MaxLines) { $line += " -- OVER CAP ($MaxLines lines): compact it before anything else (SKILL.md, 'Keep the build log small')" }
        $out += $line
        if (Test-Path -LiteralPath $hist) {
            $out += "HISTORY: present ($([math]::Round((Get-Item -LiteralPath $hist).Length / 1KB, 1)) KB) -- grep it, never read it whole"
        } elseif ($text -match $script:HistorySectionPattern) {
            $out += "MIGRATION NEEDED: the build log still holds history sections and there is no ${name}_HISTORY.md. Run split-build-log.ps1 -Auto first."
        }
    } else {
        $out += "BUILD_LOG: missing. If this project has never had docs, ask the user before scaffolding (Mode 3)."
    }

    $state = Read-SyncState $docs
    if (-not $state) {
        $out += 'No sync baseline yet: one is recorded when this sync finishes. Treat existing satellite docs as current; reconcile only what this session changed.'
        return $out
    }

    $listed = @(); $current = @{}; $planEdited = $false
    foreach ($f in (Get-DocFiles $docs)) {
        $rel = Get-RelPath $docs $f.FullName
        $current[$rel] = $true
        $type = Get-DocType -RelativePath $rel
        if ($script:OwnedTypes -contains $type) { continue }
        $isNew = -not $state.Files.ContainsKey($rel)
        $changed = $isNew -or ($state.Files[$rel] -ne (Get-DocSignature $f)) -or ($f.LastWriteTimeUtc -gt $state.Start)
        if (-not $changed) { continue }
        if ($type -eq 'project-plan') { $planEdited = $true; continue }
        $kb = [math]::Round($f.Length / 1KB, 1)
        $listed += $(if ($isNew) { "  new: $rel ($kb KB)" } else { "  changed: $rel ($kb KB)" })
    }
    foreach ($rel in $state.Files.Keys) {
        if (-not $current.ContainsKey($rel) -and ($script:OwnedTypes -notcontains (Get-DocType -RelativePath $rel))) { $listed += "  deleted: $rel" }
    }
    if ($planEdited) { $out += 'PLAN edited by hand since the last sync: grep the steps you need. It stays frozen for /sync-docs.' }
    $out += "Satellite docs changed since the last sync ($($state.Start.ToString('yyyy-MM-dd HH:mm')) UTC):"
    if ($listed.Count -eq 0) { $out += '  (none)' } else { $out += @($listed | Sort-Object) }
    return $out
}

function Complete-DocsSync {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$VaultRoot = $script:DefaultVault,
        [string]$Status = '',
        [string[]]$ExtraTags = @(),
        [string]$Date = (Get-Date -Format 'yyyy-MM-dd')
    )
    $docs = Get-DocsDir -ProjectRoot $ProjectRoot
    if (-not $docs) { throw "No documentation/ folder under $ProjectRoot" }
    $running = Join-Path $docs '.sync-docs-running'
    $start = $null
    if (Test-Path -LiteralPath $running) {
        try { $start = [datetime]::Parse((Read-DocText $running).Trim(), $null, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { }
    }
    if (-not $start) { $prev = Read-SyncState $docs; $start = if ($prev) { $prev.Start } else { [datetime]::UtcNow } }
    try {
        $out = Sync-VaultMirror -ProjectRoot $ProjectRoot -VaultRoot $VaultRoot -Status $Status -ExtraTags $ExtraTags -Date $Date
        $sig = [ordered]@{}
        foreach ($f in (Get-DocFiles $docs)) { $sig[(Get-RelPath $docs $f.FullName)] = Get-DocSignature $f }
        Write-DocText (Join-Path $docs '.sync-docs-state.json') (@{ start = $start.ToString('o'); files = $sig } | ConvertTo-Json -Depth 3)
        return $out
    } finally {
        if (Test-Path -LiteralPath $running) { [IO.File]::Delete($running) }
    }
}
