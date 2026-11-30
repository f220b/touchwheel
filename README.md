# Touch Wheel

Menu-bar app for macOS (14+), with a Windows 10/11 port in progress. While you drag a file, hold a modifier and
a radial wheel appears under the cursor; drop the file on a wedge to run that action.

| macOS   | Windows | Wheel           |
|---------|---------|-----------------|
| Shift   | Shift   | Convert formats |
| Command | Ctrl    | File tools      |
| Control | Alt     | File actions    |

On Windows only the File actions wheel works so far (Copy, Move, Copy Path, Terminal, Delete); see **Windows** below.

Drop on the centre, outside the ring, or let go of the modifier first to cancel.

Status: **phase 7** — all three wheels work; all file tools are built, including six for videos.

## Conversions (Shift)

| Input | Outputs |
|---|---|
| PNG, JPEG, HEIC, TIFF, BMP, GIF, WEBP, AVIF | PNG, JPG, HEIC, TIFF, BMP, AVIF, WEBP, PDF |
| MOV, MP4, M4V | MP4, MOV, M4V, GIF, M4A (audio only) |
| M4A, MP3, WAV, AIFF, CAF, FLAC | M4A, WAV, AIFF, CAF, FLAC |
| DOCX, RTF, HTML, TXT, ODT | DOCX, RTF, HTML, TXT, ODT, PDF |
| PDF | PNG or JPG per page (in a folder), TXT |

- Image outputs are limited to what this Mac's ImageIO reports it can write
  (`CGImageDestinationCopyTypeIdentifiers`). WebP is written by the vendored libwebp 1.5.0
  (`Vendor/libwebp`, BSD licence), because ImageIO can read WebP but not write it.
- MP3 output isn't offered (macOS has no native MP3 encoder).
- Output goes next to the source as `name.ext`, then `name 2.ext`, `name 3.ext`… The original is
  never modified. If the folder isn't writable, output goes to ~/Downloads, with a notification.
- Work happens in a temp folder and is moved into place at the end, so a failed job leaves nothing.
- HTML input is read with AppKit's HTML importer. Checked against a local server: it does **not**
  fetch remote images or stylesheets referenced by the page (they become empty placeholders).
- Known limits: animated GIF/HEICS input converts only its first frame. Video → GIF is 10 fps,
  480 px max, 300 frames max. Image → PDF uses the image's DPI (72 if unknown).

## File tools (Command)

Every tool opens its own window (round × or Esc closes it; nothing is written until you press the main button) and
saves a copy next to the original (`name compressed.jpg`, `name metadata.jpg`, `name edited.jpg`, `name annotated.jpg`,
`name background.jpg`, `name cropped.png`, `name redacted.jpg`, `name trimmed.mov`, `name 2x.mov`, `name frame 1.60s.png`, `name joined.mp4`, then `… 2`, `… 3`); the original is never changed.

| Wedge | Does |
|---|---|
| Compress | Images: **Balanced** (quality 80%) or **Strong** (55%), image size (original / 75 / 50 / 25%), optional **target file size** in MB (lowers quality, then pixel size, until it fits). PNG/TIFF/BMP/GIF are lossless, so only size or a target shrinks them; the window says so. Videos: HEVC up to 1080p, or H.264 up to 720p / 540p. Several files share one window |
| Metadata | Any file. A **File** group (kind, size, dates), then per format: images get every EXIF / GPS / TIFF / IPTC field; video and audio get **Tags**, one group per **Track** (codec, size, frame rate, sample rate, bit rate, language) and **Chapters**; PDFs get page count and document info. Search filters all of it. Plain text/number fields can be **edited** or **removed** (⊖); **Save** writes a copy with just those changes, without re-encoding. **Remove All**: images lose EXIF, GPS, IPTC and XMP (orientation kept); MP4/MOV/M4V/M4A lose their tags plus location and personal data; PDFs lose their document info. MP3, WAV, FLAC, AIFF, CAF and documents are read-only |
| Edit | Live preview with Light (exposure, brightness, contrast, highlights, shadows, gamma), Color (temperature, tint, saturation, vibrance, hue) and Detail (sharpness, vignette). Press and hold the photo to see the original |
| Annotate | Select/move, arrow, text, rectangle, ellipse, pen, highlighter, numbered labels; 8 colours (picking one recolours the selected mark); ⌘Z undo, Delete removes the selected mark |
| Add BG | Photo on a gradient, solid, custom colour or another picture; padding, rounded corners, shadow (in output pixels); ratio Auto / 1:1 / 16:9 / 4:5. The preview is drawn by the same code that writes the file |
| Crop | Free, 1:1, 16:9, 9:16, 4:3, 3:4; drag inside to move, drag a corner (or an edge, when Free) to resize, or type W × H in pixels |
| Redact | Drag on the photo to add boxes; drag a box to move it, its orange handles to resize; Delete removes the selected box, ⌘Z undoes. **Solid** (any colour) or **Blur** (pixelated, then blurred). **Faces** / **Text** find areas on this Mac (Vision) and add boxes. The copy has no metadata at all, so no thumbnail or GPS tag can give away what was covered |

Videos (MP4, MOV, M4V) get their own versions:

| Wedge | Does |
|---|---|
| Crop | The same crop box over the playing video; ratios, W × H in pixels, scrub and frame-step to check the framing. Audio is kept; sides are rounded to even pixels |
| Redact | Boxes as for photos, each with its own **time range**: one bar per box under the video (drag its ends or the whole bar), **Drag to add** for a new box over a stretch of time. Solid or blur; the preview is drawn by the same renderer as the saved copy, which has no metadata |
| Trim | Drag the orange ends on the filmstrip, or type Start / End (`0:01.60`, `1.6` or `1:02`). Play stays inside the kept part. Saved without re-encoding |
| Speed | 0.25×, 0.5×, 1×, 1.5×, 2×, 4×; the preview plays at that speed. Audio keeps its pitch |
| Frames | Scrub or step frame by frame, **Add Frame** for each one wanted; each is saved as a full-resolution PNG |
| Join | Shown when two or more videos are dropped. Reorder with the arrows; one MP4 at the first clip's size, other clips fitted inside with black bars; silent clips are fine |

Which tools appear depends on the file: images get Compress, Metadata, Edit, Annotate, Add BG, Crop, Redact;
videos get Compress, Metadata, Crop, Redact, Trim, Speed, Frames (+ Join for several); audio, PDFs and documents get
Metadata. MKV isn't readable by AVFoundation, so it gets nothing. PDF annotation and redaction aren't built.

## File actions (Control)

| Wedge | Does |
|---|---|
| AirDrop | Opens the system AirDrop sheet (peer-to-peer, no internet) |
| Float | Keeps an always-on-top thumbnail. Drag the picture to drag the file out again; drag the name strip to move it; × closes it |
| Copy / Move | Asks for a folder first; nothing changes until you pick one. Same `name 2.ext` rule, never overwrites. Moving into the folder it's already in does nothing |
| Copy Path | Puts the POSIX path(s) on the clipboard, one per line |
| Terminal | Opens Terminal at the file's folder (or at the folder itself) |
| Delete | Moves to the Trash (undo with Put Back in the Trash). No confirmation, same as Finder |

## Build (macOS)

```sh
swift build && swift test
scripts/build-app.sh        # → build/TouchWheel.app, ad-hoc signed
scripts/check-offline.sh    # fails on any networking code or framework
bench/bench.sh              # cold start, idle CPU, RSS, 3 fixed jobs (bench/results.md)
```

Code layout: `TouchWheelCore` is the platform-free logic both apps share (wheel contents, hit test, `name 2.ext`
naming, temp-folder-then-move, Copy/Move); `TouchWheelKit` + `TouchWheel` are the macOS app; `TouchWheelWin` +
`TouchWheelWinApp` are the Windows app. `swift test` on macOS also runs the Windows adapter's pure rules.

## Windows

Status: **slice 1, builds and passes its tests in CI, never launched.** The Mac can't cross-compile Swift for Windows,
so the build runs in GitHub Actions (`.github/workflows/windows.yml`) on every push. The app's behaviour on Windows
is unverified until someone runs it on a real Windows 10/11 machine.

Built so far: tray icon (right-click: Launch at Login, Quit), drag + modifier detection, the wheel overlay, and the
File actions Copy Path, Terminal (Windows Terminal, else cmd), Delete (Recycle Bin, undoable), Copy and Move (same
never-overwrite rule as macOS). Other wedges show "Not built on Windows yet". Results appear as tray notifications.
Known gaps and the plan for the rest are in `decisions.md` (D41–D44, open items).

Build and test on Windows 10/11 x64:

1. Install Swift 6.2 for Windows (swift.org/install/windows), which brings the Visual Studio build tools it needs.
2. In a Developer PowerShell:
   ```powershell
   swift build -c release
   swift test
   .build\release\TouchWheelWinApp.exe
   ```
3. Or take the `TouchWheel-windows-x64` artifact from the CI run: `TouchWheel.exe` plus the Swift runtime DLLs it
   needs, in one folder.

Windows permissions: none. The mouse hook and the HKCU Run key (Launch at Login) need no admin rights.

Command Line Tools only (no Xcode) works; `Package.swift` loads the Swift Testing macro plugin
explicitly because `swift test` on CLT doesn't find it otherwise. CLT also doesn't ship SwiftUI's macro
plugin, so the code uses `@Observable` models instead of `@State`.

## Install

```sh
cp -R build/TouchWheel.app /Applications/
open /Applications/TouchWheel.app
```

The app has no Dock icon and no window; it lives in the menu bar (◎ icon).
**Launch at Login** is a toggle in that menu (uses `SMAppService`; register from the copy in
/Applications).

## Permissions

One, and only if needed: the first time output has to fall back to ~/Downloads, macOS asks
whether Touch Wheel may send **notifications** (to tell you where the file went). Declining is
fine; the progress card says it too. Nothing else is requested. While the mouse button is down (a mouse-down event monitor, which needs no permission, starts it), drag detection polls `NSPasteboard(name: .drag).changeCount`,
`NSEvent.pressedMouseButtons` and `NSEvent.modifierFlags`, none of which need Accessibility or
Input Monitoring.

**Not sandboxed**, on purpose: it has to write output next to arbitrary dropped files.

**Offline**: no networking code. AirDrop (later phase) goes through `NSSharingService`, which is
peer-to-peer.

## Watching it work

```sh
/usr/bin/log stream --style compact --predicate 'subsystem == "app.touchwheel"'
```

Each drag logs `drag started: [...]`; each drop on a wedge logs `drop: <action> <- [files]`.
