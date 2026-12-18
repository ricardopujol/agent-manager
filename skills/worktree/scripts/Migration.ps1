# Phase 0 (backup to GitHub) and Phase 1 (move into the worktree layout).
# See agent-creator designs/worktree-layout.md and designs/worktree-layout-plan.md.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
. (Join-Path $PSScriptRoot 'Worktree.ps1')

# --- Phase 0: backup ------------------------------------------------------------------

$script:SecretPatterns = @(
    'sk-ant-[A-Za-z0-9_-]{20,}', 'sk-(proj-|svcacct-|admin-)?[A-Za-z0-9_-]{32,}', 'ghp_[A-Za-z0-9]{36}', 'github_pat_[A-Za-z0-9_]{40,}',
    'AKIA[0-9A-Z]{16}', 'AIza[0-9A-Za-z_-]{35}', 'xox[baprs]-[A-Za-z0-9-]{10,}', 'BEGIN [A-Z ]*PRIVATE KEY'
)
$script:SecretFiles = '(^|/)(\.env(\.(?!example$|sample$|template$)[^/]+)?|id_rsa[^/]*|[^/]+\.pem|[^/]+\.key|credentials[^/]*\.json)$'

function Protect-SecretValue([string]$Value) {
    # Never print a flagged value in full: its first 8 characters and its length.
    return ($Value.Substring(0, [Math]::Min(8, $Value.Length)) + "...(len $($Value.Length))")
}

function Find-Secrets {
    # Every file name ever committed on any branch, plus -G (regex over added or
    # removed diff lines) across all history, so a secret that was committed and
    # later deleted still counts: it's in the history that would be pushed.
    # -m diffs merge commits against each parent too, so a secret added only
    # while resolving a conflict is seen (Miguel F3). Each flagged commit's diff
    # is then read to name the exact values: a value Ricardo reviewed and listed
    # in -AllowedValues is skipped, any OTHER value in the same commit still
    # counts. Values are always printed masked.
    param([Parameter(Mandatory)][string]$Repo, [string[]]$AllowedValues = @())
    # Only a specific, reviewed value can be cleared: never a short one, and
    # never a generic marker such as a private-key header, which would clear
    # every real key sharing it (Dexter r2 H2). Matching is case-sensitive (L4).
    foreach ($a in $AllowedValues) {
        if ($a.Length -lt 20) { throw "-AllowSecretValue '$(Protect-SecretValue $a)' is too short to be a specific value; refused." }
        if ($a -match 'PRIVATE KEY') { throw "-AllowSecretValue can't clear a private-key marker; remove the key from history instead." }
    }
    $hits = New-Object System.Collections.ArrayList
    foreach ($n in (Invoke-Git $Repo log --all -m --name-only '--format=' | Where-Object { $_ } | Sort-Object -Unique)) {
        if ($n -match $script:SecretFiles) { [void]$hits.Add("file in history: $n") }
    }
    foreach ($p in $script:SecretPatterns) {
        $rx = New-Object System.Text.RegularExpressions.Regex($p)
        foreach ($c in (Invoke-Git $Repo log --all -m "-G$p" '--format=%h' | Sort-Object -Unique)) {
            $subject = (Invoke-Git $Repo log -1 '--format=%s' $c) -join ''
            $values = @(Invoke-Git $Repo show -m --no-color '--format=' $c | Where-Object { $_ -match '^[+-]' } |
                ForEach-Object { $rx.Matches($_) | ForEach-Object { $_.Value } } | Sort-Object -Unique)
            $flagged = @($values | Where-Object { $AllowedValues -cnotcontains $_ })
            if (-not $values.Count) { [void]$hits.Add("pattern $p in commit $c $subject (value not isolated)"); continue }
            foreach ($v in $flagged) { [void]$hits.Add("pattern $p in commit $c ${subject}: $(Protect-SecretValue $v)") }
        }
    }
    return $hits.ToArray()
}

function Get-BackupReport([string]$Repo) {
    $wts = @(Get-Worktrees $Repo)
    $dirty = @($wts | Where-Object { -not $_.prunable } | ForEach-Object {
        $n = @(Get-WorktreeChanges $_.path).Count
        if ($n) { "$($_.path): $n uncommitted" } })
    $hasRemote = Test-HasOrigin $Repo
    $local = @{}
    foreach ($l in (Invoke-Git $Repo for-each-ref '--format=%(refname:short) %(objectname)' refs/heads)) { $p = $l -split ' ', 2; $local[$p[0]] = $p[1] }
    $remote = @{}
    if ($hasRemote) {
        # Fetch so every remote head's commit exists locally for the ancestry
        # checks, pruning refs GitHub no longer has. It only moves
        # remote-tracking refs, never a branch or a file.
        Invoke-Git $Repo fetch --quiet --prune origin | Out-Null
        foreach ($l in (Invoke-Git $Repo ls-remote --heads origin)) { $p = $l -split "`t", 2; $remote[($p[1] -replace '^refs/heads/', '')] = $p[0] }
    }
    # Work that no branch carries, so neither a push nor the bundle's branches
    # would save it (Dexter F10): stashes, and detached worktrees whose commit
    # no branch, remote branch or tag contains.
    $stashes = @(Invoke-Git $Repo stash list).Count
    $orphans = @($wts | Where-Object { $_.detached -and -not $_.prunable -and
        -not @(Invoke-Git $Repo for-each-ref --count=1 --contains $_.head refs/heads refs/remotes refs/tags).Count } | ForEach-Object { $_.path })
    # new / ahead: only here, so pushed. behind: GitHub already has it all.
    # diverged: both sides have commits the other lacks, so Ricardo decides.
    $state = @{}
    foreach ($b in $local.Keys) {
        $l = $local[$b]; $r = $remote[$b]
        $state[$b] = if (-not $r) { 'new' }
            elseif ($r -eq $l) { 'synced' }
            elseif (Test-Git $Repo merge-base --is-ancestor $r $l) { 'ahead' }
            elseif (Test-Git $Repo merge-base --is-ancestor $l $r) { 'behind' }
            else { 'diverged' }
    }
    $pick = { param($s) @($state.Keys | Where-Object { @($s) -contains $state[$_] } | Sort-Object) }
    [pscustomobject]@{
        repo = $Repo; dirty = $dirty; hasRemote = $hasRemote; branches = $local.Count; state = $state; stashes = $stashes; orphans = $orphans
        unpushed = & $pick @('new', 'ahead'); behind = & $pick @('behind'); diverged = & $pick @('diverged')
    }
}

