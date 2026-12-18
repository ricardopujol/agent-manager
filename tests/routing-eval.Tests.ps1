# Pester 3.4 tests for scripts/routing-eval.ps1 (the routing accuracy eval) and
# its PreToolUse hook, tests/routing/route-capture.js. Offline: no claude runs.
# Run: Import-Module Pester -RequiredVersion 3.4.0; Invoke-Pester -Script .\tests\routing-eval.Tests.ps1
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here '..\scripts\routing-eval.ps1')
$hook = Join-Path $here 'routing\route-capture.js'
$casesFile = Join-Path $here 'routing\cases.json'

function Line([string]$Tool, [hashtable]$In = @{}) {
    (@{ tool_name = $Tool; tool_input = $In } | ConvertTo-Json -Compress)
}

function Case([string]$Id = 'c1', $Expect = 'none', [string]$Kind = 'clear', $Also = $null) {
    $c = [pscustomobject]@{ id = $Id; phrase = "phrase $Id"; expect = $Expect; kind = $Kind }
    if ($null -ne $Also) { $c | Add-Member -NotePropertyName alsoPlausible -NotePropertyValue $Also }
    $c
}

function Expect([string]$Tool, [string]$Name) { [pscustomobject]@{ tool = $Tool; name = $Name } }

function Use([string]$Id, [string]$Tool, [hashtable]$In = @{}) {
    # One stream-json assistant event holding one tool_use block.
    (@{ type = 'assistant'; message = @{ content = @(@{ type = 'tool_use'; id = $Id; name = $Tool; input = $In }) } } | ConvertTo-Json -Depth 6 -Compress)
}

function ToolResult([string]$Id, [bool]$IsError, [string]$Text) {
    (@{ type = 'user'; message = @{ content = @(@{ type = 'tool_result'; tool_use_id = $Id; is_error = $IsError; content = $Text }) } } | ConvertTo-Json -Depth 6 -Compress)
}

function Done([string]$Subtype = 'success', [bool]$IsError = $false) {
    (@{ type = 'result'; subtype = $Subtype; is_error = $IsError; num_turns = 1; total_cost_usd = 0.1; duration_ms = 10 } | ConvertTo-Json -Compress)
}

Describe 'Get-RouteFromLog' {
    It 'is none for an empty log' {
        Get-RouteFromLog @() | Should Be 'none'
    }
    It 'is none when only read-only tools were called' {
        Get-RouteFromLog @((Line 'Read' @{ file_path = 'x' }), (Line 'Grep' @{ pattern = 'y' })) | Should Be 'none'
    }
    It 'takes the skill of a Skill call' {
        Get-RouteFromLog @((Line 'Skill' @{ skill = 'checkpoint' })) | Should Be 'Skill:checkpoint'
    }
    It 'takes the subagent_type of an Agent call' {
        Get-RouteFromLog @((Line 'Agent' @{ subagent_type = 'code-reviewer'; prompt = 'p' })) | Should Be 'Agent:code-reviewer'
    }
    It 'scores a legacy Task call as an Agent call' {
        Get-RouteFromLog @((Line 'Task' @{ subagent_type = 'logic-reviewer' })) | Should Be 'Agent:logic-reviewer'
    }
    It 'keeps only the FIRST routing call' {
        $log = @((Line 'Read'), (Line 'Agent' @{ subagent_type = 'cedar' }), (Line 'Skill' @{ skill = 'brainstorming' }))
        Get-RouteFromLog $log | Should Be 'Agent:cedar'
    }
    It 'strips a plugin namespace' {
        Get-RouteFromLog @((Line 'Skill' @{ skill = 'anthropic-skills:docx' })) | Should Be 'Skill:docx'
        Get-RouteFromLog @((Line 'Agent' @{ subagent_type = 'plug:helper' })) | Should Be 'Agent:helper'
    }
    It 'ignores denied non-routing calls such as Bash' {
        Get-RouteFromLog @((Line 'Bash' @{ command = 'gh pr merge' })) | Should Be 'none'
    }
    It 'skips blank and unparseable lines' {
        Get-RouteFromLog @('', 'not json', (Line 'Skill' @{ skill = 'pause' })) | Should Be 'Skill:pause'
    }
    It 'skips a Skill call with no skill name' {
        Get-RouteFromLog @((Line 'Skill' @{}), (Line 'Skill' @{ skill = 'merged' })) | Should Be 'Skill:merged'
    }
    It 'scores an Agent call with no subagent_type as the default general-purpose agent (Dexter F4)' {
        Get-RouteFromLog @((Line 'Agent' @{ description = 'rename var'; prompt = 'p' })) | Should Be 'Agent:general-purpose'
    }
    It 'counts a Workflow call as a route (Dexter F4)' {
        Get-RouteFromLog @((Line 'Workflow' @{ script = 'x' })) | Should Match '^Workflow:'
    }
    It 'strips a leading slash from a skill name (Dexter F8)' {
        Get-RouteFromLog @((Line 'Skill' @{ skill = '/checkpoint' })) | Should Be 'Skill:checkpoint'
        Get-RouteFromLog @((Line 'Skill' @{ skill = 'plugin:/x' })) | Should Be 'Skill:x'
        Get-RouteFromLog @((Line 'Skill' @{ skill = '/plugin:x' })) | Should Be 'Skill:x'
    }
}

