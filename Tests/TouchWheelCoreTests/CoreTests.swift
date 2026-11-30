import Foundation
import Testing
@testable import TouchWheelCore

// Platform-free rules, run on macOS and Windows. Moved here from TouchWheelKitTests.

private func labels(_ wheel: Wheel, _ names: String..., canWrite: (Format) -> Bool = { _ in true }) -> [String] {
    wheelItems(wheel, for: names.map { URL(fileURLWithPath: "/tmp/\($0)") }, canWrite: canWrite).map(\.label)
}

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func `image converts to every other image format`() {
    #expect(labels(.convert, "a.png") == ["JPG", "WEBP", "HEIC", "TIFF", "AVIF", "BMP", "PDF"])
    #expect(labels(.convert, "a.JPEG") == ["PNG", "WEBP", "HEIC", "TIFF", "AVIF", "BMP", "PDF"])
    #expect(labels(.convert, "a.gif").count == 8)   // GIF isn't an image output, so nothing is excluded
}

@Test func `formats the platform can't write are not offered`() {
    #expect(labels(.convert, "a.png", canWrite: { $0 != .heic && $0 != .avif }) == ["JPG", "WEBP", "TIFF", "BMP", "PDF"])
}

@Test func `other kinds map to their matrix rows`() {
    #expect(labels(.convert, "a.mov") == ["MP4", "M4V", "GIF", "M4A"])
    #expect(labels(.convert, "a.mp3") == ["M4A", "WAV", "AIFF", "CAF", "FLAC"])
    #expect(labels(.convert, "a.docx") == ["RTF", "HTML", "TXT", "ODT", "PDF"])
    #expect(labels(.convert, "a.pdf") == ["PNG", "JPG", "TXT"])
}

@Test func `mixed or unknown inputs`() {
    #expect(labels(.convert, "a.png", "b.jpg") == ["WEBP", "HEIC", "TIFF", "AVIF", "BMP", "PDF"])
    #expect(labels(.convert, "a.png", "b.mov").isEmpty)
    #expect(labels(.convert, "a.zip").isEmpty)
    #expect(labels(.convert, "folder/").isEmpty)
}

@Test func `tools depend on kind, actions do not`() {
    #expect(labels(.tools, "a.heic") == ["COMPRESS", "METADATA", "EDIT", "ANNOTATE", "ADD BG", "CROP", "REDACT"])
    #expect(labels(.tools, "a.mp4") == ["COMPRESS", "METADATA", "CROP", "REDACT", "TRIM", "SPEED", "FRAMES"])
    #expect(labels(.tools, "a.mp4", "b.mov").last == "JOIN")
    #expect(labels(.tools, "a.mp4", "b.png") == ["COMPRESS", "METADATA", "CROP", "REDACT"])
    #expect(labels(.tools, "a.mp3") == ["METADATA"])
    #expect(labels(.tools, "a.pdf") == ["METADATA"])
    #expect(labels(.tools, "a.png", "b.docx") == ["METADATA"])
    #expect(labels(.tools, "a.zip").isEmpty)
    #expect(labels(.actions, "folder/") == ["AIRDROP", "FLOAT", "COPY", "MOVE", "COPY PATH", "TERMINAL", "DELETE"])
}

@Test func `modifier priority`() {
    #expect(Wheel.held(shift: true, command: true, control: true) == .convert)
    #expect(Wheel.held(shift: false, command: true, control: true) == .tools)
    #expect(Wheel.held(shift: false, command: false, control: true) == .actions)
    #expect(Wheel.held(shift: false, command: false, control: false) == nil)
}

@Test func `captions`() {
    #expect(WheelItem.convert(.heic).caption == "Convert to HEIC")
    #expect(WheelItem.tool(.compress).caption == "Compress")
    #expect(WheelItem.tool(.redact).caption == "Redact")
    #expect(WheelItem.action(.airdrop).caption == "AirDrop")
}