function Get-PathTail([string]$Child, [string]$Parent) {
    # What comes after $Parent in $Child, or $null when $Child isn't strictly
    # inside it. Cut from both keys (Get-PathKey), so a junction spelling on
    # either side can't shift the cut; the tail comes back as the disk spells it.
    if (-not $Child -or -not $Parent) { return $null }
    $c = (Get-PathKey $Child).TrimEnd('\')
    $p = (Get-PathKey $Parent).TrimEnd('\') + '\'
    if ($c.Length -le $p.Length -or -not $c.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) { return $null }
    return $c.Substring($p.Length)
}

function Get-WorktreeChangeEntries([string]$Path) {
    # Exact changed paths for one worktree: `git status --porcelain -z` read raw
    # as UTF-8 (no quoting; spaces and accents intact), minus any other LIVE
    # worktree nested inside it (a prunable one no longer hides files; Dexter F8).
    # Each entry: status (XY), path (relative, /), orig (rename/copy source in
    # EITHER column; Dexter F7), isDir (git listed a directory: a nested repo).
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $key = Get-PathKey $full    # git spells the other worktrees its way: compared as keys
    $others = @(Get-Worktrees $full | Where-Object { -not $_.prunable } | ForEach-Object { Get-PathKey $_.path } |
        Where-Object { $_.StartsWith($key.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) })
    $r = Invoke-GitRaw $full @('status', '--porcelain=v1', '-z', '--untracked-files=all')
    if ($r.exit -ne 0) { throw "git status failed in ${full}: $($r.err.Trim())" }
    $tok = $r.out.Split([char]0)
    $out = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $tok.Count; $i++) {
        $t = $tok[$i]
        if ($t.Length -lt 4) { continue }
        $xy = $t.Substring(0, 2); $p = $t.Substring(3); $orig = $null
        if ('RC'.Contains([string]$xy[0]) -or 'RC'.Contains([string]$xy[1])) { $i++; $orig = $tok[$i] }
        # A key can be longer than $full (junction): near 260 characters this throws under PS 5.1, which fails closed (Dexter 4, PR #54).
        $abs = [IO.Path]::GetFullPath((Join-Path $key ($p -replace '/', '\'))).TrimEnd('\')
        if ($others | Where-Object { $_ -eq $abs -or $abs.StartsWith($_ + '\', [StringComparison]::OrdinalIgnoreCase) }) { continue }
        [void]$out.Add([pscustomobject]@{ status = $xy; path = $p.TrimEnd('/'); orig = $orig; isDir = $p.EndsWith('/') })
    }
    return $out.ToArray()
}

function New-WorktreeSnapshot {
    # Zips every uncommitted and untracked (not ignored) file of every worktree
    # of $Repo, straight into the zip (no temp copy of the data; Miguel I1):
    #   <nn>-<folder>/STATUS.txt      worktree, branch, head, every status line, every gap
    #   <nn>-<folder>/staged.patch    binary-safe diff index vs HEAD (index-only content survives; Dexter F5)
    #   <nn>-<folder>/unstaged.patch  binary-safe diff worktree vs index
    #   <nn>-<folder>/files/<path>    the current file content
    # Nothing is skipped silently (Dexter F3): whatever can't be captured (a
    # nested repo or submodule directory, a locked file, an unreadable path) is
    # listed in STATUS.txt and returned as a gap. Reads only; the worktrees are
    # never touched. Writes nothing when clean. A failed zip is deleted (Miguel I2).
    param(
        [Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Zip,
        [long]$ReserveBytes = 200MB,      # free space to leave on the backup drive
        [scriptblock]$TestHook            # test seam: runs after the entries are written
    )
    $ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    # Never touch an existing file: the failure cleanup below may only ever
    # delete a zip this call created (Dexter r2 L1).
    if (Test-Path -LiteralPath $Zip) { throw "snapshot target $Zip already exists; refusing to overwrite or delete it." }

    # 1. Plan: what each worktree holds, and the bytes it will take.
    $plan = New-Object System.Collections.ArrayList
    $bytes = 0L
    foreach ($w in @(Get-Worktrees $Repo | Where-Object { -not $_.prunable })) {
        $entries = @(Get-WorktreeChangeEntries $w.path)
        if (-not $entries.Count) { continue }
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $capture = New-Object System.Collections.ArrayList
        $gaps = New-Object System.Collections.ArrayList
        foreach ($e in $entries) {
            if (-not $seen.Add($e.path)) { continue }        # e.g. 'D ' staged delete + '??' re-created
            $src = Join-Path $w.path ($e.path -replace '/', '\')
            if ($e.isDir -or (Test-Path -LiteralPath $src -PathType Container)) {
                [void]$gaps.Add("$($e.path)/ : a directory git can't list file by file (nested repo or submodule); not captured"); continue
            }
            if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
                if ($e.status -match 'D') { continue }          # a deletion: STATUS.txt and the patches record it
                [void]$gaps.Add("$($e.path) : listed by git but not readable as a file; not captured"); continue
            }
            [void]$capture.Add([pscustomobject]@{ rel = $e.path; src = $src })
            $bytes += (Get-Item -LiteralPath $src -Force).Length
        }
        [void]$plan.Add([pscustomobject]@{ wt = $w; entries = $entries; capture = $capture; gaps = $gaps })
    }
    if (-not $plan.Count) { return [pscustomobject]@{ zip = $null; files = 0; worktrees = 0; gaps = @() } }

    # 2. Room for it (the zip is at most about the size of the data).
    New-Item -ItemType Directory -Force (Split-Path $Zip -Parent) | Out-Null
    $drive = New-Object System.IO.DriveInfo ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Zip)))
    if ($drive.AvailableFreeSpace -lt ($bytes + $ReserveBytes)) {
        throw "not enough free space on $($drive.Name) for the snapshot: need $([Math]::Round(($bytes + $ReserveBytes) / 1MB)) MB, have $([Math]::Round($drive.AvailableFreeSpace / 1MB)) MB."
    }

    # 3. Write.
    $files = 0; $allGaps = New-Object System.Collections.ArrayList
    $tmpPatch = [IO.Path]::GetTempFileName()
    $z = $null
    try {
        $z = [IO.Compression.ZipFile]::Open($Zip, [IO.Compression.ZipArchiveMode]::Create)
        $n = 0
        foreach ($item in $plan) {
            $n++
            $label = '{0:D2}-{1}' -f $n, (Split-Path $item.wt.path -Leaf)
            foreach ($c in $item.capture) {
                try {
                    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $c.src, "$label/files/$($c.rel)", [IO.Compression.CompressionLevel]::Optimal)
                    $files++
                } catch {
                    [void]$item.gaps.Add("$($c.rel) : could not be read ($($_.Exception.InnerException.Message)$($_.Exception.Message)); not captured")
                }
            }
            # --cached works on an unborn HEAD too (compares against the empty tree).
            # --no-ext-diff/--no-textconv: a configured external diff tool (e.g.
            # difftastic) would otherwise write nothing to --output (Dexter r2 M1).
            foreach ($pp in @(@('staged.patch', @('diff', '--cached', '--binary', '--no-ext-diff', '--no-textconv', '--no-color')),
                              @('unstaged.patch', @('diff', '--binary', '--no-ext-diff', '--no-textconv', '--no-color')))) {
                $r = Invoke-GitRaw $item.wt.path (@($pp[1]) + "--output=$tmpPatch")
                if ($r.exit -ne 0) { [void]$item.gaps.Add("$($pp[0]) : git diff failed ($($r.err.Trim()))"); continue }
                if ((Get-Item -LiteralPath $tmpPatch).Length -gt 0) {
                    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $tmpPatch, "$label/$($pp[0])")
                }
            }
            $w = $item.wt
            $status = @("worktree: $($w.path)", "branch: $(if ($w.branch) { $w.branch } else { 'detached' })", "head: $(if ($w.head) { $w.head } else { 'none (no commits yet)' })", '') +
                      @($item.entries | ForEach-Object { "$($_.status) $($_.path)$(if ($_.isDir) { '/' })$(if ($_.orig) { " (from $($_.orig))" })" })
            if ($item.gaps.Count) { $status += @('', 'NOT CAPTURED:') + @($item.gaps) }
            $entry = $z.CreateEntry("$label/STATUS.txt")
            $sw = New-Object System.IO.StreamWriter($entry.Open(), $script:WtUtf8NoBom)
            try { foreach ($line in $status) { $sw.WriteLine($line) } } finally { $sw.Dispose() }
            foreach ($g in $item.gaps) { [void]$allGaps.Add("$($w.path): $g") }
        }
        if ($TestHook) { & $TestHook }
        $z.Dispose(); $z = $null

        # 4. Verify: every captured file is in the zip.
        $check = [IO.Compression.ZipFile]::OpenRead($Zip)
        try { $inZip = @($check.Entries | Where-Object { $_.FullName -match '^[^/]+/files/' }).Count } finally { $check.Dispose() }
        if ($inZip -ne $files) { throw "snapshot zip holds $inZip of $files files" }
        return [pscustomobject]@{ zip = $Zip; files = $files; worktrees = $plan.Count; gaps = $allGaps.ToArray() }
    } catch {
        if ($z) { $z.Dispose() }
        if (Test-Path -LiteralPath $Zip) { Remove-Item -LiteralPath $Zip -Force }
        throw "snapshot failed, no zip kept: $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath $tmpPatch) { Remove-Item -LiteralPath $tmpPatch -Force }
    }
}

function Get-ProjectName([string]$Repo) {
    $c = Get-ProjectContainer $Repo
    if ($c) { return (Split-Path $c -Leaf) }
    return (Split-Path ((Resolve-Path -LiteralPath $Repo).Path.TrimEnd('\')) -Leaf)
}

$script:GhCreator = {
    param($Owner, $Name, $Repo)
    & gh repo create "$Owner/$Name" --private --source $Repo --remote origin
    if ($LASTEXITCODE -ne 0) { throw "gh repo create $Owner/$Name failed" }
}

function Invoke-Backup {
    # Dry run by default. Never commits, stashes or touches a working tree.
    param(
        [Parameter(Mandatory)][string]$Repo, [switch]$Apply, [switch]$CreateRemote,
        [string]$BackupRoot = 'C:\Users\you\VibeCode-backups', [string]$Owner = 'ricardopujol',
        [scriptblock]$RemoteCreator = $script:GhCreator,
        # Exact secret-looking values Ricardo reviewed and cleared (e.g. a test's fake key).
        [string[]]$AllowSecretValue = @(),
        # Diverged branches Ricardo reviewed: not pushed, kept in the local bundle.
        [string[]]$AcceptDiverged = @()
    )
    $ErrorActionPreference = 'Stop'
    $Repo =(Resolve-Path -LiteralPath $Repo).Path.TrimEnd('\')
    $name = Get-ProjectName $Repo
    $rep = Get-BackupReport $Repo
    $out = [ordered]@{ repo = $Repo; name = $name; status = 'planned'; unpushed = $rep.unpushed; behind = $rep.behind; diverged = $rep.diverged; detail = @() }
    # Uncommitted work is no longer a reason to skip: it's snapshotted to a zip
    # (Ricardo's call, 2026-09-28) and the committed branches are still pushed.
    $dirtyFiles = 0; $gaps = @()
    foreach ($w in @(Get-Worktrees $Repo | Where-Object { -not $_.prunable })) { $dirtyFiles += @(Get-WorktreeChangeEntries $w.path).Count }

    # Decide first, act later: every reason to stop is collected before anything is written.
    $stop = $null; $why = @()
    # An acceptance names repo, branch AND the reviewed tip: 'repo:branch@commit'.
    # A bare branch name, another repo's entry, or a branch that has moved since
    # the review accepts nothing (Dexter r2 H1). Case-sensitive.
    $acceptedHere = @($AcceptDiverged | ForEach-Object {
        $m = [regex]::Match($_, '^(?<repo>[^:]+):(?<branch>.+)@(?<sha>[0-9a-f]{7,40})$')
        if (-not $m.Success) { $out.detail += "ignored -AcceptDiverged '$_': use repo:branch@commit"; return }
        if ($m.Groups['repo'].Value -cne $name) { return }
        $b = $m.Groups['branch'].Value
        $rp = Invoke-GitRaw $Repo @('rev-parse', '--verify', '--quiet', "refs/heads/$b")
        $tip = if ($rp.exit -eq 0) { $rp.out.Trim() } else { '' }
        if ($tip -and $tip.StartsWith($m.Groups['sha'].Value)) { $b }
        else { $out.detail += "ignored -AcceptDiverged '$_': $b is not at that commit any more (now $($tip.Substring(0, [Math]::Min(7, $tip.Length))))" }
    })
    $divergedOpen = @($rep.diverged | Where-Object { $acceptedHere -cnotcontains $_ })
    $divergedKept = @($rep.diverged | Where-Object { $acceptedHere -ccontains $_ })
    if ($divergedOpen.Count) {
        $stop = 'needs-decision'
        $why += @($divergedOpen | ForEach-Object { "diverged from origin: $_ (both sides have commits the other lacks)" })
    }
    if (@($rep.orphans).Count) {
        $stop = 'needs-decision'
        $why += @($rep.orphans | ForEach-Object { "detached worktree $_ holds commits no branch contains; put them on a branch first" })
    }
    if (-not $stop -and -not $rep.hasRemote) {
        if (-not $CreateRemote) {
            $stop = 'skipped-no-remote'; $why += "no origin; re-run with -CreateRemote to create $Owner/$name (private)"
        } else {
            $secrets = @(Find-Secrets -Repo $Repo -AllowedValues $AllowSecretValue)
            if ($secrets.Count) { $stop = 'blocked-secrets'; $why += $secrets }
            else { $out.detail += "create private repo $Owner/$name" }
        }
    }
    foreach ($b in $divergedKept) { $out.detail += "diverged $b kept in the bundle only (not pushed; accepted)" }
    if ($dirtyFiles) { $out.detail += "snapshot $dirtyFiles uncommitted file(s) to a zip ($(@($rep.dirty).Count) worktree(s): $(@($rep.dirty) -join '; '))" }
    $out.detail += 'bundle every ref'
    if (-not $stop) { $out.detail += "push $(@($rep.unpushed).Count) new/ahead branch(es) + tags", 'zip documentation\' }
    if ($stop -and -not $Apply) { $out.status = $stop; $out.detail = @($why) + @($out.detail); return [pscustomobject]$out }
    if (-not $Apply) { return [pscustomobject]$out }

    # The local safety net goes first, for every repo, even one that stops here
    # (Miguel I3): the snapshot of uncommitted work, then a bundle of every ref.
    New-Item -ItemType Directory -Force $BackupRoot | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    # Bundle first (fast, every ref), so a snapshot failure can't cost it (Dexter r2 L3).
    $bundle = Join-Path $BackupRoot "$name-$stamp.bundle"
    Invoke-Git $Repo bundle create --quiet $bundle --all | Out-Null
    $out.detail += "bundle: $bundle"
    if ($dirtyFiles) {
        $snap = New-WorktreeSnapshot -Repo $Repo -Zip (Join-Path $BackupRoot "$name-worktrees-$stamp.zip")
        $out.detail += "snapshot: $($snap.files) file(s) from $($snap.worktrees) worktree(s) -> $($snap.zip)"
        $gaps = @($snap.gaps)
        if ($gaps.Count) { $out.detail += @($gaps | ForEach-Object { "NOT CAPTURED: $_" }) }
    }
    if ($stop) { $out.status = $stop; $out.detail = @($why) + @($out.detail); return [pscustomobject]$out }

    if (-not $rep.hasRemote) { & $RemoteCreator $Owner $name $Repo }
    $push = @($rep.unpushed)
    if ($push.Count) { Invoke-Git $Repo push --quiet origin @push | Out-Null }
    Invoke-Git $Repo push --quiet origin --tags | Out-Null
    $after = Get-BackupReport $Repo
    $out.unpushed = $after.unpushed
    $out.status = if ($after.unpushed.Count -or @($after.diverged | Where-Object { $divergedKept -cnotcontains $_ }).Count) { 'mismatch' }
        elseif ($gaps.Count) { 'verified-with-gaps' }    # pushed, but the snapshot missed something (Dexter F3)
        elseif ($after.stashes) { 'verified-except-stash' }
        else { 'verified' }
    if ($after.stashes) { $out.detail += "$($after.stashes) stash entr(y/ies) exist only on this PC (the bundle keeps only the newest); apply or branch them before migrating" }
    $docs = Join-Path $Repo 'documentation'
    if (Test-Path -LiteralPath $docs) {
        $zip = Join-Path $BackupRoot "$name-documentation-$stamp.zip"
        Compress-Archive -Path (Join-Path $docs '*') -DestinationPath $zip
        $out.detail += "docs zipped: $zip"
    }
    return [pscustomobject]$out
}

# --- Phase 1: migration plan (dry run; changes nothing) ------------------------------

function ConvertTo-ClaudeProjectDirName([string]$Path) {
    # Same rule as Claude Code (claude-custom host/project-dir.js): every
    # non-alphanumeric character becomes '-'.
    return ($Path -replace '[^a-zA-Z0-9]', '-')
}

function Get-DefaultPathFiles([string]$ClaudeHome) {
    # Files that hard-code project paths and must follow a move.
    $c = @((Join-Path $ClaudeHome 'settings.json'), (Join-Path $ClaudeHome 'settings.local.json'), (Join-Path $ClaudeHome 'CLAUDE.md'),
           'C:\Users\you\VibeCode\claude-custom\registry\projects.json', 'C:\Users\you\VibeCode\claude-custom\dev\registry\projects.json')
    return @($c | Where-Object { Test-Path -LiteralPath $_ })
}

function Get-MigrationPlan {
    # Everything that would happen to move the flat repo at $Path into
    # $Path\dev + sibling worktrees, and every reason not to. Reads only.
    param(
        [Parameter(Mandatory)][string]$Path,
        [object[]]$MergedPrs = @(),   # {name, oid} from Get-MergedPrs
        [string]$ClaudeHome = (Join-Path $env:USERPROFILE '.claude'),
        [string[]]$PathFiles = $null
    )
    $ErrorActionPreference = 'Stop'
    $Path =(Resolve-Path -LiteralPath $Path).Path.TrimEnd('\')
    $blocked = New-Object System.Collections.ArrayList
    $actions = New-Object System.Collections.ArrayList
    $notes   = New-Object System.Collections.ArrayList
    $moves   = New-Object System.Collections.ArrayList   # @(old, new) path pairs
    $plan = [ordered]@{ path = $Path; dev = (Join-Path $Path 'dev'); blocked = $blocked; actions = $actions; notes = $notes; moves = $moves }

    if (Test-Path -LiteralPath (Join-Path $Path 'dev\.git') -PathType Container) {
        [void]$blocked.Add("$Path is already in the worktree layout."); return [pscustomobject]$plan
    }
    $gitDir = Join-Path $Path '.git'
    if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) {
        [void]$blocked.Add("$Path is not a repo's main checkout (.git is not a folder)."); return [pscustomobject]$plan
    }
    if (Test-Path -LiteralPath "$Path.__migrating") { [void]$blocked.Add("$Path.__migrating already exists (an earlier run stopped halfway?). Inspect it by hand.") }
    foreach ($m in 'rebase-merge', 'rebase-apply', 'MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'BISECT_LOG') {
        if (Test-Path -LiteralPath (Join-Path $gitDir $m)) { [void]$blocked.Add("a merge/rebase/cherry-pick/revert/bisect is in progress ($m); finish or abort it first.") }
    }

    $cur = (Invoke-Git $Path branch --show-current) -join ''
    if (-not $cur) { [void]$blocked.Add('the main checkout is on a detached HEAD; check out a branch first.') }
    $hasDevelop = Test-Git $Path show-ref --verify --quiet refs/heads/develop
    $trunk = if (Test-Git $Path show-ref --verify --quiet refs/heads/main) { 'main' } elseif (Test-Git $Path show-ref --verify --quiet refs/heads/master) { 'master' } else { $null }
    if (-not $hasDevelop) {
        if (-not $trunk) { [void]$blocked.Add('no develop, main or master branch to build develop from.') }
        else {
            [void]$actions.Add([pscustomobject]@{ kind = 'create-develop'; from = $trunk })
            if (Test-HasOrigin $Path) { [void]$actions.Add([pscustomobject]@{ kind = 'push-develop' }) }
        }
    }
    $base = if ($hasDevelop) { 'develop' } else { $trunk }
    # dev\ ends on develop. A checkout on some other branch moves that branch to
    # its own folder, which needs a clean tree (untracked files would stay behind
    # in dev\). Creating develop from the checked-out trunk is the same commit.
    $needsSwitch = [bool]$cur -and $cur -ne 'develop' -and -not ((-not $hasDevelop) -and $cur -eq $trunk)
    if ($needsSwitch -and @(Get-WorktreeChanges $Path).Count) {
        # Deliberately no automated WIP commit: review found too many ways a
        # generic one commits the wrong thing (2026-09-28). Commit by hand.
        [void]$blocked.Add("the main checkout is on $cur with uncommitted or untracked files; commit them first (the branch moves to its own folder).")
    }

    if (Test-HasOrigin $Path) {
        # Drop remote-tracking refs GitHub no longer has, so a stale
        # origin/feat/old can't vouch for a detached worktree's commit (Dexter F9).
        # Only moves remote-tracking refs.
        Invoke-Git $Path fetch --quiet --prune origin | Out-Null
    }

    $targets = @{ 'dev' = $true }
    [void]$moves.Add(@($Path, (Join-Path $Path 'dev')))
    foreach ($w in @(Get-Worktrees $Path | Select-Object -Skip 1)) {
        if ($w.prunable) { [void]$actions.Add([pscustomobject]@{ kind = 'prune'; branch = $w.branch; from = $w.path }); continue }
        if ($w.locked) { [void]$blocked.Add("worktree $($w.path) is locked; unlock it first."); continue }
        if ($w.branch -eq 'develop') {
            # dev\ must end on develop, and git allows a branch in one worktree only (Dexter F1).
            [void]$blocked.Add("develop is checked out in $($w.path); switch that worktree to another branch (or remove it) first."); continue
        }
        $nestedTail = Get-PathTail $w.path $Path
        if ($nestedTail) {
            # Moves with the folder (e.g. .claude\worktrees\agent-x); only needs repair.
            $new = Join-Path (Join-Path $Path 'dev') $nestedTail
            [void]$actions.Add([pscustomobject]@{ kind = 'keep-nested'; branch = $w.branch; from = $w.path; to = $new })
            [void]$moves.Add(@($w.path, $new)); continue
        }
        $dirty = @(Get-WorktreeChanges $w.path).Count -gt 0
        # Test-MergedByPr never counts develop/main/master (Dexter F1) and needs
        # the PR head to contain the whole branch, not just a matching name.
        $merged = $w.branch -and $base -and (Test-MergedByPr -Repo $Path -Branch $w.branch -MergedPrs $MergedPrs) -and
            (Test-Git $Path merge-base --is-ancestor $w.branch $base)
        # A detached worktree loses nothing when removed if some branch, local
        # or remote-tracking (pruned above), or a tag already contains its
        # commit (e.g. a gate checkout of origin/develop).
        $spentDetached = $w.detached -and [bool](@(Invoke-Git $Path for-each-ref --count=1 --contains $w.head refs/heads refs/remotes refs/tags).Count)
        if (-not $dirty -and ($merged -or $spentDetached)) {
            [void]$actions.Add([pscustomobject]@{ kind = 'remove-worktree'; branch = $w.branch; head = $w.head; from = $w.path }); continue
        }
        $leaf = if ($w.branch) { Get-WorktreeDirName $w.branch } else { Split-Path $w.path -Leaf }
        if ($targets[$leaf]) { [void]$blocked.Add("two worktrees would both land in $Path\$leaf."); continue }
        $targets[$leaf] = $true
        $new = Join-Path $Path $leaf
        [void]$actions.Add([pscustomobject]@{ kind = 'move-worktree'; branch = $w.branch; from = $w.path; to = $new; dirty = $dirty })
        [void]$moves.Add(@($w.path, $new))
    }
    if ($needsSwitch) {
        $leaf = Get-WorktreeDirName $cur
        if ($targets[$leaf]) { [void]$blocked.Add("$Path\$leaf is already a planned target.") }
        [void]$actions.Add([pscustomobject]@{ kind = 'switch-dev'; branch = $cur; to = (Join-Path $Path $leaf) })
    }

    # Claude Code history folders follow their paths (NTFS is case-insensitive, so c-- and C-- both match).
    $projRoot = Join-Path $ClaudeHome 'projects'
    foreach ($mv in $moves) {
        $old = Join-Path $projRoot (ConvertTo-ClaudeProjectDirName $mv[0])
        $new = Join-Path $projRoot (ConvertTo-ClaudeProjectDirName $mv[1])
        if (Test-Path -LiteralPath $old) {
            if (Test-Path -LiteralPath $new) { [void]$notes.Add("history folder $new already exists; leaving $old as is.") }
            else { [void]$actions.Add([pscustomobject]@{ kind = 'rename-history'; from = $old; to = $new }) }
        }
    }
    if ($null -eq $PathFiles) { $PathFiles = Get-DefaultPathFiles -ClaudeHome $ClaudeHome }
    foreach ($file in $PathFiles) {
        $n = Get-PathReferenceCount -File $file -Moves $moves.ToArray()
        if (-not $n) { continue }
        # A file inside something that moves (claude-custom's registry\projects.json
        # when claude-custom itself migrates) is rewritten where it lands (Dexter F7).
        $after = $file
        foreach ($mv in $moves) { $t = Get-PathTail $file $mv[0]; if ($t) { $after = Join-Path $mv[1] $t; break } }
        [void]$actions.Add([pscustomobject]@{ kind = 'rewrite-paths'; file = $file; after = $after; count = $n })
    }
    foreach ($v in @(Get-ChildItem -LiteralPath $Path -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq '.venv' })) {
        [void]$notes.Add("rebuild $(Join-Path $Path 'dev\.venv') after the move (Python 3.14 no-GPU / 3.12 GPU): its launchers hard-code the old path.")
    }
    return [pscustomobject]$plan
}

# --- Phase 1: path references ---------------------------------------------------------

function Get-PathVariants([string]$P) {
    # How a Windows path shows up in files: raw, JSON-escaped, forward slashes.
    return @($P, ($P -replace '\\', '\\'), ($P -replace '\\', '/'))
}

function Get-PathRewriteRules([object[]]$Moves) {
    # @(regex, replacement) per move and spelling, longest old path first. A
    # match must end at a separator, quote, space or bracket, so C:\V\proj never
    # matches C:\V\proj-other. When the new path is the old one plus a tail
    # (the repo root -> <root>\dev), an old path already followed by that tail
    # is skipped, so a second run is a no-op. Markdown wrappers (backtick, *)
    # and a sentence-ending period also end a path (Dexter F8); 'proj.git' doesn't.
    $end = '(?=$|[\\/"''\s,;\])}*`]|\.(?=$|\s))'
    $seps = @('\\', '\\\\', '/')
    $rules = New-Object System.Collections.ArrayList
    foreach ($mv in @($Moves | Sort-Object { $_[0].Length } -Descending)) {
        $olds = Get-PathVariants $mv[0]; $news = Get-PathVariants $mv[1]
        $tail = $null
        if ($mv[1].StartsWith($mv[0] + '\', [StringComparison]::OrdinalIgnoreCase)) { $tail = $mv[1].Substring($mv[0].Length + 1) }
        for ($i = 0; $i -lt 3; $i++) {
            $skip = ''
            if ($tail) { $skip = '(?!' + $seps[$i] + [regex]::Escape((Get-PathVariants $tail)[$i]) + $end + ')' }
            [void]$rules.Add(@(('(?i)' + [regex]::Escape($olds[$i]) + $skip + $end), $news[$i]))
        }
    }
    return $rules.ToArray()
}

function Get-PathRewriter([object[]]$Moves) {
    # One regex with a named group per rule, so the whole file is rewritten in
    # a single pass: a path already rewritten is never matched again by a
    # shorter rule (proj-wt -> proj\feat-b must not then become proj\dev\feat-b).
    $rules = @(Get-PathRewriteRules $Moves)
    $parts = for ($i = 0; $i -lt $rules.Count; $i++) { "(?<r$i>" + ($rules[$i][0] -replace '^\(\?i\)', '') + ')' }
    $rx = New-Object System.Text.RegularExpressions.Regex(($parts -join '|'), 'IgnoreCase')
    return [pscustomobject]@{ Regex = $rx; Rules = $rules }
}

function Get-PathReferenceCount {
    param([string]$File, [object[]]$Moves)
    if (-not (Test-Path -LiteralPath $File)) { return 0 }
    return (Get-PathRewriter $Moves).Regex.Matches([IO.File]::ReadAllText($File)).Count
}

function Update-PathReferences {
    # Rewrites every reference in one pass, keeping a one-time <file>.pre-migration
    # copy and the file's BOM (or lack of one; Miguel F6). Returns how many.
    param([string]$File, [object[]]$Moves)
    $ErrorActionPreference = 'Stop'
    $n = Get-PathReferenceCount -File $File -Moves $Moves
    if ($n -eq 0) { return 0 }
    $bytes = [IO.File]::ReadAllBytes($File)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $w = Get-PathRewriter $Moves
    $rules = $w.Rules
    $t = $w.Regex.Replace([IO.File]::ReadAllText($File), [System.Text.RegularExpressions.MatchEvaluator] {
        param($m)
        for ($i = 0; $i -lt $rules.Count; $i++) { if ($m.Groups["r$i"].Success) { return $rules[$i][1] } }
        return $m.Value
    })
    if (-not (Test-Path -LiteralPath "$File.pre-migration")) { Copy-Item -LiteralPath $File -Destination "$File.pre-migration" }
    [IO.File]::WriteAllText($File, $t, (New-Object System.Text.UTF8Encoding($hasBom)))
    return $n
}

# --- Phase 1: apply -------------------------------------------------------------------

function Get-StatusSnapshot([string]$Repo) {
    # branch (or detached:<sha>) -> sorted working-tree changes, for every worktree
    $snap = @{}
    foreach ($w in @(Get-Worktrees $Repo | Where-Object { -not $_.prunable })) {
        $key = if ($w.branch) { $w.branch } else { "detached:$($w.head)" }
        $snap[$key] = (@(Get-WorktreeChanges $w.path) | Sort-Object) -join "`n"
    }
    return $snap
}

function Invoke-MigrationPlan {
    param([Parameter(Mandatory)][object]$Plan)
    $ErrorActionPreference = 'Stop'   # stop at the first failure, whatever the caller's EAP
    if (@($Plan.blocked).Count) { throw "Plan is blocked: $(@($Plan.blocked) -join ' | ')" }
    $Path = $Plan.path; $dev = $Plan.dev; $tmp = "$Path.__migrating"
    $log = New-Object System.Collections.ArrayList

    $before = Get-StatusSnapshot $Path
    $create = $Plan.actions | Where-Object { $_.kind -eq 'create-develop' } | Select-Object -First 1
    if ($create -and $before.ContainsKey($create.from)) {
        # The checked-out trunk becomes develop in place (same commit): compare it as develop.
        $before['develop'] = $before[$create.from]; $before.Remove($create.from)
    }
    # Snapshot keys of worktrees the plan removes on purpose; a detached one is
    # keyed detached:<sha>, as in Get-StatusSnapshot (Dexter F6).
    $removed = @($Plan.actions | Where-Object { $_.kind -eq 'remove-worktree' } |
        ForEach-Object { if ($_.branch) { $_.branch } else { "detached:$($_.head)" } })

    # 1. The move. Rename first: if any process holds anything in the folder,
    #    this throws and nothing has changed yet.
    Rename-Item -LiteralPath $Path -NewName (Split-Path $tmp -Leaf)
    try {
        New-Item -ItemType Directory $Path | Out-Null
        Move-Item -LiteralPath $tmp -Destination $dev
    } catch {
        if ((Test-Path -LiteralPath $tmp) -and -not (Test-Path -LiteralPath $dev)) {
            if ((Test-Path -LiteralPath $Path) -and -not (Get-ChildItem -LiteralPath $Path -Force)) { Remove-Item -LiteralPath $Path }
            Rename-Item -LiteralPath $tmp -NewName (Split-Path $Path -Leaf)
        }
        throw
    }
    [void]$log.Add("moved $Path -> $dev")

    # Past this point the repo has moved. Any failure is reported as INCOMPLETE,
    # with what already happened, never as "blocked" (Dexter F3).
    $problems = New-Object System.Collections.ArrayList
    try {
        # 2. Reconnect every worktree: nested ones at their new path, outside ones where they still are.
        $repair = @($Plan.actions | Where-Object { $_.kind -eq 'keep-nested' } | ForEach-Object { $_.to }) +
                  @($Plan.actions | Where-Object { @('move-worktree', 'remove-worktree') -contains $_.kind } | ForEach-Object { $_.from })
        Invoke-Git $dev worktree repair @repair | Out-Null
        if ($Plan.actions | Where-Object { $_.kind -eq 'prune' }) { Invoke-Git $dev worktree prune | Out-Null }

        # 3. develop, and dev\ on it.
        foreach ($a in @($Plan.actions | Where-Object { @('create-develop', 'push-develop') -contains $_.kind })) {
            if ($a.kind -eq 'create-develop') { Invoke-Git $dev branch develop $a.from | Out-Null; [void]$log.Add("created develop from $($a.from)") }
            else { Invoke-Git $dev push --quiet -u origin develop | Out-Null; [void]$log.Add('pushed develop') }
        }
        Invoke-Git $dev switch --quiet develop | Out-Null
        $sw = $Plan.actions | Where-Object { $_.kind -eq 'switch-dev' } | Select-Object -First 1
        if ($sw) { Invoke-Git $dev worktree add --quiet $sw.to $sw.branch | Out-Null; [void]$log.Add("$($sw.branch) -> $($sw.to)") }

        # 4. Fold in the outside worktrees.
        foreach ($a in @($Plan.actions)) {
            if ($a.kind -eq 'move-worktree') { Invoke-Git $dev worktree move $a.from $a.to | Out-Null; [void]$log.Add("moved worktree $($a.from) -> $($a.to)") }
            elseif ($a.kind -eq 'remove-worktree') { Remove-WorktreeAndBranch -Dev $dev -Path $a.from -Branch $a.branch; [void]$log.Add("removed spent worktree $($a.from) ($(if ($a.branch) { $a.branch } else { 'detached' }))") }
        }

        # 5. Verify the move itself, before any path rewrite touches a tracked
        #    file (an expected edit there must not read as lost work).
        $after = Get-StatusSnapshot $dev
        $diffs = @($before.Keys | Where-Object { $removed -notcontains $_ -and $after[$_] -ne $before[$_] })

        # 6. History folders and path references follow, where they now live.
        foreach ($a in @($Plan.actions | Where-Object { $_.kind -eq 'rename-history' })) {
            Rename-Item -LiteralPath $a.from -NewName (Split-Path $a.to -Leaf); [void]$log.Add("history folder -> $($a.to)")
        }
        foreach ($a in @($Plan.actions | Where-Object { $_.kind -eq 'rewrite-paths' })) {
            $target = if ($a.after) { $a.after } else { $a.file }
            if (-not (Test-Path -LiteralPath $target)) { [void]$problems.Add("path file $target is missing; nothing rewritten"); continue }
            $n = Update-PathReferences -File $target -Moves @($Plan.moves)
            [void]$log.Add("rewrote $n path(s) in $target")
        }
    } catch {
        throw "MIGRATION INCOMPLETE after the move: $($_.Exception.Message) | done so far: $($log -join '; ') | undo: see designs/worktree-layout-plan.md Task 18 (rollback)."
    }
    $fsck = Test-Git $dev fsck --no-dangling
    return [pscustomobject]@{
        ok = ((-not $diffs.Count) -and $fsck -and -not $problems.Count); log = $log.ToArray()
        changedBranches = $diffs; fsck = $fsck; problems = $problems.ToArray(); notes = @($Plan.notes)
    }
}