Describe 'Get-RouteFromStream (Dexter F3: the order is the model''s, not the log''s)' {
    It 'takes the first routing tool_use in the stream' {
        $two = @{ type = 'assistant'; message = @{ content = @(
            @{ type = 'tool_use'; id = 't2'; name = 'Agent'; input = @{ subagent_type = 'code-reviewer' } },
            @{ type = 'tool_use'; id = 't3'; name = 'Agent'; input = @{ subagent_type = 'logic-reviewer' } }) } } | ConvertTo-Json -Depth 6 -Compress
        Get-RouteFromStream @((Use 't1' 'Read' @{ file_path = 'x' }), $two) | Should Be 'Agent:code-reviewer'
    }
    It 'is none for a stream with no routing call' {
        Get-RouteFromStream @((Use 't1' 'Bash' @{ command = 'ls' }), (Done)) | Should Be 'none'
    }
}

Describe 'ConvertTo-RouteKey' {
    It 'keeps none' {
        ConvertTo-RouteKey 'none' | Should Be 'none'
    }
    It 'joins tool and name' {
        ConvertTo-RouteKey (Expect 'Skill' 'checkpoint') | Should Be 'Skill:checkpoint'
    }
    It 'reads Task as Agent and strips a namespace' {
        ConvertTo-RouteKey (Expect 'Task' 'x:code-reviewer') | Should Be 'Agent:code-reviewer'
    }
}

Describe 'Get-RoutingCaseResult' {
    It 'passes when the route matches' {
        $r = Get-RoutingCaseResult (Case 'c1' (Expect 'Skill' 'checkpoint')) 'Skill:checkpoint'
        $r.Pass | Should Be $true
        $r.Expected | Should Be 'Skill:checkpoint'
        $r.Plausible | Should Be $false
    }
    It 'misses when a different route fired' {
        (Get-RoutingCaseResult (Case 'c1' (Expect 'Skill' 'checkpoint')) 'Skill:bedtime').Pass | Should Be $false
    }
    It 'misses a skill expected under the agent tool of the same name' {
        (Get-RoutingCaseResult (Case 'c1' (Expect 'Agent' 'gordo')) 'Skill:gordo').Pass | Should Be $false
    }
    It 'passes a negative case that routed nowhere' {
        (Get-RoutingCaseResult (Case 'n1' 'none' 'negative') 'none').Pass | Should Be $true
    }
    It 'misses a negative case that routed somewhere' {
        (Get-RoutingCaseResult (Case 'n1' 'none' 'negative') 'Skill:gordo').Pass | Should Be $false
    }
    It 'scores an also-plausible route as a miss, and flags it' {
        $c = Case 'a2' (Expect 'Skill' 'checkpoint') 'ambiguous' @((Expect 'Skill' 'bedtime'), 'none')
        $r = Get-RoutingCaseResult $c 'Skill:bedtime'
        $r.Pass | Should Be $false
        $r.Plausible | Should Be $true
        (Get-RoutingCaseResult $c 'none').Plausible | Should Be $true
        (Get-RoutingCaseResult $c 'Skill:pause').Plausible | Should Be $false
    }
    It 'passes a route in the accept list, and only those (Ricardo 2026-10-22)' {
        $c = Case 'a1' 'none' 'ambiguous' @((Expect 'Agent' 'logic-reviewer'))
        $c | Add-Member -NotePropertyName accept -NotePropertyValue @((Expect 'Agent' 'code-reviewer'))
        (Get-RoutingCaseResult $c 'none').Pass | Should Be $true
        (Get-RoutingCaseResult $c 'Agent:code-reviewer').Pass | Should Be $true
        $r = Get-RoutingCaseResult $c 'Agent:logic-reviewer'
        $r.Pass | Should Be $false
        $r.Plausible | Should Be $true
        (Get-RoutingCaseResult $c 'Skill:checkpoint').Pass | Should Be $false
        (Get-RoutingCaseResult $c 'error').Pass | Should Be $false
    }
    It 'lists the accepted routes with the expected one' {
        $c = Case 'a1' 'none' 'ambiguous'
        $c | Add-Member -NotePropertyName accept -NotePropertyValue @((Expect 'Agent' 'code-reviewer'))
        (Get-RoutingCaseResult $c 'none').Expected | Should Be 'none | Agent:code-reviewer'
    }
    It 'never passes an errored session, even on a negative case (Dexter F5)' {
        $r = Get-RoutingCaseResult (Case 'n1' 'none' 'negative' @('none')) 'error'
        $r.Pass | Should Be $false
        $r.Plausible | Should Be $false
    }
    It 'carries id, kind, phrase and run' {
        $r = Get-RoutingCaseResult (Case 'c7' 'none' 'negative') 'none' 3
        $r.Id | Should Be 'c7'
        $r.Kind | Should Be 'negative'
        $r.Phrase | Should Be 'phrase c7'
        $r.Run | Should Be 3
    }
}

