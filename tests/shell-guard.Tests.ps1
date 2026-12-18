# Pester 3.4 wrapper for skills/worktree/scripts/shell-guard.test.js and
# shell-guard.property.test.js (node:test), so Invoke-Pester runs the shell guard's tests
# with the rest of the suite. The property tests need fast-check (`npm install` at the repo
# root); without it they report as skipped, not failed.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$table = Join-Path $here '..\skills\worktree\scripts\shell-guard.test.js'
$props = Join-Path $here '..\skills\worktree\scripts\shell-guard.property.test.js'

Describe 'shell-guard' {
    It 'passes its table tests (node:test)' {
        $out = & node --test --test-concurrency=2 $table 2>&1 | Out-String
        $LASTEXITCODE | Should Be 0
        $out | Should Match 'fail 0'
    }
    It 'passes its property tests (node:test, fast-check)' {
        $out = & node --test --test-concurrency=2 $props 2>&1 | Out-String
        $LASTEXITCODE | Should Be 0
        $out | Should Match 'fail 0'
    }
}
