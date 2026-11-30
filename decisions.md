# Decisions

Every decision taken while building Touch Wheel: the options considered, what was chosen and why, and what it
costs. Append new entries at the end of their section; don't rewrite old ones. Open items are at the bottom.

---

## Detection and the wheel

### D1. How to notice a file drag
- **Options:** (a) poll `NSPasteboard(name: .drag).changeCount` + `NSEvent.pressedMouseButtons` + `NSEvent.modifierFlags`;
  (b) global `NSEvent` monitors or a `CGEventTap`; (c) a full-screen transparent drop target.
- **Chosen:** (a), at 60 Hz, reading the pasteboard only while the mouse button is down.
- **Why:** needs no Accessibility or Input Monitoring permission (a key-event tap does); (c) would intercept every
  drag on the Mac. Polling was also what the brief specified.
- **Cost:** a 60 Hz timer runs while the app is open. A very fast flick (mouse-down and drag start within one tick)
  could be missed.

### D2. What the wheel window is
- **Options:** (a) one borderless, non-activating `NSPanel` at `.popUpMenu` level that is the drag destination,
  with wedges found by angle/radius maths; (b) one `NSView` drop target per wedge.
- **Chosen:** (a).
- **Why:** one hit-test function (`WheelGeometry.segment`) drives hover, the drop and the tests. The panel never
  steals focus from the app you're dragging from.
- **Cost:** none found.

### D3. Hit-testing the gaps between wedges
- **Options:** gaps count as "nothing"; gaps belong to the nearest wedge.
- **Chosen:** nearest wedge.
- **Why:** forgiving targeting; the hub and the outside of the ring are still the cancel zones.

### D4. Wheel size
- **Options:** 380 pt (first part of the brief) or 320 pt (the later visual spec).
- **Chosen:** 320 pt.
- **Why:** the more specific, later instruction; it still fits 7 wedges with icons and labels.

### D5. Which modifier wins when several are held
- **Chosen:** Shift, then Command, then Control.
- **Why:** simple and predictable; nothing in the brief required otherwise.

### D6. What the drop accepts
- **Options:** accept only `.copy`; accept whatever the source allows.
- **Chosen:** accept any operation the source offers (preferring copy, then generic, link, move), but only ever
  read the dropped URLs.
- **Why:** holding Command or Control narrows Finder's allowed operations; accepting only copy would make those
  wheels refuse drops. Reading URLs only means a "move" drop never moves or deletes the source.

### D7. Dropping outside the wheel
- **Options:** let the drop land wherever it lands; a full-screen overlay that bounces every drop back.
- **Chosen:** drops on the hub or outside the ring *inside the panel* are refused (the file slides back); outside
  the panel the drag behaves normally.
- **Why:** a full-screen overlay would block ordinary drags everywhere.

### D8. When the wheel disappears (changed after a bug report)
- **First choice:** hide on mouse-up only when the drop wasn't on the wheel, otherwise wait for `draggingEnded`.
- **Problem:** macOS often doesn't send `draggingEnded` for drags that start in another app, so the wheel stayed
  up behind the Move folder picker (reported by the user).
- **Chosen now:** a drop on a wedge hides the wheel immediately, before any dialog opens; any other release hides
  it within 0.25 s without waiting for macOS.
- **Why:** releasing the mouse always means "chosen" or "cancelled"; neither needs the wheel.

### D9. Look and materials
- **Options for blur:** SwiftUI `Material`; `NSVisualEffectView` with behind-window blending.
- **Chosen:** `NSVisualEffectView` for the wheel base, the caption pill, the progress card and Float.
- **Why:** a live screenshot showed SwiftUI's material doesn't blur what's behind a transparent window; terminal
  text showed through sharply. The offscreen render had hidden this.
- **Also chosen:** the caption sits in a frosted pill rather than as plain grey text (unreadable over a busy
  desktop); the hovered wedge is #FF5500, except Delete, which turns red; appearing uses a 150 ms spring from
  0.92 scale, fading only with Reduce Motion on; hover changes are instant.

---

## Project and toolchain

### D10. Code layout
- **Options:** one executable target; a pure-logic library plus a thin app target.
- **Chosen:** `TouchWheelKit` (formats, wheel contents, geometry, converters, tools, naming), `TouchWheel` (AppKit/
  SwiftUI app), and `TouchWheelKitTests`.
- **Why:** the logic is testable without launching UI.

