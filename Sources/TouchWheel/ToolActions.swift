import AppKit
import SwiftUI
import TouchWheelKit

/// Command wheel: Compress, Metadata, Edit, Annotate, Add BG, Crop, Redact; for videos also Trim, Speed, Frames, Join.
extension WheelController {
    func run(_ tool: Tool, on urls: [URL]) {
        switch tool {
        case .compress: compress(urls)
        case .metadata: for url in urls { showMetadata(url) }
        case .crop: for url in urls { isVideo(url) ? showVideoCrop(url) : showCrop(url) }
        case .edit: for url in urls { showEdit(url) }
        case .addBackground: for url in urls { showBackground(url) }
        case .annotate: for url in urls { showAnnotate(url) }
        case .redact: for url in urls { isVideo(url) ? showVideoRedact(url) : showRedact(url) }
        case .trim: for url in urls { showTrim(url) }
        case .speed: for url in urls { showSpeed(url) }
        case .frames: for url in urls { showFrames(url) }
        case .join: showJoin(urls)
        }
    }

    private func compress(_ urls: [URL]) {
        let kinds = Set(urls.compactMap { Format(fileExtension: $0.pathExtension)?.kind })
        guard kinds.count == 1, let kind = kinds.first else {
            return flash("Compress", .failed("Compress images and videos separately"))
        }
        let video = kind == .video
        ToolWindow.show(title: "Compress", size: CGSize(width: 460, height: video ? 340 : 400)) { close in
            CompressView(urls: urls, video: video, close: close) { [unowned self] c in
                close()
                jobs(urls, title: "Compress") { url, progress in
                    let result = video
                        ? try await Tools.compressVideo(url, preset: Tools.videoPresets[c.videoPreset].preset, progress: progress)
                        : try await Tools.compressImage(url, scale: c.scale, quality: c.quality, targetBytes: c.targetBytes)
                    let size = { ByteCountFormatter.string(fromByteCount: Int64(Tools.fileSize($0)), countStyle: .file) }
                    return "\(result.url.lastPathComponent) (\(size(url)) → \(size(result.url)))"
                }
            }
        }
    }

    private func showMetadata(_ url: URL) {
        Task { showMetadata(url, fields: await Tools.metadata(url)) }
    }

    private func showMetadata(_ url: URL, fields: [MetadataField]) {
        ToolWindow.show(title: "Metadata", size: CGSize(width: 560, height: 600)) { close in
            MetadataView(url: url, fields: fields, close: close, onSave: { [unowned self] changes in
                close()
                jobs([url], title: "Save metadata") { url, _ in try await Tools.saveMetadata(url, changes: changes).url.lastPathComponent }
            }, onStripAll: { [unowned self] in
                close()
                jobs([url], title: "Remove metadata") { url, _ in try await Tools.stripMetadata(url).url.lastPathComponent }
            })
        }
    }

    /// Upright preview and full pixel size, or a HUD error.
    private func loadPreview(_ url: URL, _ title: String) -> (CGImage, CGSize)? {
        guard let preview = Tools.preview(url), let size = Tools.uprightSize(url) else {
            flash(title, .failed("Couldn't read \(url.lastPathComponent)"))
            return nil
        }
        return (preview, size)
    }

    private func showCrop(_ url: URL) {
        guard let (preview, size) = loadPreview(url, "Crop") else { return }
        ToolWindow.show(title: "Crop \(url.lastPathComponent)", size: CGSize(width: 640, height: 640)) { close in
            CropView(pixelSize: size, close: close, onCrop: { [unowned self] rect in
                close()
                jobs([url], title: "Crop") { url, _ in try await Tools.crop(url, to: rect).url.lastPathComponent }
            }) {
                Image(decorative: preview, scale: 1).resizable()
            } extra: {
                EmptyView()
            }
        }
    }

    private func showEdit(_ url: URL) {
        guard let preview = Tools.preview(url, maxPixel: 1000) else { return flash("Edit", .failed("Couldn't read \(url.lastPathComponent)")) }
        ToolWindow.show(title: "Edit \(url.lastPathComponent)", size: CGSize(width: 560, height: 780)) { close in
            EditView(image: preview, close: close) { [unowned self] values in
                close()
                jobs([url], title: "Edit") { url, _ in try await Tools.edit(url, values).url.lastPathComponent }
            }
        }
    }

    private func showBackground(_ url: URL) {
        guard let (preview, size) = loadPreview(url, "Add BG") else { return }
        ToolWindow.show(title: "Add BG \(url.lastPathComponent)", size: CGSize(width: 580, height: 700)) { close in
            BackgroundView(image: preview, pixelSize: size, close: close, onSave: { [unowned self] backdrop, style in
                close()
                jobs([url], title: "Add background") { url, _ in try await Tools.addBackground(url, backdrop, style).url.lastPathComponent }
            }, model: BackgroundModel(longSide: max(size.width, size.height)))
        }
    }

