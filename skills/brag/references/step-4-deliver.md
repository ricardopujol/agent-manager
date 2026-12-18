<!-- Adapted from skills/brag/references/step-4-deliver.md (v0.5.0) @ 669ab9286aa28b6c3ee30e75f181ee74319d012a (https://github.com/latent-spaces/brag), MIT License, Copyright (c) 2026 Shunit Haviv Hakimi. Adapted for Ricardo's pipeline 2026-10-25 (Hyperframes pinned to 0.8.198 with telemetry off, no preview server, music credit in the share copy, git status check); see agent-creator/provenance/absorbed.json. -->

# Step 4: Validate, render, and deliver

## Validate

Every `npx hyperframes` on this page is the pinned, env-prefixed call from `SKILL.md` → "Hyperframes: how every call is made". Written out once:

```bash
HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1 HYPERFRAMES_SKIP_SKILLS=1 npx hyperframes@0.8.198 check   # brag's single pre-render gate — fix every error it reports
```

Working directory for every call on this page: `<output-dir>/composition`. The Bash tool keeps its cwd between calls, so move there once at the start of this step (one plain `cd` on its own, not a `cd ...;` prefix on each command, which turns every call into a compound command that prompts). Before the first call, confirm `<output-dir>` resolves outside the project tree.

`0.8.198` is the version run on 2026-10-25; bumping it is an `/absorb --check-updates` decision, never a silent change. Expected network during `check`: the compiler fetches the Google Fonts the composition names (cached in `~\.cache\hyperframes\fonts\`); nothing else.

Fix all errors. `check` is brag's single pre-render gate — run it and fix everything it reports, including WCAG contrast failures (they gate as errors, not warnings). Each contrast finding carries a suggested compliant color, so apply it or adjust within the palette family and re-run `check` — most fixes need no screenshot. There is no per-element contrast escape hatch for real text; the only bypass is `check --no-contrast`, which skips the entire WCAG pass (all-or-nothing), not a way to accept one borderline element. For exact contrast thresholds, layout escape hatches, and reporting details, follow the current hyperframes-cli `check` guidance. `check`'s layout pass backstops the "keep all text readable" creative law — fix any reported overflow.

Read the contrast coverage too. If the composition has visible DOM text but reports `0/0 text checks` or zero elements checked, its contrast is unverified even if `check` prints "passed". Inspect the pinned `check --json` and the sampled frames to find what was skipped. If unsupported `oklch()` colors are the cause, convert the affected colors to equivalent sRGB hex or `rgb()` values, verify that the palette still matches, and rerun `check`. Continue only when the expected text is actually audited and the contrast findings are resolved; `--no-contrast` does not satisfy this gate.

For the visual gut-check before rendering, capture key frames and look at them (every scene settled, and mid-transition):

```bash
HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1 HYPERFRAMES_SKIP_SKILLS=1 npx hyperframes@0.8.198 snapshot   # PNG key frames
```

## No preview

Upstream runs `hyperframes preview` here and waits for the user at a localhost URL. **Skip it**: it starts a server and blocks the session. The stills from `snapshot` are the visual check, and Ricardo sees the rendered `brag.mp4`. If a preview server got started anyway, stop it by its own PID (never by process name) before going on.

## Render

```bash
HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1 HYPERFRAMES_SKIP_SKILLS=1 npx hyperframes@0.8.198 render --output ../brag.mp4
```

This outputs to `<output-dir>/brag.mp4` (one level up from the composition directory).

For a faster iteration render:
```bash
HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1 HYPERFRAMES_SKIP_SKILLS=1 npx hyperframes@0.8.198 render --quality draft --output ../brag.mp4
```

For final delivery:
```bash
HYPERFRAMES_NO_TELEMETRY=1 DO_NOT_TRACK=1 HYPERFRAMES_NO_UPDATE_CHECK=1 HYPERFRAMES_SKIP_SKILLS=1 npx hyperframes@0.8.198 render --quality delivery --output ../brag.mp4
```

## Pick the poster frame

The poster is the still shown before the video plays — the first thing anyone sees when it's idle or unplayed. Don't leave it to the raw first frame or an arbitrary timestamp; those land on fades, mid-transitions, blank intro backgrounds, or half-rendered text.

You built this composition, so you already know its strongest moment and exactly when it lands — the hook line, the hero reveal, or the final logo. Pick that beat at a **settled** point: text fully animated in, before it exits (the storyboard timings tell you the safe window). Then extract that one frame full-res with ffmpeg. From `<output-dir>/composition`:

```bash
# use the timestamp of your strongest settled beat, e.g. 3.2s
ffmpeg -ss 3.2 -i ../brag.mp4 -frames:v 1 -q:v 2 ../brag.jpg
```

Aim for a frame that's postable on its own (the "show the thing" law — any frozen frame should be shareable). If the pulled frame lands on a transition or mid-animation, nudge the timestamp a few tenths of a second and re-extract.

### Bake the poster as frame 0

A bare `.mp4` has no `poster` attribute — every player and platform picks its own idle thumbnail, and almost all of them grab **frame 0**. Slack, Twitter/X, and Discord regenerate thumbnails server-side and ignore embedded cover-art metadata, so the *only* reliable way to control the idle image everywhere is to make frame 0 *be* the poster.

Replace **only** the first frame's pixels with `brag.jpg`, leaving every other frame and all timing untouched — same duration, same frame count, audio copied through. At 30fps the poster shows for 1/30s before the intro rolls, so it's imperceptible on playback but it's what every thumbnail grabber sees. From `<output-dir>`:

```bash
ffmpeg -y -i brag.mp4 -i brag.jpg \
  -filter_complex "[0:v][1:v]overlay=0:0:enable='eq(n,0)'[v]" \
  -map "[v]" -map "0:a?" -c:v libx264 -crf 18 -preset slow -pix_fmt yuv420p \
  -c:a copy -movflags +faststart brag.poster.mp4 \
  && mv brag.poster.mp4 brag.mp4
```

The poster (`brag.jpg`) matches the video's dimensions because it was pulled from the same render, so the overlay lines up exactly. Keep `brag.jpg` alongside — it's the custom-thumbnail asset for platforms that accept an upload (Instagram, TikTok, YouTube, Facebook, and the LinkedIn post editor) and the `poster="brag.jpg"` image for any `<video>` that embeds the brag (a gallery card, the user's site).

## Write share copy

Write `<output-dir>/share-copy.txt`.

The share copy should be:
- One to three sentences max
- Postable as-is to Twitter/X, LinkedIn, or Discord
- Specific to the project — no generic "excited to share" language
- Tone-matched to the brag video
- Ending with the music credit whenever there's music: `Music: Sascha Ende, ende.app (CC BY 4.0)` for one of the ende.app tracks (CC BY requires it), `Music: Ricardo Pujol` for one of his own cues. No music, no credit line.

`share-copy.txt` is the canonical single caption. Do not put multi-platform variants, long launch notes, or Product Hunt copy in this file.

If variants are useful, write them to a separate optional file:

```text
<output-dir>/share-copy-variants.md
```

### Share copy by tone

**`default`:**
```
Made [App Name]. It's [what it does, in the project's own absurd terms].
[The best line from the product.]
```

**`polished`:**
```
Introducing [App Name]: [clean one-liner from the site].
Built with [stack if notable].
```

**`yc-parody`:**
```
We built [App Name] to solve [problem stated completely seriously].
[Deadpan feature or stat.]
```

**`chaotic`:**
```
[ALL CAPS CLAIM].
[App Name] is [wildly overstated description].
Link below.
```

**`deadpan`:**
```
I made [App Name].
It [what it does].
```

**`cinematic`:**
```
[App Name].
[Tagline from the site, verbatim or lightly adapted.]
```

**`app-store`:**
```
[App Name] is now live.
[Feature 1], [Feature 2], and [Feature 3] — all in one place.
```

### Example: Taxi for Taxis

```
Every day, taxis carry us. But who carries the taxis?
Taxi for Taxis: the ride-hailing app for ride-hailing assets.
Available in 12 metros.
```

## Final output structure

After this step, `<output-dir>/` should contain:

```
<output-dir>/
  brag.mp4                — the rendered video
  brag.jpg                — the poster (best frame, for <video poster>)
  brag-plan.md            — the plan and storyboard
  composition-brief.md    — the Hyperframes handoff brief
  share-copy.txt          — the share caption
  composition/            — the Hyperframes project
    index.html
    ...
```

## Telling the user

Before telling Ricardo anything, run `git status --porcelain` in the source project and compare it with the one taken at the start of the run. They must match: `<output-dir>` is outside the project, so a difference means something wrote into it. Report it as a bug, don't tidy it.

After everything is done, tell Ricardo:
- Where the video is (`<output-dir>/brag.mp4`, as a full absolute path)
- Where the share copy is (full absolute path)
- One sentence on what the video does creatively
- That the project is untouched (the `git status` comparison)
- Optionally: offer to re-roll a scene, change tone, or try a different angle
