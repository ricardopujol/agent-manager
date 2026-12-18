# /pause and /unpause helpers: what every worktree of a repo looks like right
# now, and the wip commit that parks a lane's uncommitted work before a shutdown.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.

. (Join-Path $PSScriptRoot '..\..\worktree\scripts\Worktree.ps1')
. (Join-Path $PSScriptRoot '..\..\sync-docs\scripts\SyncDocs.ps1')

# Never get a wip commit: PRs are the only way in.
$script:PauseProtectedBranches = @('develop', 'main', 'master')
# An untracked file with one of these names never goes into a wip commit: the
# commit is pushed, and nothing rewrites it afterwards (Miguel 1). Matched on
# the file name alone, any case. Tracked files are in history already.
$script:PauseSecretPatterns = @('.env', '.env.*', '*.env', '*.pem', '*.key', '*.pfx', '*.p12', '*.p8', '*.ppk', '*.gpg',
    '*.jks', '*.keystore', '*.kdbx', 'id_rsa*', 'id_dsa*', 'id_ecdsa*', 'id_ed25519*', '*_rsa',
    'credentials', 'credentials.*', 'client_secret*', 'secret.*', 'secrets.*', '*.secret', 'service-account*.json',
    '.npmrc', '.pypirc', '.netrc', '.git-credentials', '.htpasswd', '*.tfstate', '*.tfstate.*', '*.tfvars')
$script:PauseSecretAllowed = @('.env.example', '.env.sample', '.env.template', '.env.dist')

function Test-LooksLikeSecret([string]$Leaf) {
    if ($script:PauseSecretAllowed -contains $Leaf) { return $false }
    foreach ($p in $script:PauseSecretPatterns) { if ($Leaf -like $p) { return $true } }
    return $false
}

function Get-GitInProgress([string]$Worktree) {
    # What is half-done in this worktree. A commit made now would conclude a
    # merge, land in the middle of a rebase, or commit conflict markers, and an
    # index.lock means git is running (or died) there. 'conflict' is unmerged
    # paths in the index: `merge --squash`, `stash apply` and `cherry-pick -n`
    # leave those with no MERGE_HEAD to announce them (Dexter 2).
    $gitDir = Get-WorktreeGitDir $Worktree
    $has = { param($name) Test-Path -LiteralPath (Join-Path $gitDir $name) }
    $found = New-Object System.Collections.ArrayList
    if (& $has 'MERGE_HEAD') { [void]$found.Add('merge') }
    if (& $has 'rebase-merge') { [void]$found.Add('rebase') }
    elseif (& $has 'rebase-apply') { [void]$found.Add($(if (& $has 'rebase-apply\applying') { 'am' } else { 'rebase' })) }
    if (& $has 'CHERRY_PICK_HEAD') { [void]$found.Add('cherry-pick') }
    if (& $has 'REVERT_HEAD') { [void]$found.Add('revert') }
    if (& $has 'sequencer') { [void]$found.Add('sequencer') }    # more picks or reverts queued (Dexter 9)
    if (& $has 'BISECT_LOG') { [void]$found.Add('bisect') }
    if (@(Invoke-Git $Worktree ls-files --unmerged).Count) { [void]$found.Add('conflict') }
    if (& $has 'index.lock') { [void]$found.Add('index.lock') }
    return $found.ToArray()
}

function Get-PauseManifestPath([string]$Main, [string]$TempDir = $env:TEMP) {
    # With the briefs, or %TEMP%\PAUSED-<project>.md for a project without docs.
    $docs = Get-DocsDir -ProjectRoot $Main
    if ($docs) { return (Join-Path $docs 'handoffs\PAUSED.md') }
    return (Join-Path $TempDir "PAUSED-$(Get-ProjectLeaf $Main).md")
}

function Get-UntrackedFiles([string]$Worktree) {
    # Untracked, non-ignored paths relative to the worktree, '/'-separated and
    # exact (-z: no quoting). A repository inside the worktree (a nested
    # worktree, a clone) comes back as one entry ending in '/'.
    $r = Invoke-GitRaw $Worktree @('ls-files', '--others', '--exclude-standard', '-z')
    if ($r.exit -ne 0) { throw "git ls-files failed in ${Worktree}: $($r.err.Trim())" }
    return @($r.out -split "`0" | Where-Object { $_ })
}