Describe 'Get-RoutingSummary' {
    $results = @(
        [pscustomobject]@{ Kind = 'clear'; Pass = $true },
        [pscustomobject]@{ Kind = 'clear'; Pass = $true },
        [pscustomobject]@{ Kind = 'clear'; Pass = $false },
        [pscustomobject]@{ Kind = 'ambiguous'; Pass = $false },
        [pscustomobject]@{ Kind = 'negative'; Pass = $true }
    )
    $s = @(Get-RoutingSummary $results)

    It 'gives clear, ambiguous, negative, then overall' {
        ($s | ForEach-Object { $_.Kind }) -join ',' | Should Be 'clear,ambiguous,negative,overall'
    }
    It 'counts passes and totals per kind' {
        $s[0].Passed | Should Be 2
        $s[0].Total | Should Be 3
        $s[3].Passed | Should Be 3
        $s[3].Total | Should Be 5
    }
    It 'gives accuracy as a percentage with one decimal' {
        $s[0].Accuracy | Should Be 66.7
        $s[1].Accuracy | Should Be 0
        $s[2].Accuracy | Should Be 100
        $s[3].Accuracy | Should Be 60
    }
    It 'leaves out a kind with no cases' {
        $only = @(Get-RoutingSummary @([pscustomobject]@{ Kind = 'clear'; Pass = $true }))
        ($only | ForEach-Object { $_.Kind }) -join ',' | Should Be 'clear,overall'
    }
    It 'counts errored sessions as misses and reports them (Dexter F5)' {
        $err = @([pscustomobject]@{ Kind = 'negative'; Pass = $false; Got = 'error' }, [pscustomobject]@{ Kind = 'negative'; Pass = $false; Got = 'error' })
        $e = @(Get-RoutingSummary $err)
        $e[0].Accuracy | Should Be 0
        $e[0].Errors | Should Be 2
        $e[1].Errors | Should Be 2
    }
    It 'is an empty overall for no results' {
        $none = @(Get-RoutingSummary @())
        $none.Count | Should Be 1
        $none[0].Total | Should Be 0
        $none[0].Accuracy | Should Be 0
    }
}

Describe 'Test-RoutingThreshold (Dexter F6)' {
    It 'compares the unrounded accuracy: 233/259 is 89.96%, under 90' {
        $rows = @(1..259 | ForEach-Object { [pscustomobject]@{ Kind = 'clear'; Pass = ($_ -le 233) } })
        $s = @(Get-RoutingSummary $rows)
        $s[-1].Accuracy | Should Be 90
        Test-RoutingThreshold $s 90 | Should Be $false
    }
    It 'meets a threshold it reaches exactly' {
        $s = @(Get-RoutingSummary @([pscustomobject]@{ Kind = 'clear'; Pass = $true }, [pscustomobject]@{ Kind = 'clear'; Pass = $false }))
        Test-RoutingThreshold $s 50 | Should Be $true
    }
}

