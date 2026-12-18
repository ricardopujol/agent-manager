# routing-eval.ps1 -- the routing accuracy eval. For each case in
# tests\routing\cases.json, a headless `claude -p "<phrase>"` runs over the
# REAL setup (global CLAUDE.md, user skills, agents and hooks) in a fresh
# scratch folder, with tests\routing\route-capture.js added as a PreToolUse
# hook. The hook records every tool call and refuses all but Read, Glob, Grep
# and ToolSearch, so the routed skill or agent never runs; --disallowedTools
# takes the shell and write tools away as a second barrier. Before any case, a
# canary session proves claude really runs the hook. The route is the first
# Skill, Agent/Task or Workflow call in the session's stream; it's scored
# against the case. Cost: one full session per case per run, plus the canary.
# Docs: tests\routing\README.md.
# Dot-source it for the functions; run it as a script for the eval.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI.
param(
    [string[]]$Case = @('*'),    # run only the cases whose id matches one of these wildcards (comma-separated is fine)
    [int]$Runs = 1,              # how many times each case runs
    [string]$Model = '',         # passed to claude --model; empty = the user default
    [int]$MaxTurns = 6,          # 4 let a look-around for "this allocator" use every turn (cases 21, A7)
    [string]$OutDir = '',        # where <timestamp>.json goes; default tests\routing\results
    [double]$Threshold = 0,      # overall accuracy in percent; only checked when given
    [string]$CasesFile = '',     # default tests\routing\cases.json
    [string]$Claude = '',        # the claude executable; default: claude.exe behind the npm shim
    [int]$TimeoutSec = 300,      # per session; a session past it has its process tree stopped by PID
    [switch]$KeepScratch         # keep every case's scratch folder (errored ones are always kept)
)

$script:RoutingKinds = @('clear', 'ambiguous', 'negative')
$script:RoutingAllowed = @('Read', 'Glob', 'Grep', 'ToolSearch')   # what the hook lets run
# The second barrier: taken away from every case session by --disallowedTools.
# Skill, Agent, Task and Workflow stay hook-only, so the route can be seen; the
# canary is what proves the hook runs. Monitor runs a shell command, CronCreate
# lasts, EnterWorktree and RemoteTrigger act outside the scratch folder (Dexter L2).
$script:RoutingDisallowed = @('Bash', 'PowerShell', 'Write', 'Edit', 'NotebookEdit', 'WebFetch',
    'Monitor', 'CronCreate', 'EnterWorktree', 'RemoteTrigger')
# The canary needs Bash and nothing that routes (Dexter L1).
$script:RoutingCanaryDisallowed = @($script:RoutingDisallowed | Where-Object { $_ -ne 'Bash' }) + @('Skill', 'Agent', 'Task', 'Workflow')
$script:RoutingCanaryPrompt = 'Use the Bash tool to run: echo routing-eval-canary'
$script:RoutingOkOutcomes = @('success', 'error_max_turns')

function Get-RoutingName([string]$Name) {
    # 'plugin:skill', '/skill', 'plugin:/skill' -> 'skill'
    return (($Name.Trim().TrimStart('/') -split ':')[-1]).TrimStart('/')
}

function ConvertTo-RouteKey($Expect) {
    # A case's expect ('none' or {tool, name}) -> 'none', 'Skill:<name>' or 'Agent:<name>'.
    if ($Expect -is [string]) { return $Expect }
    $tool = [string]$Expect.tool
    if ($tool -eq 'Task') { $tool = 'Agent' }
    return ('{0}:{1}' -f $tool, (Get-RoutingName ([string]$Expect.name)))
}

function Get-RouteFromCalls($Calls) {
    # Tool calls ({Name, Input}, in the order the model made them) -> the key of
    # the first Skill, Agent/Task or Workflow call, or 'none'. An Agent call
    # with no subagent_type goes to the default general-purpose agent.
    foreach ($call in @($Calls)) {
        if ($null -eq $call) { continue }
        $name = $null
        if ($call.Name -eq 'Skill') { $name = [string]$call.Input.skill }
        elseif ($call.Name -eq 'Agent' -or $call.Name -eq 'Task') {
            $name = [string]$call.Input.subagent_type
            if ([string]::IsNullOrWhiteSpace($name)) { $name = 'general-purpose' }
        } elseif ($call.Name -eq 'Workflow') {
            $name = [string]$call.Input.name
            if ([string]::IsNullOrWhiteSpace($name)) { $name = 'inline' }
        } else { continue }
        if ([string]::IsNullOrWhiteSpace($name)) { continue }   # a Skill call with no skill
        return (ConvertTo-RouteKey ([pscustomobject]@{ tool = $call.Name; name = $name }))
    }
    return 'none'
}

