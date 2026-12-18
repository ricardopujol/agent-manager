# agent-manager

This is a snapshot of my Claude Code library: the agents, skills and commands I use every day. On my portfolio it's called Agent Manager.

The live library sits in a private repo that syncs with my `~/.claude/` folder on every edit. Now and then I export it here by hand. The export copies only the folders meant to be public, swaps my user folder and a few private project names for neutral ones, and scans the result. If the scan finds a client name, an e-mail, a key or a private path, nothing gets published. So this repo moves in big steps, one commit per export, and it's always a little behind what I'm running.

The agents were written for me, so you'll still find my name and my own rules all through them. I'd copy the pieces you like rather than install the lot and forget about it.

## What's inside

- 42 agents in `agents/`, one Markdown file each. Most have a name and a job. Dexter (`logic-reviewer`) tries to break the logic of a diff. Miguel (`code-reviewer`) reviews quality. Mortimer (`mutation-tester`) checks whether the tests would notice a bug. Paris (`agent-organizer`) splits big jobs across the others. Nova (`agent-creator`) writes new agents.
- 121 retired agents in `agents-archive/`. I retired them in October because I'd never used them.
- 71 skills in `skills/`, one folder each with a `SKILL.md`. Some are short checklists (`/tdd`, `/brainstorming`, `/writing-plans`). Others ship scripts: `/worktree` sets up one git worktree per branch, `/sync-docs` keeps a project's build log short and current, and `/pause` parks every open session before I shut the laptop.
- 2 commands in `commands/`.
- Reference folders in `references/` that one agent reads when it needs them: an ffmpeg toolbox, a security-audit method, UI checklists, social media platform specs.
- `scripts/` for the sync, the routing eval and a token audit. `scripts-global/heavy-lock.ps1` stops two heavy jobs from running at the same time.
- `tests/` for the scripts: Pester for PowerShell, `node --test` for the hooks.

A desktop app I built draws a portrait for each agent. The app and the portraits live in another repo.

## Does the routing work?

Claude picks a skill or an agent from its `description:` line, so I test those lines. `tests/routing/` sends a list of phrases to a headless Claude session over my real setup and records the first skill or agent it calls.

On 22 Oct 2026 the list had 37 phrases, and each ran three times: 104 of 111 runs picked the expected skill or agent (93.7%). One phrase missed every time: "send this diff to Miguel", with no diff in the folder for Claude to see. That run cost 43.26 USD, so I don't run it often. It also only measures my setup. With your own `CLAUDE.md` and plugins the numbers will be different.

## How my sync works

In my private repo, a PostToolUse hook (`scripts/hook-sync-agent.ps1`) fires whenever Claude writes or edits a `.md` file under `~/.claude/agents/`, `skills/` or `commands/`. It copies the file into the repo, commits that one file and pushes. A rule in my global `CLAUDE.md` then has Claude run `/align-agents`, which compares the two agent folders and copies whichever copy is newer.

The hook is here so you can read it, but nothing installs it. If you wire it up, point `$repoBase` at the top of the script to your own clone, and use a repo you own: it pushes every edit.

## Quick start

You need Windows, Windows PowerShell 5.1, git and Claude Code. The tests also need Node 22.13 or newer (I run 26) and Pester 3.4 (Windows ships 3.4).

Try it in a throwaway home folder first, so nothing touches your real `~/.claude/`:

```powershell
git clone https://github.com/ricardopujol/agent-manager.git
cd agent-manager
Set-ExecutionPolicy -Scope Process Bypass
$env:USERPROFILE = "$env:TEMP\agent-manager-try"
.\scripts\sync-push.ps1
```

The `Set-ExecutionPolicy` line lets this one window run the repo's scripts, which Windows blocks by default. `sync-push.ps1` copies `agents/`, `skills/`, `commands/` and `references/` into `%TEMP%\agent-manager-try\.claude\`, and `scripts-global/` into its `scripts\` folder. Have a look in there, then close the window. Git and npm read `USERPROFILE` too, so they'd look in the wrong place if you kept going.

To install for real, open a new window in the repo folder and run the same thing without the `USERPROFILE` line. It overwrites files with the same name and never deletes anything, so back up `~/.claude/` first if you already have agents or skills with these names. Restart Claude Code after it runs.

To run the tests from the repo folder:

```powershell
npm ci
npm test
Import-Module Pester -RequiredVersion 3.4.0
Invoke-Pester -Script .\tests
```

`npm test` runs 239 Node tests in a few seconds. The Pester suite has 687 tests and took about 20 minutes on my laptop, so start it and go do something else. If you have Pester 5 installed, the `Import-Module` line matters: the tests are written for 3.4 and fail under 5. One test file sits outside both: `python -m pytest tests/test_token_audit.py`.

## Limits

- It's Windows only. The scripts are PowerShell 5.1, and the hooks expect Windows paths.
- It's written for me. 61 agent, skill and command files mention me by name, and 65 files have paths into a home folder (`C:\Users\you\...`) where my real one used to be. They point at my vault and my other repos, which you won't have. A search and replace on those paths gets you most of the way.
- Some skills need things you may not have. `/council` spends OpenRouter credit, `/tools` and `/reel` expect an Obsidian vault, and `/gpu-room` checks which of my laptops it's on.
- A few skills change things on your machine or your remotes when you run them, so read them first. `/pause` parks the uncommitted work of each lane of a repo as a `wip:` commit and pushes it. `/merged` merges the current PR and deletes its branch on `origin`. `/bedtime` merges PRs that passed their gate into `develop` overnight. The `/worktree` hook, if you wire it into `settings.json`, deletes the folders of finished worktrees. `skills/worktree/scripts/Migration.ps1` pushes branches and `--tags` to `origin`.
- `/tools` needs a project map. Copy `skills/tools/project-folders.example.json` to `project-folders.json` next to it and put your own folders in.
- The routing eval costs real money: about 14 USD for one pass of the set on Opus.
- The export renames a few private projects, so a handful of examples in the agents talk about "Project G" or "Project L". Those were real projects; the names are just hidden.

## Credits and licence

My own files are MIT, see `LICENSE`. A lot here started in other people's repos. The biggest are VoltAgent's subagent collection (most of the agents in the archive), itseffi's agentic-os (40 of the skills) and freshtechbro's claudedesignskills (7 skills). Those files keep their own licences. `THIRD_PARTY_NOTICES.md` lists every one with its upstream, its licence and its copyright line, and where an upstream shipped its own licence file, that file is here too, next to what it covers.
