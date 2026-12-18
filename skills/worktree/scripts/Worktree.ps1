# Worktree layout helpers. The layout: <project>\dev\ is the real repo (always
# on develop, never removed); every other branch is a sibling worktree
# <project>\<branch with / -> ->\. See agent-creator designs/worktree-layout.md.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.

$script:BranchPrefixes = @('feat', 'fix', 'spike', 'chore', 'docs', 'refactor', 'test')
$script:WtUtf8NoBom = New-Object System.Text.UTF8Encoding($false)
# How long a removal keeps trying a folder that looks busy before giving up:
# rides out a passing handle (a virus scan, an editor's git status).
$script:BusyGraceSeconds = 5

# Git runs as a process started directly, not through PowerShell's native
# call: PS 5.1 strips embedded quotes and mangles a trailing backslash in
# arguments, and decodes output with the console code page (so non-ASCII
# paths came back garbled). Here arguments are quoted with the Windows rules
# git parses, and stdout/stderr are decoded as UTF-8 in any host, console or
# not (Miguel I4/I5, 2026-09-28).
$script:GitExe = $null

function Get-GitExe {
    if (-not $script:GitExe) {
        $c = @(Get-Command git -CommandType Application -ErrorAction Stop | Where-Object { $_.Source -match '\.exe$' })
        if (-not $c.Count) { throw 'git.exe not found on PATH.' }
        $script:GitExe = $c[0].Source
    }
    return $script:GitExe
}

function ConvertTo-CommandLineArg([string]$Arg) {
    # One argument, quoted the way the Windows C runtime (and git) splits a command line.
    if ($Arg.Length -gt 0 -and $Arg -notmatch '[\s"]') { return $Arg }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $Arg.ToCharArray()) {
        if ($ch -eq [char]92) { $bs++; continue }                       # backslash: count, decide later
        if ($ch -eq [char]34) { [void]$sb.Append([char]92, 2 * $bs + 1); [void]$sb.Append([char]34) }
        else { if ($bs) { [void]$sb.Append([char]92, $bs) }; [void]$sb.Append($ch) }
        $bs = 0
    }
    if ($bs) { [void]$sb.Append([char]92, 2 * $bs) }                    # before the closing quote: doubled
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-GitRaw([string]$Repo, [string[]]$GitArgs) {
    # Runs git; returns exit code and the full stdout/stderr text, unsplit.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Get-GitExe
    $psi.Arguments = (@('-C', $Repo) + @($GitArgs) | ForEach-Object { ConvertTo-CommandLineArg ([string]$_) }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $script:WtUtf8NoBom
    $psi.StandardErrorEncoding = $script:WtUtf8NoBom
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $err = $p.StandardError.ReadToEndAsync()      # drain both pipes, or a chatty git can deadlock
        $out = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        return [pscustomobject]@{ exit = $p.ExitCode; out = $out; err = $err.Result }
    } finally { $p.Dispose() }
}

function Invoke-Git {
    # Usage: Invoke-Git <repo> <git args...>. A simple function on purpose, so
    # dash arguments (--quiet, -b) reach git untouched. Returns stdout lines as
    # strings; throws with git's own message on a non-zero exit.
    $repo = $args[0]; $rest = @($args | Select-Object -Skip 1 | ForEach-Object { [string]$_ })
    $r = Invoke-GitRaw $repo $rest
    if ($r.exit -ne 0) {
        throw "git $($rest -join ' ') failed in ${repo}: $((($r.err + ' ' + $r.out) -replace '\s+', ' ').Trim())"
    }
    if (-not $r.out) { return @() }
    $lines = @($r.out -split "`n" | ForEach-Object { $_.TrimEnd("`r") })
    if ($lines.Count -and $lines[$lines.Count - 1] -eq '') { $lines = @($lines | Select-Object -First ($lines.Count - 1)) }
    return $lines
}

function Test-Git {
    # Usage: Test-Git <repo> <git args...>. True when git exits 0 (for
    # merge-base --is-ancestor, show-ref --verify and friends).
    $repo = $args[0]; $rest = @($args | Select-Object -Skip 1 | ForEach-Object { [string]$_ })
    return ((Invoke-GitRaw $repo $rest).exit -eq 0)
}

# Path identity (lane fix/worktree-junction-paths, 2026-11-25). On the main laptop
# C:\Users\you is a directory junction to C:\Users\Your Name. git prints
# the REAL path of a folder (links followed, 8.3 short names made long); a
# caller passes the spelling it started from. As strings the two never
# matched: setup said "isn't the top folder of a worktree", and the removal
# checks missed a nested worktree, a lock and the current session's folder.
# Get-PathKey is the folder a path really names, for COMPARING paths only.
# Never show it, return it, run git in it, or name a Claude transcript folder
# after it: callers keep the spelling they were given. The rules of
# claude-custom's host/real-path.js (PR #257): a path not made yet resolves
# its deepest existing parent and keeps the rest as given; a path whose drive
# letter is not a local disk (UNC, \\?\, a mapped or missing drive) is returned
# as given without a disk call. A local path that goes through a link onto a
# share DOES reach the share (the disk calls follow the link) and can wait for
# its timeout; its key is then the path as given (Dexter 5, PR #54). Anything
# the disk won't answer leaves the path as given, which is the behaviour
# before this. On a machine with no links and no short names (Laptop-B) every key
# is the path itself.
# Not used on purpose in Resolve-SetupCopyPath and Assert-NoLinkOnPath: they
# must see the links as spelled, so they stay string-based (Miguel S7).
$script:WtLocalDrives = @{}
$script:WtFinalPathBroken = $false    # Add-Type failed once in this process: never try again (Dexter 3, Miguel Y1)

function Test-WtFinalPathType { return [bool]('WtFinalPath1' -as [type]) }

function Get-FinalPathName([string]$Path) {
    # The path Windows itself resolves for an existing file or folder
    # (GetFinalPathNameByHandle: junctions, symlinks, short names), as
    # \\?\C:\... or \\?\UNC\..., or $null. The handle asks for no access and
    # shares everything, so it never blocks or busies the folder. Compiled once
    # per process, on first use. A failed compile (no writable %TEMP%, csc
    # blocked, Constrained Language) is remembered, so later calls return $null
    # at once instead of paying another compile each.
    if ($script:WtFinalPathBroken) { return $null }
    if (-not (Test-WtFinalPathType)) {
        try { Add-WtFinalPathType } catch { $script:WtFinalPathBroken = $true; return $null }
    }
    return [WtFinalPath1]::Get($Path)
}

function Add-WtFinalPathType {
    # The P/Invoke behind Get-FinalPathName. Its own function so a test can make it fail.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
public static class WtFinalPath1 {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle handle, StringBuilder path, uint size, uint flags);
    public static string Get(string path) {
        // access 0, share read|write|delete, OPEN_EXISTING, BACKUP_SEMANTICS (folders too).
        using (SafeFileHandle h = CreateFileW(path, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero)) {
            if (h.IsInvalid) return null;
            StringBuilder sb = new StringBuilder(1024);
            uint n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
            if (n >= sb.Capacity) { sb = new StringBuilder((int)n + 1); n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0); }
            if (n == 0 || n >= sb.Capacity) return null;
            return sb.ToString();
        }
    }
}
'@
}

function Test-LocalDrive([string]$Full) {
    # True for a path on a fixed, removable or RAM drive letter. The drive type
    # comes from Windows without touching the drive (a mapped one answers
    # Network), and is kept per process.
    if ($Full -notmatch '^([A-Za-z]):\\') { return $false }
    $letter = $Matches[1].ToUpperInvariant()
    if (-not $script:WtLocalDrives.ContainsKey($letter)) {
        $type = 'Unknown'
        try { $type = [string](New-Object IO.DriveInfo $letter).DriveType } catch { }
        $script:WtLocalDrives[$letter] = @('Fixed', 'Removable', 'Ram') -contains $type
    }
    return $script:WtLocalDrives[$letter]
}