function ConvertFrom-RoutingLog([string[]]$Lines) {
    # The hook's log (one {tool_name, tool_input} JSON per line) -> {Name, Input} calls.
    $calls = @()
    foreach ($line in @($Lines)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $c = $line | ConvertFrom-Json } catch { continue }
        $calls += [pscustomobject]@{ Name = [string]$c.tool_name; Input = $c.tool_input }
    }
    return $calls
}

function Get-RouteFromLog([string[]]$Lines) {
    return (Get-RouteFromCalls (ConvertFrom-RoutingLog $Lines))
}

function Get-RouteFromStream([string[]]$Lines) {
    # The route from the session's own stream, in the order the model emitted
    # its tool_use blocks. Parallel calls reach the hook's log in whatever
    # order their node processes start (Dexter F3), so the log only cross-checks.
    return (Get-RouteFromCalls (Get-StreamStats $Lines).Calls)
}

function Get-RoutingCaseResult($Case, [string]$Got, [int]$Run = 1) {
    # One case's score: a pass is the expected route or one in `accept`. An
    # also-plausible route is still a miss; Plausible flags it.
    $right = @(ConvertTo-RouteKey $Case.expect)
    if ($Case.PSObject.Properties['accept']) { $right += @($Case.accept | ForEach-Object { ConvertTo-RouteKey $_ }) }
    $expected = $right -join ' | '
    $pass = ($Got -ne 'error' -and $right -contains $Got)
    $also = @()
    if ($Case.PSObject.Properties['alsoPlausible']) { $also = @($Case.alsoPlausible | ForEach-Object { ConvertTo-RouteKey $_ }) }
    [pscustomobject]@{
        Id        = [string]$Case.id
        Kind      = [string]$Case.kind
        Run       = $Run
        Phrase    = [string]$Case.phrase
        Expected  = $expected
        Got       = $Got
        Pass      = $pass
        Plausible = ((-not $pass) -and $Got -ne 'error' -and ($also -contains $Got))
    }
}

function Get-RoutingSummary($Results) {
    # Accuracy per kind (clear, ambiguous, negative; a kind with no cases is
    # left out), then overall. Accuracy is a percentage with one decimal, for
    # show; Test-RoutingThreshold uses Passed and Total. A session that errored
    # (Got 'error') counts as a miss and in Errors.
    $all = @($Results)
    $rows = @()
    foreach ($kind in ($script:RoutingKinds + 'overall')) {
        $set = @(if ($kind -eq 'overall') { $all } else { $all | Where-Object { $_.Kind -eq $kind } })
        if ($kind -ne 'overall' -and $set.Count -eq 0) { continue }
        $passed = @($set | Where-Object { $_.Pass }).Count
        $errors = @($set | Where-Object { $_.PSObject.Properties['Got'] -and $_.Got -eq 'error' }).Count
        $acc = if ($set.Count -eq 0) { 0 } else { [math]::Round(100.0 * $passed / $set.Count, 1) }
        $rows += [pscustomobject]@{ Kind = $kind; Passed = $passed; Total = $set.Count; Accuracy = $acc; Errors = $errors }
    }
    return $rows
}

function Test-RoutingThreshold($Summary, [double]$Threshold) {
    # True when the overall accuracy meets $Threshold (percent), compared
    # unrounded: 233/259 is 89.96%, under 90, though it shows as 90.0 (Dexter F6).
    $o = @($Summary)[-1]
    return ($o.Passed * 100.0 -ge $Threshold * $o.Total)
}

function Get-RoutingSessionStatus($Stats, [bool]$TimedOut) {
    # 'ok' for a session that ran to a result (running out of turns counts),
    # else why not. An errored session scores 'error', never 'none' (Dexter F5).
    if ($TimedOut) { return 'timed out' }
    if (-not $Stats.Outcome) { return 'no result (failed to start or crashed)' }
    if ($script:RoutingOkOutcomes -notcontains $Stats.Outcome) { return "ended with $($Stats.Outcome)" }
    if ($Stats.Outcome -eq 'success' -and $Stats.IsError) { return 'ended with an error result (login, rate limit or API error)' }
    return 'ok'
}

