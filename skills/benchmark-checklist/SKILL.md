---
name: benchmark-checklist
description: "Vet a measured number before you trust, report or act on it: a speedup, a regression, a throughput, a latency, a mutation score, an eval result. Explain the number (what limits it, what else it could be measuring), then the seven checks: limiter, tuning, physical limits, errors, repeatability, relevance, and whether the work actually happened. Use when you run a benchmark, report a speedup or regression, compare two options by a number, or hand Ricardo any performance figure. NOT for designing an experiment (/experiment-design) or auditing a decision gate (Esther)."
---

<!-- Adapted from pstack/skills/benchmark-checklist/SKILL.md and pstack/skills/principle-explain-the-number/SKILL.md @ d73344bee8cf22e53b9d5f4cf5749d38ba38c174 (https://github.com/cursor/plugins), MIT License, Copyright (c) 2026 Lauren Tan. Merged and adapted for Ricardo's pipeline 2026-10-10 (Cursor playbook references removed); see agent-creator/provenance/absorbed.json. -->

# Benchmark checklist

Use this when you produce a performance number: a PR's before and after, a regression claim, a tuning loop, a library or config choice, a mutation score, an eval result. Answer each question below with evidence from a run, not from a guess about the code.

For a quick ballpark Ricardo asked for, one run is enough. Still check questions 4 and 7, and say that it's one run. Skip the rest unless that run looks wrong. A choice between options is never a ballpark.

## Explain the number first

A measured number is a claim about a system. A run that went wrong still prints a plausible number: requests that failed, a cache that skipped the work, code that never ran, a side left on default settings, and run-to-run noise all produce results that look fine. If you can't say why the number isn't twice as good, you don't know what you measured.

- **Ask "why not double?"** Name the resource or code path that bounds the result (a core, a lock, the disk, the network, the load generator itself). Get it from a profile or system counters taken during a run, then map it to source. A guess from reading the code isn't a limiter.
- **List what else the number could be measuring, and rule out each one with evidence.** The usual suspects: errors, skipped or cached work, an untuned side, noise, a piece too small to matter end to end.
- **Keep the evidence with the number.** Run count, spread and limiter go in the notes or a linked file, so a reader can check the claim.

You skipped this when a number ships with no run count, no spread or no named limiter, or when the time saved is larger than the time the changed piece took.

## Before you run anything

- Write down the claim you expect to make, in the words you'd ship ("export is 30% faster at p50 on the 60k-row dataset"). The questions test that sentence.
- Read the measurement script. Note what it times, what it counts, and what it ignores.
- Check the machine's load and core count: on Windows `Get-CimInstance Win32_Processor | Select-Object NumberOfLogicalProcessors, LoadPercentage` (or Task Manager); on Linux `uptime` and `nproc`. If the machine is busy (a mutation run, Defender, an Electron probe), find out what's running. If you can't stop it, interleave the sides so both see the same noise, and say so in the report. Never kill a process by name to free the machine.

## The seven questions

1. **Why not double?** Name the limiter. Profile in a run you don't report, because profilers slow the work down (`node --cpu-prof`, `py-spy`, `perf`; CPU per process from Task Manager, `Get-Process`, `top` or `pidstat`; I/O wait; syscall counts with `strace -c` on Linux). Map the hot spot to source. Watch the load generator too: if it saturates first, you measured the load generator. If a change didn't move the number, the limiter explains why; find it before you call the change useless.
2. **Was it tuned?** Run every side the way production runs it: release builds, production flags and env, batching and transaction settings, connection pools, caches as warm or cold as production sees them, the same versions and data. If one side runs on defaults, you compared configurations, not implementations. A limiter that's a setting (a commit per row, a debug build, a missing index) means that side is untuned: tune it and measure again before you pick a winner. If you can't tune it, don't pick a winner from that run.
3. **Did it break limits?** Do the arithmetic. Compare bytes per second with disk and network bandwidth, and operations per second times the cost per operation with the cores you have. Compare the time saved with the time the changed piece took: removing a piece that takes 10% of the run makes the run at most about 11% faster. A result past a limit means the run measured something other than the work (a cache, a no-op, a bug).
4. **Did it error?** Count failures and non-success responses, and check that the outputs are correct, not just present. Rejections are often fast; timeouts and retries are slow. If the script doesn't count errors, add the count.
5. **Does it reproduce?** Run each side at least 5 times, alternating sides (A, B, A, B, …) so warmup, lazy initialisation, caches and drift don't favour one side. Report the median and the range. A gap smaller than the run-to-run variation is no measurable difference. When the call is close, use a rank-sum test or the harness's own statistics.
6. **Does it matter?** Next to any micro result, measure the end-to-end path a user waits on, with realistic data sizes and concurrency. Report the micro result as a share of the whole: a helper that takes 1% of a request makes the request at most 1% faster, however fast the helper gets.
7. **Did it even happen?** Confirm the work ran inside the timed region: the request reached the server, the rows were written, the bytes were read, the code used the result. Lazy code (generators nobody iterates, promises nobody awaits, results the JIT can discard) and timeouts all produce numbers for work that never happened.

## Report

- Lead with the verdict: faster, slower, no measurable difference, or inconclusive.
- Give the number with its unit, the run count, the range and the limiter. For example: "p50 41 ms → 33 ms, median of 7 runs per side, range 32 to 35 ms after, bound by JSON parsing on one core."
- Call it inconclusive when you claim a difference but can't name the limiter, when a side ran untuned, or when you couldn't check questions 4 and 7. Name the gap.
- A PR body carries one primary number. The runs, the range and the limiter evidence go in a notes file next to the probe (full path stated) or in the build log.

## Eval results and mutation scores

Same discipline, different suspects. For an eval: did every trial actually do the task, does the gap hold across trials and models, does the scenario matter. For a mutation score: what's in the denominator (function bodies only; constants and decorated members are invisible), which files produced no number (a missing number is a blocking finding, per the global CLAUDE.md), and whether the tree moved during the run.
