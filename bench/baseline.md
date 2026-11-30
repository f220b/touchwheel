# Baseline (before any port or optimisation)

Measured 2026-11-30 with `bench/bench.sh` (driver: `bench/bench.swift`). Release build from
`scripts/build-app.sh`, Apple M2, 16 GB, macOS 27.2.1, on AC power. Binary: 3,672,544 bytes.
The installed copy in /Applications was running during both passes (it was not touched).

| Metric | Pass 1 | Pass 2 | Baseline (mean) |
|---|---|---|---|
| Cold start, launch → `isFinishedLaunching` (median of 5) | 103.6 ms | 114.2 ms | **109 ms** |
| Idle CPU, 60 s after 10 s settle (% of one core) | 0.73 % | 0.72 % | **0.73 %** |
| RSS after idle | 61.1 MB | 63.6 MB | **62.4 MB** |
| Physical footprint after idle | 14.4 MB | 14.4 MB | **14.4 MB** |
| Modifier press → wheel window on screen | — | — | **31.9 ms** median (18.0–51.1, 30 samples; measured later, on this build rebuilt from the pre-change backup. An earlier 10-sample run gave 25.3 ms) |
| 20 MP HEIC → JPG (median of 5) | 257 ms | 262 ms | **260 ms** |
| 1 min 1080p MOV → MP4 (median of 5) | 113 ms | 116 ms | **115 ms** |
| 30-page PDF → PNG (median of 5) | 773 ms | 770 ms | **772 ms** |

Raw runs (ms): cold start 77 104 116 116 99 / 77 117 112 114 115; HEIC 347 257 265 256 254 / 363 255 257 262 266;
MOV 129 102 112 113 120 / 116 107 116 111 122; PDF 805 820 759 765 773 / 825 775 770 758 760.

## Method and caveats

- **Fixtures** are generated deterministically by `bench fixtures` into `$TMPDIR/touchwheel-bench`:
  5472×3648 HEIC (q 0.9, gradient + noise, 13.1 MB); 1920×1080 30 fps H.264 MOV, 60 s, 12 Mbit/s, no audio
  (90 MB); 30-page Letter PDF with vector text and shapes (148 KB).
- **Conversions** call the app's real `Converter.convert` (the driver links the release `TouchWheelKit.o`),
  including temp-folder-then-move; each output is deleted after its run.
- **MOV → MP4 is a re-wrap**: H.264 fits MP4, so the app uses `AVAssetExportPresetPassthrough`. The 115 ms is
  container I/O, not encoding. A re-encode would need an HEVC/ProRes source, which the job spec didn't ask for.
- **Cold start** is not a cold-cache start (no `purge`, which needs sudo); the first run of each pass (77 ms)
  is the fastest, so the median is used. Spread between passes is ~10 %, larger than the 5 % regression bar;
  compare medians over several passes.
- **Endpoint for cold start** is LaunchServices' `isFinishedLaunching` (flips after
  `applicationDidFinishLaunching`, which creates the status item and starts the drag timer). The menu-bar item
  itself isn't measurable from outside: on macOS 27 it isn't a window owned by the app.
- **Idle CPU** is user+system CPU time from `proc_pid_rusage` over 60 s of wall time. The app polls at 60 Hz
  all the time (decisions.md D1), which is the whole idle cost.
- **Wheel latency**: `bench/bench.sh latency` watches the modifier keys and the app's popUpMenu-level (101)
  window; endpoint is the window being on screen, which is up to one frame before its first pixels.

## Re-run

```sh
bench/bench.sh            # RUNS=5 by default
bench/bench.sh latency    # then drag a file and press Shift while dragging, 10 times
```