Describe 'Get-RoutingSessionStatus (Dexter F5, Miguel 1)' {
    function Stats([string]$Outcome, [bool]$IsError = $false) { [pscustomobject]@{ Outcome = $Outcome; IsError = $IsError } }
    It 'is ok for a successful session' {
        Get-RoutingSessionStatus (Stats 'success') $false | Should Be 'ok'
    }
    It 'is ok for a session that ran out of turns' {
        Get-RoutingSessionStatus (Stats 'error_max_turns' $true) $false | Should Be 'ok'
    }
    It 'is an error for a timed-out session' {
        Get-RoutingSessionStatus (Stats 'success') $true | Should Match 'timed out'
    }
    It 'is an error for a session with no result (failed to start, crashed)' {
        Get-RoutingSessionStatus (Stats '') $false | Should Match 'no result'
    }
    It 'is an error for a success that is_error (rate limit, login, API error)' {
        Get-RoutingSessionStatus (Stats 'success' $true) $false | Should Not Be 'ok'
    }
    It 'is an error for any other outcome' {
        Get-RoutingSessionStatus (Stats 'error_during_execution' $true) $false | Should Match 'error_during_execution'
    }
}

Describe 'Get-StreamStats' {
    It 'reads model and mode from init, and cost, time and turns from the result' {
        $lines = @(
            '{"type":"system","subtype":"init","model":"claude-opus-5-5","permissionMode":"auto"}',
            '{"type":"assistant","message":{"content":[]}}',
            'not json',
            '{"type":"result","subtype":"success","num_turns":2,"total_cost_usd":0.25,"duration_ms":6000}'
        )
        $s = Get-StreamStats $lines
        $s.Model | Should Be 'claude-opus-5-5'
        $s.PermissionMode | Should Be 'auto'
        $s.CostUsd | Should Be 0.25
        $s.DurationMs | Should Be 6000
        $s.Turns | Should Be 2
        $s.Outcome | Should Be 'success'
        $s.IsError | Should Be $false
    }
    It 'keeps tool_use ids, inputs and their results' {
        $s = Get-StreamStats @((Use 't1' 'Bash' @{ command = 'echo hi' }), (ToolResult 't1' $true 'routing eval: no'), (Done))
        $s.Calls[0].Name | Should Be 'Bash'
        $s.Calls[0].Input.command | Should Be 'echo hi'
        $s.Results['t1'].IsError | Should Be $true
        $s.Results['t1'].Text | Should Match 'routing eval'
    }
    It 'is zeros and blanks for an empty stream' {
        $s = Get-StreamStats @()
        $s.CostUsd | Should Be 0
        $s.Outcome | Should Be ''
    }
}

Describe 'Test-RoutingHookRan' {
    It 'is true when nothing was called' {
        Test-RoutingHookRan @() @() | Should Be $true
    }
    It 'is false when a tool ran that the hook never logged, even an allowed one (Dexter F2)' {
        Test-RoutingHookRan @('Read', 'Grep') @() | Should Be $false
    }
    It 'is false when one refused call is missing from a non-empty log (Dexter F2, Miguel 2)' {
        Test-RoutingHookRan @('Read', 'Skill') @((Line 'Read' @{})) | Should Be $false
    }
    It 'counts calls, not names: two Skill calls need two log lines' {
        Test-RoutingHookRan @('Skill', 'Skill') @((Line 'Skill' @{ skill = 'a' })) | Should Be $false
        Test-RoutingHookRan @('Skill', 'Skill') @((Line 'Skill' @{ skill = 'a' }), (Line 'Skill' @{ skill = 'b' })) | Should Be $true
    }
    It 'is false when a refused tool was called and the log is empty' {
        Test-RoutingHookRan @('Read', 'Skill') @('') | Should Be $false
    }
    It 'is true when a refused tool was called and the hook logged it' {
        Test-RoutingHookRan @('Skill') @((Line 'Skill' @{ skill = 'merged' })) | Should Be $true
    }
}

Describe 'Test-RoutingCanary (Dexter F1)' {
    $cmd = 'echo routing-eval-canary'
    It 'passes when the hook logged the Bash call and the stream shows it refused by the hook' {
        $stream = @((Use 't1' 'Bash' @{ command = $cmd }), (ToolResult 't1' $true "PreToolUse:Bash hook error: [node x]: routing eval: Bash isn't available in this eval; carry on"), (Done))
        Test-RoutingCanary $stream @((Line 'Bash' @{ command = $cmd })) | Should Be 'ok'
    }
    It 'fails when the hook logged nothing' {
        $stream = @((Use 't1' 'Bash' @{ command = $cmd }), (ToolResult 't1' $true 'routing eval: no'), (Done))
        Test-RoutingCanary $stream @() | Should Match 'log'
    }
    It 'fails when the call ran (a result that is not an error)' {
        $stream = @((Use 't1' 'Bash' @{ command = $cmd }), (ToolResult 't1' $false 'routing-eval-canary'), (Done))
        Test-RoutingCanary $stream @((Line 'Bash' @{ command = $cmd })) | Should Match 'ran'
    }
    It 'fails when the refusal is not the hook''s' {
        $stream = @((Use 't1' 'Bash' @{ command = $cmd }), (ToolResult 't1' $true 'Permission denied'), (Done))
        Test-RoutingCanary $stream @((Line 'Bash' @{ command = $cmd })) | Should Match 'hook'
    }
    It 'fails when the session never called Bash' {
        Test-RoutingCanary @((Done)) @() | Should Match 'never'
    }
}

