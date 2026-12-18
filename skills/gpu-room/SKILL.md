---
name: gpu-room
description: "Make room on the GPU before a heavy local job on Ricardo's machines, then launch it so it can be watched and stopped: check which machine it is, measure free VRAM against the job's known peak, unload Ollama models safely, list (never kill) other GPU users, stream logs, catch stalls, clean up orphaned child processes. Use before loading or running a local model or CUDA workload: ACE-Step, Whisper, Ollama, Stable Diffusion/ComfyUI, llama.cpp, vLLM, PyTorch inference or training, Demucs/stem separation. Triggers: 'run ACE-Step', 'load the model locally', 'transcribe with Whisper', 'generate locally', 'run it on the GPU', 'pause, we need the PC', or Claude about to launch a CUDA job. NOT for light GPU use (a browser, the desktop)."
---

# gpu-room

On Windows, a CUDA job that runs short of VRAM usually doesn't crash with out-of-memory. It spills into shared system memory and crawls. On 2026-11-10 an ACE-Step song that normally takes ~6 min hung for a full hour, timed out and made no audio, because Ollama was holding 2.6 GB. **Silence isn't progress:** the symptom is a stage taking many times longer than usual while the GPU shows busy. This skill measures first, makes room safely, and launches so a stall gets seen.

## 1. Know the machine

```powershell
$env:COMPUTERNAME
```

- **`LAPTOP-B`:** RTX 4070 Laptop, 8 GB VRAM (8188 MiB total, ~7.2 GB really usable). The same ceiling is in the music-pipeline memory note `gpu-8gb-vram-ceiling` (`C:\Users\you\.claude\projects\C--Users-you-VibeCode-music-pipeline-dev\memory\gpu-8gb-vram-ceiling.md`).
- **Anything else:** assume the third laptop, say so in one line, and read `C:\Users\you\VibeCode\laptop-sync\dev\machines\laptop-c.md` for its GPU and VRAM before going further. Specs for both are in `C:\Users\you\VibeCode\laptop-sync\dev\machines\`.

## 2. Measure the room before launching

One command per call, all read-only:

```
nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv
nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv
ollama ps
```

- The first gives free VRAM (total minus used).
- The second shows who's on the GPU. On Windows most rows say `[N/A]` for memory, so it tells you *who*, not *how much*.
- `ollama ps` shows any Ollama model held in VRAM, with its size and how long until it unloads.

Compare the free VRAM with the job's peak:

| Job | Settings | Peak VRAM | Measured | Note |
|---|---|---|---|---|
| ACE-Step 1.5 | turbo + 0.6B LM, CPU offload | 7,619 MiB | 2026-08 spike | Needs a nearly empty GPU on the second laptop |
| Wan 2.1 VACE 1.3B (diffusers) | 288×512, 17 frames, 30 steps, leaf group offload, umT5 on CPU fp32 | 1,495 MiB (torch allocator peak) | 2026-11-16, viral true-crime test | 3 min wall (38–88 s prompt encode on CPU, ~23 GB RAM); runs beside a busy desktop |

**Add a row whenever a job's peak gets measured** (step 7). A job with no row has an unknown peak: say so, and launch only on a nearly empty GPU.

**Launch only when free VRAM ≥ peak + ~300 MiB headroom.**

## 3. If there isn't room, make room the safe way

- **Ollama:** `ollama stop <model>` unloads a model. It's reversible, so do it and say so in one line. Description: `⚠️ Risk: an app using <model> loses it until it reloads — unloads <model> from VRAM.`
  - **If `ollama ps` shows it back within a few minutes,** something on the PC is calling it (2026-11-10: `llama3.2:3b`, 2.6 GB, kept reloading during an ACE-Step run). Don't relaunch into that. Find the caller (`Get-CimInstance Win32_Process` for processes whose command line mentions `ollama` or port `11434`), or ask Ricardo to close it.
- **Any other process on the GPU this session didn't start:** never stop it. List it for Ricardo (name and PID) and ask him to close it. This goes into the question batch if other work can go on meanwhile.
- **Never kill processes by name.** Only stop a process this session started, by its literal PID: `taskkill /PID <pid> /T /F`. The shell-guard hook blocks name-based kills and comma lists in `Stop-Process`.
- Re-measure (step 2) after making room. Don't launch until the headroom rule holds.

## 4. Launch it so it can be watched and stopped

- **Python 3.12** for GPU jobs (global rule). Local model installs live in `C:\Users\you\Repo\Repos\<name>` (e.g. `C:\Users\you\Repo\Repos\ace-step`).
- **Stream logs to files as it runs:** stdout and stderr redirected to files, with `python -u` or `PYTHONUNBUFFERED=1`. Never `capture_output`: a timeout or kill then leaves no logs at all.
- **Run it in the background** (`run_in_background`) and watch the log with `Monitor`, using a filter that matches progress **and** failure (`Traceback|out of memory|CUDA error|EOFError|Timeout|timed out|Error`), not only success.
- **Give each stage an expected time** (from the table's run, or the tool's docs) and say it before launch. **3× over it is a stall:** re-run step 2 (`nvidia-smi`, `ollama ps`) instead of waiting it out. Shared-memory spill looks like high GPU utilisation with little progress.

## 5. Stopping, timeouts and "pause, we need the PC"

- **Wrappers spawn children.** `uv run`, a launcher script or a subprocess timeout stops the parent and leaves the real Python on the GPU at 100%. After any stop or timeout:
  1. Find the orphans by command line: `Get-CimInstance Win32_Process` filtered on the job's script and config path (read-only).
  2. `taskkill /PID <pid> /T /F` for each one, one call per PID, only for processes this session's job started. Description: `⚠️ Risk: stops PID <pid> (<the job>) and its children; unsaved output from that run is lost —`.
  3. Confirm with `nvidia-smi --query-gpu=memory.used,memory.total --format=csv` that the VRAM came back.
- **When Ricardo says "pause, we need the PC":** stop everything this way, then record in the project's handoff brief (`<repo>\documentation\handoffs\CURRENT-<branch>.md`, full path in the reply) what finished, what didn't, and the exact resume command. Then say the GPU is free, with the measured free VRAM.

## 6. Shell rules (from `C:\Users\you\.claude\CLAUDE.md`)

- No `cd` prefixes, one command per call, plain command heads. Put the plain-language description on any call that might prompt.
- `⚠️ Risk` when stopping a process or unloading a model someone else's app uses.
- **Never install drivers, CUDA, PyTorch builds or other packages without asking** (`⚠️ Risk`); that goes in the question batch.

## 7. Report

- **Before launch, one line:** `GPU room: <free> MiB free of <total> on <machine>; <job> peaks at <peak> MiB; unloaded <model> (or nothing).`
- **After, one line:** the wall time per stage and the peak VRAM measured (sample `nvidia-smi` during the run). If the peak is new or different, add or update its row in step 2's table: edit `C:\Users\you\VibeCode\agent-creator\dev\skills\gpu-room\SKILL.md` and deploy it, or edit `C:\Users\you\.claude\skills\gpu-room\SKILL.md` and run `sync-pull.ps1`.

Write prose with contractions, give every file and folder as a full absolute path, and end the reply with the next step.