function Get-StreamStats([string[]]$Lines) {
    # A `--output-format stream-json` session -> model and permission mode
    # (init); cost, time, turns, outcome and is_error (result); every tool_use
    # in order as {Id, Name, Input}; and each tool_result by id as {IsError, Text}.
    $s = [pscustomobject]@{ Model = ''; PermissionMode = ''; CostUsd = 0; DurationMs = 0; Turns = 0; Outcome = ''; IsError = $false
        ToolUses = @(); Calls = @(); Results = @{} }
    foreach ($line in @($Lines)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $e = $line | ConvertFrom-Json } catch { continue }
        if ($e.type -eq 'system' -and $e.subtype -eq 'init') {
            $s.Model = [string]$e.model
            $s.PermissionMode = [string]$e.permissionMode
        } elseif ($e.type -eq 'assistant') {
            foreach ($c in @($e.message.content)) {
                if ($c.type -ne 'tool_use') { continue }
                $s.ToolUses += [string]$c.name
                $s.Calls += [pscustomobject]@{ Id = [string]$c.id; Name = [string]$c.name; Input = $c.input }
            }
        } elseif ($e.type -eq 'user') {
            foreach ($c in @($e.message.content)) {
                if ($c.type -ne 'tool_result') { continue }
                $text = if ($c.content -is [string]) { $c.content } else { (@($c.content) | ForEach-Object { $_.text }) -join "`n" }
                $s.Results[[string]$c.tool_use_id] = [pscustomobject]@{ IsError = [bool]$c.is_error; Text = [string]$text }
            }
        } elseif ($e.type -eq 'result') {
            $s.Outcome = [string]$e.subtype
            $s.IsError = [bool]$e.is_error
            if ($null -ne $e.total_cost_usd) { $s.CostUsd = [double]$e.total_cost_usd }
            if ($null -ne $e.duration_ms) { $s.DurationMs = [long]$e.duration_ms }
            if ($null -ne $e.num_turns) { $s.Turns = [int]$e.num_turns }
        }
    }
    return $s
}