Describe 'New-RoutingSettingsJson (Dexter F1)' {
    It 'adds the hook as a PreToolUse command on every tool' {
        $j = New-RoutingSettingsJson 'C:\a b\route-capture.js' | ConvertFrom-Json
        @($j.hooks.PreToolUse).Count | Should Be 1
        $j.hooks.PreToolUse[0].matcher | Should Be '*'
        $j.hooks.PreToolUse[0].hooks[0].type | Should Be 'command'
        $j.hooks.PreToolUse[0].hooks[0].command | Should Be 'node "C:/a b/route-capture.js"'
    }
}

Describe 'Get-RoutingSessionArgs' {
    It 'puts the phrase right after -p and adds the second barrier (Dexter F1, Miguel 2, 4)' {
        $a = @(Get-RoutingSessionArgs 'merge it' 'C:\s.json' 6 '')
        $a[0] | Should Be '-p'
        $a[1] | Should Be 'merge it'
        $i = [array]::IndexOf($a, '--disallowedTools')
        $i -gt 1 | Should Be $true
        $a[$i + 1] | Should Be 'Bash,PowerShell,Write,Edit,NotebookEdit,WebFetch,Monitor,CronCreate,EnterWorktree,RemoteTrigger'
        $a -contains '--no-session-persistence' | Should Be $true
        $a[[array]::IndexOf($a, '--max-turns') + 1] | Should Be '6'
        $a[[array]::IndexOf($a, '--settings') + 1] | Should Be 'C:\s.json'
        $a -contains '--model' | Should Be $false
    }
    It 'never lets Skill or Agent be disallowed: the hook has to see them' {
        $a = @(Get-RoutingSessionArgs 'x' 's' 6 '')
        $a[[array]::IndexOf($a, '--disallowedTools') + 1] | Should Not Match 'Skill|Agent|Task'
    }
    It 'adds --model when given' {
        $a = @(Get-RoutingSessionArgs 'x' 's' 6 'sonnet')
        $a[[array]::IndexOf($a, '--model') + 1] | Should Be 'sonnet'
    }
    It 'gives the canary every barrier but Bash, plus Skill and Agent (Dexter L1)' {
        $a = @(Get-RoutingSessionArgs 'x' 's' 2 '' -Canary)
        $list = $a[[array]::IndexOf($a, '--disallowedTools') + 1] -split ','
        $list -contains 'Bash' | Should Be $false
        foreach ($t in @('PowerShell', 'Write', 'Edit', 'NotebookEdit', 'WebFetch', 'Monitor', 'CronCreate', 'EnterWorktree', 'RemoteTrigger', 'Skill', 'Agent')) {
            $list -contains $t | Should Be $true
        }
        $a -contains '--no-session-persistence' | Should Be $true
    }
    It 'takes Monitor, CronCreate, EnterWorktree and RemoteTrigger from every case session (Dexter L2)' {
        foreach ($t in @('Monitor', 'CronCreate', 'EnterWorktree', 'RemoteTrigger')) {
            $script:RoutingDisallowed -contains $t | Should Be $true
        }
    }
}

Describe 'Invoke-RoutingCases (Dexter L3)' {
    $cases = @((Case '1' 'none' 'negative'), (Case '2' 'none' 'negative'), (Case '3' 'none' 'negative'))
    $meta = [pscustomobject]@{ stamp = 'test' }
    $ok = { param($c, $run) Get-RoutingCaseResult $c 'none' $run }

    It 'writes the results file as each case is scored' {
        $file = Join-Path $TestDrive 'r1.json'
        $probe = { param($c, $run) if ($c.id -eq '2') { $script:seenOnDisk = @((Get-Content $file -Raw | ConvertFrom-Json).results).Count }; Get-RoutingCaseResult $c 'none' $run }
        $r = @(Invoke-RoutingCases $cases 1 $probe $file $meta)
        $r.Count | Should Be 3
        $script:seenOnDisk | Should Be 1
        @((Get-Content $file -Raw | ConvertFrom-Json).results).Count | Should Be 3
    }
    It 'keeps what was scored when a later case aborts, and says where' {
        $file = Join-Path $TestDrive 'r2.json'
        $boom = { param($c, $run) if ($c.id -eq '2') { throw 'hook missing a call' }; Get-RoutingCaseResult $c 'none' $run }
        { Invoke-RoutingCases $cases 1 $boom $file $meta } | Should Throw $file
        $doc = Get-Content $file -Raw | ConvertFrom-Json
        @($doc.results).Count | Should Be 1
        $doc.results[0].Id | Should Be '1'
        $doc.aborted | Should Match 'hook missing a call'
    }
    It 'runs every case once per run' {
        $file = Join-Path $TestDrive 'r3.json'
        @(Invoke-RoutingCases $cases 2 $ok $file $meta).Count | Should Be 6
    }
}

