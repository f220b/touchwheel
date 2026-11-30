# Results: baseline vs after

Same machine, script and fixtures as `baseline.md` (Apple M2, macOS 27.2.1, `bench/bench.sh`, RUNS=5, two passes
each; the table shows the mean of the two pass medians). Changes measured: D45 (poll only while the button is down)
and D46 (parallel PDF page encoding) in decisions.md.

| Metric | Baseline | After | Change |
|---|---|---|---|
| Cold start (→ `isFinishedLaunching`) | 109 ms (104, 114) | 109 ms (110, 108) | 0 % (no change made; pass spread ±5 %) |
| Idle CPU, % of one core | 0.73 % | **0.00 %** | **−100 %** (D45) |
| RSS after idle | 62.4 MB | 63.9 MB (64.2, 63.6) | +2.4 % (within the 5 % bar) |
| Physical footprint after idle | 14.4 MB | 14.7 MB (15.0, 14.4) | +2.1 % (within the 5 % bar) |
| Modifier → wheel visible (median, 30 samples) | 31.9 ms (18.0–51.1) | **27.5 ms** (20.2–50.1) | −14 %. A first run of 10 samples gave 25.3 → 29.1 (+15 %); the sign flipped with more samples, so the difference is noise within one 16.7 ms poll tick: no regression |
| 20 MP HEIC → JPG | 260 ms | 241 ms (242, 239) | −7 % (no code change in this path; treat as noise/thermal) |
| 1 min 1080p MOV → MP4 (re-wrap) | 115 ms | 117 ms (117, 116) | +1.7 % (no code change; noise) |
| 30-page PDF → PNG | 772 ms | **174 ms** (174, 174) | **−77 %** (D46) |
| macOS binary | 3,672,544 B | 3,687,792 B | +0.4 % |

No metric regressed by more than 5 %.

## Profiles behind the two changes

- **Idle:** `sample <pid> 10` on the idle app: every sampled stack under `__CFRunLoopDoTimer` →
  `WheelController.tick()` (`NSEvent.pressedMouseButtons`, `NSPasteboard(name: .drag)`), 60 times a second.
- **PDF → PNG:** `sample` during 8 conversions: 617 of ~700 samples in `CGImageDestinationFinalize` (`png_write_*`),
  ~70 in `PDFPage.thumbnail`. Encoding is per-page independent, so it now runs on all cores.
- **Not changed:** HEIC → JPG is one ImageIO decode + encode (no hotspot of ours); MOV → MP4 is a passthrough
  re-wrap bound by file I/O; cold start is AppKit/SwiftUI launch work with nothing of ours over a few ms.

## Windows

Built and tested in CI only (GitHub Actions `windows-latest`, Swift 6.2, run 46477688248, 2026-11-30): build,
17 tests (shared core + Windows adapter rules), offline check and packaging pass. The app itself has **not been
launched**: no runtime numbers (cold start, idle CPU, latency, jobs) exist for Windows.

| Artifact | Size |
|---|---|
| `TouchWheel.exe` | 447 KB |
| exe + Swift runtime DLLs (unpacked) | 59.5 MB, of which `_FoundationICU.dll` is 35.9 MB |
| CI artifact `TouchWheel-windows-x64` (zipped) | 25.1 MB |