function Get-LaneFingerprint([string]$Worktree, [string]$Head, [string[]]$Changes) {
    # Changes whenever the lane does: HEAD, a change line, or the write time or
    # size of any changed or untracked file. The change lines alone say which
    # files are dirty, not what's in them, so two inventories couldn't tell a
    # quiet lane from one whose dirty files are still being rewritten (Dexter R2-1).
    $full = [IO.Path]::GetFullPath($Worktree)
    $r = Invoke-GitRaw $full @('diff', '--name-only', '-z', 'HEAD')
    if ($r.exit -ne 0) { throw "git diff failed in ${full}: $($r.err.Trim())" }
    $paths = @($r.out -split "`0" | Where-Object { $_ }) + @(Get-UntrackedFiles $full | ForEach-Object { $_.TrimEnd('/') })
    $stats = @($paths | Sort-Object -Unique | ForEach-Object {
        $item = Get-Item -LiteralPath (Join-Path $full $_) -Force -ErrorAction SilentlyContinue
        if (-not $item) { "$_|gone" }
        elseif ($item.PSIsContainer) { "$_|$($item.LastWriteTimeUtc.Ticks)" }
        else { "$_|$($item.LastWriteTimeUtc.Ticks)|$($item.Length)" }
    })
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($script:WtUtf8NoBom.GetBytes(((@($Head) + @($Changes) + $stats) -join "`n")))
        return (-join ($hash[0..7] | ForEach-Object { $_.ToString('x2') }))
    } finally { $sha.Dispose() }
}

function Get-PauseStatus {
    # One row per worktree of the repo at -Path (main checkout first), plus
    # where the pause manifest goes. Reads only; changes nothing. A worktree
    # git can't read gets its message in `error` and the rest still list.
    # -> @{ project; main; manifest; lanes = @(@{ path; branch; head; missing; protected;
    #       changes; fingerprint; unpushed; inProgress; brief; briefStale; merged; error }) }
    param([string]$Path = '.', [string]$TempDir = $env:TEMP)
    $worktrees = @(Get-Worktrees (Resolve-Path -LiteralPath $Path).Path)
    $main = $worktrees[0].path
    $hasOrigin = Test-HasOrigin $main

    $lanes = foreach ($wt in $worktrees) {
        $row = [ordered]@{
            path = $wt.path; branch = $wt.branch; head = $wt.head; missing = $false
            protected = (-not $wt.branch -or $script:PauseProtectedBranches -contains $wt.branch)
            changes = @(); fingerprint = $null; unpushed = $null; inProgress = @()
            brief = $null; briefStale = $false; merged = $false; error = $null
        }
        if ($wt.prunable -or -not (Test-Path -LiteralPath $wt.path -PathType Container)) {
            $row.missing = $true
            [pscustomobject]$row
            continue
        }
        try {
            $row.changes = @(Get-WorktreeChanges $wt.path)
            $row.fingerprint = Get-LaneFingerprint $wt.path $wt.head $row.changes
            # Commits on no origin branch at all, so it needs no upstream (lanes are created with --no-track).
            if ($hasOrigin) { $row.unpushed = [int]((Invoke-Git $wt.path rev-list --count HEAD --not --remotes=origin) -join '') }
            $row.inProgress = @(Get-GitInProgress $wt.path)
            if ($wt.branch) {
                $brief = Get-BriefPath -Cwd $wt.path -TempDir $TempDir
                if (Test-Path -LiteralPath $brief -PathType Leaf) {
                    $row.brief = $brief
                    $row.briefStale = [bool](Get-StaleBrief -Cwd $wt.path -TempDir $TempDir)
                }
            }
            $row.merged = Test-Path -LiteralPath (Join-Path (Get-WorktreeGitDir $wt.path) 'claude-merged.json')
        } catch { $row.error = $_.Exception.Message }
        [pscustomobject]$row
    }
    return [pscustomobject]@{
        project = (Get-ProjectLeaf $main); main = $main
        manifest = (Get-PauseManifestPath -Main $main -TempDir $TempDir); lanes = @($lanes)
    }
}