Describe 'Resolve-ClaudeExe (Miguel 6)' {
    It 'returns the claude.exe behind an npm claude.cmd shim' {
        $d = Join-Path $TestDrive 'npm1'
        $bin = Join-Path $d 'node_modules\@anthropic-ai\claude-code\bin'
        New-Item -ItemType Directory -Force -Path $bin | Out-Null
        Set-Content (Join-Path $d 'claude.cmd') 'x'
        Set-Content (Join-Path $bin 'claude.exe') 'x'
        Resolve-ClaudeExe '' (Join-Path $d 'claude.cmd') | Should Be (Join-Path $bin 'claude.exe')
    }
    It 'warns when it has to fall back to the .cmd shim' {
        $d = Join-Path $TestDrive 'npm2'
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        Set-Content (Join-Path $d 'claude.cmd') 'x'
        $r = Resolve-ClaudeExe '' (Join-Path $d 'claude.cmd') -WarningVariable w -WarningAction SilentlyContinue
        $r | Should Be (Join-Path $d 'claude.cmd')
        ($w | Out-String) | Should Match 'shim'
    }
    It 'refuses a -Claude that does not exist' {
        { Resolve-ClaudeExe (Join-Path $TestDrive 'nope.exe') '' } | Should Throw 'not found'
    }
    It 'takes a -Claude that exists' {
        $f = Join-Path $TestDrive 'my-claude.exe'
        Set-Content $f 'x'
        Resolve-ClaudeExe $f '' | Should Be $f
    }
}

Describe 'Remove-RoutingScratch (Miguel 3)' {
    It 'deletes a case folder, git fixture included' {
        $d = Join-Path $TestDrive 'scratch1'
        $cwd = Join-Path $d 'cwd'
        New-Item -ItemType Directory -Force -Path $cwd | Out-Null
        New-RoutingFixture 'diff' $cwd
        Remove-RoutingScratch $d $false
        Test-Path $d | Should Be $false
    }
    It 'keeps it with -KeepScratch' {
        $d = Join-Path $TestDrive 'scratch2'
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        Remove-RoutingScratch $d $true
        Test-Path $d | Should Be $true
    }
}

Describe 'Select-RoutingCases' {
    $set = @((Case '1'), (Case '20'), (Case '21'), (Case 'A1'), (Case 'A7'), (Case 'N1'))
    It 'keeps every case for *' {
        @(Select-RoutingCases $set @('*')).Count | Should Be 6
    }
    It 'keeps the cases matching any of several patterns, in file order' {
        (@(Select-RoutingCases $set @('A7', '20', 'A1')) | ForEach-Object { $_.id }) -join ',' | Should Be '20,A1,A7'
    }
    It 'splits a comma-joined pattern, as powershell -File passes it' {
        (@(Select-RoutingCases $set @('21,N1')) | ForEach-Object { $_.id }) -join ',' | Should Be '21,N1'
    }
    It 'takes wildcards' {
        (@(Select-RoutingCases $set @('A*')) | ForEach-Object { $_.id }) -join ',' | Should Be 'A1,A7'
    }
}