    private func showAnnotate(_ url: URL) {
        guard let (preview, size) = loadPreview(url, "Annotate") else { return }
        ToolWindow.show(title: "Annotate \(url.lastPathComponent)", size: CGSize(width: 640, height: 700)) { close in
            AnnotateView(image: preview, pixelSize: size, close: close) { [unowned self] annotations in
                close()
                jobs([url], title: "Annotate") { url, _ in try await Tools.annotate(url, annotations).url.lastPathComponent }
            }
        }
    }

    private func showRedact(_ url: URL) {
        guard let (preview, size) = loadPreview(url, "Redact") else { return }
        ToolWindow.show(title: "Redact \(url.lastPathComponent)", size: CGSize(width: 600, height: 720)) { close in
            RedactView(image: preview, pixelSize: size, close: close) { [unowned self] rects, style in
                close()
                jobs([url], title: "Redact") { url, _ in try await Tools.redact(url, rects, style).url.lastPathComponent }
            }
        }
    }

    // MARK: Video

    private func isVideo(_ url: URL) -> Bool { Format(fileExtension: url.pathExtension)?.kind == .video }

    /// Loads the video's size and length, then opens its window (or shows why it can't).
    private func withVideo(_ url: URL, _ title: String, _ open: @escaping (VideoModel) -> Void) {
        Task {
            do {
                open(VideoModel(url: url, info: try await Tools.videoInfo(url)))
            } catch {
                flash(title, .failed(describe(error)))
            }
        }
    }

    private func showTrim(_ url: URL) {
        withVideo(url, "Trim") { [unowned self] video in
            ToolWindow.show(title: "Trim \(url.lastPathComponent)", size: CGSize(width: 520, height: 640)) { close in
                TrimView(video: video, close: close, onTrim: { start, end in
                    close()
                    self.jobs([url], title: "Trim") { url, p in try await Tools.trim(url, from: start, to: end, progress: p).url.lastPathComponent }
                }, model: TrimModel(duration: video.duration))
            }
        }
    }

    private func showVideoCrop(_ url: URL) {
        withVideo(url, "Crop") { [unowned self] video in
            ToolWindow.show(title: "Crop \(url.lastPathComponent)", size: CGSize(width: 560, height: 720)) { close in
                CropView(title: "Crop Video", pixelSize: video.info.size, close: close, onCrop: { rect in
                    close()
                    let size = video.info.size
                    let pixels = CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
                    self.jobs([url], title: "Crop") { url, p in try await Tools.cropVideo(url, to: pixels, progress: p).url.lastPathComponent }
                }) {
                    PlayerSurface(player: video.player)
                } extra: {
                    Scrubber(video: video)
                    Transport(video: video, play: false)
                }
            }
        }
    }

    private func showSpeed(_ url: URL) {
        withVideo(url, "Speed") { [unowned self] video in
            ToolWindow.show(title: "Speed \(url.lastPathComponent)", size: CGSize(width: 480, height: 620)) { close in
                SpeedView(video: video, close: close) { rate in
                    close()
                    self.jobs([url], title: "Change speed") { url, p in try await Tools.changeSpeed(url, by: rate, progress: p).url.lastPathComponent }
                }
            }
        }
    }

    private func showFrames(_ url: URL) {
        withVideo(url, "Frames") { [unowned self] video in
            ToolWindow.show(title: "Frames \(url.lastPathComponent)", size: CGSize(width: 500, height: 680)) { close in
                FramesView(video: video, close: close) { times in
                    close()
                    self.jobs([url], title: "Save frames") { url, _ in
                        let saved = try await Tools.saveFrames(url, at: times)
                        return saved.count == 1 ? saved[0].url.lastPathComponent : "\(saved.count) frames"
                    }
                }
            }
        }
    }

    private func showJoin(_ urls: [URL]) {
        ToolWindow.show(title: "Join Videos", size: CGSize(width: 480, height: 420)) { close in
            JoinView(close: close, onJoin: { [unowned self] ordered in
                close()
                jobs([ordered[0]], title: "Join") { _, p in try await Tools.join(ordered, progress: p).url.lastPathComponent }
            }, model: JoinModel(urls))
        }
    }

    private func showVideoRedact(_ url: URL) {
        withVideo(url, "Redact") { [unowned self] video in
            ToolWindow.show(title: "Redact \(url.lastPathComponent)", size: CGSize(width: 560, height: 800)) { close in
                RedactVideoView(video: video, close: close) { boxes, style in
                    close()
                    self.jobs([url], title: "Redact") { url, p in try await Tools.redactVideo(url, boxes, style, progress: p).url.lastPathComponent }
                }
            }
        }
    }
}