function Get-PathKey([string]$Path) {
    # The full path with every link and short name on it resolved, no trailing
    # backslash (a drive root keeps its own). For comparing only: see above.
    if (-not $Path) { return $Path }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $Path }
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    if (-not (Test-LocalDrive $full)) { return $full }
    $head = $full
    $tail = New-Object System.Collections.Generic.List[string]
    while (-not ([IO.Directory]::Exists($head) -or [IO.File]::Exists($head))) {
        $up = [IO.Path]::GetDirectoryName($head)
        if (-not $up) { return $full }                     # not even the root is there
        $tail.Insert(0, [IO.Path]::GetFileName($head))
        $head = $up
    }
    $real = $null
    try { $real = Get-FinalPathName $head } catch { $real = $null }
    # Only a drive-letter answer is a key: \\?\UNC\ (a link onto a share) and
    # \\?\Volume{...}\ (a volume with no letter) keep the path as given (Miguel S4).
    if (-not $real -or $real -notmatch '^\\\\\?\\[A-Za-z]:\\') { return $full }
    $real = $real.Substring(4)
    foreach ($t in $tail) { $real = [IO.Path]::Combine($real, $t) }
    if ($real.Length -gt 3) { $real = $real.TrimEnd('\') }
    return $real
}

function Test-SamePath([string]$A, [string]$B) {
    # Do $A and $B name the same file or folder, whatever their spelling?
    if (-not $A -or -not $B) { return $false }
    return [string]::Equals((Get-PathKey $A), (Get-PathKey $B), [StringComparison]::OrdinalIgnoreCase)
}

function Get-WorktreeDirName([string]$Branch) { return ($Branch -replace '[\\/:*?"<>|\s]+', '-') }

function Test-BranchName([string]$Branch) {
    $seg = '[A-Za-z0-9][A-Za-z0-9._-]*'
    if ($Branch -cnotmatch "^([a-z]+)/$seg(/$seg)*$") { return $false }
    if ($script:BranchPrefixes -cnotcontains $Matches[1]) { return $false }
    if ($Branch -match '\.\.|\.lock$|\.$') { return $false }
    return $true
}

function Get-ProjectContainer([string]$Path) {
    # Walks up from $Path to the folder holding dev\.git\ (a directory, so the
    # real repo, not a worktree's .git file). $null for flat repos.
    $ErrorActionPreference = 'Stop'
    $dir =(Resolve-Path -LiteralPath $Path).Path.TrimEnd('\')
    while ($dir) {
        if (Test-Path -LiteralPath (Join-Path $dir 'dev\.git') -PathType Container) { return $dir }
        $parent = Split-Path $dir -Parent
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $null
}

function Get-Worktrees([string]$Repo) {
    # Parses `git worktree list --porcelain`. Main checkout first.
    $items = New-Object System.Collections.ArrayList
    $cur = $null
    foreach ($line in (Invoke-Git $Repo worktree list --porcelain)) {
        if ($line -like 'worktree *') {
            if ($cur) { [void]$items.Add([pscustomobject]$cur) }
            $cur = [ordered]@{ path = [IO.Path]::GetFullPath($line.Substring(9)); head = $null; branch = $null; detached = $false; locked = $false; prunable = $false }
        }
        elseif ($line -like 'HEAD *') { $cur.head = $line.Substring(5) }
        elseif ($line -like 'branch refs/heads/*') { $cur.branch = $line.Substring(18) }
        elseif ($line -eq 'detached') { $cur.detached = $true }
        elseif ($line -like 'locked*') { $cur.locked = $true }
        elseif ($line -like 'prunable*') { $cur.prunable = $true }
    }
    if ($cur) { [void]$items.Add([pscustomobject]$cur) }
    return $items.ToArray()
}

function Get-WorktreeChanges([string]$Path) {
    # `git status --porcelain` for one worktree, minus the untracked entries
    # that are just another worktree nested inside it (e.g. .claude\worktrees\x
    # in a repo that doesn't ignore that folder). Those aren't anyone's work.
    # --untracked-files=all lists files one by one, so a real file never hides
    # behind a collapsed '?? .claude/' that also holds a worktree (Dexter F2);
    # git still reports a nested worktree as one entry, which is dropped only
    # when it IS (or is inside) another worktree.
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $key = Get-PathKey $full
    # Only worktrees INSIDE this one can show up in its status; a parent (e.g.
    # the main checkout around .claude\worktrees\x) must not hide this
    # worktree's own files (Dexter r2 note A). Compared as keys: git spells
    # them its way, the caller its own.
    $others = @(Get-Worktrees $full | Where-Object { -not $_.prunable } | ForEach-Object { Get-PathKey $_.path } |
        Where-Object { $_.StartsWith($key.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) })
    return @(Invoke-Git $full status --porcelain --untracked-files=all | Where-Object {
        if ($_ -notlike '?? *') { return $true }
        # The key can be longer than the caller's path (C:\Users\Your Name vs
        # C:\Users\you). Near 260 characters GetFullPath throws under PS 5.1:
        # that fails closed, the caller reports 'failed' and removes nothing (Dexter 4, PR #54).
        $entry = [IO.Path]::GetFullPath((Join-Path $key ($_.Substring(3).Trim('"')))).TrimEnd('\')
        -not ($others | Where-Object { $_ -eq $entry -or $entry.StartsWith($_ + '\', [StringComparison]::OrdinalIgnoreCase) })
    })
}

function Get-DevPath([string]$Project) {
    $container = Get-ProjectContainer $Project
    if (-not $container) { throw "$Project is not a worktree-layout project (no dev\.git). Migrate it first: migrate-project.ps1 -Path <repo>." }
    return (Join-Path $container 'dev')
}

function Test-HasOrigin([string]$Repo) { return (@(Invoke-Git $Repo remote) -contains 'origin') }

function Sync-DevBranch([string]$Dev) {
    # dev\ must be on develop. Fetches and fast-forwards develop to
    # origin/develop. Never merges, rebases or resets: a diverged develop throws.
    $cur = (Invoke-Git $Dev branch --show-current) -join ''
    if ($cur -ne 'develop') { throw "dev\ is on '$cur', not develop. Switch it back (git -C `"$Dev`" switch develop) first." }
    if (-not (Test-HasOrigin $Dev)) { return }
    Invoke-Git $Dev fetch --quiet --prune origin | Out-Null
    if (Test-Git $Dev show-ref --verify --quiet refs/remotes/origin/develop) {
        Invoke-Git $Dev merge --ff-only --quiet origin/develop | Out-Null
    }
}

function New-ProjectWorktree {
    # -Base main is for hotfixes: the branch starts from the latest origin/main
    # (local main without a remote), doesn't track it, and isn't held up by
    # develop's state, which a hotfix doesn't touch.
    param([Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][string]$Branch,
          [ValidateSet('develop', 'main')][string]$Base = 'develop')
    $ErrorActionPreference = 'Stop'
    if (-not (Test-BranchName $Branch)) {
        throw "Branch '$Branch' must start with one of: $(($script:BranchPrefixes | ForEach-Object { "$_/" }) -join ' ') (e.g. feat/music)."
    }
    $dev = Get-DevPath $Project
    $dir = Join-Path (Split-Path $dev -Parent) (Get-WorktreeDirName $Branch)
    if (Test-Path -LiteralPath $dir) { throw "$dir already exists." }
    if (Test-Git $dev show-ref --verify --quiet "refs/heads/$Branch") { throw "Branch $Branch already exists." }
    if ($Base -eq 'develop') {
        Sync-DevBranch $dev
        Invoke-Git $dev worktree add --quiet $dir -b $Branch develop | Out-Null
    } else {
        # Full ref names: a stray local branch called origin/main, or a tag
        # main, must not win (Dexter F7). With a remote, only its main counts:
        # a local main may be stale.
        if (Test-HasOrigin $dev) {
            Invoke-Git $dev fetch --quiet --prune origin | Out-Null
            if (-not (Test-Git $dev show-ref --verify --quiet refs/remotes/origin/main)) {
                throw "origin has no main branch to base a hotfix on (a local main may be stale, so it isn't used)."
            }
            $from = 'refs/remotes/origin/main'
        } elseif (Test-Git $dev show-ref --verify --quiet refs/heads/main) { $from = 'refs/heads/main' }
        else { throw "There's no main branch to base a hotfix on." }
        Invoke-Git $dev worktree add --quiet --no-track $dir -b $Branch $from | Out-Null
    }
    return [pscustomobject]@{ path = $dir; branch = $Branch }
}

function Get-WorktreeGitDir([string]$Worktree) {
    $d = (Invoke-Git $Worktree rev-parse --git-dir) -join ''
    if (-not [IO.Path]::IsPathRooted($d)) { $d = Join-Path $Worktree $d }
    return [IO.Path]::GetFullPath($d)
}

function Assert-LinkedWorktree([string]$Worktree) {
    # Throws for the main checkout (dev\): only a linked worktree can be marked or kept.
    if ((Get-WorktreeGitDir $Worktree) -notmatch '\\worktrees\\[^\\]+$') { throw "$Worktree is the main checkout, not a linked worktree; there is nothing to mark." }
}

function Write-MergedMarker {
    # Contract B: <worktree git-dir>\claude-merged.json, outside the working tree.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Branch, [Parameter(Mandatory)][int]$Pr,
          [string]$MergedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))
    Assert-LinkedWorktree $Worktree
    $gitDir = Get-WorktreeGitDir $Worktree
    $json = [pscustomobject]@{ branch = $Branch; pr = $Pr; mergedAt = $MergedAt } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $gitDir 'claude-merged.json'), $json, $script:WtUtf8NoBom)
}

function New-WorktreeError([string]$Message, [string]$Reason) {
    # An exception that says why, for callers that expect some refusals:
    # 'has-brief' (remove-worktree.ps1 exits 2), 'busy', 'probe-stuck'.
    $e = New-Object System.InvalidOperationException($Message)
    $e.Data['reason'] = $Reason
    return $e
}

function Remove-DirectoryLinks([string]$Root) {
    # `git worktree remove` follows directory junctions and symlinks and
    # deletes what they point at (Dexter F3: a .venv or node_modules junction
    # into dev\ would empty dev's copy). Deleting the link itself leaves the
    # target alone, so every directory link in the worktree goes first.
    $stack = New-Object System.Collections.Stack
    $stack.Push((New-Object IO.DirectoryInfo $Root))
    while ($stack.Count) {
        foreach ($sub in $stack.Pop().GetDirectories()) {
            if ($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($sub.FullName, $false) }
            else { $stack.Push($sub) }
        }
    }
}

function Remove-WorktreeAndBranch([string]$Dev, [string]$Path, [string]$Branch) {
    # Order matters: git refuses to delete a branch still checked out in a
    # worktree. No `git worktree prune` afterwards: `worktree remove` already
    # drops this worktree's registration, and a prune would also drop any other
    # worktree a busy probe has renamed for that instant (Dexter F4).
    if ($Path) {
        Remove-DirectoryLinks $Path
        Invoke-Git $Dev worktree remove $Path | Out-Null    # never --force
    }
    if ($Branch) { Invoke-Git $Dev branch -d $Branch | Out-Null }       # -d: refuses unmerged
}

function Get-LiveBrief {
    # The branch's handoff brief if it has one, else $null. It looks
    # everywhere Get-BriefPath (SyncDocs.ps1) writes one for a session in this
    # worktree, from its top or any subfolder (Dexter F2): the worktree's own
    # documentation\handoffs when it keeps living docs, dev\documentation\handoffs,
    # or %TEMP%\CURRENT-<project>-<branch>.md for a project without docs.
    # A brief means there's more work on the branch, so its worktree stays.
    param([Parameter(Mandatory)][string]$Dev, [Parameter(Mandatory)][string]$Branch, [string]$Worktree, [string]$TempDir = $env:TEMP)
    $slug = Get-WorktreeDirName $Branch
    $candidates = New-Object System.Collections.ArrayList
    if ($Worktree) { [void]$candidates.Add((Join-Path $Worktree "documentation\handoffs\CURRENT-$slug.md")) }
    $docs = Get-ChildItem -LiteralPath $Dev -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq 'documentation' } | Select-Object -First 1
    if ($docs) { [void]$candidates.Add((Join-Path $docs.FullName "handoffs\CURRENT-$slug.md")) }
    elseif ($TempDir) { [void]$candidates.Add((Join-Path $TempDir ('CURRENT-' + (Split-Path (Split-Path $Dev -Parent) -Leaf) + "-$slug.md"))) }
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c -PathType Leaf) { return $c } }
    return $null
}

function Assert-NoLiveBrief([string]$Dev, [string]$Branch, [string]$Worktree, [string]$TempDir = $env:TEMP) {
    $brief = Get-LiveBrief -Dev $Dev -Branch $Branch -Worktree $Worktree -TempDir $TempDir
    if ($brief) {
        throw (New-WorktreeError "$Branch still has a handoff brief ($brief), so there's more work on it. Nothing was removed. Archive the brief once that work is merged." 'has-brief')
    }
}

function Get-IgnoredDocs([string]$Worktree) {
    # Gitignored files under any documentation\ folder in the worktree: living
    # docs or briefs that `git worktree remove` would delete without a word
    # (it only refuses tracked changes and untracked files) (Dexter F2).
    $r = Invoke-GitRaw $Worktree @('ls-files', '--others', '--ignored', '--exclude-standard', '--directory')
    if ($r.exit -ne 0) { throw "git ls-files failed in ${Worktree}: $($r.err.Trim())" }
    return @($r.out -split "`n" | ForEach-Object { $_.TrimEnd("`r") } |
        Where-Object { $_ -and (@($_.Trim('"') -split '/') -contains 'documentation') })
}

function Get-NestedWorktrees([string]$Dev, [string]$Worktree) {
    # Other worktrees living inside this one (e.g. <lane>\.claude\worktrees\agent-x).
    # `git worktree remove` deletes their files with it, uncommitted work
    # included, when their folder is gitignored (Dexter r2 note, reproduced).
    # Strictly inside, compared as keys (one per worktree): git spells them its way.
    $inside = (Get-PathKey $Worktree).TrimEnd('\') + '\'
    return @(Get-Worktrees $Dev | Where-Object { (Get-PathKey $_.path).StartsWith($inside, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { $_.path })
}

function Use-RemoveLock {
    # Runs -Body holding the folder's removal lock (Get-RemoveLockName), so
    # removals, busy probes and marker changes on one folder never interleave
    # across processes (Dexter F7, Miguel 1). Re-entrant within one thread.
    # Throws a 'busy' error when the lock isn't free within -TimeoutSeconds.
    param([Parameter(Mandatory)][string]$LockPath, [Parameter(Mandatory)][scriptblock]$Body, [int]$TimeoutSeconds = 120)
    $wtLock = New-Object System.Threading.Mutex($false, (Get-RemoveLockName $LockPath))
    $wtHeld = $false
    try {
        try { $wtHeld = $wtLock.WaitOne([TimeSpan]::FromSeconds($TimeoutSeconds)) }
        catch [System.Threading.AbandonedMutexException] { $wtHeld = $true }    # its holder died; the lock is ours
        if (-not $wtHeld) { throw (New-WorktreeError "another removal of $LockPath is still running. Nothing was removed." 'busy') }
        & $Body
    } finally {
        if ($wtHeld) { $wtLock.ReleaseMutex() }
        $wtLock.Dispose()
    }
}

function Test-FolderFree([string]$Path, [int]$GraceSeconds = 0) {
    # True when nothing is using the folder. Windows won't rename a folder that
    # is a process's working folder or holds an open file, so a rename (undone
    # at once) proves it's free. Checked before every removal: on a busy folder
    # `git worktree remove` deletes files first and fails after. -GraceSeconds
    # keeps trying that long, so a passing handle (a virus scan, an editor's
    # git status) doesn't count as busy. Handles opened with FILE_SHARE_DELETE
    # (Node, editor file watchers) don't stop a rename, but they don't stop a
    # deletion either, so missing them is safe (Miguel 7). The rename runs
    # under the folder's removal lock: a folder being removed counts as busy,
    # and no other remover ever sees it half-renamed.
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $full -PathType Container)) { return $false }    # nothing to wait for (Miguel 6)
    try {
        return (Use-RemoveLock -LockPath $full -TimeoutSeconds ([Math]::Max(1, $GraceSeconds)) -Body {
            $deadline = (Get-Date).AddSeconds($GraceSeconds)
            while ($true) {
                if (-not (Test-Path -LiteralPath $full -PathType Container)) { return $false }
                $probe = "$full.free-probe-" + [guid]::NewGuid().ToString('N').Substring(0, 6)
                $moved = $false
                try { [IO.Directory]::Move($full, $probe); $moved = $true } catch { }
                if ($moved) {
                    for ($i = 0; $i -lt 50; $i++) {
                        try { [IO.Directory]::Move($probe, $full); return $true } catch { Start-Sleep -Milliseconds 100 }
                    }
                    throw (New-WorktreeError "$full was renamed to $probe to check nothing was using it, and couldn't be renamed back. Rename it back by hand." 'probe-stuck')
                }
                if ((Get-Date) -ge $deadline) { return $false }
                Start-Sleep -Milliseconds 500
            }
        })
    } catch {
        if ($_.Exception.Data['reason'] -eq 'busy') { return $false }    # a removal holds it
        throw
    }
}

function Stop-WorktreeSessions {
    # Windowless sessions PR 3 (claude-custom): a merged worktree's background
    # sessions are stopped before its folder is removed, else a session nobody
    # can see keeps the folder busy forever. Runs `claude-custom <folder> --stop`
    # (exit 0: nothing left serving it; 3: something may be), which never stops
    # a session with a window open. Called only once every other removal check
    # has passed. It never decides removal: Test-FolderFree after it is still
    # the only gate, so a failed or missing claude-custom changes nothing.
    # Never throws. -> @{ ran; exit; output }
    # Run as a child process with a timeout (Miguel 1): a hung claude-custom
    # must not hold a removal forever. -TimeoutSeconds covers the whole stop
    # (each session can take up to 15 s to end).
    # $env:CLAUDE_WORKTREE_STOP_COMMAND: a command to run instead (test seam), or 'none'.
    param([Parameter(Mandatory)][string]$Path, [int]$TimeoutSeconds = 180, [int]$HelpTimeoutSeconds = 20)
    $none = [pscustomobject]@{ ran = $false; exit = $null; output = @() }
    $cmd = $env:CLAUDE_WORKTREE_STOP_COMMAND
    if ($cmd -eq 'none') { return $none }
    if (-not $cmd) {
        $found = Get-Command claude-custom -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $found) { return $none }
        $cmd = $found.Source
    }
    try {
        # A build before claude-custom PR #83 doesn't know --stop: it would take
        # the folder as a launch target, open a WINDOW on the very folder being
        # removed, and wait for it to close. Its --help says whether it knows.
        $help = Invoke-Captured -Command $cmd -Arguments @('--help') -TimeoutSeconds $HelpTimeoutSeconds
        if ($help.timedOut -or -not @($help.output | Where-Object { $_ -match '(^|\s)--stop(\s|$)' }).Count) { return $none }
        $r = Invoke-Captured -Command $cmd -Arguments @($Path, '--stop') -TimeoutSeconds $TimeoutSeconds
        return [pscustomobject]@{ ran = $true; exit = $r.exit; output = $r.output }
    } catch {
        return [pscustomobject]@{ ran = $true; exit = $null; output = @("claude-custom --stop failed: $($_.Exception.Message)") }
    }
}

function Invoke-Captured {
    # Runs a command as its own process, stdout and stderr captured as UTF-8
    # lines, killed with its children after -TimeoutSeconds. A .ps1 runs under
    # powershell.exe. -> @{ exit; output; timedOut }
    param([Parameter(Mandatory)][string]$Command, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 60)
    $file = $Command; $list = @($Arguments)
    if ($Command -match '\.ps1$') { $file = 'powershell.exe'; $list = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Command) + $list }
    # Windows argv quoting: a backslash run before the closing quote is doubled.
    $quoted = $list | ForEach-Object { '"' + (($_ -replace '"', '\"') -replace '(\\+)$', '$1$1') + '"' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $file
    $psi.Arguments = $quoted -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        & taskkill.exe /PID $p.Id /T /F 2>$null | Out-Null
        return [pscustomobject]@{ exit = $null; timedOut = $true
            output = @("claude-custom $($Arguments -join ' ') did not finish in $TimeoutSeconds s and was stopped.") }
    }
    # The process is gone; its pipes close unless a child it left holds them,
    # so the reads get a bound of their own (Dexter, PR #11 R2 L3).
    $code = $p.ExitCode
    $text = @()
    foreach ($t in $out, $err) { if ($t.Wait(10000)) { $text += $t.Result } }
    $p.Dispose()
    $lines = @(($text -join "`n") -split "`r?`n" | Where-Object { $_ -ne '' })
    return [pscustomobject]@{ exit = $code; timedOut = $false; output = $lines }
}

function Get-StopNote($Stop) {
    # What `--stop` said when it didn't clear the folder, for a busy message:
    # every line but "stopped: ...", so a kept session, one that started
    # meanwhile, an unchecked list or a timeout all show (Miguel 3). '' otherwise.
    if (-not $Stop -or -not $Stop.ran -or $Stop.exit -eq 0) { return '' }
    $said = @($Stop.output | Where-Object { $_ -notmatch '^stopped: ' })
    if (-not $said.Count) { return '' }
    return " claude-custom --stop: $($said -join ' ')"
}

function Test-WorktreeLocked([string]$Dev, [string]$Full) {
    # `git worktree lock`ed (or a leftover "initializing" lock): git won't remove
    # it, so nothing may be stopped for it (Dexter, PR #11 F2).
    return [bool](@(Get-Worktrees $Dev) | Where-Object { $_.locked -and (Test-SamePath $_.path $Full) })
}

function Get-RemoveLockName([string]$Path) {
    # One lock per worktree folder, shared by every process that removes it
    # (claude-custom, the session-end helper, a hand run of remove-worktree.ps1),
    # whichever spelling each was given: the name comes from the path's key.
    # Known limit (Dexter 2, PR #54): a short (8.3) name on a part that does not
    # exist right now (e.g. the folder is renamed away by a Test-FolderFree
    # probe) can't be made long, so that spelling gets another lock. Not a
    # regression (develop locked by spelling). That remover sees the folder
    # missing and can log 'already-removed' while the probe holds it renamed;
    # it removes nothing.
    $key = (Get-PathKey $Path).ToLowerInvariant()
    $sha = [Security.Cryptography.SHA1]::Create()
    try { $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key)) | ForEach-Object { $_.ToString('x2') }) }
    finally { $sha.Dispose() }
    return "Local\claude-worktree-remove-$hash"
}

function Remove-FinishedWorktree {
    # Contract C, under the folder's removal lock. Removes a worktree only when:
    # /merged marked it; the folder still holds that same branch, not a new one
    # or a detached HEAD (Dexter F1); the branch has no handoff brief (checked
    # first: a kept brief is exit 2, not a failure, Dexter F5); it's fully in
    # develop (checked BEFORE removing, so a commit added after /merged leaves
    # it in place, Dexter F12); it has no uncommitted changes and no gitignored
    # documentation (Dexter F2); it isn't `git worktree lock`ed; and nothing is
    # using the folder.
    # -StopSessions (claude-custom windowless sessions PR 3): when every check
    # passes and the folder is busy, first stop its windowless claude-custom
    # sessions (Stop-WorktreeSessions). Only the reaper for the worktree whose
    # OWN session just ended passes it (Ricardo, 2026-10-02): a windowless
    # session can still be in use through Remote Control, so a cleanup started
    # anywhere else must not end it (Dexter, PR #11 F1). Done OUTSIDE the lock,
    # since a stop can take 15 s a session (Dexter F5); the checks then run
    # again under the lock.
    # Returns 'removed', or 'already-removed' when another remover got there first.
    param([Parameter(Mandatory)][string]$Path, [int]$LockTimeoutSeconds = 120, [string]$TempDir = $env:TEMP, [switch]$StopSessions)
    $ErrorActionPreference = 'Stop'
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $checks = {
        $marker = Join-Path (Get-WorktreeGitDir $full) 'claude-merged.json'
        if (-not (Test-Path -LiteralPath $marker)) { throw "$full is not marked merged (no claude-merged.json). Run /merged in it first." }
        $branch = [string](Get-Content -Raw -LiteralPath $marker | ConvertFrom-Json).branch
        $dev = Get-DevPath $full
        $now = (Invoke-Git $full branch --show-current) -join ''
        if ($now -cne $branch) {
            throw "$full is on $(if ($now) { $now } else { 'a detached HEAD' }) now, not $branch (the branch /merged finished). Nothing was removed."
        }
        Assert-NoLiveBrief -Dev $dev -Branch $branch -Worktree $full -TempDir $TempDir
        $inDevelop = (Test-Git $dev merge-base --is-ancestor $branch develop) -or
                     ((Test-Git $dev show-ref --verify --quiet refs/remotes/origin/develop) -and (Test-Git $dev merge-base --is-ancestor $branch origin/develop))
        if (-not $inDevelop) { throw "$branch has commits that are not in develop (added after /merged?). Nothing was removed." }
        if (@(Get-WorktreeChanges $full).Count) { throw "$full has uncommitted changes. Nothing was removed." }
        $inner = @(Get-NestedWorktrees $dev $full)
        if ($inner.Count) { throw "$full has other worktrees inside it ($($inner -join ', ')); removing it would delete their files. Nothing was removed." }
        $docs = @(Get-IgnoredDocs $full)
        if ($docs.Count) { throw "$full holds gitignored documentation that removing it would delete ($($docs -join ', ')). Nothing was removed; move it into dev\documentation first." }
        if (Test-WorktreeLocked $dev $full) { throw "$full is locked (git worktree lock), so git won't remove it. Nothing was removed; git worktree unlock it first." }
        [pscustomobject]@{ branch = $branch; dev = $dev }
    }
    $note = ''
    if ($StopSessions) {
        # Every check passes, under the lock, before anything is stopped.
        $ready = Use-RemoveLock -LockPath $full -TimeoutSeconds $LockTimeoutSeconds -Body {
            if (Test-Path -LiteralPath $full) { & $checks }
        }
        # Only a busy folder has anything to stop (Miguel 4).
        if ($ready -and -not (Test-FolderFree $full)) { $note = Get-StopNote (Stop-WorktreeSessions -Path $full) }
    }
    Use-RemoveLock -LockPath $full -TimeoutSeconds $LockTimeoutSeconds -Body {
        if (-not (Test-Path -LiteralPath $full)) { return (Resolve-GoneWorktree $full) }
        $c = @(& $checks)[-1]
        if (-not (Test-FolderFree $full -GraceSeconds $script:BusyGraceSeconds)) {
            throw (New-WorktreeError "$full is in use (a session, a terminal or an open file). Nothing was removed; it goes once that's closed.$note" 'busy')
        }
        Assert-NoLiveBrief -Dev $c.dev -Branch $c.branch -Worktree $full -TempDir $TempDir    # again: one written during the busy wait (Dexter F8)
        Remove-WorktreeAndBranch -Dev $c.dev -Path $full -Branch $c.branch
        return 'removed'
    }
}

function Resolve-GoneWorktree([string]$Path) {
    # The folder is gone. Fine when git agrees (another remover finished first);
    # not when it was deleted behind git's back and git still lists it.
    $near = Split-Path $Path -Parent
    while ($near -and -not (Test-Path -LiteralPath $near)) { $near = Split-Path $near -Parent }
    $container = if ($near) { Get-ProjectContainer $near } else { $null }
    if (-not $container) { throw "$Path doesn't exist and isn't inside a worktree-layout project." }
    $dev = Join-Path $container 'dev'
    if (Get-Worktrees $dev | Where-Object { Test-SamePath $_.path $Path }) {
        throw "$Path is gone, but git still lists it as a worktree. Run: git -C `"$dev`" worktree prune, then /merged --sweep."
    }
    return 'already-removed'
}

function Get-MarkedWorktrees([string]$Dev) {
    # Worktrees /merged has marked (contract B), found through their admin
    # folders dev\.git\worktrees\<id>\, whose 'gitdir' file points at <worktree>\.git.
    $admin = Join-Path $Dev '.git\worktrees'
    if (-not (Test-Path -LiteralPath $admin)) { return }
    foreach ($d in (Get-ChildItem -LiteralPath $admin -Directory)) {
        $marker = Join-Path $d.FullName 'claude-merged.json'
        $gitdir = Join-Path $d.FullName 'gitdir'
        if (-not (Test-Path -LiteralPath $marker) -or -not (Test-Path -LiteralPath $gitdir)) { continue }
        try {
            $m = Get-Content -Raw -LiteralPath $marker | ConvertFrom-Json
            $raw = ([IO.File]::ReadAllText($gitdir)).Trim()
            # worktree.useRelativePaths writes it relative to this admin folder (Dexter F10).
            if (-not [IO.Path]::IsPathRooted($raw)) { $raw = Join-Path $d.FullName $raw }
            $wt = Split-Path ([IO.Path]::GetFullPath($raw)) -Parent
        } catch { continue }
        [pscustomobject]@{ path = $wt.TrimEnd('\'); branch = [string]$m.branch; pr = $m.pr }
    }
}

function Invoke-WorktreeReap {
    # Removes every worktree /merged marked that Remove-FinishedWorktree
    # accepts (all the checks live there, under the folder's lock). One row per
    # marked worktree: removed, already-removed, busy, has-brief,
    # current-session, missing-folder or failed. A single worktree never stops
    # the run, except a folder a probe couldn't rename back: that one stops
    # everything, since carrying on could lose it (Dexter F4).
    # -StopFor: the worktree whose OWN session just ended (the SessionEnd -WaitFor).
    # Only that worktree may have its windowless sessions stopped (Ricardo,
    # 2026-10-02; Dexter, PR #11 F1), matched exactly; every other one stays
    # busy until a sweep.
    param([Parameter(Mandatory)][string]$Project, [string]$Exclude, [string]$StopFor, [string]$TempDir = $env:TEMP)
    $dev = Get-DevPath $Project
    foreach ($m in @(Get-MarkedWorktrees $dev)) {
        $result = $null; $err = $null
        if ($Exclude -and (Test-PathInside $Exclude $m.path)) { $result = 'current-session' }
        elseif (-not (Test-Path -LiteralPath $m.path)) { $result = 'missing-folder' }
        else {
            # IS that worktree, not merely holds it (Dexter, PR #11 R2-1): a nested
            # lane's session ending must never stop its parent's sessions.
            $own = [bool]($StopFor -and (Test-SamePath $StopFor $m.path))
            try { $result = Remove-FinishedWorktree -Path $m.path -LockTimeoutSeconds 10 -TempDir $TempDir -StopSessions:$own }
            catch {
                $why = [string]$_.Exception.Data['reason']
                if ($why -eq 'probe-stuck') { throw }
                if ($why -eq 'has-brief' -or $why -eq 'busy') { $result = $why }
                else { $result = 'failed'; $err = $_.Exception.Message }
            }
        }
        [pscustomobject]@{ path = $m.path; branch = $m.branch; result = $result; error = $err }
    }
}

function Get-ReapLogPath {
    if ($env:CLAUDE_WORKTREE_REAP_LOG) { return $env:CLAUDE_WORKTREE_REAP_LOG }    # test seam
    return (Join-Path $env:USERPROFILE '.claude\logs\worktree-reap.log')
}

function Write-ReapLog([string]$Log, [string]$Line) {
    # One line in the reap log. Several reapers can run at once (one hook per
    # session), so it retries a locked file and never throws: a log that can't
    # be written must not turn a removal into a failure (Miguel 2).
    $bytes = $script:WtUtf8NoBom.GetBytes("$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Line`r`n")
    for ($i = 0; $i -lt 10; $i++) {
        try {
            $dir = Split-Path $Log -Parent
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
            $fs = New-Object IO.FileStream($Log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
            try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
            return
        } catch { Start-Sleep -Milliseconds 100 }
    }
}

function Get-ReapLaunch {
    # What the SessionStart/SessionEnd hook starts in the background: $null, or
    # reap-worktrees.ps1's arguments and the folder to run it from (dev\, so it
    # never holds a folder it removes). Session end in a finished worktree waits
    # for that folder to free up; session start leaves the session's folder alone.
    param([Parameter(Mandatory)]$HookInput)
    $evt = [string]$HookInput.hook_event_name
    if ($evt -eq 'SessionEnd') { if ([string]$HookInput.reason -eq 'clear') { return $null } }    # /clear: same process, same folder
    elseif ($evt -eq 'SessionStart') { if ([string]$HookInput.source -eq 'compact') { return $null } }
    else { return $null }
    $cwd = [string]$HookInput.cwd
    if (-not $cwd -or -not (Test-Path -LiteralPath $cwd -PathType Container)) { return $null }
    $container = Get-ProjectContainer $cwd
    if (-not $container) { return $null }
    $dev = Join-Path $container 'dev'
    $marked = @(Get-MarkedWorktrees $dev)
    if (-not $marked.Count) { return $null }
    $top = $null
    $r = Invoke-GitRaw $cwd @('rev-parse', '--show-toplevel')
    if ($r.exit -eq 0 -and $r.out.Trim()) { $top = [IO.Path]::GetFullPath($r.out.Trim()).TrimEnd('\') }
    $arguments = @('-Project', $container)
    # git spells $top its way and $dev comes from the hook's cwd: compared as keys.
    if ($top -and -not (Test-SamePath $top $dev)) {
        if ($evt -eq 'SessionStart') { $arguments += @('-Exclude', $top) }
        elseif ($marked | Where-Object { Test-SamePath $_.path $top }) { $arguments += @('-WaitFor', $top) }
    }
    return [pscustomobject]@{ workingDirectory = $dev; arguments = $arguments }
}

function Test-MergedByPr {
    # True only when a merged PR for this branch name exists AND the branch has
    # nothing beyond that PR's head commit. Name alone isn't enough: a fresh
    # branch can reuse an old PR's name (Dexter F4). develop/main/master are
    # never "merged": develop is the head of every release PR (Dexter F1).
    param([string]$Repo, [string]$Branch, [object[]]$MergedPrs)
    if (@('main', 'master', 'develop') -contains $Branch) { return $false }
    foreach ($pr in @($MergedPrs | Where-Object { $_.name -eq $Branch -and $_.oid })) {
        if (-not (Test-Git $Repo cat-file -e "$($pr.oid)^{commit}")) { continue }
        if (Test-Git $Repo merge-base --is-ancestor $Branch $pr.oid) { return $true }
    }
    return $false
}

function Test-PathInside([string]$Child, [string]$Parent) {
    # $Child is $Parent or inside it, whatever either's spelling. A question
    # about the PATH, not about where its files live: the child is climbed AS
    # SPELLED, and each of its folders is asked whether it IS $Parent
    # (Test-SamePath). So a link ABOVE the parent is followed
    # (C:\Users\you\p\feat-x\a is inside C:\Users\Your Name\p\feat-x), and
    # a link BELOW it is not stepped through: feat-x\node_modules\left-pad, where
    # feat-x\node_modules is a junction to dev\node_modules, stays inside feat-x
    # and is not inside dev (Dexter 1, PR #54; the same rule as claude-custom
    # host/project-layout.js isInside, PR #257).
    if (-not $Child -or -not $Parent) { return $false }
    try {
        $c = [IO.Path]::GetFullPath($Child)
        $p = [IO.Path]::GetFullPath($Parent)
    } catch { return $false }
    if ($c.Length -gt 3) { $c = $c.TrimEnd('\') }
    if ($p.Length -gt 3) { $p = $p.TrimEnd('\') }
    # As spelled first: no disk call, and the answer develop gave.
    if ([string]::Equals($c, $p, [StringComparison]::OrdinalIgnoreCase) -or
        $c.StartsWith($p.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    $pk = Get-PathKey $p
    for ($cur = $c; $cur; $cur = [IO.Path]::GetDirectoryName($cur)) {
        if ([string]::Equals((Get-PathKey $cur), $pk, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-SweepPlan {
    # Merged = Test-MergedByPr (a merged PR whose head contains the whole
    # branch; evidence from gh, passed in) AND the tip is in origin/develop.
    param([Parameter(Mandatory)][string]$Project, [object[]]$MergedPrs = @(), [string]$CurrentPath = (Get-Location).Path)
    $dev = Get-DevPath $Project
    Sync-DevBranch $dev
    $base = if (Test-Git $dev show-ref --verify --quiet refs/remotes/origin/develop) { 'origin/develop' } else { 'develop' }
    $wts = @(Get-Worktrees $dev)
    $rows = New-Object System.Collections.ArrayList
    foreach ($b in (Invoke-Git $dev for-each-ref '--format=%(refname:short)' refs/heads)) {
        if (-not (Test-MergedByPr -Repo $dev -Branch $b -MergedPrs $MergedPrs)) { continue }
        if (-not (Test-Git $dev merge-base --is-ancestor $b $base)) { continue }
        $wt = $wts | Where-Object { $_.branch -eq $b } | Select-Object -First 1
        $action = 'remove'
        $wtPath = if ($wt -and -not $wt.prunable -and (Test-Path -LiteralPath $wt.path)) { $wt.path } else { $null }
        # A brief means more work on the branch: it keeps its worktree and branch.
        if (Get-LiveBrief -Dev $dev -Branch $b -Worktree $wtPath) { $action = 'skip-has-brief' }
        elseif ($wt) {
            # Cheap, folder-free checks first: a missing or locked folder must
            # not make the status check below throw (Dexter F5).
            if ($wt.path -eq $wts[0].path) { $action = 'skip-checked-out-in-dev' }
            elseif (-not $wtPath) { $action = 'skip-missing-folder' }
            elseif ($wt.locked) { $action = 'skip-locked' }
            elseif (Test-PathInside $CurrentPath $wt.path) { $action = 'skip-current-session' }
            elseif (@(Get-WorktreeChanges $wt.path).Count) { $action = 'skip-dirty' }
            elseif (@(Get-NestedWorktrees $dev $wt.path).Count) { $action = 'skip-nested-worktree' }
            elseif (@(Get-IgnoredDocs $wt.path).Count) { $action = 'skip-ignored-docs' }
            # Whether something is using the folder is checked when applying
            # (Invoke-SweepPlan): the dry run renames nothing, and a folder can
            # get busy between the plan and -Apply.
        }
        [void]$rows.Add([pscustomobject]@{ branch = $b; worktree = $(if ($wt) { $wt.path } else { $null }); action = $action })
    }
    return $rows.ToArray()
}

function Invoke-SweepPlan {
    # -CurrentPath: as in Get-SweepPlan (sweep.ps1 runs both in one process).
    param([Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][object[]]$Plan, [string]$CurrentPath = (Get-Location).Path)
    $dev = Get-DevPath $Project
    foreach ($row in $Plan) {
        if ($row.action -ne 'remove') { [pscustomobject]@{ branch = $row.branch; result = $row.action; error = $null }; continue }
        try {
            if ($row.worktree) {
                $wt = [IO.Path]::GetFullPath($row.worktree).TrimEnd('\')
                # Re-checked under the folder's lock: the plan may be stale by now (Dexter F8).
                $skipReason = {
                    if (-not (Test-Path -LiteralPath $wt)) { return 'skip-missing-folder' }
                    if (Test-PathInside $CurrentPath $wt) { return 'skip-current-session' }    # Dexter 1, PR #54
                    if (((Invoke-Git $wt branch --show-current) -join '') -cne $row.branch) { return 'skip-branch-changed' }
                    if (Get-LiveBrief -Dev $dev -Branch $row.branch -Worktree $wt) { return 'skip-has-brief' }
                    if (@(Get-WorktreeChanges $wt).Count) { return 'skip-dirty' }
                    if (@(Get-NestedWorktrees $dev $wt).Count) { return 'skip-nested-worktree' }
                    if (@(Get-IgnoredDocs $wt).Count) { return 'skip-ignored-docs' }
                    if (Test-WorktreeLocked $dev $wt) { return 'skip-locked' }    # Dexter, PR #11 F2
                    return $null
                }
                # The sweep is run by hand, its table approved: a busy folder's
                # windowless claude-custom sessions are stopped first (PR 3),
                # once every check passes, outside the lock (Dexter F5).
                $note = ''
                $pre = Use-RemoveLock -LockPath $wt -TimeoutSeconds 10 -Body { & $skipReason }
                if (-not $pre -and -not (Test-FolderFree $wt)) { $note = (Get-StopNote (Stop-WorktreeSessions -Path $wt)).Trim() }
                $r = Use-RemoveLock -LockPath $wt -TimeoutSeconds 10 -Body {
                    $skip = & $skipReason
                    if ($skip) { return [pscustomobject]@{ result = $skip; error = $null } }
                    # On a busy folder `git worktree remove` deletes files first and fails after.
                    if (-not (Test-FolderFree $wt -GraceSeconds $script:BusyGraceSeconds)) {
                        return [pscustomobject]@{ result = 'skip-busy'; error = $(if ($note) { $note }) }
                    }
                    Remove-WorktreeAndBranch -Dev $dev -Path $wt -Branch $row.branch
                    return [pscustomobject]@{ result = 'removed'; error = $null }
                }
                $r = @($r)[-1]    # the last word: a helper's stray output must not become the result
                [pscustomobject]@{ branch = $row.branch; result = $r.result; error = $r.error }
                continue
            } elseif (Get-LiveBrief -Dev $dev -Branch $row.branch) {
                $result = 'skip-has-brief'
            } else {
                Remove-WorktreeAndBranch -Dev $dev -Branch $row.branch
                $result = 'removed'
            }
            [pscustomobject]@{ branch = $row.branch; result = $result; error = $null }
        } catch {
            $result = if ($_.Exception.Data['reason'] -eq 'busy') { 'skip-busy' } else { 'failed' }
            [pscustomobject]@{ branch = $row.branch; result = $result; error = $(if ($result -eq 'failed') { $_.Exception.Message }) }
        }
    }
}

function Get-MergedPrs([string]$Repo) {
    # Merged PRs from GitHub as {name, oid}: head branch name and head commit
    # at merge time. Throws when there's no origin or gh fails.
    if (-not (Test-HasOrigin $Repo)) { throw "No origin remote: /merged and the sweep need GitHub PRs. Create the remote first." }
    $url = (Invoke-Git $Repo remote get-url origin) -join ''
    $json = & gh pr list -R $url --state merged --limit 2000 --json headRefName,headRefOid
    if ($LASTEXITCODE -ne 0) { throw "gh pr list failed for $url" }
    return @(ConvertFrom-MergedPrJson ($json -join ''))
}

function ConvertFrom-MergedPrJson([string]$Json) {
    # gh's JSON array as one {name, oid} row per PR. A foreach, not the
    # pipeline: PS 5.1's ConvertFrom-Json emits an array as ONE object, so
    # `| ForEach-Object` saw every PR at once and, with two or more merged
    # PRs, the sweep never matched a single branch.
    foreach ($p in @($Json | ConvertFrom-Json)) {
        foreach ($one in @($p)) { [pscustomobject]@{ name = [string]$one.headRefName; oid = [string]$one.headRefOid } }
    }
}

function Complete-Merge {
    # Runs after `gh pr merge` succeeded: fast-forward dev, prove the merge
    # landed, mark the worktree (contract B), archive the branch's brief
    # (unless -KeepBrief: Ricardo said there's more work on this branch, so
    # the brief, its Active Lanes row and the worktree all stay, and the
    # worktree is NOT marked: the marker means finished, and claude-custom's
    # merged close stops the lane's session and removes its folder when it
    # sees one; claude-custom #220), then the docs side effects (drop lane,
    # history line) when the project has docs and SyncDocs.ps1 is loaded.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][int]$Pr, [switch]$KeepBrief, [string]$TempDir = $env:TEMP)
    $ErrorActionPreference = 'Stop'
    $Path =(Resolve-Path -LiteralPath $Path).Path
    $branch = (Invoke-Git $Path branch --show-current) -join ''
    if (-not $branch) { throw "$Path is not on a branch." }
    # Only a linked worktree, checked before any side effect: Write-MergedMarker
    # used to be the only guard, and -KeepBrief skips it (PR #56 Miguel M1).
    Assert-LinkedWorktree $Path
    $dev = Get-DevPath $Path
    Sync-DevBranch $dev
    if (-not (Test-Git $dev merge-base --is-ancestor $branch develop)) {
        throw "develop does not contain $branch's tip. Either the PR isn't merged or commits were added after merging. Nothing was marked."
    }
    # Marker first, brief second: if archiving fails, the brief stays and keeps
    # the worktree (the safe side); re-running /merged finishes it (Miguel 10).
    # -KeepBrief writes none, and takes back one an earlier /merged left, under
    # the removal lock like Resolve-LaneBrief (a reaper mid-removal holds it;
    # PR #56 Dexter F3).
    $marked = -not $KeepBrief
    if ($marked) { Write-MergedMarker -Worktree $Path -Branch $branch -Pr $Pr }
    else {
        Use-RemoveLock -LockPath $Path -Body {
            if (-not (Test-Path -LiteralPath $Path)) { throw "$Path was removed while -KeepBrief waited for its removal lock; recreate the lane with /worktree." }
            $marker = Join-Path (Get-WorktreeGitDir $Path) 'claude-merged.json'
            if (Test-Path -LiteralPath $marker) { [IO.File]::Delete($marker) }
        }
    }
    $brief = Get-LiveBrief -Dev $dev -Branch $branch -Worktree $Path -TempDir $TempDir
    $kept = [bool]($brief -and $KeepBrief)
    if ($brief -and -not $kept) { Move-BriefToArchive -Brief $brief -TempDir $TempDir | Out-Null }
    $docs = Join-Path $dev 'documentation'
    if ((Test-Path -LiteralPath $docs) -and (Get-Command Set-ActiveLane -ErrorAction SilentlyContinue)) {
        # The row goes with the worktree: -KeepBrief keeps both, brief or not (PR #56 Dexter F2).
        if (-not $KeepBrief -and (Get-ChildItem -LiteralPath $docs -File -Filter '*_BUILD_LOG.md')) { Set-ActiveLane -ProjectRoot $dev -Branch $branch -Remove }
        Add-HistoryEntry -ProjectRoot $dev -Kind status -Text "merged PR #$Pr ($branch)"
    }
    $cmd = "powershell -NoProfile -File `"$env:USERPROFILE\.claude\skills\worktree\scripts\remove-worktree.ps1`" -Path `"$Path`""
    return [pscustomobject]@{ branch = $branch; pr = $Pr; worktree = $Path; brief = $brief; briefKept = $kept; marked = $marked; removeCommand = $cmd }
}

function Move-BriefToArchive {
    # handoffs\archive\<date>-CURRENT-<branch>.md (a %TEMP% brief goes to
    # %TEMP%\claude-handoffs-archive\). A second one the same day gets -2, -3...
    param([Parameter(Mandatory)][string]$Brief, [string]$TempDir = $env:TEMP)
    $dir = Split-Path $Brief -Parent
    $inTemp = $TempDir -and ($dir.TrimEnd('\') -eq [IO.Path]::GetFullPath($TempDir).TrimEnd('\'))
    $arch = Join-Path $dir $(if ($inTemp) { 'claude-handoffs-archive' } else { 'archive' })
    New-Item -ItemType Directory -Force $arch | Out-Null
    $base = (Get-Date -Format 'yyyy-MM-dd') + '-' + [IO.Path]::GetFileNameWithoutExtension($Brief)
    $dest = Join-Path $arch "$base.md"
    for ($n = 2; Test-Path -LiteralPath $dest; $n++) { $dest = Join-Path $arch "$base-$n.md" }
    Move-Item -LiteralPath $Brief -Destination $dest
    return $dest
}

function Add-LaneRow {
    # The build log's Active Lanes row for a worktree just created. Returns a
    # warning when it couldn't be added, else $null (a project without a build
    # log simply has no lanes table). Needs SyncDocs.ps1 loaded.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Branch)
    if (-not (Get-Command Set-ActiveLane -ErrorAction SilentlyContinue)) { return $null }
    try {
        $root = Resolve-ProjectRoot -Path $Worktree
        $docs = Get-DocsDir -ProjectRoot $root
        if ($docs -and (Get-ChildItem -LiteralPath $docs -File -Filter '*_BUILD_LOG.md')) {
            Set-ActiveLane -ProjectRoot $root -Branch $Branch -Folder (Split-Path $Worktree -Leaf) -Status 'active'
        }
        return $null
    } catch {
        return "worktree created, but the Active Lanes row was not added: $($_.Exception.Message)"
    }
}

function Add-BranchWorktree {
    # A worktree for a lane whose branch may already exist: a local branch, or
    # one only on origin (tracked), gets its worktree as it is; otherwise a new
    # branch from develop, exactly as New-ProjectWorktree. Returns the path.
    param([Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][string]$Branch)
    $ErrorActionPreference = 'Stop'
    $dev = Get-DevPath $Project
    $dir = Join-Path (Split-Path $dev -Parent) (Get-WorktreeDirName $Branch)
    $local = Test-Git $dev show-ref --verify --quiet "refs/heads/$Branch"
    if (-not $local) {
        Sync-DevBranch $dev    # fetches, so a branch pushed from elsewhere shows up
        if (-not (Test-Git $dev show-ref --verify --quiet "refs/remotes/origin/$Branch")) {
            return (New-ProjectWorktree -Project $Project -Branch $Branch).path
        }
    }
    if (Test-Path -LiteralPath $dir) { throw "$dir already exists." }
    if ($local) { Invoke-Git $dev worktree add --quiet $dir $Branch | Out-Null }
    else { Invoke-Git $dev worktree add --quiet --track -b $Branch $dir "origin/$Branch" | Out-Null }
    return $dir
}

function Resolve-LaneBrief {
    # Where to write the handoff brief for a lane of work, creating the lane's
    # worktree first when it has none: a brief never exists without its
    # worktree. Needs SyncDocs.ps1 loaded (Get-BriefPath, the lanes row).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Branch)
    $ErrorActionPreference = 'Stop'
    $container = Get-ProjectContainer $Path
    if (-not $container) {
        throw "$Path isn't in the worktree layout (no dev\ folder), so a lane can't get its own worktree. Keep the lane in the step handoff until the project is migrated."
    }
    $dev = Join-Path $container 'dev'
    $mine = @(Get-Worktrees $dev | Where-Object { $_.branch -ceq $Branch })
    $wt = $mine | Where-Object { -not $_.prunable -and (Test-Path -LiteralPath $_.path) } | Select-Object -First 1
    $gone = $mine | Where-Object { $_.prunable -or -not (Test-Path -LiteralPath $_.path) } | Select-Object -First 1
    if (-not $wt -and $gone) {
        throw "$Branch's worktree folder $($gone.path) is gone, but git still lists it. Run: git -C `"$dev`" worktree prune, then try again (Dexter F9)."
    }
    $r = [ordered]@{ brief = $null; worktree = $null; branch = $Branch; created = $false }
    if ($wt) {
        # A new brief for a lane /merged marked finished means more work on it:
        # take the mark back, under the removal lock, so no remover takes the
        # worktree after this (Dexter F8). If one already did, make it again.
        $alive = Use-RemoveLock -LockPath $wt.path -Body {
            if (-not (Test-Path -LiteralPath $wt.path)) { return $false }
            $marker = Join-Path (Get-WorktreeGitDir $wt.path) 'claude-merged.json'
            if (Test-Path -LiteralPath $marker) { [IO.File]::Delete($marker) }
            $true
        }
        if ($alive) { $r.worktree = $wt.path }
    }
    if (-not $r.worktree) {
        $r.worktree = Add-BranchWorktree -Project $container -Branch $Branch
        $r.created = $true
        $warning = Add-LaneRow -Worktree $r.worktree -Branch $Branch
        if ($warning) { $r.warning = $warning }
    }
    $r.brief = Get-BriefPath -Cwd $r.worktree
    return [pscustomobject]$r
}

function Resolve-SetupCopyPath([string]$Rel, [string]$Root) {
    # A manifest copy entry as a full path inside $Root (dev\ or the worktree).
    # Whatever Windows makes of it ('..', '.. ', UNC, drive-relative, a ':'
    # stream), the result must land inside $Root (Miguel I4).
    # Keep this string-based: no Get-PathKey here; links are Assert-NoLinkOnPath's job.
    if (-not $Rel -or -not $Rel.Trim()) { throw "copy: an empty path." }
    $p = $Rel.Trim() -replace '/', '\'
    if ([IO.Path]::IsPathRooted($p) -or $p.Contains(':')) { throw "copy: '$Rel' must be a plain path relative to dev\." }
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    try { $full = [IO.Path]::GetFullPath((Join-Path $rootFull $p)).TrimEnd('\') }
    catch { throw "copy: '$Rel' isn't a valid path." }
    if (-not $full.StartsWith($rootFull + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "copy: '$Rel' leads outside $rootFull ('..' isn't allowed)."
    }
    return $full
}

function Assert-NoLinkOnPath([string]$Root, [string]$Full, [string]$Entry) {
    # No junction or symlink on any existing step from $Root down to $Full: a
    # link above the entry would read from outside dev\, or write outside the
    # worktree (Dexter F4).
    # Keep this string-based: resolving links here (Get-PathKey) would hide the links it must find.
    $at = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    foreach ($seg in ($Full.Substring($at.Length).TrimStart('\') -split '\\')) {
        $at = Join-Path $at $seg
        if (-not (Test-Path -LiteralPath $at)) { return }
        if ((Get-Item -LiteralPath $at -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "copy: '$Entry' goes through a link ($at); setup never reads or writes through links."
        }
    }
}

function Assert-NoLinks([string]$Path, [string]$Rel) {
    # Contract E copies, never links (a junction once let a recursive delete
    # wipe dev's node_modules), so a source folder holding a link fails up
    # front. Copy-SetupItem checks again as it goes, for one made in between.
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "copy: '$Rel' is a link (junction or symlink); copy its target by hand." }
    if (-not $item.PSIsContainer) { return }
    $stack = New-Object System.Collections.Stack
    $stack.Push($item)
    while ($stack.Count) {
        foreach ($c in $stack.Pop().GetFileSystemInfos()) {
            if ($c.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "copy: '$Rel' contains a link ($($c.FullName)); copy its target by hand." }
            if ($c -is [IO.DirectoryInfo]) { $stack.Push($c) }
        }
    }
}

function Copy-SetupItem([string]$Source, [string]$Dest, [System.Collections.ArrayList]$Copied) {
    # Real copies, merged into what's there. A file the worktree lacks is
    # copied to a temp name and then renamed, so a failure never leaves half a
    # file; a file it has is kept, never overwritten. A folder is filled file
    # by file, so a copy that failed partway is completed by the next run, and
    # a folder the worktree already has still gets what it's missing (Dexter
    # F1, F2). Adds each file it copies to $Copied.
    $item = Get-Item -LiteralPath $Source -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$Source is a link; setup never copies links." }
    if (Test-Path -LiteralPath $Dest) {
        if ((Get-Item -LiteralPath $Dest -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$Dest is a link; setup never writes through links." }
    }
    if (-not $item.PSIsContainer) {
        if (Test-Path -LiteralPath $Dest) { return }
        $parent = Split-Path $Dest -Parent
        if (-not (Test-Path -LiteralPath $parent)) { [void][IO.Directory]::CreateDirectory($parent) }
        $tmp = "$Dest.setup-tmp-" + [guid]::NewGuid().ToString('N').Substring(0, 6)
        try {
            [IO.File]::Copy($Source, $tmp)
            [IO.File]::Move($tmp, $Dest)
        } finally {
            if (Test-Path -LiteralPath $tmp) { [IO.File]::Delete($tmp) }
        }
        [void]$Copied.Add($Dest)
        return
    }
    if (Test-Path -LiteralPath $Dest -PathType Leaf) { throw "$Dest is a file, but $Source is a folder." }
    if (-not (Test-Path -LiteralPath $Dest)) { [void][IO.Directory]::CreateDirectory($Dest) }
    foreach ($c in $item.GetFileSystemInfos()) { Copy-SetupItem $c.FullName (Join-Path $Dest $c.Name) $Copied }
}

function Stop-ProcessTree([int]$Id) {
    # The process and everything it started (a hung npm, its node children).
    # Continue, not the caller's Stop: under Stop, PS 5.1 makes taskkill's stderr ("could not
    # be terminated" for a child that went first) a terminating error that hides "timed out".
    $ErrorActionPreference = 'Continue'
    & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /T /F /PID $Id 2>&1 | Out-Null
}

function Invoke-SetupCommand([string]$Command, [string]$WorkingDirectory, [IO.StreamWriter]$Log, [int]$TimeoutSeconds) {
    # One manifest command via cmd /c in the worktree. stdout and stderr go to
    # the log line by line as they come (claude-custom can tail it). stdin is
    # closed, so nothing waits for input. Once cmd has exited, a background
    # child still holding its output doesn't hold setup (Dexter F3). Past
    # $TimeoutSeconds the whole process tree is killed (Miguel I1). Returns the
    # exit code; throws 'timed out' on a timeout.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $psi.Arguments = '/d /s /c "' + $Command + '"'
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $p.StandardInput.Close()
        $readers = @($p.StandardOutput, $p.StandardError)
        $pending = @($readers[0].ReadLineAsync(), $readers[1].ReadLineAsync())
        $open = @($true, $true)
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        $exitedAt = $null
        while ($open[0] -or $open[1]) {
            $got = $false
            for ($i = 0; $i -lt 2; $i++) {
                if (-not $open[$i] -or -not $pending[$i].IsCompleted) { continue }
                $line = $pending[$i].Result
                if ($null -eq $line) { $open[$i] = $false; continue }
                $Log.WriteLine($line)
                $pending[$i] = $readers[$i].ReadLineAsync()
                $got = $true
            }
            if (-not $p.HasExited -and (Get-Date) -gt $deadline) {
                Stop-ProcessTree $p.Id
                throw "timed out after $TimeoutSeconds s and was stopped"
            }
            if ($p.HasExited) {
                # What cmd wrote is already in the pipes; after a moment, what's
                # still open is held by a background child it started.
                if (-not $exitedAt) { $exitedAt = Get-Date }
                elseif (((Get-Date) - $exitedAt).TotalMilliseconds -gt 1500) { break }
            }
            if (-not $got) { Start-Sleep -Milliseconds 50 }
        }
        [void]$p.WaitForExit(5000)
        return $p.ExitCode
    } finally {
        if (-not $p.HasExited) { Stop-ProcessTree $p.Id }    # e.g. the log write threw
        $p.Dispose()
    }
}

function Read-SetupManifest([string]$Path) {
    # dev\.claude-custom\worktree-setup.json as {copy, run}: a JSON object with
    # only those keys, each a list of non-blank strings (Dexter F6, Miguel S5,
    # S8). Every refusal names the file.
    try { $m = [IO.File]::ReadAllText($Path) | ConvertFrom-Json }
    catch { throw "$Path isn't valid JSON: $($_.Exception.Message)" }
    # [pscustomobject] would match anything here: PS wraps every value in a PSObject.
    if ($null -eq $m -or $m -isnot [System.Management.Automation.PSCustomObject]) { throw "$Path must be a JSON object with 'copy' and/or 'run'." }
    foreach ($k in $m.PSObject.Properties.Name) {
        if (@('copy', 'run') -notcontains $k) { throw "$Path has an unknown key '$k' (only 'copy' and 'run')." }
    }
    $lists = [ordered]@{}
    foreach ($k in 'copy', 'run') {
        $v = $m.$k
        if ($null -eq $v) { $lists[$k] = @(); continue }
        if ($v -isnot [array]) { throw "$Path '$k' must be a list of strings." }
        foreach ($e in $v) {
            if ($e -isnot [string] -or -not $e.Trim()) { throw "$Path '$k' must be a list of non-blank strings." }
        }
        $lists[$k] = @($v)
    }
    return [pscustomobject]$lists
}

function Get-ElectronArch([string]$Worktree) {
    # The arch electron's install.js downloads for: npm_config_arch, else the
    # node that ran it (`process.arch`), asked in the worktree so a per-project
    # node (volta, .nvmrc) answers (PR #56 Dexter F5). The OS's arch only when
    # node can't be asked.
    if ($env:npm_config_arch) { return $env:npm_config_arch }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $psi.Arguments = '/d /c node -p process.arch'
        $psi.WorkingDirectory = $Worktree
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        try {
            $err = $p.StandardError.ReadToEndAsync()
            $out = $p.StandardOutput.ReadToEnd().Trim()
            if ($p.WaitForExit(30000) -and $p.ExitCode -eq 0 -and $out -match '^[a-z0-9]+$') { return $out }
        } finally { if (-not $p.HasExited) { Stop-ProcessTree $p.Id }; $p.Dispose() }
    } catch { }
    $cpu = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    switch ($cpu) { 'ARM64' { return 'arm64' } 'x86' { return 'ia32' } default { return 'x64' } }
}

function Test-ElectronInstalled([string]$PkgDir, [string]$Version) {
    # electron's install.js isInstalled(), mirrored: dist\version (a leading
    # "v" dropped) is the package's version, path.txt is exactly electron.exe,
    # and dist\electron.exe exists (install.js would look at
    # ELECTRON_OVERRIDE_DIST_PATH instead; Repair-ElectronDist never gets here
    # when that is set). install.js writes path.txt last, so a cut-off unpack
    # never passes.
    try {
        if (([IO.File]::ReadAllText((Join-Path $PkgDir 'dist\version')) -replace '^v', '') -cne $Version) { return $false }
        if ([IO.File]::ReadAllText((Join-Path $PkgDir 'path.txt')) -cne 'electron.exe') { return $false }
    } catch { return $false }
    return [bool](Test-Path -LiteralPath (Join-Path $PkgDir 'dist\electron.exe') -PathType Leaf)
}

function Repair-ElectronDist {
    # claude-custom #238. On Node 26, electron's postinstall (extract-zip 2.0.1
    # -> yauzl 2.10 -> fd-slicer 1.1.0) stops after the zip's first entry and
    # exits 0: fd-slicer sets its stream's `destroyed` at end of data, and Node
    # 26's Readable.resume() ignores a destroyed stream, so once pipe() has
    # paused it for backpressure the rest never flows, the promise never
    # settles and node exits with an empty event loop. npm sees success; dist\
    # holds LICENSES.chromium.html only. When the worktree has electron and
    # install.js's own check (Test-ElectronInstalled) fails, unpack the zip
    # electron already downloaded (its cache: $env:electron_config_cache, else
    # %LOCALAPPDATA%\electron\Cache) with Windows tar.exe into dist.unpacking\,
    # swap it in for dist\, then write path.txt as install.js does, last: a
    # cut-off run leaves no path.txt, so the next run repairs again (PR #56
    # Dexter F1). ELECTRON_SKIP_BINARY_DOWNLOAD or ELECTRON_OVERRIDE_DIST_PATH
    # set means no binary in dist\ on purpose: no repair (Dexter F4, Miguel
    # M2). tar gets the setup's -TimeoutSeconds (Miguel S2). Returns
    # {unpacked = the zip or $null; skipped}. Throws when no zip matches or tar fails.
    param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][IO.StreamWriter]$Log, [int]$TimeoutSeconds = 1800)
    $none = [pscustomobject]@{ unpacked = $null; skipped = $false }
    $pkgDir = Join-Path $Worktree 'node_modules\electron'
    $pkg = Join-Path $pkgDir 'package.json'
    $dist = Join-Path $pkgDir 'dist'
    if (-not (Test-Path -LiteralPath $pkg -PathType Leaf)) { return $none }
    foreach ($optOut in 'ELECTRON_SKIP_BINARY_DOWNLOAD', 'ELECTRON_OVERRIDE_DIST_PATH') {
        if ([Environment]::GetEnvironmentVariable($optOut)) {
            $Log.WriteLine("electron: $optOut is set, so its binary is not expected in dist\: left as it is")
            return [pscustomobject]@{ unpacked = $null; skipped = $true }
        }
    }
    $version = [string]([IO.File]::ReadAllText($pkg) | ConvertFrom-Json).version
    if (-not $version) { throw "$pkg has no version." }
    if (Test-ElectronInstalled $pkgDir $version) { return $none }
    $name = "electron-v$version-win32-$(Get-ElectronArch $Worktree).zip"
    $cache = if ($env:electron_config_cache) { $env:electron_config_cache } else { Join-Path $env:LOCALAPPDATA 'electron\Cache' }
    $zip = $null
    if (Test-Path -LiteralPath $cache) {
        $zip = Get-ChildItem -LiteralPath $cache -Recurse -File -Filter $name | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }
    if (-not $zip) { throw "$dist has no complete install (no electron.exe, dist\version or path.txt: electron's install stopped early), and no $name is in electron's cache $cache to unpack." }
    $Log.WriteLine("electron: $dist is not a complete install; unpacking $($zip.FullName) with tar.exe")
    $pathTxt = Join-Path $pkgDir 'path.txt'
    if (Test-Path -LiteralPath $pathTxt) { [IO.File]::Delete($pathTxt) }
    $tmp = Join-Path $pkgDir 'dist.unpacking'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    try {
        [void][IO.Directory]::CreateDirectory($tmp)
        $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
        $code = Invoke-SetupCommand "`"$tar`" -xf `"$($zip.FullName)`" -C `"$tmp`"" $Worktree $Log $TimeoutSeconds
        if ($code -ne 0) { throw "tar.exe exited with $code unpacking $($zip.FullName)." }
        if (-not (Test-Path -LiteralPath (Join-Path $tmp 'electron.exe') -PathType Leaf)) { throw "unpacked $($zip.FullName), but it has no electron.exe." }
        # install.js moves a zip's electron.d.ts up next to package.json.
        $dts = Join-Path $tmp 'electron.d.ts'
        if (Test-Path -LiteralPath $dts) { Move-Item -LiteralPath $dts -Destination (Join-Path $pkgDir 'electron.d.ts') -Force }
        if (Test-Path -LiteralPath $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }
        [IO.Directory]::Move($tmp, $dist)
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
    [IO.File]::WriteAllText($pathTxt, 'electron.exe', $script:WtUtf8NoBom)
    return [pscustomobject]@{ unpacked = $zip.FullName; skipped = $false }
}

function Invoke-WorktreeSetup {
    # Contract E. Gets a new worktree ready to run, from the project's manifest
    # dev\.claude-custom\worktree-setup.json: {"copy": [paths relative to dev\],
    # "run": [commands]}. Every copy entry is checked first (inside dev\ and the
    # worktree, no link on the way, present in dev\). Then the copies, merged
    # file by file (Copy-SetupItem), then the commands in order via cmd /c in
    # the worktree, stopping at the first non-zero exit or timeout, then
    # Repair-ElectronDist. Output goes to <git-dir>\claude-setup.log. No
    # manifest: nothing to do.
    param([Parameter(Mandatory)][string]$Path, [int]$CommandTimeoutSeconds = 1800)
    $ErrorActionPreference = 'Stop'
    $full = (Resolve-Path -LiteralPath $Path).Path.TrimEnd('\')
    $container = Get-ProjectContainer $full
    if (-not $container) { throw "$full isn't in the worktree layout (no dev\ folder)." }
    $dev = Join-Path $container 'dev'
    if (Test-SamePath $full $dev) { throw "$full is dev itself; setup copies from dev\ into a new worktree." }
    $r = Invoke-GitRaw $full @('rev-parse', '--show-toplevel')
    $top = if ($r.exit -eq 0) { [IO.Path]::GetFullPath($r.out.Trim()).TrimEnd('\') } else { $null }
    # git prints the real path (junction followed); $full keeps the caller's spelling.
    if (-not (Test-SamePath $top $full)) { throw "$full isn't the top folder of a worktree." }
    $result = [ordered]@{ path = $full; manifest = $false; copied = @(); kept = @(); ran = @(); electronUnpacked = $null; electronSkipped = $false; log = $null }
    $manifestPath = Join-Path $dev '.claude-custom\worktree-setup.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return [pscustomobject]$result }
    $result.manifest = $true
    $m = Read-SetupManifest $manifestPath
    $copies = @(foreach ($c in $m.copy) {
        $src = Resolve-SetupCopyPath $c $dev
        $dst = Resolve-SetupCopyPath $c $full
        Assert-NoLinkOnPath $dev $src $c
        Assert-NoLinkOnPath $full $dst $c
        if (-not (Test-Path -LiteralPath $src)) { throw "copy: '$c' doesn't exist in $dev." }
        Assert-NoLinks $src $c
        [pscustomobject]@{ name = $c; src = $src; dst = $dst }
    })
    $result.log = Join-Path (Get-WorktreeGitDir $full) 'claude-setup.log'
    $fs = New-Object IO.FileStream($result.log, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
    $log = New-Object IO.StreamWriter($fs, $script:WtUtf8NoBom)
    $log.AutoFlush = $true
    try {
        $log.WriteLine("setup of $full, $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
        $copied = New-Object System.Collections.ArrayList; $kept = New-Object System.Collections.ArrayList; $ran = New-Object System.Collections.ArrayList
        foreach ($c in $copies) {
            $files = New-Object System.Collections.ArrayList
            try { Copy-SetupItem $c.src $c.dst $files }
            catch { throw "copy: '$($c.name)' failed: $($_.Exception.Message) (log: $($result.log))" }
            if ($files.Count) { [void]$copied.Add($c.name); $log.WriteLine("copied $($c.name) ($($files.Count) file(s))") }
            else { [void]$kept.Add($c.name); $log.WriteLine("kept   $($c.name)") }
        }
        foreach ($cmd in $m.run) {
            $log.WriteLine("> $cmd")
            try { $code = Invoke-SetupCommand $cmd $full $log $CommandTimeoutSeconds }
            catch { throw "run: '$cmd' $($_.Exception.Message) (output in $($result.log))." }
            if ($code -ne 0) { throw "run: '$cmd' exited with $code (output in $($result.log))." }
            [void]$ran.Add($cmd)
        }
        try {
            $e = Repair-ElectronDist -Worktree $full -Log $log -TimeoutSeconds $CommandTimeoutSeconds
            $result.electronUnpacked = $e.unpacked; $result.electronSkipped = $e.skipped
        } catch { throw "electron: $($_.Exception.Message) (log: $($result.log))" }
        $log.WriteLine('done')
        $result.copied = $copied.ToArray(); $result.kept = $kept.ToArray(); $result.ran = $ran.ToArray()
    } catch {
        try { $log.WriteLine("FAILED: $($_.Exception.Message)") } catch { }
        throw
    } finally { $log.Dispose() }
    return [pscustomobject]$result
}

function Get-ReviewStatus {
    # Latest report per reviewer for a branch, with its verdict text.
    # Reports: ~/.claude/reviews/<project>/<YYYY-MM-DD>-<branch-slug>-<reviewer>[-r<N>].md
    # "Latest" is (date, round), date first: rounds restart each day, so yesterday's
    # -r2 must not outrank today's fresh review.
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Branch,
          [string]$ReviewsRoot = (Join-Path $env:USERPROFILE '.claude\reviews'))
    $dir = Join-Path $ReviewsRoot $Repo
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    $slug = [regex]::Escape((Get-WorktreeDirName $Branch))
    $reports = foreach ($f in (Get-ChildItem -LiteralPath $dir -File -Filter '*.md')) {
        # gordo (El Gordo, trial) and vladimir (manual) joined the cast 2026-10-10; claude-custom's host/review-reports.js keeps the same list.
        $m = [regex]::Match($f.Name, "^(\d{4}-\d{2}-\d{2})-$slug-(dexter|miguel|mortimer|gordo|vladimir)(?:-r(\d+))?\.md$")
        if (-not $m.Success) { continue }
        [pscustomobject]@{
            reviewer = $m.Groups[2].Value; date = $m.Groups[1].Value
            round = $(if ($m.Groups[3].Success) { [int]$m.Groups[3].Value } else { 1 })
            file = $f.FullName
        }
    }
    # ISO dates sort correctly as text; round is an int. Newest (date, round) per reviewer wins,
    # independent of the order the directory lists files in.
    $latest = @($reports | Sort-Object date, round | Group-Object reviewer | ForEach-Object { $_.Group[-1] })
    return @($latest | Sort-Object reviewer | ForEach-Object {
        $_ | Add-Member -NotePropertyName verdict -NotePropertyValue (Get-ReportVerdict $_.file) -PassThru
    })
}

function Get-ReportVerdict([string]$Path) {
    # Best effort only -- report formats vary, so /merged reads the findings
    # table too. Handles '## Verdict: **X**', '## Verdict' + a later line,
    # '**Verdict: X**' at line start, and 'Veredicto'.
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $m = [regex]::Match($lines[$i], '^(?:#{1,3}\s*|\*\*)Vere?dict(?:o)?\s*:?\s*(.*)$')
        if (-not $m.Success) { continue }
        $v = $m.Groups[1].Value
        if (-not ($v -replace '\*', '').Trim()) { for ($j = $i + 1; $j -lt $lines.Count; $j++) { if ($lines[$j].Trim()) { $v = $lines[$j]; break } } }
        return ($v -replace '\*', '').Trim()
    }
    return '(no verdict line: read the report)'
}