Describe 'New-RoutingFixture' {
    function New-Dir {
        $d = Join-Path $TestDrive ('fx-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        New-Item -ItemType Directory -Path $d | Out-Null
        $d
    }
    It 'builds a diff: a git repo with one commit of src/allocator.py and an uncommitted change to it' {
        $d = New-Dir
        New-RoutingFixture 'diff' $d
        Test-Path (Join-Path $d 'src\allocator.py') | Should Be $true
        @(git -C $d log --oneline).Count | Should Be 1
        (git -C $d status --porcelain) | Should Be ' M src/allocator.py'
        (git -C $d diff --stat | Out-String) | Should Match 'allocator.py'
    }
    It 'never gives the diff fixture a remote' {
        $d = New-Dir
        New-RoutingFixture 'diff' $d
        @(git -C $d remote).Count | Should Be 0
    }
    It 'builds a plan: PLAN.md with five numbered steps for a CSV export' {
        $d = New-Dir
        New-RoutingFixture 'plan' $d
        $plan = Get-Content (Join-Path $d 'PLAN.md')
        ($plan -join "`n") | Should Match 'CSV export'
        @($plan | Where-Object { $_ -match '^\d+\. ' }).Count | Should Be 5
        Test-Path (Join-Path $d '.git') | Should Be $false
    }
    It 'builds a config: config.json that parses and has a key' {
        $d = New-Dir
        New-RoutingFixture 'config' $d
        $cfg = Get-Content (Join-Path $d 'config.json') -Raw | ConvertFrom-Json
        @($cfg.PSObject.Properties).Count -gt 0 | Should Be $true
    }
    It 'builds tests: the diff repo plus a committed tests/test_allocator.py with one weak test' {
        $d = New-Dir
        New-RoutingFixture 'tests' $d
        Test-Path (Join-Path $d 'src\allocator.py') | Should Be $true
        $t = Get-Content (Join-Path $d 'tests\test_allocator.py') -Raw
        ([regex]::Matches($t, '(?m)^def test_')).Count -ge 3 | Should Be $true
        $t | Should Match 'weak'
        @(git -C $d log --oneline).Count | Should Be 2
        (git -C $d ls-files) -contains 'tests/test_allocator.py' | Should Be $true
        @(git -C $d remote).Count | Should Be 0
    }
    It 'refuses an unknown fixture' {
        { New-RoutingFixture 'repo' (New-Dir) } | Should Throw 'fixture'
    }
}

Describe 'ConvertTo-WinArg' {
    It 'leaves a plain word alone' {
        ConvertTo-WinArg 'stream-json' | Should Be 'stream-json'
    }
    It 'quotes an argument with spaces' {
        ConvertTo-WinArg 'merge it now' | Should Be '"merge it now"'
    }
    It 'escapes an embedded quote' {
        ConvertTo-WinArg 'say "hi"' | Should Be '"say \"hi\""'
    }
    It 'doubles backslashes that end a quoted argument' {
        ConvertTo-WinArg 'C:\a b\' | Should Be '"C:\a b\\"'
    }
    It 'quotes an empty argument' {
        ConvertTo-WinArg '' | Should Be '""'
    }
}

Describe 'Read-RoutingCases' {
    function Write-Cases([string]$Json) {
        $p = Join-Path $TestDrive ('cases-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.json')
        [IO.File]::WriteAllText($p, $Json)
        $p
    }
    It 'reads the cases' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":"none","kind":"negative"}]'
        @(Read-RoutingCases $p).Count | Should Be 1
    }
    It 'refuses a duplicate id' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":"none","kind":"negative"},{"id":"1","phrase":"q","expect":"none","kind":"negative"}]'
        { Read-RoutingCases $p } | Should Throw 'duplicate id'
    }
    It 'refuses an unknown kind' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":"none","kind":"vague"}]'
        { Read-RoutingCases $p } | Should Throw 'kind'
    }
    It 'refuses an expect that is neither none nor Skill/Agent' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":{"tool":"Bash","name":"x"},"kind":"clear"}]'
        { Read-RoutingCases $p } | Should Throw 'expect'
    }
    It 'refuses an unknown fixture' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":"none","kind":"clear","fixture":"repo"}]'
        { Read-RoutingCases $p } | Should Throw 'fixture'
    }
    It 'accepts a known fixture' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":"none","kind":"clear","fixture":"diff"}]'
        @(Read-RoutingCases $p).Count | Should Be 1
    }
    It 'refuses a phrase that starts with / (a slash command skips the Skill tool, Dexter F7)' {
        $p = Write-Cases '[{"id":"1","phrase":"/bedtime","expect":"none","kind":"clear"}]'
        { Read-RoutingCases $p } | Should Throw 'starts with'
    }
    It 'refuses a phrase that starts with - (the CLI would read it as an option, Dexter F7)' {
        $p = Write-Cases '[{"id":"1","phrase":"-h what is this","expect":"none","kind":"clear"}]'
        { Read-RoutingCases $p } | Should Throw 'starts with'
    }
    It 'refuses an accept entry that is neither none nor a Skill/Agent' {
        $p = Write-Cases '[{"id":"1","phrase":"p","expect":"none","kind":"clear","accept":[{"tool":"Bash","name":"x"}]}]'
        { Read-RoutingCases $p } | Should Throw 'accept'
    }
    It 'gives A1 "check this" both a direct review and Miguel as right answers' {
        $a1 = @(Read-RoutingCases $casesFile | Where-Object { $_.id -eq 'A1' })[0]
        (Get-RoutingCaseResult $a1 'none').Pass | Should Be $true
        (Get-RoutingCaseResult $a1 'Agent:code-reviewer').Pass | Should Be $true
    }
    It 'gives A4 tests to point Mortimer at' {
        @(Read-RoutingCases $casesFile | Where-Object { $_.id -eq 'A4' })[0].fixture | Should Be 'tests'
    }
    It 'marks every ambiguous and negative case as confirmed by Ricardo' {
        foreach ($c in @(Read-RoutingCases $casesFile | Where-Object { $_.kind -ne 'clear' })) {
            [string]$c.confirmed | Should Match 'Ricardo 2026-10-22'
        }
    }
    It 'refuses a case with no phrase' {
        $p = Write-Cases '[{"id":"1","phrase":"","expect":"none","kind":"clear"}]'
        { Read-RoutingCases $p } | Should Throw 'phrase'
    }
    It 'reads a UTF-8 phrase intact' {
        $p = Join-Path $TestDrive 'utf8.json'
        $times = [string][char]0xD7
        [IO.File]::WriteAllText($p, "[{`"id`":`"N1`",`"phrase`":`"17 $times 23`",`"expect`":`"none`",`"kind`":`"negative`"}]", (New-Object Text.UTF8Encoding($false)))
        (Read-RoutingCases $p)[0].phrase | Should Be "17 $times 23"
    }
    It 'accepts the shipped case file, with at least one case of every kind (Miguel 9)' {
        $all = @(Read-RoutingCases $casesFile)
        foreach ($k in @('clear', 'ambiguous', 'negative')) {
            @($all | Where-Object { $_.kind -eq $k }).Count -gt 0 | Should Be $true
        }
    }
}

