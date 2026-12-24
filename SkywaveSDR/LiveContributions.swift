import Combine
import Foundation

enum LiveSelection: Sendable {
    case decoder(LiveModule, homeGrid: String? = nil)
    case calendar([LiveCalendarSelection])
    case discoveries([LiveDiscoverySelection])

    var module: LiveModule {
        switch self {
        case .decoder(let module, _): module
        case .calendar: .calendar
        case .discoveries: .discoveries
        }
    }

    @MainActor func snapshot(for key: LiveModuleKey, in session: RadioSession,
                             device: RadioDevice) async throws -> LiveStationSnapshot {
        var items: [LiveStationItem] = []
        switch self {
        case .decoder(let source, let grid):
            if session.receiverDevices.contains(where: { $0.physicalIdentity == device.physicalIdentity }) {
                items = LiveStationSources.current(source, in: session, device: device)
            }
            return .init(key, items: items, homeGrid: grid)
        case .calendar(let selections):
            for record in selections.prefix(6) where record.channel.deviceKey == device.discoveryKey {
                try Task.checkCancellation()
                items += try await record.read(session)
            }
        case .discoveries(let records):
            for record in records.prefix(10) {
                try Task.checkCancellation()
                guard record.entry.monitorReceiverID == nil || record.entry.monitorReceiverID == device.discoveryKey else { continue }
                guard record.entry.monitorExpires.map({ $0 > Date() }) != false else { continue }
                items.append(try await record.read(session.discoveryFleet.journal))
            }
        }
        return .init(key, items: items)
    }
}

struct LivePostedFile: Identifiable {
    let id: String
    let metadata: LiveRecordingMetadata
}

/// One session-only consent per source and receiver. Never infer a grant
/// from starting a decoder, opening the sheet, or publishing spectrum.
@MainActor final class LiveContributions: ObservableObject {
    private struct Publication {
        let transport: LiveStationTransport
        let task: Task<Void, Never>
    }

    @Published private(set) var status: [LiveModuleKey: String] = [:]
    @Published private(set) var posting = false
    @Published private(set) var receipts: [LivePostedFile] = []
    @Published var message: String?
    private var transfers: [LiveModuleKey: Publication] = [:]
    private var clears: [LiveModuleKey: Task<Void, Never>] = [:]
    private var upload: Task<Void, Never>?

    var sharing: Bool { !status.isEmpty || posting }
    func using(_ slot: LiveSlot) -> Bool { status.keys.contains { $0.slot == slot } }

    func start(_ source: LiveSelection, slot: LiveSlot, live: SkywaveLiveController) {
        let key = LiveModuleKey(slot: slot, module: source.module)
        guard transfers[key] == nil, let device = live.selected[slot], device.family == slot.family else { return }
        do {
            let transport = try live.stationTransport()
            let previous = clears.removeValue(forKey: key)
            message = nil
            status[key] = "Starting…"
            let task = Task { [weak self, weak live] in
                await previous?.value
                while !Task.isCancelled {
                    guard let live else { return }
                    do {
                        let snapshot = try await source.snapshot(for: key, in: live.session, device: device)
                        try Task.checkCancellation()
                        try await transport.send(snapshot)
                        try Task.checkCancellation()
                        let n = snapshot.items.count
                        var label = n == 0 ? "Waiting for observations" : "\(n) shared"
                        if case .decoder(.digital, let grid) = source, let publicGrid = LiveStationItem.locator(grid) {
                            label += " · home \(publicGrid)"
                        }
                        if self?.status[key] != label { self?.status[key] = label }
                    } catch {
                        guard !Task.isCancelled else { return }
                        if let failure = error as? LiveContributionError {
                            self?.stop(key)
                            self?.message = source.module.title + " · " + failure.localizedDescription
                            return
                        }
                        self?.status[key] = "Unavailable · retrying"
                    }
                    try? await Task.sleep(for: .seconds(source.module.refreshSeconds))
                }
            }
            transfers[key] = .init(transport: transport, task: task)
        } catch { message = error.localizedDescription }
    }

    func stop(_ key: LiveModuleKey) {
        guard let publication = transfers.removeValue(forKey: key) else { return }
        publication.task.cancel()
        status[key] = nil
        // Serialize clearing and immediate re-enabling of the same module.
        // A disconnected relay also forgets data on its short expiry timer.
        clears[key] = Task {
            await publication.task.value
            try? await publication.transport.send(.init(key, items: []))
        }
    }

    func share(_ file: LiveRecording, metadata: LiveRecordingMetadata, live: SkywaveLiveController) {
        guard upload == nil else { return }
        do {
            let transport = try live.stationTransport()
            posting = true
            message = nil
            upload = Task { [weak self] in
                defer {
                    if !Task.isCancelled {
                        self?.upload = nil
                        self?.posting = false
                    }
                }
                do {
                    let id = try await transport.share(file.bytes, metadata: metadata)
                    try Task.checkCancellation()
                    self?.receipts.insert(.init(id: id, metadata: metadata), at: 0)
                    self?.message = "Shared “\(metadata.title)”. Manage it in Recordings on the website."
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.message = (error as? LiveContributionError)?.localizedDescription
                        ?? "Upload not confirmed. Check Recordings before trying again."
                }
            }
        } catch { message = error.localizedDescription }
    }

    func cancelUpload() {
        guard let upload else { return }
        upload.cancel()
        self.upload = nil
        posting = false
        message = "Upload cancelled. Check Recordings for any file already received."
    }

    func forgetReceipts() { receipts.removeAll(); message = nil }

    func stopAll() {
        cancelUpload()
        for key in Array(transfers.keys) { stop(key) }
    }
}