### D11. Building with Command Line Tools only (no Xcode)
- **Problem 1:** `swift test` didn't load the Swift Testing macro plugin.
- **Chosen fix:** `Package.swift` adds `-load-plugin-library` for the CLT plugin when that file exists.
- **Problem 2:** CLT doesn't ship SwiftUI's macro plugin, so `@State` won't compile.
- **Chosen fix:** view state lives in small `@Observable` classes (the Observation macros do ship).
- **Cost:** an `unsafeFlags` setting in the package; on a machine with Xcode it's skipped.

### D12. App bundle
- **Chosen:** `scripts/build-app.sh` assembles `TouchWheel.app` from the SwiftPM release binary and ad-hoc signs
  it; `LSUIElement` (no Dock icon); bundle ID `app.touchwheel.TouchWheel`; not sandboxed.
- **Why:** the brief ruled out XcodeGen/Tuist/CocoaPods. The sandbox would block writing next to arbitrary files.

### D13. Launch at login
- **Chosen:** `SMAppService.mainApp` toggle in the menu. Registered from `/Applications` (verified in the
  login-items database).

### D14. Offline guarantee
- **Chosen:** `scripts/check-offline.sh` greps Swift sources for `URLSession`, `Network`, `NWConnection` and
  `http(s)://`, greps the vendored C for socket/curl calls (its licence comments contain URLs), and fails if
  `otool -L` lists a networking framework.
- **Why:** checks both the source and the shipped binary.

---

## Shift: conversions

### D15. Which formats to offer
- **Chosen:** the brief's matrix, with image outputs filtered at runtime by what
  `CGImageDestinationCopyTypeIdentifiers` reports. MP3 output is never offered.
- **Why:** shows only what this Mac can actually write. The probe on this Mac listed PNG, JPEG, HEIC, TIFF, BMP,
  AVIF, GIF and PDF, but not WebP. macOS has no MP3 encoder.

### D16. WebP output
- **Options:** drop WebP; vendor libwebp (pre-approved in the brief).
- **Chosen:** libwebp 1.5.0 as source in `Vendor/libwebp` (SHA-256 of the release tarball `668c9aba…0f37`).
- **Why:** ImageIO reads WebP but can't write it. The vendored code has no network calls.
- **Cost:** 2.9 MB of C in the repo.

### D17. Output naming and safety
- **Chosen:** output goes next to the source as `name.ext`, then `name 2.ext`, `name 3.ext`… Tools add a suffix:
  `name compressed.jpg`, `name stripped.jpg`, `name cropped.png`.
- **Why:** never overwrites, including the original (whose own name would collide for same-format tools).

### D18. No partial files on failure
- **Options:** write in place and delete on failure; write into a temp folder and move at the end.
- **Chosen:** temp folder on the same volume (`itemReplacementDirectory`), moved into place only on success.
- **Why:** a crash or error can't leave half a file next to the user's original.

### D19. Unwritable source folder
- **Chosen:** output goes to ~/Downloads, the progress card says so, and a system notification is posted.
  Notification permission is requested the first time it's needed, not at launch.
- **Why:** the user approved notifications. Asking lazily avoids a prompt for people who never hit this case.

### D20. HTML input
- **Concern:** AppKit's HTML importer uses WebKit and might fetch remote images.
- **Test:** converted a page referencing an image and stylesheet on a local server; the server received no
  request from the conversion.
- **Chosen:** keep HTML as an input. Checked on this macOS version only.

### D21. Conversion details
- Images: orientation is applied to the pixels; JPEG output flattens transparency onto white (otherwise black).
- Documents: read and written through `NSAttributedString`; PDF output goes through `NSPrintOperation` saving to a
  file, so it paginates.
- Video: passthrough re-wrap when the codecs fit, otherwise re-encode; progress via the macOS 15 export API, with a
  macOS 14 fallback that has no progress bar.
- Audio: `AVAudioFile` in chunks, keeping 16–24-bit depth.
- **Accepted limits (user confirmed):** animated GIF input converts only the first frame; video → GIF is 10 fps,
  480 px, at most 300 frames.

### D22. Progress feedback
- **Chosen:** a small floating card where the wheel was, one row per file, files processed one after another off
  the main thread; successes fade after 2.5 s, errors stay 8 s with the real error text.

---

## Control: file actions

### D23. Copy and Move
- **Chosen:** a folder picker first; nothing changes until a folder is chosen; same naming rule as conversions;
  moving into the folder the file is already in does nothing.

