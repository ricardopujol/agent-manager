<#
.SYNOPSIS
    Phase 0: back repos up to GitHub before any migration. Dry run by default
    (it does `git fetch`, which only moves remote-tracking refs). -Apply first
    zips every uncommitted and untracked file of every worktree
    (<name>-worktrees-<stamp>.zip: STATUS.txt with any NOT CAPTURED gaps,
    staged.patch, unstaged.patch, files\) after writing a git bundle of every
    ref, then pushes each branch that is new or ahead of
    origin plus tags, verifies against ls-remote, and zips documentation\
    (gitignored, so GitHub never has it). Branches only behind origin are
    already safe and left alone; a diverged branch stops the repo
    ('needs-decision') before anything is pushed. -CreateRemote also
    creates a private repo (after a history-wide secret scan) when there is no
    origin. Never commits, stashes or touches a working tree. Exit code = number
    of repos that didn't end 'verified' (or 'planned' on a dry run); a local
    stash ('verified-except-stash') or a detached worktree holding commits no
    branch contains ('needs-decision') counts as not done.
.EXAMPLE
    & "C:\Users\you\.claude\skills\worktree\scripts\backup-project.ps1" -Repo C:\Users\you\VibeCode\music-pipeline -CreateRemote
#>
param(
    [Parameter(Mandatory)][string[]]$Repo, [switch]$Apply, [switch]$CreateRemote,
    # Exact values Ricardo reviewed and cleared (never whole commits, never a
    # generic marker, 20+ chars, case-sensitive): other values still block.
    [string[]]$AllowSecretValue = @(),
    # Diverged branches Ricardo reviewed, as 'repo:branch@commit': that repo's
    # branch at that tip is not pushed but kept in the bundle.
    [string[]]$AcceptDiverged = @()
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Migration.ps1')
$bad = 0
foreach ($r in $Repo) {
    try { $x = Invoke-Backup -Repo $r -Apply:$Apply -CreateRemote:$CreateRemote -AllowSecretValue $AllowSecretValue -AcceptDiverged $AcceptDiverged }
    catch { $x = [pscustomobject]@{ repo = $r; status = 'error'; unpushed = @(); detail = @($_.Exception.Message) } }
    "== $($x.repo): $($x.status)"
    if (@($x.unpushed).Count) { "   to push ($(@($x.unpushed).Count)): $(@($x.unpushed) -join ', ')" }
    if (@($x.behind).Count) { "   behind origin, already safe ($(@($x.behind).Count)): $(@($x.behind) -join ', ')" }
    @($x.detail) | ForEach-Object { "   $_" }
    if (@('verified', 'planned') -notcontains $x.status) { $bad++ }
}
exit $bad