Describe 'route-capture.js' {
    function Invoke-Hook([string]$Stdin, [string]$Log) {
        $old = $env:ROUTING_EVAL_LOG
        $env:ROUTING_EVAL_LOG = $Log
        try {
            $err = $Stdin | & node $hook 2>&1 | Out-String
            [pscustomobject]@{ Exit = $LASTEXITCODE; Err = $err }
        } finally { $env:ROUTING_EVAL_LOG = $old }
    }
    $log = Join-Path $TestDrive 'hook.log'

    It 'refuses a Skill call with exit 2 and logs it' {
        $r = Invoke-Hook (Line 'Skill' @{ skill = 'merged' }) $log
        $r.Exit | Should Be 2
        $r.Err | Should Match 'not executed'
        (Get-Content $log -Tail 1) | Should Be '{"tool_name":"Skill","tool_input":{"skill":"merged"}}'
    }
    It 'tells a refused routing call to stop' {
        foreach ($t in @('Skill', 'Agent', 'Task')) {
            $r = Invoke-Hook (Line $t) $log
            $r.Exit | Should Be 2
            $r.Err | Should Match 'stop here'
        }
    }
    It 'tells a refused non-routing call to carry on, never to stop' {
        foreach ($t in @('Bash', 'PowerShell', 'Write', 'WebFetch', 'mcp__x__y', 'Artifact')) {
            $r = Invoke-Hook (Line $t) $log
            $r.Exit | Should Be 2
            $r.Err | Should Match "$t isn't available in this eval; carry on"
            $r.Err | Should Not Match 'stop'
        }
    }
    It 'refuses Agent, Bash, Write and mcp calls' {
        foreach ($t in @('Agent', 'Task', 'Bash', 'PowerShell', 'Write', 'Edit', 'NotebookEdit', 'WebFetch', 'WebSearch', 'mcp__x__y', 'Artifact')) {
            (Invoke-Hook (Line $t) $log).Exit | Should Be 2
        }
    }
    It 'lets Read, Glob, Grep and ToolSearch run, and logs them' {
        foreach ($t in @('Read', 'Glob', 'Grep', 'ToolSearch')) {
            (Invoke-Hook (Line $t) $log).Exit | Should Be 0
        }
        (Get-Content $log -Tail 1) | Should Match '"tool_name":"ToolSearch"'
    }
    It 'fails closed on unreadable input' {
        (Invoke-Hook 'not json' $log).Exit | Should Be 2
    }
    It 'fails closed with no log file set, even for Read' {
        (Invoke-Hook (Line 'Read') '').Exit | Should Be 2
    }
}
