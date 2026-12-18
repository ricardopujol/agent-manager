# tools-check.ps1 -- the once-a-day check of the external tools catalog
# (the Index table of the vault note AI\Curated AI Resources.md). Reads the
# note, refreshes each row's Checked and News from a read-only `git fetch` or
# one GitHub API GET, writes the changed rows and the frontmatter `checked:`
# date back onto the note as it is at write time, and prints the
# morning-report block. Design: designs/tools-catalog.md.
# No bedtime logic lives here, so agent-os can call it as-is later.
# Dot-source it for the functions; run it as a script for the check.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
param(
    [string]$Note = 'C:\Users\you\Obsidian-Vault\AI\Curated AI Resources.md',
    [string]$ReposRoot = 'C:\Users\you\Repo\Repos',
    [switch]$Force,          # ignore the once-a-day guard
    [string]$Row = '',       # refresh this one row only (the fresh-on-offer path)
    [switch]$Report,         # print the morning-report block after writing
    [switch]$WhatIf          # print the block, write nothing
)

$script:ToolsDot   = [string][char]0xB7      # capability tags . project tags
$script:ToolsArrow = [string][char]0x2192    # absorbed -> /x
$script:ToolsDash  = [string][char]0x2014    # an empty cell Ricardo types as an em dash
$script:ToolsHeader = @('Tool', 'Does', 'Tags', 'Status', 'Use', 'Local', 'Checked', 'News')
$script:ToolsInvariant = [Globalization.CultureInfo]::InvariantCulture

function Test-ToolsEmptyCell([string]$Cell) {
    return ($Cell -eq '' -or $Cell -eq '-' -or $Cell -eq $script:ToolsDash)
}

function Get-ToolsUrl([string]$Text) {
    # The first http(s) url in $Text, without the backtick, bracket or
    # punctuation Markdown glues onto it.
    $m = [regex]::Match($Text, 'https?://[^\s|)\x60>\]]+')
    if (-not $m.Success) { return '' }
    return $m.Value.TrimEnd('.', ',', ';', ':', "'", '"')
}