### D24. Delete (changed by the user)
- **First choice:** permanent delete with a confirmation dialog, Cancel as the default button.
- **Changed to:** Move to Trash, no confirmation, same as Finder.
- **Why:** the user asked for Trash. Trashing can be undone with Put Back, so a dialog only adds friction.
  The wedge still turns red on hover.

### D25. Float
- **Chosen:** an always-on-top card with a Quick Look thumbnail. Dragging the picture drags the file out (offering
  the same operations Finder does); dragging the name strip moves the card; × closes it.
- **Cost:** Float cards don't survive quitting the app.

### D26. Terminal, Copy Path, AirDrop
- Terminal opens through `NSWorkspace` with Terminal.app, so no Apple Events permission is needed.
- Copy Path puts POSIX paths on the clipboard, one per line.
- AirDrop uses `NSSharingService(.sendViaAirDrop)`, which is peer-to-peer.

---

## Command: file tools

### D27. Compress
- **Chosen:** an alert with a preset menu. Images: same size at 70% quality, or 75 / 50 / 25% size, same format.
  Videos: HEVC up to 1080p, or H.264 up to 720p / 540p, same container. The progress card shows size before → after.
- **Why:** the brief asked for minimal versions; presets avoid a settings window.

### D28. Metadata
- **Chosen:** a window listing every EXIF / GPS / TIFF / IPTC field with a GPS warning; Strip All writes a copy.
- **Scope change:** image only. Video and audio no longer show Metadata (audio files get no Command tools).
- **Bug found and fixed:** the lossless strip silently fell back to re-encoding every time, because ImageIO
  rejects the "replace metadata" and "set orientation" options together. Orientation now goes inside the
  replacement metadata, and a test checks the orientation tag survives (proof the lossless path ran).

### D29. Crop
- **Chosen:** a crop window with Free, Original, 1:1, 4:3, 3:2, 16:9; drag the box to move, drag a corner to
  resize. The selection is stored as fractions of the upright image, which is what the crop function takes.

### D30. Not-yet-built tools
- **Chosen:** Edit, Annotate, Add BG and Redact appear greyed out with a "SOON" tag; they never light up, the
  caption reads "Edit · Soon", and a drop on them is refused.
- **Why:** the brief asked to show them without building them.

### D33. Tool windows redesigned from reference screenshots (2026-10-30)
- **Chosen:** one shared chrome (`ToolSheet`): hidden traffic lights, round × + centred title, content, footer with
  the secondary action left and the accent primary right (Return triggers it, Esc closes). Photos sit in a dark well.
  Native controls (segmented pickers, sliders, text fields) throughout.
- **Why:** the user supplied six screenshots of this layout as the target. Native controls keep keyboard, VoiceOver and
  dark mode for free.
- **Rejected:** a borderless custom window (would lose system shadow, resizing and corners).
- **Cost:** the header lives in the transparent title bar area; window dragging works through
  `isMovableByWindowBackground`.

### D34. Edit, Annotate and Add BG built; Redact still "Soon"
- **Chosen:** each renders its preview with the same Kit function that writes the file (`Tools.adjusted`,
  `Tools.annotated`, `Tools.framed`), at preview scale, so the preview can't drift from the saved result.
  Annotations are stored in full-image pixels; Add BG sizes are output pixels.
- **Scope:** images only. Edit no longer appears for videos, Annotate no longer appears for PDFs (they were "Soon" there).
- **Skipped:** Annotate magnifier and insert-image, Edit dehaze/grain/noise reduction, blur for picture backgrounds.
- **Cost:** sharpness is previewed at preview resolution, so it looks slightly stronger than in the full-size file.
  A picture background is re-read on every slider change; fine for normal photos, could lag with huge ones.

### D35. Compress presets and target size
- **Chosen:** Balanced / Strong replace the four-item menu; image size is a separate menu; target size searches
  quality (6 binary-search steps) and then shrinks pixels by 20% at a time.
- **Bug found and fixed:** `URL.resourceValues` caches file size, so the loop kept reading the first encode's size.
  `Tools.fileSize` now reads attributes fresh.

### D36. Metadata editing is lossless
- **Chosen:** `CGImageDestinationCopyImageSource` with `kCGImageDestinationMergeMetadata`; a removed tag is set to
  `kCFNull` by its XMP path, an edited one through `CGImageMetadataSetValueMatchingImageProperty`. A test checks a
  changed, a removed and an untouched tag, plus orientation.
- **Limit:** only plain string/number fields that map to a tag are editable; arrays and structural fields
  (pixel size, DPI, colour model) are read-only.

---

## Working practice

