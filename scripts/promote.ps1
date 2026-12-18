<#
.SYNOPSIS
    Promote a reviewed skill from skills-for-review/ -> skills/<name>/SKILL.md.

.DESCRIPTION
    Takes a flat .md file from skills-for-review/, places it in the proper
    folder structure under skills/, and optionally deploys it to ~/.claude/skills/.

.PARAMETER Name
    Skill name (without .md extension). E.g. "brainstorming"

.PARAMETER Deploy
    If set, also runs sync-push for the skills directory after promoting.

.EXAMPLE
    .\scripts\promote.ps1 -Name brainstorming
    .\scripts\promote.ps1 -Name brainstorming -Deploy
#>

param(
    [Parameter(Mandatory)]
    [string]$Name,

    [switch]$Deploy
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent

$Src  = "$Root\skills-for-review\$Name.md"
$Dst  = "$Root\skills\$Name\SKILL.md"

if (-not (Test-Path $Src)) {
    Write-Error "Source not found: $Src"
    exit 1
}

$DstDir = Split-Path $Dst -Parent
if (-not (Test-Path $DstDir)) {
    New-Item -ItemType Directory -Force $DstDir | Out-Null
}

Copy-Item $Src $Dst -Force
Write-Host "Promoted: $Src -> $Dst"

if ($Deploy) {
    $Claude = "$env:USERPROFILE\.claude\skills\$Name"
    if (-not (Test-Path $Claude)) { New-Item -ItemType Directory -Force $Claude | Out-Null }
    Copy-Item $Dst $Claude -Force
    Write-Host "Deployed: $Dst -> $Claude\SKILL.md"
}

Write-Host ""
Write-Host "Next steps:"
Write-Host "  1. Review $Dst"
Write-Host "  2. Delete skills-for-review\$Name.md when satisfied"
Write-Host "  3. git add -A && git commit -m 'promote: $Name skill'"
if (-not $Deploy) {
    Write-Host "  4. Run .\scripts\sync-push.ps1 to deploy"
}
