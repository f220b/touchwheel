import AppKit
import SwiftUI

@Observable
final class HUDModel {
    struct Job: Identifiable {
        enum State { case running(Double?), done(String), failed(String) }
        let id = UUID()
        let title: String
        var state: State = .running(nil)
    }

    var jobs: [Job] = []
    var onEmpty: () -> Void = {}

    func add(_ title: String) -> UUID {
        let job = Job(title: title)
        jobs.append(job)
        return job.id
    }

    func update(_ id: UUID, _ state: Job.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = state
        // Successes go quickly; errors stay long enough to read.
        let linger: Double? = switch state {
        case .running: nil
        case .done: 2.5
        case .failed: 8
        }
        if let linger {
            DispatchQueue.main.asyncAfter(deadline: .now() + linger) {
                self.jobs.removeAll { $0.id == id }
                if self.jobs.isEmpty { self.onEmpty() }
            }
        }
    }
}

/// Small floating progress panel shown where the wheel was.
final class HUDPanel: NSPanel {
    let model = HUDModel()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingController(rootView: HUDView(model: model))
        host.sizingOptions = .preferredContentSize
        contentViewController = host
        model.onEmpty = { [unowned self] in orderOut(nil) }
    }

    override var canBecomeKey: Bool { false }

    /// Starts a job row and shows the panel centred on `point`.
    func start(_ title: String, at point: CGPoint) -> UUID {
        let id = model.add(title)
        if !isVisible {
            let size = contentViewController?.view.fittingSize ?? .zero
            setFrameTopLeftPoint(CGPoint(x: point.x - size.width / 2, y: point.y + size.height / 2))
            orderFrontRegardless()
        }
        return id
    }
}

struct HUDView: View {
    let model: HUDModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.jobs) { job in row(job) }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
        .padding(20)   // room for the shadow
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .opacity(model.jobs.isEmpty ? 0 : 1)
    }

    /// AppKit's linear ProgressView ignores tint, so draw the bar.
    private func bar(_ p: Double) -> some View {
        Capsule().fill(.quaternary)
            .overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(accent).frame(width: g.size.width * min(max(p, 0), 1)) }
            }
            .frame(height: 5)
    }

    private func row(_ job: HUDModel.Job) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            switch job.state {
            case .running(let p):
                if let p { bar(p) } else { ProgressView().controlSize(.small) }
            case .done(let message):
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
