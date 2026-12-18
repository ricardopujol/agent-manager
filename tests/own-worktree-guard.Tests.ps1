# Pester 3.4 wrapper for skills/worktree/scripts/own-worktree-guard.test.js (node:test),
# so Invoke-Pester runs the guard's tests with the rest of the suite (PR #13, Miguel #5).
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$test = Join-Path $here '..\skills\worktree\scripts\own-worktree-guard.test.js'

Describe 'own-worktree-guard' {
    It 'passes its node:test suite' {
        $out = & node --test $test 2>&1 | Out-String
        $LASTEXITCODE | Should Be 0
        $out | Should Match 'fail 0'
    }
}