### D31. Verifying the UI without driving it
- **Chosen:** offscreen renders and screenshots of Touch Wheel's own windows by window ID (`screencapture -l`).
- **Why:** full-screen captures twice picked up the user's full-screen video instead. Window-ID capture can't
  record anything else on screen. Real drags still need the user; that's stated wherever it applies.

### D32. Temporary preview hooks
- **Chosen:** environment-variable hooks added only for a check, then the file restored from a backup and grepped
  to confirm no hook remains.

### D37. Redact built (images); the "Soon" mechanism removed (2026-10-30)
- **Chosen:** boxes in full-size pixels, drawn by `Tools.redacted` for both preview and file (D33 pattern). Blur is
  CIPixellate (block = 2% of the long side) then a Gaussian blur, because a plain blur of text can sometimes be
  reversed. The copy is written with **no metadata**: an EXIF thumbnail would show the uncovered photo.
- **Detection:** Vision on the preview, on-device. Faces: `VNDetectFaceRectanglesRequest`, boxes grown 20% for
  hair and jaw. Text: `VNRecognizeTextRequest` at `.fast`; `.accurate` took 43 s on first use in tests, `.fast`
  takes 0.05 s and the boxes are all we need.
- **Rejected:** PDF redaction. Covering a PDF page with a box leaves the text underneath selectable; doing it
  properly means rasterising or rewriting page content. Redact now appears for images only.
- With every tool built, `WheelItem.isEnabled` and the SOON tag (D30) were deleted.

### D38. Metadata for any file
- **Chosen:** `Tools.metadata` is async and dispatches by kind. Audio/video use AVFoundation (asset tags, tracks,
  chapters); saving re-wraps with `AVAssetExportPresetPassthrough` and `session.metadata`, so nothing is
  re-encoded. Remove All also sets `metadataItemFilter = .forSharing()`. PDFs use PDFKit `documentAttributes`.