function ConvertFrom-ToolsRow([string]$Line) {
    # One Index row -> an object, $null for a line that is no row, or an
    # object whose .Error says why the row is outside the grammar.
    if ($Line -notmatch '^\s*\|') { return $null }
    $parts = @([regex]::Split($Line.Trim(), '(?<!\\)\|'))        # '\|' inside a wikilink is not a cell border
    if ($parts.Count -lt 3) { return $null }
    $cells = @($parts[1..($parts.Count - 2)] | ForEach-Object { $_.Trim() })
    if (@($cells | Where-Object { $_ -notmatch '^:?-+:?$' }).Count -eq 0) { return $null }   # the separator row
    $row = [pscustomobject]@{
        Raw = $Line; Cells = $cells; Suffix = $parts[$parts.Count - 1]; Error = $null
        Name = ''; Url = ''; Does = ''; Caps = @(); Projects = @()
        StatusKind = ''; StatusTarget = ''; StatusUntil = ''; StatusWhy = ''
        Use = ''; Local = ''; Checked = ''; News = ''
    }
    if ($cells.Count -ne $script:ToolsHeader.Count) {
        $row.Error = "expected $($script:ToolsHeader.Count) cells, found $($cells.Count)"
        return $row
    }
    # Tool: [[path\|name]], [[name]], [name](url) or a bare name.
    $tool = $cells[0]
    if ($tool -match '^\[\[(?:[^\]]*?\\?\|)?([^\]|]+)\]\]$') { $row.Name = $Matches[1].Trim() }
    elseif ($tool -match '^\[([^\]]+)\]\(([^)]+)\)$') { $row.Name = $Matches[1].Trim(); $row.Url = $Matches[2].Trim() }
    else { $row.Name = $tool }
    if ($row.Url -eq '') { $row.Url = Get-ToolsUrl ($cells[1] + ' ' + $cells[4]) }
    $row.Does = $cells[1]
    # Tags: 'cap, cap . proj, proj'; the right side may be empty.
    $sides = $cells[2] -split [regex]::Escape($script:ToolsDot), 2
    $row.Caps = @(($sides[0] -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($sides.Count -eq 2 -and -not (Test-ToolsEmptyCell $sides[1].Trim())) {
        $row.Projects = @(($sides[1] -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    }
    # Status: one of six forms.
    $s = $cells[3]
    if ($s -match '^(noted|cloned|trialled|in use)$') { $row.StatusKind = $s }
    elseif ($s -match ('^absorbed\s*(?:' + [regex]::Escape($script:ToolsArrow) + '|->)\s*(.+)$')) { $row.StatusKind = 'absorbed'; $row.StatusTarget = $Matches[1].Trim() }
    elseif ($s -match '^parked until (\d{4}-\d{2}-\d{2})\s*(?:\((.*)\))?$') { $row.StatusKind = 'parked'; $row.StatusUntil = $Matches[1]; $row.StatusWhy = "$($Matches[2])" }
    elseif ($s -match '^dropped\s*(?:\((.*)\))?$') { $row.StatusKind = 'dropped'; $row.StatusWhy = "$($Matches[1])" }
    else { $row.Error = "status '$s' is not in the grammar (noted, cloned, trialled, in use, absorbed -> x, parked until YYYY-MM-DD, dropped)"; return $row }
    $row.Use = $cells[4]
    if (-not (Test-ToolsEmptyCell $cells[5])) { $row.Local = $cells[5] }
    if ($cells[6] -ne '' -and $cells[6] -notmatch '^\d{4}-\d{2}-\d{2}$') { $row.Error = "Checked '$($cells[6])' is not an ISO date"; return $row }
    $row.Checked = $cells[6]
    $row.News = $cells[7]
    return $row
}

function ConvertTo-ToolsRow($Row) {
    # The row back as a table line. Only Checked and News are the script's to
    # change; every other cell, and any text after the last pipe, is written
    # back as it was read.
    $cells = @($Row.Cells)
    $cells[6] = $Row.Checked
    $cells[7] = $Row.News
    return '|' + (($cells | ForEach-Object { if ($_ -eq '') { ' ' } else { " $_ " } }) -join '|') + '|' + $Row.Suffix
}

function Read-ToolsNote([string]$Path) {
    # The note as lines, its frontmatter dates and closed tag lists (flow or
    # block style), and the parsed Index rows (each with its LineIndex). A row
    # outside the grammar goes to Errors and is skipped; a tag outside the
    # lists is a Warning; a header in the wrong column order is an Error and
    # no row is read.
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $text = [Text.Encoding]::UTF8.GetString($bytes, $(if ($hasBom) { 3 } else { 0 }), $bytes.Length - $(if ($hasBom) { 3 } else { 0 }))
    $lines = @($text -split "`r?`n")
    $note = [pscustomobject]@{
        Path = $Path; Lines = $lines; NewLine = $(if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }); HasBom = $hasBom
        FrontEnd = -1; Checked = ''; Reviewed = ''; Capabilities = @(); Projects = @()
        Rows = @(); Errors = @(); Warnings = @()
    }
    if ($lines.Count -gt 0 -and $lines[0] -eq '---') {
        for ($i = 1; $i -lt $lines.Count; $i++) {
            $l = $lines[$i]
            if ($l -eq '---') { $note.FrontEnd = $i; break }
            if ($l -match '^checked:\s*(\S*)') { $note.Checked = $Matches[1] }
            elseif ($l -match '^reviewed:\s*(\S*)') { $note.Reviewed = $Matches[1] }
            elseif ($l -match '^(capabilities|projects):\s*(.*)$') {
                $key = $Matches[1]; $rest = $Matches[2]
                $list = @()
                if ($rest -match '^\[') {
                    $buf = $rest
                    while ($buf -notmatch '\]' -and ($i + 1) -lt $lines.Count -and $lines[$i + 1] -ne '---') { $i++; $buf += ' ' + $lines[$i] }   # a flow list wrapped over lines
                    if ($buf -match '\[(.*)\]') { $list = @(($Matches[1] -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }) }
                } else {
                    while (($i + 1) -lt $lines.Count -and $lines[$i + 1] -match '^\s*-\s+(.+?)\s*$') { $i++; $list += $Matches[1] }   # a block list, as Obsidian Properties writes it ('---' has no space after its dash)
                }
                if ($key -eq 'capabilities') { $note.Capabilities = $list } else { $note.Projects = $list }
            }
        }
    }
    $inIndex = $false; $seenHeader = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if (-not $inIndex) { if ($l -match '^##\s+Index\b') { $inIndex = $true }; continue }
        if ($l -match '^#') { break }
        if ($l -notmatch '^\s*\|') { if ($seenHeader) { break } else { continue } }
        if (-not $seenHeader) {
            $seenHeader = $true
            $head = @([regex]::Split($l.Trim(), '(?<!\\)\|'))
            $head = @($head[1..($head.Count - 2)] | ForEach-Object { $_.Trim() })
            if (($head -join '|') -ne ($script:ToolsHeader -join '|')) {
                $note.Errors += "line $($i + 1): the Index header is not '" + ($script:ToolsHeader -join ' | ') + "'; no row read"
                break
            }
            continue
        }
        $row = ConvertFrom-ToolsRow $l
        if ($null -eq $row) { continue }
        if ($row.Error) { $note.Errors += "line $($i + 1): $($row.Error): $l"; continue }
        $row | Add-Member -NotePropertyName LineIndex -NotePropertyValue $i
        foreach ($c in $row.Caps) { if ($note.Capabilities -notcontains $c) { $note.Warnings += "$($row.Name): capability '$c' is not in the capabilities list" } }
        foreach ($p in $row.Projects) { if ($note.Projects -notcontains $p) { $note.Warnings += "$($row.Name): project '$p' is not in the projects list" } }
        $note.Rows += $row
    }
    return $note
}

function Update-ToolsNote([string]$Path, [hashtable]$Changes, [string]$Checked = '') {
    # Applies $Changes (row name -> @{ Checked; News }) and the frontmatter
    # checked: date onto the note AS IT IS NOW (re-read, so an edit saved
    # while the check ran survives), rewriting only those lines, through a
    # temp file replaced in one step. Newline style, BOM and a comment after
    # the date are kept. $false when the note is gone.
    $n = Read-ToolsNote $Path
    if ($null -eq $n) { return $false }
    $lines = @($n.Lines)
    foreach ($r in $n.Rows) {
        if (-not $Changes.ContainsKey($r.Name)) { continue }
        $c = $Changes[$r.Name]
        if ($c.ContainsKey('Checked')) { $r.Checked = $c.Checked }
        if ($c.ContainsKey('News')) { $r.News = $c.News }
        $lines[$r.LineIndex] = ConvertTo-ToolsRow $r
    }
    if ($Checked -ne '' -and $n.FrontEnd -ge 1) {
        $found = $false
        for ($i = 1; $i -lt $n.FrontEnd; $i++) {
            if ($lines[$i] -match '^checked:') { $lines[$i] = $lines[$i] -replace '^(checked:\s*)\S*', "`${1}$Checked"; $found = $true }
        }
        if (-not $found) { $lines = @($lines[0..($n.FrontEnd - 1)]) + @("checked: $Checked") + @($lines[$n.FrontEnd..($lines.Count - 1)]) }
    }
    $tmp = "$Path.tmp"
    [IO.File]::WriteAllText($tmp, ($lines -join $n.NewLine), (New-Object Text.UTF8Encoding $n.HasBom))
    try { [IO.File]::Replace($tmp, $Path, $null); return $true }
    catch {
        try { Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop; return $true }
        catch { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; return $false }   # locked by Obsidian or a sync client: nothing written, no .tmp left
    }
}

function Invoke-ToolsGit([string[]]$GitArgs, [string]$Exe = 'git', [int]$TimeoutSec = 60) {
    # The real git, as a child process that can never prompt (no terminal
    # prompt, no credential manager UI, ssh in batch mode) and never hangs
    # (killed after $TimeoutSec, exit 124). Stdout and stderr come back apart.
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = (@($GitArgs) | ForEach-Object { if ($_ -eq '' -or $_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $psi.EnvironmentVariables['GCM_INTERACTIVE'] = 'never'
    $psi.EnvironmentVariables['GIT_SSH_COMMAND'] = 'ssh -o BatchMode=yes'
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch { }
        $p.WaitForExit()
        # A child (credential helper, ssh) may still hold the pipes open after the kill: bound the wait.
        $out = $(if ($outTask.Wait(5000)) { $outTask.Result } else { '' })
        return @{ out = $out; err = "timed out after $TimeoutSec s"; exit = 124 }
    }
    return @{ out = $outTask.Result; err = $errTask.Result; exit = $p.ExitCode }
}

function Invoke-ToolsHttp([string]$Url) {
    # One GET; GitHub refuses requests without a User-Agent. GITHUB_TOKEN, when
    # set, lifts the 60/hour unauthenticated limit.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'tools-check'; 'Accept' = 'application/vnd.github+json' }
    if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)" }
    try {
        $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 20 -Headers $headers
        return @{ status = [int]$r.StatusCode; body = [string]$r.Content }
    } catch {
        $status = 0; $body = ''
        if ($_.Exception.Response) {
            $status = [int]$_.Exception.Response.StatusCode
            try { $body = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch { }
        }
        return @{ status = $status; body = $body }
    }
}

function ConvertTo-ToolsLocalDate($Value) {
    # An ISO instant (string, or the DateTime pwsh's ConvertFrom-Json makes
    # of it) -> the local calendar date, or '' when it does not parse.
    try {
        $dto = if ($Value -is [datetime]) { [DateTimeOffset]$Value } else { [DateTimeOffset]::Parse(([string]$Value).Trim(), $script:ToolsInvariant) }
        return $dto.ToLocalTime().ToString('yyyy-MM-dd')
    } catch { return '' }
}

function New-ToolsOutcome { [pscustomobject]@{ News = ''; Checked = $true; Moved = $false; Problem = $false; RateLimited = $false; Transient = $false } }

function Get-RepoNews([string]$Path, [scriptblock]$Git = $null) {
    # News for a cloned row, keyed on the remote pointer: origin/HEAD (or @{u})
    # before and after a read-only fetch. Moved when the sha changed, i.e.
    # something ARRIVED since the last fetch, whatever the commits are dated
    # (a commit made before last night's check and pushed after it still
    # counts, Dexter R2-1), with the count of before..after and the latest
    # commit's local date for the text. Checked = $false means the row keeps
    # its date and its News.
    if (-not $Git) { $Git = ${function:Invoke-ToolsGit} }
    $o = New-ToolsOutcome
    if (-not (Test-Path -LiteralPath $Path)) { $o.News = 'folder missing'; $o.Problem = $true; return $o }
    if (-not (Test-Path -LiteralPath (Join-Path $Path '.git'))) { $o.News = 'not a git repo'; $o.Problem = $true; return $o }
    $ref = 'origin/HEAD'
    $before = & $Git @('-C', $Path, 'rev-parse', $ref)
    if ($before.exit -ne 0) { $ref = '@{u}'; $before = & $Git @('-C', $Path, 'rev-parse', $ref) }
    if ($before.exit -ne 0) { $o.News = 'no upstream branch'; $o.Problem = $true; return $o }
    $f = & $Git @('-C', $Path, '-c', 'core.fsmonitor=false', 'fetch', '--quiet', '--no-recurse-submodules', 'origin')
    if ($f.exit -ne 0) {
        $first = (("$($f.err)`n$($f.out)" -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
        $o.News = 'fetch failed: ' + "$first".Trim()
        $o.Checked = $false; $o.Problem = $true
        return $o
    }
    $after = & $Git @('-C', $Path, 'rev-parse', $ref)
    if ($after.exit -ne 0) { $o.News = 'cannot read the upstream pointer after the fetch'; $o.Problem = $true; return $o }
    $old = "$($before.out)".Trim(); $new = "$($after.out)".Trim()
    if ($old -eq $new) { return $o }
    $o.Moved = $true
    $c = & $Git @('-C', $Path, 'rev-list', '--count', "$old..$new")
    $count = 0
    [int]::TryParse("$($c.out)".Trim(), [ref]$count) | Out-Null
    $last = & $Git @('-C', $Path, 'log', '-1', '--format=%cI', $ref)
    $lastDate = $(if ($last.exit -eq 0) { ConvertTo-ToolsLocalDate "$($last.out)" } else { '' })
    $o.News = "+$count commits" + $(if ($lastDate -ne '') { ", latest $lastDate" } else { '' })
    return $o
}

function Get-GitHubNews([string]$Url, [string]$Since, [scriptblock]$Http = $null) {
    # News for a GitHub row that is not cloned: the repo's last push, as a
    # local date, moved when on or after $Since. $null for a url that is not a
    # GitHub repo. RateLimited / Transient tell the caller to stop asking the
    # API for the rest of the run.
    if ($Url -notmatch 'github\.com/([^/\s]+)/([^/\s#?]+)') { return $null }
    $owner = $Matches[1]; $repo = $Matches[2] -replace '\.git$', ''
    if ($owner -notmatch '^[A-Za-z0-9_.-]+$' -or $repo -notmatch '^[A-Za-z0-9_.-]+$') { return $null }
    if (-not $Http) { $Http = ${function:Invoke-ToolsHttp} }
    $r = & $Http "https://api.github.com/repos/$owner/$repo"
    $o = New-ToolsOutcome
    switch ([int]$r.status) {
        200 {
            $pushed = $null
            try { $pushed = (ConvertFrom-Json $r.body).pushed_at } catch { }
            $date = ConvertTo-ToolsLocalDate $pushed
            if ($date -eq '') { $o.News = 'cannot read pushed_at'; $o.Problem = $true; return $o }
            if ($Since -eq '' -or $date -ge $Since) { $o.Moved = $true; $o.News = "pushed $date" }
        }
        403 {
            if ("$($r.body)" -match 'rate limit') { $o.RateLimited = $true; $o.Checked = $false }
            else { $o.News = 'blocked on GitHub (403)'; $o.Problem = $true }
        }
        429 { $o.RateLimited = $true; $o.Checked = $false }
        404 { $o.News = 'not found on GitHub (404)'; $o.Problem = $true }
        default { $o.Transient = $true; $o.Checked = $false }
    }
    return $o
}

function Format-ToolsReport($R) {
    # The morning-report block, from a check's result.
    $lines = @("## Tools ($($R.Today))")
    if ($R.Exit -eq 3) { $lines += "tools catalog not on this machine ($($R.Note))"; return ($lines -join "`n") }
    if ($R.Skipped -ne '') { $lines += "$($R.Skipped) ($($R.Today))" }
    else {
        $parts = @("checked $($R.Looked) rows, $(@($R.Moved).Count) moved")
        $np = @($R.Problems).Count
        if ($np -gt 0) { $parts += "$np problem$(if ($np -ne 1) { 's' })" }
        if ($R.Unchecked -gt 0) { $parts += "$($R.Unchecked) kept their date (fetch failed)" }
        if ($R.ApiSkipped -gt 0) { $parts += "$($R.ApiSkipped) skipped ($($R.ApiStop))" }
        if (@($R.Errors).Count -gt 0) { $parts += "$(@($R.Errors).Count) did not parse" }
        $lines += ($parts -join '; ')
        foreach ($m in $R.Moved) { $lines += "- $m" }
        foreach ($p in $R.Problems) { $lines += "- $p" }
        foreach ($e in $R.Errors) { $lines += "- $e" }
        foreach ($w in $R.Warnings) { $lines += "- warning: $w" }
    }
    if ($R.ReviewDue) { $lines += "weekly review due (last $(if ($R.Reviewed -ne '') { $R.Reviewed } else { 'never' }))" }
    return ($lines -join "`n")
}

function Invoke-ToolsCheck {
    # The check itself. Returns the result object; the caller prints .Report
    # and exits with .Exit (0 ok, 1 parse error, 2 review due, 3 no note).
    # Variable names are case-insensitive: the result is $result and a row is
    # $item, never $R / $r next to the -Row parameter.
    param(
        [string]$Note, [string]$ReposRoot, [switch]$Force, [string]$Row = '', [switch]$WhatIf,
        [scriptblock]$Git = $null, [scriptblock]$Http = $null, [string]$Today = ''
    )
    if ($Today -eq '') { $Today = (Get-Date).ToString('yyyy-MM-dd') }
    $result = [pscustomobject]@{
        Note = $Note; Today = $Today; Exit = 0; Skipped = ''; Looked = 0; Moved = @(); Problems = @(); Unchecked = 0
        ApiSkipped = 0; ApiStop = ''; Errors = @(); Warnings = @(); ReviewDue = $false; Reviewed = ''; Report = ''
    }
    $n = Read-ToolsNote $Note
    if ($null -eq $n) { $result.Exit = 3; $result.Report = Format-ToolsReport $result; return $result }
    $result.Reviewed = $n.Reviewed
    $result.Errors = @($n.Errors)
    $result.Warnings = @($n.Warnings)
    $rows = @($n.Rows)
    if ($Row -ne '') {
        $rows = @($rows | Where-Object { $_.Name -ieq $Row })
        if ($rows.Count -eq 0) { $result.Errors += "row '$Row' not found"; $result.Exit = 1; $result.Report = Format-ToolsReport $result; return $result }
    } elseif (-not $Force -and $n.Checked -eq $Today) {
        $result.Skipped = 'already checked today'
        $result.Report = Format-ToolsReport $result
        return $result
    }
    $rootFull = [IO.Path]::GetFullPath($ReposRoot).TrimEnd('\') + '\'
    $apiDead = $false
    $changes = @{}
    foreach ($item in $rows) {
        $outcome = $null
        if (@('cloned', 'trialled', 'in use') -contains $item.StatusKind -and $item.Local -ne '') {
            $full = [IO.Path]::GetFullPath((Join-Path $ReposRoot $item.Local))
            if (-not $full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { $result.Problems += "$($item.Name): Local escapes $ReposRoot ($($item.Local))"; continue }
            $outcome = Get-RepoNews -Path $full -Git $Git
        } elseif (@('noted', 'cloned', 'trialled', 'in use') -contains $item.StatusKind -and $item.Url -match 'github\.com/') {
            if ($apiDead) { $result.ApiSkipped++; continue }
            $outcome = Get-GitHubNews -Url $item.Url -Since $item.Checked -Http $Http
            if ($null -eq $outcome) { continue }
            if ($outcome.RateLimited) { $apiDead = $true; $result.ApiStop = 'GitHub rate limit'; $result.ApiSkipped++; continue }
            if ($outcome.Transient) { $apiDead = $true; $result.ApiStop = 'GitHub unreachable'; $result.ApiSkipped++; continue }
        } else { continue }    # web tools, absorbed, parked, dropped
        if (-not $outcome.Checked) { $result.Unchecked++; $result.Problems += "$($item.Name): $($outcome.News)"; continue }   # the row keeps its date and its News
        $result.Looked++
        if ($outcome.Problem) { $result.Problems += "$($item.Name): $($outcome.News)" }
        elseif ($outcome.Moved -and $outcome.News -ne $item.News) { $result.Moved += "$($item.Name): $($outcome.News)" }
        $changes[$item.Name] = @{ Checked = $Today; News = $outcome.News }
    }
    $stamp = $(if ($Row -eq '' -and $result.Looked -gt 0) { $Today } else { '' })
    if (-not $WhatIf -and ($changes.Count -gt 0 -or $stamp -ne '')) {
        if (-not (Update-ToolsNote -Path $Note -Changes $changes -Checked $stamp)) { $result.Errors += 'the note vanished before the write; nothing written' }
    }
    if ($Row -eq '') {
        if ($n.Reviewed -eq '') { $result.ReviewDue = $true }
        else {
            try {
                $last = [datetime]::ParseExact($n.Reviewed, 'yyyy-MM-dd', $script:ToolsInvariant)
                $now = [datetime]::ParseExact($Today, 'yyyy-MM-dd', $script:ToolsInvariant)
                if (($now - $last).Days -ge 7) { $result.ReviewDue = $true }
            } catch { $result.ReviewDue = $true }
        }
    }
    # A due review wins: /bedtime reviews on exit 2, and the parse errors are in the block either way.
    if ($result.ReviewDue) { $result.Exit = 2 } elseif (@($result.Errors).Count -gt 0) { $result.Exit = 1 }
    $result.Report = Format-ToolsReport $result
    return $result
}

if ($MyInvocation.InvocationName -ne '.') {
    $result = Invoke-ToolsCheck -Note $Note -ReposRoot $ReposRoot -Force:$Force -Row $Row -WhatIf:$WhatIf
    if ($Report -or $WhatIf -or $result.Exit -ne 0) { Write-Output $result.Report }
    exit $result.Exit
}
