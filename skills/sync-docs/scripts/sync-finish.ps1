<#
.SYNOPSIS
    /sync-docs last step. Mirrors every doc (subfolders and handoffs included)
    into the Obsidian vault, skipping notes that are already current, then
    records the sync as complete and clears the running marker. Prints one
    summary line plus the notes it actually wrote or skipped.
.EXAMPLE
    & "C:\Users\you\.claude\skills\sync-docs\scripts\sync-finish.ps1" -ExtraTags python, audio
    & "C:\Users\you\.claude\skills\sync-docs\scripts\sync-finish.ps1" -Status shipped
    & "C:\Users\you\.claude\skills\sync-docs\scripts\sync-finish.ps1" -MirrorOnly
#>
param(
    [string]$ProjectRoot = '.',
    [ValidateSet('', 'active', 'paused', 'shipped', 'blocked')][string]$Status = '',
    [ValidatePattern('^[A-Za-z0-9_][A-Za-z0-9_/.\-]*$')][string[]]$ExtraTags = @(),
    [string]$VaultRoot = 'C:\Users\you\Obsidian-Vault\Tools\VibeCode',
    # Mirror only: don't record a completed sync. /handoff uses this so a doc
    # edited after the last checkpoint still shows up as changed next time.
    [switch]$MirrorOnly
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SyncDocs.ps1')
$root = Resolve-ProjectRoot -Path $ProjectRoot
if ($MirrorOnly) { $result = @(Sync-VaultMirror -ProjectRoot $root -VaultRoot $VaultRoot -Status $Status -ExtraTags $ExtraTags) }
else { $result = @(Complete-DocsSync -ProjectRoot $root -VaultRoot $VaultRoot -Status $Status -ExtraTags $ExtraTags) }
$shown = @($result | Where-Object { $_ -notlike 'unchanged *' })
"vault mirror: $(@($shown | Where-Object { $_ -notlike 'skipped *' }).Count) written, $($result.Count - $shown.Count) unchanged, $(@($shown | Where-Object { $_ -like 'skipped *' }).Count) skipped"
$shown | ForEach-Object { "  $_" }
