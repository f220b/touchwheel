// Touch Wheel benchmark driver. Built and run by bench/bench.sh; links the release TouchWheelKit objects,
// so the conversion jobs run the app's real Converter code, not a copy.
//   bench fixtures DIR          make the 3 fixed inputs (deterministic)
//   bench convert FILE FMT N    run Converter.convert N times, print median ms (outputs deleted)
//   bench launch APP N          launch N times: ms until the app reports finished launching; then idle CPU % and RSS
//   bench latency              interactive: modifier press during a file drag → wheel window on screen
import AppKit
import AVFoundation
import CoreText
import Darwin
import TouchWheelKit

func median(_ xs: [Double]) -> Double { let s = xs.sorted(); return s[s.count / 2] }
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

// MARK: Fixtures

/// Deterministic noise + gradients, so encoders get photo-like entropy rather than flat colour.
func pattern(_ w: Int, _ h: Int, seed: UInt32, into data: UnsafeMutableRawPointer, rowBytes: Int) {
    var s = seed
    for y in 0..<h {
        let row = data.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
        for x in 0..<w {
            s = s &* 1664525 &+ 1013904223
            let n = Int(s >> 27)   // 0…31 noise
            row[x * 4 + 0] = UInt8((x * 255 / w + n) & 255)          // B (or R)
            row[x * 4 + 1] = UInt8((y * 255 / h + n) & 255)          // G
            row[x * 4 + 2] = UInt8(((x + y) * 127 / (w + h) + n * 2) & 255)
            row[x * 4 + 3] = 255
        }
    }
}

func makeHEIC(_ url: URL) {
    let w = 5472, h = 3648   // 19.96 MP
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    pattern(w, h, seed: 1, into: ctx.data!, rowBytes: ctx.bytesPerRow)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.heic" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { fail("HEIC write failed") }
}

func makeMOV(_ url: URL) async throws {
    let w = 1920, h = 1080, fps: Int32 = 30, frames = 60 * Int(fps)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
        kCVPixelBufferHeightKey as String: h,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for i in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        pattern(w, h, seed: UInt32(i % 30 + 1), into: CVPixelBufferGetBaseAddress(pb!)!, rowBytes: CVPixelBufferGetBytesPerRow(pb!))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
    }
    input.markAsFinished()
    await writer.finishWriting()
    if writer.status != .completed { fail("MOV write failed: \(String(describing: writer.error))") }
}

func makePDF(_ url: URL) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
    for page in 1...30 {
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 50, y: 700, width: 512, height: 40))
        for i in 0..<12 { ctx.strokeEllipse(in: CGRect(x: 60 + i * 40, y: 620, width: 30 + page, height: 30)) }
        for line in 0..<55 {
            let text = "Page \(page) line \(line): the quick brown fox jumps over the lazy dog 0123456789 " +
                "Lorem ipsum dolor sit amet, consectetur adipiscing elit."
            let ct = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            ctx.textPosition = CGPoint(x: 50, y: 600 - line * 10)
            CTLineDraw(ct, ctx)
        }
        ctx.endPDFPage()
    }
    ctx.closePDF()
}

// MARK: Process sampling

/// Total CPU time (ms) and resident size (bytes) of `pid`.
func sample(_ pid: pid_t) -> (cpuMs: Double, rss: UInt64, footprint: UInt64) {
    var ri = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &ri) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { fail("proc_pid_rusage(\(pid)) failed; process gone?") }
    var tb = mach_timebase_info()
    mach_timebase_info(&tb)
    let ticks = Double(ri.ri_user_time + ri.ri_system_time)
    var ti = proc_taskinfo()
    proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size))
    return (ticks * Double(tb.numer) / Double(tb.denom) / 1e6, ti.pti_resident_size, ri.ri_phys_footprint)
}

func windows(of pid: pid_t) -> [[String: Any]] {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
}

