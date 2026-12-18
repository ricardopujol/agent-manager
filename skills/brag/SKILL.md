---
name: brag
description: "Make a short launch clip of the current project with Hyperframes: '/brag', 'make a launch clip of this project', '20-second demo video for the site'. Reads the code, storyboards, composes and renders brag.mp4 with a poster and share copy. NOT for editing footage (that's Lukas's ffmpeg toolbox)."
argument-hint: "[--full] [--tone x] [--format vertical] [--music <path>] [--out <dir>]"
disable-model-invocation: true
---

<!-- Adapted from skills/brag/SKILL.md (v0.5.0) @ 669ab9286aa28b6c3ee30e75f181ee74319d012a (https://github.com/latent-spaces/brag), MIT License, Copyright (c) 2026 Shunit Haviv Hakimi. Adapted for Ricardo's pipeline 2026-10-25 (Hyperframes pinned to 0.8.198 with telemetry off, output outside the project, bundled music and SFX not vendored, slim by default); see agent-creator/provenance/absorbed.json. -->

# /brag

You built it. Now brag about it: a 15–25 second launch clip of the current project, rendered with Hyperframes, plus a poster frame and share copy. Narrow, opinionated, fun.

Ricardo types `/brag`; this skill never fires on its own (it runs `npx` and reads a whole project).

## Dispatch (must happen first)

Two workflows live in this folder:

- **slim** (`slim.md`): one file, no bundled assets. You build the whole video yourself with the tools already on the machine (Hyperframes included when it's the best tool).
- **full** (this file plus `references/`): the staged workflow. Inspect → plan → hand a brief to Hyperframes → check → render → deliver.

**`/brag` = slim unless `--full` (or "use the full brag") is in the invocation, or `--voice` is (slim doesn't narrate).** Upstream switches to slim only when the model is Opus 5.5; here that model check is advisory: whatever model you are, slim is the default and `--full` is the switch. Say which one you're running in one line, e.g. "Running /brag slim; say `--full` for the staged Hyperframes workflow."

Before reading anything in the project, parse the complete invocation. Flags or plain language both work (`/brag this. Make it feel like a ridiculous startup launch.`):

| Option | Values | Default |
|---|---|---|
| `--full` | flag | off (slim) |
| `--tone` | preset or freeform description | inferred |
| `--format` | `landscape`, `vertical`, `square` | `landscape` |
| `--duration` | seconds | auto (15–25 s) |
| `--music <path>` | an audio file on disk | none: no music bed, and the reply says so |
| `--no-sfx` | flag | SFX on when a local SFX source exists |
| `--title` | string | inferred from the project |
| `--voice` | flag | narration off; full workflow only |
| `--out <dir>` | directory | see *Output directory* |

Tone presets: `default`, `polished`, `yc-parody`, `chaotic`, `deadpan`, `cinematic`, `app-store`, or a creative direction such as "fake Series A launch from 2016", "museum exhibit", "overproduced mobile game ad". Freeform direction maps to the nearest preset for pacing and structure but stays in the plan and the brief as written.

**Music.** Upstream bundles five CC BY 4.0 tracks by Sascha Ende (ende.app). They aren't vendored; Ricardo plans to replace them with his own cues. Pass `--music <path>` to use any track. The five tracks' cue presets (beat grid and strong cues) *are* vendored under `<skill-dir>/assets/music/cues/`, so `--music <path to the same ende.app track>` still gets beat sync for free; any other track gets its beats from `hyperframes beats` at composition time (`references/audio.md`).

**Voice.** `--voice` enables narration for that run only, through Kokoro via the pinned Hyperframes CLI (`references/step-3-compose.md`). The CLI downloads the Kokoro model the first time: say so before running it. Never enable narration on your own.

## Output directory

**Never inside the project.** Upstream writes `brag-output/` into the project tree; here the project is read-only for the whole run.

- Default: `<project>\..\brag-out\<project-name>\`, where `<project>` is the folder `/brag` runs in and `<project-name>` is its repo's name. Flat repo `C:\Users\you\VibeCode\foo` → `C:\Users\you\VibeCode\brag-out\foo\`. Worktree layout `C:\Users\you\VibeCode\foo\dev` → `C:\Users\you\VibeCode\foo\brag-out\` (the layout folder already carries the name, so it isn't repeated).
- `--out <dir>` or a path Ricardo names wins over the default, with one check: resolve it to an absolute path and refuse it if it sits inside the project tree (say so and ask for another path, the project stays read-only).
- If the directory already exists and Ricardo didn't ask to overwrite, suffix a timestamp generated once at the start of the run (`brag-out\foo-2026-10-25-143022\`) and use it for every path in that run.
- Intermediates (frames, downloads, scripts, stems) go in `<output-dir>/work/` (slim) or `<output-dir>/_scripts/`, `_snaps/` (full).
- Take `git status --porcelain` in the project at the start and again at the end. The two must match; if they don't, something wrote into the project and that's a bug to report, not to tidy.

## Skill directory

`<skill-dir>` is the directory containing this `SKILL.md` (Claude Code prints it as "Base directory for this skill" when the skill loads; at runtime it's `~/.claude/skills/brag/`). Vendored here: `slim.md`, `references/`, and `assets/music/cues/` (presets only). Not vendored: music, SFX, `scripts/analyze_music_cues.py`. Nothing in this folder is executed.

## Hyperframes: how every call is made

These rules apply to every `npx hyperframes` in this skill, `slim.md` and the references. Where a reference shows a bare `npx hyperframes <cmd>`, read it as the pinned, env-prefixed form below.

1. **Pinned version.** Always `npx hyperframes@0.8.198 <cmd>`, the version run on 2026-10-25. Never `npx hyperframes` bare, never `@latest`, and never the scaffold's own `upgrade` advice. Bumping the pin is an `/absorb --check-updates` decision recorded in `provenance/absorbed.json`, never a silent change mid-run.
2. **Telemetry and update checks off.** Telemetry is on by default and `init` checks GitHub for skills otherwise. Prefix every call:

   ```bash
   HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1 HYPERFRAMES_SKIP_SKILLS=1 npx hyperframes@0.8.198 check
   ```

   Use the Bash tool for these calls so the env prefix and the command are one line (a PowerShell `$env:` chain is a compound command and prompts).
3. **Hyperframes skills come from the pinned package, never from `~/.claude/skills`.** Read `hyperframes`, `hyperframes-cli` and `media-use` from the npx cache: `<npm cache>\_npx\<hash>\node_modules\hyperframes\dist\skills\` (find it with `npm config get cache`, then the `_npx\*\node_modules\hyperframes\package.json` whose version is `0.8.198`; the hash changes whenever the npx cache is rebuilt, so look it up every run, never hard-code one). Don't install or copy them into `~/.claude/skills`. `hyperframes-registry` isn't in the package and pulls from GitHub raw: skip it and hand-write effects, transitions and titles.
4. **`media-use`'s `audio/scripts/extract-audio-data.py`** is ffmpeg + numpy with no network. Copy it into `<output-dir>/_scripts/` and run it there with `python -I` (never from inside the npx cache, never with the cache on `sys.path`).
5. **No `preview`.** `hyperframes preview` starts a server and waits; skip it and use `snapshot` stills instead. If one got started, stop it by its PID, never by process name.
6. **Expected network:** npx fetching the pinned package the first time, and the compiler fetching the Google Fonts a composition names (cached in `~\.cache\hyperframes\fonts\`). `publish` never runs. The package's transitive dependencies weren't audited for their own calls: if a call reports traffic to, or an error from, any host other than the npm registry and Google Fonts, stop and report it before continuing.

---

## Step 1: Inspect the project

**Read:** [references/step-1-inspect.md](references/step-1-inspect.md)

Scan the project directory and extract the information needed to plan the brag video. Read only; nothing is written into the project.

**Gate:** You can answer all 9 questions in the brag planning rubric.

---

## Step 2: Plan and storyboard

**Read:** [references/step-2-plan.md](references/step-2-plan.md)

Write `<output-dir>/brag-plan.md`. Answer the planning rubric. Commit to a creative angle. Write the beat-by-beat storyboard including scenes, text, timing, transitions, and SFX cues.

When music is selected, include a compact `Music cue guidance` section: read the track's cue preset from `<skill-dir>/assets/music/cues/` if there is one, otherwise note that cues will be detected at composition time (`references/audio.md`). Cue metadata is optional timing guidance only: story, readability, pacing, and product clarity stay primary.

**Gate:** `<output-dir>/brag-plan.md` exists with a full storyboard. Scene durations sum to 15–25 seconds.

---

## Step 3: Hand off to Hyperframes

**Read:** the Hyperframes skills from the pinned package (rule 3 above): `hyperframes` (contract, `references/format.md`, `references/motion.md`, `references/look.md`), `hyperframes-cli`, and `media-use` for audio. /brag is its own workflow: skip the `hyperframes` storyline step: don't read `references/types/*` or `references/story.md`, don't propose storylines, and don't write a `SPEC.md`. The brag plan and composition brief replace them, including the LOOK line `references/look.md` asks for. Also skip its `usage`, `history`, `feedback` and REVIEW.md steps; `check` is brag's gate. Do not route into its generic launch-video workflow.
**Read:** [references/step-3-compose.md](references/step-3-compose.md)
**Read:** [references/audio.md](references/audio.md)

Write the composition brief and use Hyperframes to create the video implementation in `<output-dir>/composition/`.

`/brag` owns the product angle, source material, storyboard, tone, format, audio selection, music cue guidance, and delivery expectations. Hyperframes owns the concrete composition structure, exact animation timing, animation mechanics, runtime choices, linting rules, and render workflow.

**Gate:** the pinned `check` passes with zero errors inside `<output-dir>/composition/` (the single browser gate before render; `hyperframes-cli` says what it audits).

---

## Step 4: Validate, render, and deliver

**Read:** [references/step-4-deliver.md](references/step-4-deliver.md)

Validate, render to `<output-dir>/brag.mp4`, pick the best poster frame into `<output-dir>/brag.jpg`, bake that poster as the video's frame 0 so it's the idle thumbnail everywhere, and write `<output-dir>/share-copy.txt`.

**Gate:** `<output-dir>/brag.mp4` exists. A best-frame poster `<output-dir>/brag.jpg` is picked (not an arbitrary frame) and baked as frame 0 of `brag.mp4`. Share copy is written, with its music credit. `git status --porcelain` in the project matches the start of the run.

---

## Music credit

Share copy always ends with the credit when a CC BY track is used: `Music: Sascha Ende, ende.app (CC BY 4.0)`. With one of Ricardo's own cues, credit him instead: `Music: Ricardo Pujol`. No music, no credit line.

---

## Tone system

Seven tone presets ship with `/brag`. Each changes scripting energy, pacing, typography personality, and transition style. Presets are defaults, not limits.

Full definitions: [references/tones.md](references/tones.md)

| Tone | Energy | One-liner |
|---|---|---|
| `default` | Playful, clean, postable | The good-vibes default |
| `polished` | Serious, elegant | For projects that are not jokes |
| `yc-parody` | Deadpan startup energy | Fake seriousness applied to absurd projects |
| `chaotic` | Fast, loud, aggressive | Over-the-top and unhinged |
| `deadpan` | Calm, dry, understated | The joke is that nothing is a joke |
| `cinematic` | Dramatic, trailer-scale | Big motion, bigger claims |
| `app-store` | Smooth, feature-card clean | Corporate but not boring |

Always allow a freeform creative direction to refine or override the preset.

---

## Creative laws

These apply to every brag video regardless of tone.

**Short.** 15–25 seconds. Not one second more without a reason. This holds whether or not narration is on; narration does not extend the window.

**Readable.** Keep the pace high through motion and cuts, never by flashing text. Every line a viewer must read holds long enough to read it (short label ~0.8s settled; a sentence ~0.3s per word). Fast-in, then hold; never fast-in, then gone.

**Specific.** The video must feel like it was made for this exact project, not any project.

**Show the thing.** At least one scene must display actual UI, copy, or a key visual from the product. No abstract filler.

**No generic SaaS language.** "Streamline your workflow" is banned. Use the project's actual copy and claims.

**The hook is everything.** The first 2 seconds determine whether someone keeps watching. Plan the hook before anything else.

**Funny earns its place.** Humor should come from the project's absurdity, not from trying to be funny.

**Nothing secret leaves the project.** No keys, tokens, hostnames, real user names or personal data in the plan, the video or the share copy (`references/step-1-inspect.md`).

**Pattern:**
```
Hook (2-3s) → Reveal (2-4s) → 2-3 sharp highlights (5-12s) → Punchline/outro (2-4s)
```

Adapt this. Not every project needs exactly 3 highlights. The pattern is a starting shape, not a template.
