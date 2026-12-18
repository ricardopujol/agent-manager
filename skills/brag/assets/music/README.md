<!-- Adapted from skills/brag/assets/music/README.md (v0.5.0) @ 669ab9286aa28b6c3ee30e75f181ee74319d012a (https://github.com/latent-spaces/brag), MIT License, Copyright (c) 2026 Shunit Haviv Hakimi. Adapted for Ricardo's pipeline 2026-10-25 (the MP3s aren't vendored, only their cue presets); see agent-creator/provenance/absorbed.json. -->

# Music

Upstream bundles five tracks here. **They aren't vendored**: they're binary, CC BY 4.0 (not MIT), and Ricardo plans to replace the music with his own cues. `/brag` takes the music as `--music <path>` instead.

What upstream ships, for reference (all from [ende.app](https://ende.app/en), "Happy Beats / Business Moves"):

- `happy-beats-business-moves-vol-1-by-ende-dot-app.mp3` (2:44)
- `happy-beats-business-moves-vol-9-by-ende-dot-app.mp3` (1:54)
- `happy-beats-business-moves-vol-10-by-ende-dot-app.mp3` (1:00)
- `happy-beats-business-moves-vol-11-by-ende-dot-app.mp3` (1:28)
- `happy-beats-business-moves-vol-12-by-ende-dot-app.mp3` (1:58)

## Cue presets (vendored)

`cues/` holds the beat and strong-cue metadata for those five tracks:

- `<track-stem>.music-cues.json`: full-track beat grid and strong cues (schema in `references/audio.md`).
- `<track-stem>.music-cues.md`: compact planning guidance for the first 20–25 seconds.

So `--music <path to the same ende.app track>` still gets beat sync without any analysis step. Upstream generated these with `skills/brag/scripts/analyze_music_cues.py` (librosa; not vendored, the presets cover it). For any other track, including Ricardo's own cues, `/brag` uses the pinned `hyperframes beats` at composition time, or continues without beat sync when that's unavailable.

The JSON files can't carry a comment header; this README is their attribution: same upstream path (`skills/brag/assets/music/cues/`), version, SHA and license as the line at the top of this file.

## License of the tracks

The tracks are "Happy Beats / Business Moves" (Vol. 1, 9, 10, 11, 12) by Sascha Ende ([ende.app](https://ende.app/en)), licensed under [CC BY 4.0](https://ende.app/en/standard-license). They're not covered by upstream's MIT license nor by this repo's. If one is used, the share copy ends with the credit: `Music: Sascha Ende, ende.app (CC BY 4.0)`.