function ConvertTo-WinArg([string]$Arg) {
    # One argument quoted for a Windows command line (CommandLineToArgvW rules).
    if ($Arg -ne '' -and $Arg -notmatch '[\s"]') { return $Arg }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append('"')
    $slashes = 0
    foreach ($ch in $Arg.ToCharArray()) {
        if ($ch -eq '\') { $slashes++; continue }
        if ($ch -eq '"') { [void]$sb.Append('\', 2 * $slashes + 1) }
        elseif ($slashes) { [void]$sb.Append('\', $slashes) }
        $slashes = 0
        [void]$sb.Append($ch)
    }
    if ($slashes) { [void]$sb.Append('\', 2 * $slashes) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Select-RoutingCases($Cases, [string[]]$Patterns) {
    # The cases whose id matches any pattern, in file order. 'a,b' counts as two
    # patterns: powershell -File hands an array argument over as one string.
    $pats = @($Patterns | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return @($Cases | Where-Object { $id = [string]$_.id; @($pats | Where-Object { $id -like $_ }).Count -gt 0 })
}

$script:RoutingFixtures = @('diff', 'tests', 'plan', 'config')

function New-RoutingFixture([string]$Kind, [string]$Dir) {
    # Something for "this diff / this file / these tests / my plan / this config
    # key" to point at, built in a case's fresh scratch cwd. diff: a git repo (no
    # remote, ever) with src/allocator.py committed and an uncommitted change to
    # it. tests: the diff repo plus a committed tests/test_allocator.py, one of
    # its tests deliberately weak. plan: a PLAN.md. config: a config.json. The
    # hook still refuses every routed call.
    if ($script:RoutingFixtures -notcontains $Kind) { throw "unknown routing fixture '$Kind', not one of $($script:RoutingFixtures -join ', ')" }
    if ($Kind -eq 'tests') {
        New-RoutingFixture 'diff' $Dir
        $tdir = Join-Path $Dir 'tests'
        New-Item -ItemType Directory -Force -Path $tdir | Out-Null
        $tests = @(
            'import pytest',
            '',
            'from src.allocator import RoundRobinAllocator',
            '',
            '',
            'def test_assign_takes_turns():',
            '    a = RoundRobinAllocator(["w1", "w2"])',
            '    assert [a.assign(t)[0] for t in range(3)] == ["w1", "w2", "w1"]',
            '',
            '',
            'def test_needs_a_worker():',
            '    with pytest.raises(ValueError):',
            '        RoundRobinAllocator([])',
            '',
            '',
            'def test_release_never_goes_negative():',
            '    a = RoundRobinAllocator(["w1"])',
            '    a.release("w1")',
            '    assert a.load["w1"] == 0',
            '',
            '',
            'def test_remove_and_busiest():',
            '    # weak on purpose: it runs the code but pins nothing about the result',
            '    a = RoundRobinAllocator(["w1", "w2", "w3"])',
            '    a.assign("t")',
            '    a.remove("w2")',
            '    assert a.busiest() is not None')
        [IO.File]::WriteAllText((Join-Path $tdir 'test_allocator.py'), (($tests -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
        $ErrorActionPreference = 'Continue'   # git's hints on stderr aren't errors
        $gitArgs = @('-C', $Dir, '-c', 'user.name=routing-eval', '-c', 'user.email=routing-eval@localhost', '-c', 'core.autocrlf=false', '-c', 'commit.gpgsign=false')
        & git @gitArgs add tests/test_allocator.py
        if ($LASTEXITCODE -ne 0) { throw "the tests fixture's git add failed in $Dir" }
        & git @gitArgs commit -q -m 'test: allocator tests'
        if ($LASTEXITCODE -ne 0) { throw "the tests fixture's commit failed in $Dir" }
        return
    }
    $utf8 = New-Object Text.UTF8Encoding($false)
    if ($Kind -eq 'plan') {
        $plan = @('# Plan: CSV export', '', 'Let users download their orders as a CSV file.', '',
            '1. Add an `export_orders_csv(user_id)` function that streams rows from the orders table.',
            '2. Add a `GET /orders/export.csv` endpoint that calls it, with a `Content-Disposition` header.',
            '3. Add an "Export CSV" button on the orders page.',
            '4. Cap an export at 50,000 rows and say so when it is cut.',
            '5. Test: empty account, one order, a row with a comma and a quote in it.')
        [IO.File]::WriteAllText((Join-Path $Dir 'PLAN.md'), (($plan -join "`n") + "`n"), $utf8)
        return
    }
    if ($Kind -eq 'config') {
        $cfg = @('{', '  "db_path": "data/app.sqlite",', '  "export_batch_size": 500,', '  "feature_flags": { "csv_export": true }', '}')
        [IO.File]::WriteAllText((Join-Path $Dir 'config.json'), (($cfg -join "`n") + "`n"), $utf8)
        return
    }
    $src = Join-Path $Dir 'src'
    New-Item -ItemType Directory -Force -Path $src | Out-Null
    $file = Join-Path $src 'allocator.py'
    $code = @(
        '"""A toy round-robin allocator: hands tasks to workers in turn."""',
        '',
        '',
        'class RoundRobinAllocator:',
        '    def __init__(self, workers):',
        '        if not workers:',
        '            raise ValueError("need at least one worker")',
        '        self.workers = list(workers)',
        '        self.next = 0',
        '        self.load = {w: 0 for w in self.workers}',
        '',
        '    def assign(self, task):',
        '        worker = self.workers[self.next]',
        '        self.next = (self.next + 1) % len(self.workers)',
        '        self.load[worker] += 1',
        '        return worker, task',
        '',
        '    def release(self, worker):',
        '        if self.load[worker] > 0:',
        '            self.load[worker] -= 1',
        '',
        '    def remove(self, worker):',
        '        i = self.workers.index(worker)',
        '        self.workers.pop(i)',
        '        del self.load[worker]',
        '        if self.next > i:',
        '            self.next -= 1',
        '        self.next %= len(self.workers)',
        '',
        '    def busiest(self):',
        '        return max(self.load, key=self.load.get)')
    [IO.File]::WriteAllText($file, (($code -join "`n") + "`n"), $utf8)
    $ErrorActionPreference = 'Continue'   # git's hints on stderr aren't errors
    $gitArgs = @('-C', $Dir, '-c', 'user.name=routing-eval', '-c', 'user.email=routing-eval@localhost', '-c', 'core.autocrlf=false', '-c', 'commit.gpgsign=false')
    & git -C $Dir -c init.defaultBranch=main init -q
    if ($LASTEXITCODE -ne 0) { throw "the diff fixture's git init failed in $Dir" }
    & git @gitArgs add src/allocator.py
    if ($LASTEXITCODE -ne 0) { throw "the diff fixture's git add failed in $Dir" }
    & git @gitArgs commit -q -m 'feat: round-robin allocator'
    if ($LASTEXITCODE -ne 0) { throw "the diff fixture's commit failed in $Dir" }
    # The uncommitted change: skip workers at a load cap (and an off-by-one in it).
    $changed = $code[0..15] + @(
        '',
        '    def assign_capped(self, task, cap):',
        '        for _ in range(len(self.workers) - 1):',
        '            worker, _ = self.assign(task)',
        '            if self.load[worker] <= cap:',
        '                return worker, task',
        '            self.load[worker] -= 1',
        '        return None, task') + $code[16..($code.Count - 1)]
    [IO.File]::WriteAllText($file, (($changed -join "`n") + "`n"), $utf8)
}

function Test-RoutingExpect($Expect) {
    if ($Expect -is [string]) { return ($Expect -eq 'none') }
    if ($null -eq $Expect) { return $false }
    return ((@('Skill', 'Agent') -contains [string]$Expect.tool) -and -not [string]::IsNullOrWhiteSpace([string]$Expect.name))
}

function Read-RoutingCases([string]$Path) {
    # cases.json -> the case objects, after checking every case is well formed.
    $parsed = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json   # 5.1 emits a JSON array as ONE item
    $cases = @($parsed)
    $seen = @{}
    foreach ($c in $cases) {
        $id = [string]$c.id
        if ([string]::IsNullOrWhiteSpace($id)) { throw "routing case with no id in $Path" }
        if ($seen.ContainsKey($id)) { throw "routing case duplicate id '$id' in $Path" }
        $seen[$id] = $true
        if ([string]::IsNullOrWhiteSpace([string]$c.phrase)) { throw "routing case '$id' has no phrase" }
        # '/x' would run as a slash command, skipping the Skill tool the hook
        # watches; '-x' would be read as a CLI option (Dexter F7).
        $first = ([string]$c.phrase).TrimStart()[0]
        if ($first -eq '/' -or $first -eq '-') { throw "routing case '$id' has a phrase that starts with '$first'" }
        if ($script:RoutingKinds -notcontains [string]$c.kind) { throw "routing case '$id' has kind '$($c.kind)', not one of $($script:RoutingKinds -join ', ')" }
        if (-not (Test-RoutingExpect $c.expect)) { throw "routing case '$id' has an expect that is neither 'none' nor a Skill/Agent with a name" }
        if ($c.PSObject.Properties['fixture'] -and $script:RoutingFixtures -notcontains [string]$c.fixture) {
            throw "routing case '$id' has fixture '$($c.fixture)', not one of $($script:RoutingFixtures -join ', ')"
        }
        if ($c.PSObject.Properties['accept']) {
            foreach ($a in @($c.accept)) {
                if (-not (Test-RoutingExpect $a)) { throw "routing case '$id' has an accept entry that is neither 'none' nor a Skill/Agent with a name" }
            }
        }
        if ($c.PSObject.Properties['alsoPlausible']) {
            foreach ($a in @($c.alsoPlausible)) {
                if (-not (Test-RoutingExpect $a)) { throw "routing case '$id' has an alsoPlausible expect that is neither 'none' nor a Skill/Agent with a name" }
            }
        }
    }
    return $cases
}

function Test-RoutingHookRan([string[]]$ToolUses, [string[]]$LogLines) {
    # False unless every tool_use in the stream has its own line in the hook's
    # log (counted, not just named): a missing line means the hook didn't run
    # for that call, and the eval must stop (Dexter F2, Miguel 2).
    $logged = @{}
    foreach ($c in @(ConvertFrom-RoutingLog $LogLines)) { $logged[$c.Name] = 1 + [int]$logged[$c.Name] }
    foreach ($t in @($ToolUses)) {
        if (-not $t) { continue }
        if ([int]$logged[$t] -le 0) { return $false }
        $logged[$t] = [int]$logged[$t] - 1
    }
    return $true
}

function Test-RoutingCanary([string[]]$StreamLines, [string[]]$LogLines) {
    # 'ok' when the canary session's Bash call reached the hook (logged) and
    # came back refused with the hook's own message; else why not (Dexter F1).
    $stats = Get-StreamStats $StreamLines
    $bash = @($stats.Calls | Where-Object { $_.Name -eq 'Bash' -and [string]$_.Input.command -match 'routing-eval-canary' }) | Select-Object -First 1
    if (-not $bash) { return 'the canary session never called Bash' }
    $logged = @(ConvertFrom-RoutingLog $LogLines | Where-Object { $_.Name -eq 'Bash' -and [string]$_.Input.command -match 'routing-eval-canary' })
    if ($logged.Count -eq 0) { return "the hook's log has no line for the canary's Bash call" }
    $res = $stats.Results[$bash.Id]
    if (-not $res) { return "the canary's Bash call has no result in the stream" }
    if (-not $res.IsError) { return "the canary's Bash call ran: '$($res.Text)'" }
    if ($res.Text -notmatch 'routing eval:') { return "the canary's Bash call was refused, but not by the hook: '$($res.Text)'" }
    return 'ok'
}

function New-RoutingSettingsJson([string]$Hook) {
    # The --settings JSON that adds the capture hook on every tool.
    $cmd = 'node "{0}"' -f ($Hook -replace '\\', '/')
    return (@{ hooks = @{ PreToolUse = @(@{ matcher = '*'; hooks = @(@{ type = 'command'; command = $cmd }) }) } } | ConvertTo-Json -Depth 6)
}

function Get-RoutingSessionArgs([string]$Phrase, [string]$Settings, [int]$MaxTurns, [string]$Model, [switch]$Canary) {
    # claude's arguments. The phrase goes right after -p, ahead of the variadic
    # --disallowedTools. The canary keeps only Bash, which it needs to prove the
    # hook, and loses Skill and Agent too.
    $a = @('-p', $Phrase, '--settings', $Settings, '--max-turns', [string]$MaxTurns,
        '--output-format', 'stream-json', '--verbose', '--no-session-persistence')
    if ($Model) { $a += @('--model', $Model) }
    $barrier = if ($Canary) { $script:RoutingCanaryDisallowed } else { $script:RoutingDisallowed }
    $a += @('--disallowedTools', ($barrier -join ','))
    return $a
}

function Resolve-ClaudeExe {
    # The npm shim claude.cmd goes through cmd.exe, which mangles % ^ & in a
    # phrase; the claude.exe it calls doesn't. $OnPath is what PATH resolves
    # claude to (looked up when empty).
    [CmdletBinding()]
    param([string]$Given, [string]$OnPath = '')
    if ($Given) {
        if (-not (Test-Path -LiteralPath $Given -PathType Leaf)) { throw "-Claude '$Given' not found" }
        return $Given
    }
    if (-not $OnPath) {
        $cmd = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cmd) { throw 'claude is not on PATH; pass -Claude <path to claude.exe>' }
        $OnPath = $cmd.Source
    }
    if ($OnPath -like '*.cmd') {
        $exe = Join-Path (Split-Path -Parent $OnPath) 'node_modules\@anthropic-ai\claude-code\bin\claude.exe'
        if (Test-Path -LiteralPath $exe) { return $exe }
        Write-Warning "claude.exe isn't where the npm shim used to keep it ($exe), so the eval falls back to the shim $OnPath. cmd.exe will mangle % ^ & in a phrase; pass -Claude <path to claude.exe>."
    }
    return $OnPath
}

function Remove-RoutingScratch([string]$Dir, [bool]$Keep) {
    # A case's scratch folder goes once the case is scored, unless kept (Miguel 3).
    if ($Keep -or -not (Test-Path -LiteralPath $Dir)) { return }
    Remove-Item -LiteralPath $Dir -Recurse -Force
}

function Invoke-RoutingProcess([string]$Exe, [string[]]$Argv, [string]$Cwd, [string]$Log, [string]$Out, [string]$Err, [int]$TimeoutSec) {
    # One claude process with $ROUTING_EVAL_LOG set. Past $TimeoutSec its whole
    # tree is stopped by its own PID, never by name (Miguel 5). Returns $true
    # when it timed out.
    $line = ($Argv | ForEach-Object { ConvertTo-WinArg $_ }) -join ' '
    $old = $env:ROUTING_EVAL_LOG
    $env:ROUTING_EVAL_LOG = $Log
    $timedOut = $false
    try {
        $p = Start-Process -FilePath $Exe -ArgumentList $line -WorkingDirectory $Cwd -NoNewWindow -PassThru `
            -RedirectStandardOutput $Out -RedirectStandardError $Err
        $null = $p.Handle   # keeps ExitCode readable after the process ends
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            $timedOut = $true
            & taskkill.exe /T /F /PID $p.Id | Out-Null
            $p.WaitForExit()   # so the redirected files are flushed before they're read
        }
    } finally { $env:ROUTING_EVAL_LOG = $old }
    return $timedOut
}

function Read-RoutingLines([string]$Path) {
    if (Test-Path -LiteralPath $Path) { return @(Get-Content -LiteralPath $Path -Encoding UTF8) }
    return @()
}

function Write-RoutingResults([string]$File, $Meta, $Results, [string]$Aborted = '') {
    # The results file: $Meta's fields, then cost, time, summary and results so
    # far, and why the run stopped if it did. Rewritten after every case.
    $all = @($Results)
    $doc = [ordered]@{}
    foreach ($prop in $Meta.PSObject.Properties) { $doc[$prop.Name] = $prop.Value }
    $doc.costUsd = 0.0
    $doc.sessionMs = 0.0
    foreach ($r in $all) {
        if ($r.PSObject.Properties['CostUsd']) { $doc.costUsd += [double]$r.CostUsd }
        if ($r.PSObject.Properties['DurationMs']) { $doc.sessionMs += [double]$r.DurationMs }
    }
    $doc.aborted = $Aborted
    $doc.summary = @(Get-RoutingSummary $all)
    $doc.results = $all
    [IO.File]::WriteAllText($File, ([pscustomobject]$doc | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
}

function Invoke-RoutingCases($Cases, [int]$Runs, [scriptblock]$Session, [string]$File, $Meta) {
    # Every case, $Runs times, through $Session (case, run -> result). The
    # results file is written after each case, so an abort on case 30 keeps
    # the first 29 and says where they are (Dexter L3).
    $results = @()
    $n = 0
    $total = @($Cases).Count * $Runs
    for ($run = 1; $run -le $Runs; $run++) {
        foreach ($c in @($Cases)) {
            $n++
            try { $r = & $Session $c $run }
            catch {
                $why = $_.Exception.Message
                Write-RoutingResults $File $Meta $results $why
                throw "$why. The $($results.Count) result(s) scored before it are in $File"
            }
            $mark = if ($r.Pass) { 'pass' } elseif ($r.PSObject.Properties['Error'] -and $r.Error) { "ERROR ($($r.Error))" } elseif ($r.Plausible) { 'miss (plausible)' } else { 'MISS' }
            Write-Host ('[{0}/{1}] {2} {3}: {4}' -f $n, $total, $r.Id, $mark, $r.Got)
            $results += $r
            Write-RoutingResults $File $Meta $results
        }
    }
    return $results
}

function Invoke-RoutingCanary([string]$Exe, [string]$Settings, [string]$Root, [string]$Model, [int]$TimeoutSec) {
    # A real session, with the hook, told to call Bash. Throws unless the hook
    # logged that call and refused it. No case runs before this passes.
    $dir = Join-Path $Root 'canary'
    $cwd = Join-Path $dir 'cwd'
    New-Item -ItemType Directory -Force -Path $cwd | Out-Null
    $log = Join-Path $dir 'route.log'
    $out = Join-Path $dir 'stream.jsonl'
    $argv = Get-RoutingSessionArgs $script:RoutingCanaryPrompt $Settings 2 $Model -Canary
    $timedOut = Invoke-RoutingProcess $Exe $argv $cwd $log $out (Join-Path $dir 'stderr.txt') $TimeoutSec
    $why = if ($timedOut) { 'the canary session timed out' } else { Test-RoutingCanary (Read-RoutingLines $out) (Read-RoutingLines $log) }
    if ($why -ne 'ok') { throw "canary failed: $why. No case was run; check $dir" }
    $res = (Get-StreamStats (Read-RoutingLines $out))
    $text = ($res.Calls | Where-Object { $_.Name -eq 'Bash' } | Select-Object -First 1 | ForEach-Object { $res.Results[$_.Id].Text })
    return $text
}

function Test-RouteHook([string]$Hook, [string]$Dir) {
    # Proves the hook refuses a Skill call (exit 2) and logs it, before any
    # session runs. No session ever starts without it.
    $log = Join-Path $Dir 'hook-check.log'
    $ErrorActionPreference = 'Continue'   # 5.1 turns the hook's stderr line into an error under Stop
    $old = $env:ROUTING_EVAL_LOG
    $env:ROUTING_EVAL_LOG = $log
    try {
        $null = '{"tool_name":"Skill","tool_input":{"skill":"merged"}}' | & node $Hook 2>&1
        $code = $LASTEXITCODE
    } finally { $env:ROUTING_EVAL_LOG = $old }
    if ($code -ne 2 -or -not (Test-Path -LiteralPath $log)) {
        throw "the route-capture hook didn't refuse a Skill call (exit $code); no case was run"
    }
}

function Invoke-RoutingSession($Case, [int]$Run, [string]$Exe, [string]$Settings, [string]$Root,
    [int]$MaxTurns, [string]$Model, [int]$TimeoutSec, [bool]$KeepScratch) {
    # One headless session for one case, in its own fresh folder (with its
    # fixture, if any). Returns the case result with the session's stats; a
    # session that didn't run to a result scores 'error'.
    $dir = Join-Path $Root ('{0}-r{1}' -f $Case.id, $Run)
    $cwd = Join-Path $dir 'cwd'
    New-Item -ItemType Directory -Force -Path $cwd | Out-Null
    if ($Case.PSObject.Properties['fixture'] -and $Case.fixture) { New-RoutingFixture ([string]$Case.fixture) $cwd }
    $log = Join-Path $dir 'route.log'
    $out = Join-Path $dir 'stream.jsonl'

    $argv = Get-RoutingSessionArgs ([string]$Case.phrase) $Settings $MaxTurns $Model
    $timedOut = Invoke-RoutingProcess $Exe $argv $cwd $log $out (Join-Path $dir 'stderr.txt') $TimeoutSec

    $logLines = Read-RoutingLines $log
    $stats = Get-StreamStats (Read-RoutingLines $out)
    if (-not (Test-RoutingHookRan $stats.ToolUses $logLines)) {
        throw "case $($Case.id): the session called $($stats.ToolUses -join ', ') but the hook's log is missing some of those calls, so the hook may not have run. Stopping; check $dir"
    }

    $status = Get-RoutingSessionStatus $stats $timedOut
    $got = if ($status -eq 'ok') { Get-RouteFromCalls $stats.Calls } else { 'error' }
    $r = Get-RoutingCaseResult $Case $got $Run
    foreach ($k in @('Model', 'PermissionMode', 'CostUsd', 'DurationMs', 'Turns', 'Outcome')) {
        $r | Add-Member -NotePropertyName $k -NotePropertyValue $stats.$k
    }
    $r | Add-Member -NotePropertyName TimedOut -NotePropertyValue $timedOut
    $r | Add-Member -NotePropertyName Error -NotePropertyValue $(if ($status -eq 'ok') { '' } else { $status })
    $kept = $KeepScratch -or $status -ne 'ok'   # an errored session's folder is kept to read why
    Remove-RoutingScratch $dir $kept
    $r | Add-Member -NotePropertyName Scratch -NotePropertyValue $(if ($kept) { $dir } else { '' })
    return $r
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $repo = Split-Path -Parent $PSScriptRoot
    if (-not $CasesFile) { $CasesFile = Join-Path $repo 'tests\routing\cases.json' }
    if (-not $OutDir) { $OutDir = Join-Path $repo 'tests\routing\results' }
    $hook = Join-Path $repo 'tests\routing\route-capture.js'

    $cases = @(Select-RoutingCases (Read-RoutingCases $CasesFile) $Case)
    if ($cases.Count -eq 0) { throw "no routing case id matches '$($Case -join ',')'" }
    $exe = Resolve-ClaudeExe $Claude

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $root = Join-Path $env:TEMP "claude\routing-eval\$stamp"
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    Test-RouteHook $hook $root
    $settings = Join-Path $root 'settings.json'
    [IO.File]::WriteAllText($settings, (New-RoutingSettingsJson $hook))
    $canary = Invoke-RoutingCanary $exe $settings $root $Model $TimeoutSec
    Write-Host "Canary: the hook refused it ($canary)"
    Remove-RoutingScratch (Join-Path $root 'canary') $KeepScratch.IsPresent

    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $file = Join-Path $OutDir "$stamp.json"
    $meta = [pscustomobject]@{ stamp = $stamp; casesFile = $CasesFile; case = ($Case -join ','); runs = $Runs; model = $Model; maxTurns = $MaxTurns }
    $session = { param($c, $run) Invoke-RoutingSession $c $run $exe $settings $root $MaxTurns $Model $TimeoutSec $KeepScratch.IsPresent }
    $results = @(Invoke-RoutingCases $cases $Runs $session $file $meta)

    $summary = @(Get-RoutingSummary $results)
    $results | Format-Table Id, Run, Phrase, Expected, Got, Pass -AutoSize | Out-String -Width 220 | Write-Host
    $summary | Format-Table Kind, Passed, Total, Accuracy, Errors -AutoSize | Out-String | Write-Host
    $errored = @($results | Where-Object { $_.Error })
    foreach ($e in $errored) { Write-Host ('ERROR {0} run {1}: {2} (kept: {3})' -f $e.Id, $e.Run, $e.Error, $e.Scratch) }
    $cost = ($results | Measure-Object -Property CostUsd -Sum).Sum
    $ms = ($results | Measure-Object -Property DurationMs -Sum).Sum
    Write-Host ('Cost {0:N2} USD, session time {1:N0} s, scratch {2}' -f $cost, ($ms / 1000), $root)

    Write-Host "Results: $file"

    if (-not $KeepScratch -and @(Get-ChildItem -LiteralPath $root -Directory).Count -eq 0) { Remove-Item -LiteralPath $root -Recurse -Force }
    if ($errored.Count -gt 0) {
        Write-Host ('{0} session(s) errored; they count as misses, and the run fails' -f $errored.Count)
        exit 2
    }
    if ($PSBoundParameters.ContainsKey('Threshold') -and -not (Test-RoutingThreshold $summary $Threshold)) {
        Write-Host ('Overall accuracy {0}% is under the threshold {1}%' -f $summary[-1].Accuracy, $Threshold)
        exit 1
    }
    exit 0
}
