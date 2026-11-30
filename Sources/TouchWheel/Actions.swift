import AppKit
import TouchWheelKit

/// Control wheel: AirDrop, Float, Copy, Move, Copy Path, Terminal.
extension WheelController {
    func perform(_ action: Action, on urls: [URL]) {
        switch action {
        case .airdrop: airDrop(urls)
        case .float: for (i, url) in urls.enumerated() { FloatPanel.show(url, at: center, offset: i) }
        case .copy: transfer(urls, move: false)
        case .move: transfer(urls, move: true)
        case .copyPath: copyPaths(urls)
        case .terminal: openTerminal(urls)
        case .delete: delete(urls)
        }
    }

    /// Peer-to-peer via the system AirDrop sheet; no internet involved.
    private func airDrop(_ urls: [URL]) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            return flash("AirDrop", .failed("AirDrop isn't available on this Mac right now"))
        }
        NSApp.activate()
        service.perform(withItems: urls)
    }

    /// Asks for a folder, then copies or moves there. Nothing happens to the files until a folder is picked.
    private func transfer(_ urls: [URL], move: Bool) {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = move ? "Move Here" : "Copy Here"
        picker.message = "\(move ? "Move" : "Copy") \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items") to…"
        picker.begin { [unowned self] response in
            guard response == .OK, let dest = picker.url else { return }
            transfer(urls, to: dest, move: move)
        }
        bringToFront(picker)   // runModal() would open it behind Finder
    }

    private func transfer(_ urls: [URL], to dest: URL, move: Bool) {
        jobs(urls, title: move ? "Move" : "Copy", prefix: "") { url, _ in
            let result = try await TouchWheelKit.transfer(url, to: dest, move: move)
            return result == url ? "Already in \(dest.lastPathComponent)" : "\(move ? "Moved" : "Copied") to \(dest.lastPathComponent)/\(result.lastPathComponent)"
        }
    }

    private func copyPaths(_ urls: [URL]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        flash("Copy Path", .done(urls.count == 1 ? urls[0].path : "\(urls.count) paths copied"))
    }

    /// Opens Terminal at each file's folder (or at the folder itself). LaunchServices, so no Apple Events.
    private func openTerminal(_ urls: [URL]) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return flash("Terminal", .failed("Terminal.app not found"))
        }
        let folders = urls.map { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : url.deletingLastPathComponent()
        }
        let unique = folders.reduce(into: [URL]()) { if !$0.contains($1) { $0.append($1) } }
        NSWorkspace.shared.open(unique, withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                let message = describe(error)
                Task { @MainActor in self.flash("Terminal", .failed(message)) }
            }
        }
    }

    /// Moves to the Trash, so it can be put back; no confirmation, same as Finder.
    private func delete(_ urls: [URL]) {
        for url in urls {
            let row = hud.start("Trash \(url.lastPathComponent)", at: center)
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                hud.model.update(row, .done("Moved to Trash"))
                log.notice("trashed: \(url.path, privacy: .public)")
            } catch {
                hud.model.update(row, .failed(describe(error)))
            }
        }
    }
}