function Save-PauseLane {
    # Parks one lane for a shutdown: commits its uncommitted work on its own
    # branch as "wip: pause <time>" (never a stash: the stash stack is shared by
    # every worktree) and pushes the branch, so a copy exists off this machine.
    # The files on disk don't change. A clean lane gets no commit, only the push.
    #
    # Refuses, before touching anything: a git operation half-done or a
    # conflict in the index, a detached HEAD, develop/main/master, and a lane
    # /merged has finished (its remote branch may be gone; a push would bring
    # it back). If git refuses the commit (a hook), the index goes back exactly
    # as it was.
    #
    # Untracked files left out of the commit, on disk, and returned in `skipped`
    # with a reason: 'nested-repo' (a worktree or clone inside the lane, which
    # would be staged as a bare gitlink), 'excluded' (-Exclude: a file, or a
    # folder and all in it), 'looks-like-secret', 'too-large' (-MaxFileBytes;
    # GitHub rejects a push with a 100 MB file, and nothing rewrites the commit).
    #
    # The push is never forced and never waits on a prompt; a failed or hung
    # push is reported, not thrown: the commit is what matters.
    # -> @{ path; branch; committed; head; pushed; pushError; skipped }   (pushed: $null = not tried)
    param([Parameter(Mandatory)][string]$Path, [string[]]$Exclude = @(), [switch]$NoPush,
          [long]$MaxFileBytes = 50MB, [int]$PushTimeoutSeconds = 120, [datetime]$Now = (Get-Date))
    $full = [IO.Path]::GetFullPath(((Invoke-Git (Resolve-Path -LiteralPath $Path).Path rev-parse --show-toplevel) -join '')).TrimEnd('\')
    # First, since a rebase or bisect also detaches HEAD and this is the reason that says why.
    $busy = @(Get-GitInProgress $full)
    if ($busy.Count) { throw "$full has a $($busy -join ', ') in progress. Nothing was committed: finish or abort it first." }
    $branch = Get-GitBranch -Path $full
    if (-not $branch) { throw "$full is on a detached HEAD: there is no branch to park its work on. Nothing was committed." }
    if ($script:PauseProtectedBranches -contains $branch) { throw "$full is on ${branch}: a wip commit never goes on $branch. Nothing was committed; its changes stay on disk." }
    if (Test-Path -LiteralPath (Join-Path (Get-WorktreeGitDir $full) 'claude-merged.json')) {
        throw "$full ($branch) was finished by /merged. Nothing was committed; anything changed there since stays on disk."
    }
    $hasOrigin = Test-HasOrigin $full    # asked now: nothing after the commit may throw (Miguel 4)

    $excluded = @($Exclude | Where-Object { $_ } | ForEach-Object { ($_ -replace '\\', '/').Trim('/') })
    $skipped = New-Object System.Collections.ArrayList
    foreach ($entry in (Get-UntrackedFiles $full)) {
        $rel = $entry.TrimEnd('/')
        $reason = $null
        if ($entry.EndsWith('/')) { $reason = 'nested-repo' }
        elseif ($excluded | Where-Object { $rel -eq $_ -or $rel.StartsWith("$_/", [StringComparison]::OrdinalIgnoreCase) }) { $reason = 'excluded' }
        elseif (Test-LooksLikeSecret (($rel -split '/')[-1])) { $reason = 'looks-like-secret' }
        elseif ((Get-Item -LiteralPath (Join-Path $full $rel) -Force).Length -gt $MaxFileBytes) { $reason = 'too-large' }
        if ($reason) { [void]$skipped.Add([pscustomobject]@{ path = $rel; reason = $reason }) }
    }

    $index = (Invoke-Git $full write-tree) -join ''    # the index as it is now, to put back if the commit is refused
    $committed = $false
    try {
        $add = @('add', '-A', '--', '.') + @($skipped | ForEach-Object { ':(exclude,literal)' + $_.path })
        $r = Invoke-GitRaw $full $add
        if ($r.exit -ne 0) { throw "git add failed in ${full}: $((($r.err + ' ' + $r.out) -replace '\s+', ' ').Trim())" }
        if (-not (Test-Git $full diff --cached --quiet)) {
            $stamp = $Now.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
            Invoke-Git $full commit --quiet -m "wip: pause $stamp" | Out-Null
            $committed = $true
        }
    } catch {
        [void](Invoke-GitRaw $full @('read-tree', $index))    # Dexter 4: a refusal changes nothing
        throw
    }
    $head = (Invoke-GitRaw $full @('rev-parse', 'HEAD')).out.Trim()

    $pushed = $null; $pushError = $null
    if (-not $NoPush -and $hasOrigin) {
        $pushed = $false
        $saved = @{ GIT_TERMINAL_PROMPT = $env:GIT_TERMINAL_PROMPT; GCM_INTERACTIVE = $env:GCM_INTERACTIVE }
        try {
            $env:GIT_TERMINAL_PROMPT = '0'; $env:GCM_INTERACTIVE = 'never'    # a prompt nobody sees must not hold a shutdown (Miguel 2)
            $p = Invoke-Captured -Command (Get-GitExe) -Arguments @('-C', $full, 'push', '--quiet', 'origin', $branch) -TimeoutSeconds $PushTimeoutSeconds    # never forced
            if ($p.timedOut) { $pushError = "git push did not finish in $PushTimeoutSeconds s and was stopped." }
            elseif ($p.exit -eq 0) { $pushed = $true }
            else {
                $pushError = (($p.output -join ' ') -replace '\s+', ' ').Trim()
                if (-not $pushError) { $pushError = "git push exited $($p.exit)." }
            }
        } catch { $pushError = $_.Exception.Message }
        finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') } }
    }
    return [pscustomobject]@{
        path = $full; branch = $branch; committed = $committed; head = $head
        pushed = $pushed; pushError = $pushError; skipped = $skipped.ToArray()
    }
}
