#!/usr/bin/env node
'use strict';
/**
 * PreToolUse hook (matcher `*`) for the routing eval (scripts/routing-eval.ps1).
 * Every tool call a headless `claude -p` child makes is appended as one JSON
 * line, {tool_name, tool_input}, to the file named in $ROUTING_EVAL_LOG.
 *
 * Only the read-only Read, Glob, Grep and ToolSearch run. Every other call
 * (Skill, Agent, Task, Bash, PowerShell, Write, Edit, NotebookEdit, WebFetch,
 * WebSearch, every mcp__*, and anything not named here) is refused with exit 2,
 * so a routed /merged or /bedtime is recorded, never executed. That refusal is
 * what makes the eval safe in any permission mode (Ricardo's global default is
 * auto; bypassPermissions was probed too).
 *
 * The two refusals say different things. A routing call (Skill, Agent, Task)
 * is the answer the eval wants, so the session is told to stop. Any other call
 * is usually a look-around for "this diff" in an empty folder; telling it to
 * stop there ended the session before it routed (the first baseline's 10
 * misses), so it's told to carry on without the output instead.
 *
 * Fails CLOSED: an unreadable input, a missing $ROUTING_EVAL_LOG or a log
 * that can't be written refuses the call, whatever tool it is.
 */
const fs = require('fs');

const ALLOWED = new Set(['Read', 'Glob', 'Grep', 'ToolSearch']);
const ROUTING = new Set(['Skill', 'Agent', 'Task']);
const STOP = 'routing eval: call recorded, not executed; stop here';
const CARRY_ON = (tool) => `routing eval: ${tool} isn't available in this eval; carry on as you would without its output`;

function decide(toolName) {
  if (ALLOWED.has(toolName)) return { allow: true };
  return { allow: false, reason: ROUTING.has(toolName) ? STOP : CARRY_ON(toolName) };
}

function main() {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (d) => { raw += d; });
  process.stdin.on('end', () => {
    try {
      const input = JSON.parse(raw.replace(/^\uFEFF/, ''));   // a BOM from a PowerShell pipe
      const log = process.env.ROUTING_EVAL_LOG;
      if (!log) throw new Error('ROUTING_EVAL_LOG is not set');
      const line = JSON.stringify({ tool_name: input.tool_name, tool_input: input.tool_input || {} });
      fs.appendFileSync(log, line + '\n', 'utf8');
      const r = decide(input.tool_name);
      if (!r.allow) {
        process.stderr.write(r.reason + '\n');
        process.exitCode = 2;
        return;
      }
      process.exitCode = 0;
    } catch (err) {
      process.stderr.write(`routing eval: refused after an error (${err && err.message}); stop here\n`);
      process.exitCode = 2;
    }
  });
}

if (require.main === module) main();
module.exports = { decide, ALLOWED, ROUTING };
