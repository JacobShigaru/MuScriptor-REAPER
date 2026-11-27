# muscriptor_worker

Small command-line wrapper around [DamRsn/muscriptor.cpp](https://github.com/DamRsn/muscriptor.cpp)
used by `MuScriptor.lua`. It loads a GGUF v1 MuScriptor model, transcribes one
16 kHz mono float WAV file, and writes an append-only note table that the REAPER
script imports.

The wrapper links the upstream `muscriptor_ggml` target. MuScriptor models are
not part of this repository; they are downloaded from
`DamRsn/muscriptor-gguf` by the REAPER script.

## Build

Requirements:

- CMake >= 3.24 and a C++23 compiler with `std::expected` (MSVC 19.3x / VS 2022,
  or a recent clang with a matching standard library).
- Git, because upstream pulls ggml with CMake `FetchContent`.
- Optional: Vulkan SDK (headers, loader and `glslc`) for GPU transcription.

```powershell
git clone https://github.com/DamRsn/muscriptor.cpp cpp-research/muscriptor.cpp
git -C cpp-research/muscriptor.cpp checkout 8589219cc3b584bce970f95aec2ec4a04e53b280

# CPU only, portable CPU variants:
cmake -S worker -B build-cpu -G Ninja -DCMAKE_BUILD_TYPE=Release `
  -DMUSCRIPTOR_VULKAN=OFF -DMUSCRIPTOR_NATIVE=OFF -DMUSCRIPTOR_CPU_VARIANTS=ON
cmake --build build-cpu --parallel

# CPU + Vulkan:
cmake -S worker -B build-vulkan -G Ninja -DCMAKE_BUILD_TYPE=Release `
  -DMUSCRIPTOR_VULKAN=ON -DMUSCRIPTOR_NATIVE=OFF -DMUSCRIPTOR_CPU_VARIANTS=ON
cmake --build build-vulkan --parallel
```

Run the commands from a VS 2022 developer shell, or set `CC`, `CXX` and `RC`.
The output is `build-cpu/muscriptor_worker.exe` (or
`build-vulkan/muscriptor_worker.exe`).

## CLI

```text
muscriptor_worker --list-devices
muscriptor_worker --audio input.wav --model muscriptor-medium-f16.gguf `
  --job-dir job-001 --device auto --threads 4 `
  --instruments acoustic_piano,drums
```

Options:

| Option | Meaning |
| --- | --- |
| `--device auto\|cpu\|NAME\|vulkan:N` | Backend or device. `auto` may fall back to CPU. |
| `--instruments a,b` | Exact MuScriptor instrument names; empty means auto. |
| `--threads N` | CPU threads. |
| `--lead-in SECONDS` | Lead-in inserted by the library (0..5, default 0.2). |
| `--no-lead-in` | Disable lead-in. |
| `--silence-db DBFS` | Silence gate threshold (default -60). |
| `--silence-min SECONDS` | Minimum silence duration (default 0.3). |
| `--silence-release SECONDS` | Release (default 0.1). |
| `--no-silence-gate` | Disable the silence gate. |

Input must be RIFF WAV, mono, 16000 Hz, IEEE float32 (format 3 or the matching
WAVE_FORMAT_EXTENSIBLE float GUID). `MuScriptor.lua` prepares it with ffmpeg.

## Files in `--job-dir`

| File | Purpose |
| --- | --- |
| `notes.tsv` | Append-only notes: `start\tend\tpitch\tprogram\tis_drum`. Seconds relative to the WAV start. |
| `progress.tsv` | Atomic progress snapshot: phase, progress, finalized watermark, note count, message. |
| `state.tsv` | Private checkpoint for pause/resume; do not edit. |
| `stdout.log`, `stderr.log` | Worker output captured by the REAPER launcher. |
| `done.marker` | Written by the launcher after exit code 0. |
| `pause.flag`, `cancel.flag` | Cooperative control flags (the GUI currently uses cancel only). |

Exit codes: `0` done, `1` error, `20` paused, `21` cancelled. The GUI polls
`progress.tsv` no faster than 5 Hz and waits for `done.marker`.

## Notes

- The upstream library does not report velocity. `MuScriptor.lua` assigns
  velocity (Basic Pitch / Transkun references or audio dynamics for drums).
- The wrapper is not a real-time component and holds the whole audio file,
  notes and model weights in memory.
- `--device` names are process-local; identical GPU names need `vulkan:N`.
- The upstream checkout is pinned in `docs/BUILD_WORKER.md` for reproducible
  releases.