@Test func `hit testing`() {
    let r: CGFloat = 100   // inside the ring
    #expect(WheelGeometry.segment(at: CGPoint(x: 0, y: r), count: 7) == 0)        // top
    #expect(WheelGeometry.segment(at: CGPoint(x: r, y: 0), count: 4) == 1)        // right
    #expect(WheelGeometry.segment(at: CGPoint(x: 0, y: -r), count: 6) == 3)       // bottom
    #expect(WheelGeometry.segment(at: CGPoint(x: -r, y: 1), count: 6) == 5)       // left, just above
    #expect(WheelGeometry.segment(at: CGPoint(x: -1, y: r), count: 6) == 0)       // just left of top wraps to 0
    #expect(WheelGeometry.segment(at: CGPoint(x: 10, y: 10), count: 6) == nil)    // hub
    #expect(WheelGeometry.segment(at: CGPoint(x: 200, y: 0), count: 6) == nil)    // outside
    #expect(WheelGeometry.segment(at: CGPoint(x: 0, y: r), count: 0) == nil)
}

@Test func `collision naming`() {
    let dir = URL(fileURLWithPath: "/x")
    let taken: Set<String> = ["a.png", "a 2.png", "b"]
    let exists = { (u: URL) in taken.contains(u.lastPathComponent) }
    #expect(uniqueURL(in: dir, name: "a", ext: "png", exists: exists).lastPathComponent == "a 3.png")
    #expect(uniqueURL(in: dir, name: "a", ext: "jpg", exists: exists).lastPathComponent == "a.jpg")
    #expect(uniqueURL(in: dir, name: "b", ext: "", exists: exists).lastPathComponent == "b 2")
    #expect(Tools.name(URL(fileURLWithPath: "/x/photo.jpg"), "cropped") == "photo cropped")
}

@Test func `produce moves into place on success and leaves nothing on failure`() async throws {
    let dir = try tempDir()
    let src = dir.appendingPathComponent("doc.txt")
    try Data("original".utf8).write(to: src)
    struct Boom: Error {}
    await #expect(throws: Boom.self) {
        try await produce(nextTo: src, name: "doc", ext: "txt") { out in
            try Data("half".utf8).write(to: out)
            throw Boom()
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["doc.txt"])
    let r = try await produce(nextTo: src, name: "doc", ext: "txt") { try Data("new".utf8).write(to: $0) }
    #expect(r.url.lastPathComponent == "doc 2.txt" && !r.inDownloads)
    #expect(try String(contentsOf: src, encoding: .utf8) == "original")   // the original is never touched
}

@Test func `copy and move never overwrite`() async throws {
    let dir = try tempDir()
    let dest = dir.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
    let file = dir.appendingPathComponent("pic.png")
    try Data("source".utf8).write(to: file)
    try Data("existing".utf8).write(to: dest.appendingPathComponent("pic.png"))

    let copied = try await transfer(file, to: dest, move: false)
    #expect(copied.lastPathComponent == "pic 2.png")
    #expect(FileManager.default.fileExists(atPath: file.path))                                   // copy keeps the source
    #expect(try String(contentsOf: dest.appendingPathComponent("pic.png"), encoding: .utf8) == "existing")

    #expect(try await transfer(file, to: dir, move: true) == file)                              // same folder: no-op
    let moved = try await transfer(file, to: dest, move: true)
    #expect(moved.lastPathComponent == "pic 3.png")
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let folder = dir.appendingPathComponent("My.Stuff")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: dest.appendingPathComponent("My.Stuff"), withIntermediateDirectories: false)
    #expect(try await transfer(folder, to: dest, move: false).lastPathComponent == "My.Stuff 2")
}

@Test func `same folder ignores a trailing slash`() {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tw-same")
    #expect(sameFolder(dir.appendingPathComponent("a.png").deletingLastPathComponent(), dir))
    #expect(!sameFolder(dir, dir.appendingPathComponent("sub")))
}

@Test func `aspect presets fit inside the image`() {
    #expect(Tools.largestRect(aspect: 1, in: CGSize(width: 200, height: 100)) == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
    #expect(Tools.largestRect(aspect: 4, in: CGSize(width: 200, height: 100)) == CGRect(x: 0, y: 0.25, width: 1, height: 0.5))
}

@Test func `timecodes format and parse`() {
    #expect(Tools.timecode(1.6) == "0:01.60" && Tools.timecode(62.5) == "1:02.50")
    #expect(Tools.seconds(fromTimecode: "1:02.5") == 62.5 && Tools.seconds(fromTimecode: "4") == 4)
    #expect(Tools.seconds(fromTimecode: "0:01:00") == 60 && Tools.seconds(fromTimecode: "a:1") == nil)
}