- **Limit:** writable only for MP4/MOV/M4V/M4A (passthrough export can't write MP3/WAV/FLAC/AIFF/CAF), PDF and
  images. Track and chapter rows are read-only. Tags are matched by their position in the asset's list.
- **Unverified:** whether Remove All also drops chapters; PDFKit may re-add a Producer entry when writing.

### D39. Video tools from reference screenshots (2026-10-30)
- **Chosen:** six video tools (Trim, Crop, Speed, Frames, Join, Redact), all AVFoundation, no new dependency.
  Crop, Join and Redact render frames with `AVMutableVideoComposition(applyingCIFiltersWithHandler:)`. For a single
  asset the handler's source image is already upright; in a composition built for Join it is raw, so each clip is
  rotated by its own `preferredTransform`. Tests cover both with a sideways "phone" clip.
- Trim is passthrough (no re-encode). Speed scales the composition's time range and sets
  `audioTimePitchAlgorithm = .spectral`. Frames use an image generator with zero time tolerance.
- **Redact preview** uses the export's own composition on the player item, reading boxes through a lock on every
  frame, so the preview is the saved result (the D33 rule).
- **Reuse:** `CropView` now takes any background view (photo or player); the Redact box drawing moved into
  `RedactModel` / `RedactCanvas` and is shared by the photo and video windows. The blur step (`Tools.obscured`) is
  shared by photo and video redaction.
- **Rejected:** MKV input (AVFoundation can't read it); face/text detection on video (not in the reference).
- Join's output is always MP4; the other tools keep the source container.

### D40. Tool windows open in front of the drag source (2026-10-30)
- **Problem:** windows opened behind the Finder window the file came from. Since macOS 14, `NSApp.activate()` is a
  request that the active app (Finder, still finishing its drag) can keep, so `makeKeyAndOrderFront` ordered the
  window only within our inactive app.
- **Chosen:** one helper, `bringToFront`, used by every tool window and the Copy/Move folder picker (now non-modal
  `begin` instead of `runModal`, so it can be ordered front): activate, make key, and `orderFrontRegardless()`,
  the same call the HUD and Float already used.
- **Cost:** if macOS refuses the activation, the window is on top but typing still goes to Finder until it's
  clicked once.
- **Unverified:** launching from Terminal didn't reproduce the bug (macOS allowed the activation there), so the fix
  is untested with a real Finder drop.

---

## Cross-platform and performance (2026-11-30)

### D41. Architecture for Windows support (approved by the user)
- **Options:** (a) keep Swift: a shared platform-free core, macOS unchanged, a new Swift Windows front end;
  (b) a full rewrite in Rust (Tauri, or winit plus a GPU overlay) or C#/.NET (Avalonia);
  (c) move media work to bundled FFmpeg/libvips on both platforms.
- **Chosen:** (a). `TouchWheelCore` (Foundation only) holds wheel contents, the modifier rule, geometry and hit
  test, `name 2.ext` naming, never-overwrite placement, temp-folder-then-move, Copy/Move, timecodes and crop
  ratios. `TouchWheelKit` + the app stay on Apple frameworks; `TouchWheelWin` is Win32/OLE through the toolchain's
  WinSDK module.
- **Why:** nothing that works today is rewritten, and macOS loses nothing. One language means the core is linked
  directly, with no foreign-function layer. (b) rewrites 5.2k working lines and loses Vision, AVFoundation and the
  native blur on macOS; a web-view overlay costs memory and latency. (c) adds ~60 MB and LGPL duties on macOS and
  replaces native paths that are already fast, for no measured gain.
- **Cost:** two front ends to keep in step. Windows code can only be compiled in CI (`.github/workflows/windows.yml`);
  the Mac can't cross-compile Swift for Windows. Expected Windows size: exe plus Swift runtime DLLs (Foundation's ICU
  data is the largest part), plus FFmpeg (~25 MB) once video lands; measured by the CI job, not yet run.
- **Dependencies approved:** swift-winrt (BSD-3) and FFmpeg (LGPL, dynamically linked, no GPL encoders) for the
  Windows slices that need them; neither is added yet because slice 1 doesn't use them. PDFium was offered as
  optional and is **not** added; the PDF gaps below stay open.

### D42. Windows modifier mapping (user's choice)
- **Chosen:** Shift → Convert, Ctrl → Tools (Command on macOS), Alt → Actions (Control on macOS). The priority order
  (Shift, then Command/Ctrl, then Control/Alt) is the shared `Wheel.held` in the core.

### D43. Windows drag detection
- **Problem:** Windows has no global drag pasteboard to tell a file drag from any other mouse drag.
- **Chosen:** a low-level mouse hook (no admin, no prompt) starts a 60 Hz timer on left-button-down. Past the system
  drag threshold with a modifier held, an invisible probe window (alpha 1/255, an OLE drop target) opens under the
  cursor; the wheel is drawn only once an OLE drag carrying files (CF_HDROP) enters it. No files within 400 ms:
  it hides until the button is released.
- **Why:** no flash of the wheel during ordinary drags such as Shift-selecting text; no permission needed.
- **Cost:** the wedges can only be known once the drag enters the probe, i.e. on the next mouse move or key change;
  latency on real hardware is unmeasured.
- **Safety:** the drop target never reports MOVE (`safeDropEffect`, tested): Explorer deletes the source after a
  MOVE drop, which would break "the original is never modified".

### D44. Windows wheel drawing
- **Chosen:** a layered top-most, non-activating, tool window; pixels computed per frame from the shared geometry (the same
  `WheelGeometry.segment` that hit-tests), labels via a GDI text mask; per-monitor DPI aware.
- **Cost:** no rounded wedge corners and no background blur (layered windows can't take the Windows 11 backdrop);
  a dark translucent base instead.

### D45. Idle CPU: poll only while the mouse button is down (supersedes the cost noted in D1)
- **Profile:** `sample` of the idle app showed all its CPU in `WheelController.tick()` (the always-on 60 Hz timer).
- **Chosen:** global + local `NSEvent` monitors for left-mouse-down (mouse monitors need no Accessibility permission)
  start the timer and record the drag-pasteboard baseline; the first tick with the button up stops it.
- **Result:** idle CPU 0.73 % → 0.00 % of one core (bench/results.md). The very-fast-flick risk from D1 is unchanged
  or better: the baseline is now read at the mouse-down event rather than on the next tick.

### D46. PDF → PNG/JPG: encode pages in parallel
- **Profile:** PNG encoding was ~85 % of the job; rendering ~10 %.
- **Chosen:** `DispatchQueue.concurrentPerform` over pages; rendering stays serial under a lock (PDFKit isn't
  documented as thread-safe); the first error wins and is thrown, and the temp folder is discarded as before.
- **Result:** 30 pages 772 ms → 174 ms.
- **Side effect found:** three test helpers passed `&array` to `CGContext(data:)`, a pointer that dangles after the
  call. The extra parallel allocation made the redaction test fail; the helpers now keep the buffer alive.

### D47. Benchmarks
- **Chosen:** `bench/bench.sh` + `bench/bench.swift`, linking the release `TouchWheelCore.o`/`TouchWheelKit.o`, so the
  jobs run the app's real code. Fixtures are generated deterministically. Cold start is measured to
  `isFinishedLaunching`, because on macOS 27 the menu-bar item isn't a window owned by the app.

### D48. Dropped the Windows port (2026-11-30)
- **Why:** the user's decision: Touch Wheel is macOS-only. At that point the port had never been launched on a real
  Windows machine (open items below) and could only be compiled in CI, so nothing working was lost.
- **Removed:** `Sources/TouchWheelWin/`, `Sources/TouchWheelWinApp/`, `Tests/TouchWheelWinTests/`,
  `.github/workflows/windows.yml` (and the now-empty `.github/`); the Windows targets, `#if os(Windows)` branch and
  `ole32` link from `Package.swift`; the Windows sections of README.md and bench/results.md; Windows comments in
  the core. `sameFolder` (added only for the Windows trailing-slash bug) is gone; `transfer` is back to comparing
  standardized URLs, as before that fix. The macOS same-folder Move test still passes.
- **Kept:** `TouchWheelCore` stays a separate target with its own tests; it is not merged back into
  `TouchWheelKit`. D41–D44 stay as the record of what was built.
- **Cost:** restarting the port means restoring it from git history (commits `cd0455d`..`39be583`).

## Open items
- Not yet tested with a real drag: every Command-wheel tool window (Compress, Metadata Save/Remove All, Edit,
  Annotate, Add BG, Crop, Redact incl. Faces/Text, and all six video windows); the AirDrop sheet; dragging a file back out of Float. Windows were checked by offscreen
  screenshot only (D31), and the save paths by unit tests.
- The macOS 14 video export path (no progress bar) has only run on macOS 15+ code paths here.
- Copying a package such as `Foo.app` into a folder that already has one gives `Foo.app 2`, not Finder's
  `Foo 2.app`.
- Face detection has no automated test (no face image without using someone's photo); text detection has one.
- The project isn't a git repository yet, so diagrams can't link to pinned source lines.
- **Closed (2026-11-30, D48: Windows port dropped):** **Windows builds and tests in CI but has never been launched** (run 46477688248: build, 17 tests, offline check,
  packaging pass). CI found and fixed: two un-imported C macros, the HDROP pointer type, a missing `ole32` link, and a
  core bug where Move into the file's own folder renamed it on Windows (URL trailing slash; now `sameFolder`).
  Tray, detection, the wheel, drops and every action are unverified until run on a real Windows 10/11 machine.
- **Closed (2026-11-30, D48: Windows port dropped):** Windows package is 59.5 MB unpacked (25 MB zipped); 36 MB is ICU data for Foundation. Copying only the DLLs the exe
  actually loads (likely dropping FoundationNetworking/XML, RegexBuilder, Distributed…) needs a run on Windows to check.
- **Closed (2026-11-30, D48: Windows port dropped):** **Windows slice 1 covers:** tray icon, Launch at Login (HKCU Run key), drag + modifier detection, the wheel, Copy
  Path, Terminal (Windows Terminal, else cmd), Recycle Bin, Copy, Move, balloon notifications. Dropping on any
  other wedge says "Not built on Windows yet".
- **Closed (2026-11-30, D48: Windows port dropped):** **Windows, not built yet (next slices):** image conversion via WIC (then the Convert wheel offers image formats);
  video/audio via FFmpeg; PDF render via `Windows.Data.Pdf`; every Command-wheel tool window; Float; the progress
  card (balloons stand in); Nearby Share for the AirDrop wedge (swift-winrt).
- **Closed (2026-11-30, D48: Windows port dropped):** **Windows gaps with no equivalent:** AirDrop to Apple devices (Nearby Share is Windows-only); DOCX/ODT/HTML document
  conversion (no built-in reader/writer); PDF → TXT and PDF metadata editing (no PDFium); HEIC/AVIF output only where
  the Store HEVC/AV1 extensions are installed; no blur and no rounded wedge corners on the wheel; the wheel can't
  appear over exclusive-fullscreen games.
- **Wheel latency** on macOS: 31.9 ms before D45, 27.5 ms after (medians of 30 each, 2026-11-30). An earlier 10-sample
  pair showed the opposite sign (25.3 → 29.1), so the difference is noise; no regression. Windows latency is unmeasured.
- The mouse-down monitor (D45) worked with a real Finder drag on 2026-11-30 (the app log shows `drag started`).