func launch(_ app: String, runs: Int) {
    var starts: [Double] = []
    var pid: pid_t = 0
    for i in 0..<runs {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/TouchWheel")
        let t0 = now()
        try! p.run()
        // Menu-bar items aren't the app's own windows on recent macOS, so the endpoint is LaunchServices'
        // "finished launching" flag, which flips after applicationDidFinishLaunching (status item + timer set up).
        while NSRunningApplication(processIdentifier: p.processIdentifier)?.isFinishedLaunching != true {
            if now() - t0 > 10_000 { p.terminate(); fail("app didn't finish launching in 10 s") }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.0005))
        }
        starts.append(now() - t0)
        if i < runs - 1 { p.terminate(); p.waitUntilExit(); usleep(300_000) } else { pid = p.processIdentifier }
    }
    print(String(format: "cold_start_ms median %.1f  (runs: %@)", median(starts), starts.map { String(format: "%.0f", $0) }.joined(separator: " ")))
    sleep(10)   // let launch work settle
    let a = sample(pid), t0 = now()
    sleep(60)
    let b = sample(pid), wall = now() - t0
    print(String(format: "idle_cpu_pct %.2f  (of one core, 60 s)", (b.cpuMs - a.cpuMs) / wall * 100))
    print(String(format: "rss_mb %.1f  phys_footprint_mb %.1f", Double(b.rss) / 1_048_576, Double(b.footprint) / 1_048_576))
    kill(pid, SIGTERM)
}

/// Watches modifier keys and the wheel window (popUpMenu level = 101) of `pid`. The user drags a file and
/// presses Shift/Command/Control while dragging; each press that makes the wheel appear is one sample.
func latency(pid: pid_t, samples: Int) {
    print("Drag any file, then (still dragging) press Shift. Release, repeat. Collecting \(samples) samples…")
    let mods: CGEventFlags = [.maskShift, .maskCommand, .maskControl]
    var results: [Double] = []
    var wasDown = false, pressedAt: Double?
    while results.count < samples {
        let flags = CGEventSource.flagsState(.combinedSessionState).intersection(mods)
        let mouse = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let down = !flags.isEmpty
        if down, !wasDown, mouse { pressedAt = now() }
        if !down || !mouse { pressedAt = nil }
        wasDown = down
        if let t = pressedAt, windows(of: pid).contains(where: { ($0[kCGWindowLayer as String] as? Int) == 101 }) {
            results.append(now() - t)
            print(String(format: "  sample %d: %.1f ms", results.count, results.last!))
            pressedAt = nil
        }
        usleep(500)
    }
    print(String(format: "wheel_latency_ms median %.1f  min %.1f  max %.1f", median(results), results.min()!, results.max()!))
}

// MARK: Main

let args = CommandLine.arguments
switch args.dropFirst().first {
case "fixtures":
    let dir = URL(fileURLWithPath: args[2])
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    makeHEIC(dir.appendingPathComponent("photo20mp.heic"))
    makePDF(dir.appendingPathComponent("doc30p.pdf"))
    try await makeMOV(dir.appendingPathComponent("clip1080p60s.mov"))
case "convert":
    let src = URL(fileURLWithPath: args[2]), runs = Int(args[4])!
    guard let format = Format(rawValue: args[3]) else { fail("unknown format \(args[3])") }
    var times: [Double] = []
    for _ in 0..<runs {
        let t0 = now()
        let r = try await Converter.convert(src, to: format)
        times.append(now() - t0)
        try FileManager.default.removeItem(at: r.url)
    }
    print(String(format: "%@ -> %@ median %.0f ms  (runs: %@)", src.lastPathComponent, format.label, median(times),
                 times.map { String(format: "%.0f", $0) }.joined(separator: " ")))
case "launch": launch(args[2], runs: Int(args[3])!)
case "latency": latency(pid: pid_t(args[2])!, samples: Int(args[3]) ?? 10)
default: fail("usage: see top of bench/bench.swift")
}
