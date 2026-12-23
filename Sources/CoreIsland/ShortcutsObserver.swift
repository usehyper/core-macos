import CoreIslandKit
import Foundation

protocol ShortcutsCatalogProviding: Sendable {
    func catalog() async throws -> ShortcutsCatalogObservation
}

enum SystemShortcutsCatalogError: LocalizedError {
    case commandFailed(Int32)
    case unreadableOutput

    var errorDescription: String? {
        switch self {
        case .commandFailed(let status):
            "The Shortcuts catalog command failed with status \(status)."
        case .unreadableOutput:
            "The Shortcuts catalog returned unreadable output."
        }
    }
}

struct SystemShortcutsCatalogProvider: ShortcutsCatalogProviding {
    func catalog() async throws -> ShortcutsCatalogObservation {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["list", "--show-identifiers"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw SystemShortcutsCatalogError.commandFailed(process.terminationStatus)
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else {
                throw SystemShortcutsCatalogError.unreadableOutput
            }
            return ShortcutsCatalogObservation.parse(text, observedAt: Date())
        }.value
    }
}

@MainActor
final class ShortcutsObserver {
    var onChange: ((ShortcutsCatalogObservation) -> Void)?
    var onFailure: ((String) -> Void)?

    private let provider: any ShortcutsCatalogProviding
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var lastProjectionFingerprint: String?
    private var lastProjectionPublishedAt: Date?

    init(provider: any ShortcutsCatalogProviding = SystemShortcutsCatalogProvider()) {
        self.provider = provider
    }

    func start() {
        stop()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        timer?.tolerance = 30
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        refreshTask?.cancel()
        refreshTask = nil
        lastProjectionFingerprint = nil
        lastProjectionPublishedAt = nil
    }

    private func refresh() {
        refreshTask?.cancel()
        let provider = self.provider
        refreshTask = Task { [weak self] in
            do {
                let observation = try await provider.catalog()
                guard !Task.isCancelled, let self else { return }
                let publishedAt = Date()
                guard ExpiringProjectionPublicationPolicy.shouldPublish(
                    fingerprint: observation.projectionFingerprint,
                    previousFingerprint: lastProjectionFingerprint,
                    now: publishedAt,
                    lastPublishedAt: lastProjectionPublishedAt,
                    maximumSilence: 5 * 60
                ) else { return }
                lastProjectionFingerprint = observation.projectionFingerprint
                lastProjectionPublishedAt = publishedAt
                onChange?(observation)
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                onFailure?(error.localizedDescription)
            }
        }
    }
}
