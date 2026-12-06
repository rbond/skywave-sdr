import AppKit
import Combine
import Foundation

/// Every phone owns its query and sheet state. This adapter observes existing
/// receiver streams only; closing a sheet cannot stop/tune a radio or another
/// owner's recognition. SongIdentificationStore handles the actual provider.
@MainActor
final class RemoteSongIdentificationService {
    private final class Budget {
        var lastIdentify = Date.distantPast
        var lastDetails = Date.distantPast
    }
    private final class Watch {
        var request: RemoteSongIdentificationRequest
        let sourceKey: String
        let store: SongIdentificationStore
        let budget: Budget
        var identifiedRequest: UUID?
        var messageOverride: String?
        var detailsErrorOverride: String?
        var lastCredentials = Date.distantPast

        init(request: RemoteSongIdentificationRequest, store: SongIdentificationStore, budget: Budget) {
            self.request = request; self.sourceKey = request.receiverID; self.store = store; self.budget = budget
        }
    }

    private let target: @MainActor (String) -> SongListeningTarget
    private let makeStore: @MainActor () -> SongIdentificationStore
    private var watches: [UUID: Watch] = [:]
    private var budgets: [UUID: Budget] = [:]
    private var lifecycle: Set<AnyCancellable> = []
    private let maximumWatches = 4

    init(target: @escaping @MainActor (String) -> SongListeningTarget,
         makeStore: @escaping @MainActor () -> SongIdentificationStore = { SongIdentificationStore(observeLifecycle: false) },
         observeLifecycle: Bool = true) {
        self.target = target; self.makeStore = makeStore
        if observeLifecycle {
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in Task { @MainActor [weak self] in self?.pause() } }
                .store(in: &lifecycle)
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { [weak self] _ in Task { @MainActor [weak self] in self?.stop() } }
                .store(in: &lifecycle)
        }
    }

    func watch(_ request: RemoteSongIdentificationRequest?, owner: UUID, selectedKey: String?) {
        guard let request else { closeWatch(owner); return }
        guard request.valid else { closeWatch(owner); return }
        if let current = watches[owner], current.request == request { return }
        closeWatch(owner)
        guard watches.count < maximumWatches, budgets[owner] != nil || budgets.count < maximumWatches else { return }
        let store = makeStore()
        let budget = budgets[owner] ?? Budget()
        budgets[owner] = budget
        let watch = Watch(request: request, store: store, budget: budget)
        watches[owner] = watch
        let key = request.receiverID
        store.bindSource { [weak self] in
            self?.target(key) ?? SongListeningTarget(unavailableReason: "The receiver is unavailable.")
        }
        if request.receiverID != selectedKey { watch.messageOverride = "The selected receiver changed. Open Song Identification again." }
    }

    func identify(_ request: RemoteSongIdentificationRequest, owner: UUID, selectedKey: String?) {
        guard request.valid, let watch = watches[owner] else { return }
        // An ordered duplicate must not create another catalog request.
        if watch.identifiedRequest == request.id { return }
        watch.store.cancel()
        watch.request = request
        watch.identifiedRequest = request.id
        watch.messageOverride = nil; watch.detailsErrorOverride = nil
        guard let reason = unavailableReason(watch, selectedKey: selectedKey) else {
            let now = Date()
            guard now.timeIntervalSince(watch.budget.lastIdentify) >= 2 else {
                watch.messageOverride = "Wait a moment before identifying another song."
                return
            }
            watch.budget.lastIdentify = now
            watch.store.identify()
            return
        }
        watch.messageOverride = reason
    }

    func cancel(_ requestID: UUID, owner: UUID, selectedKey: String?) {
        guard let watch = watches[owner], watch.request.id == requestID else { return }
        watch.store.cancel()
        watch.messageOverride = unavailableReason(watch, selectedKey: selectedKey)
    }

    func requestDetails(_ requestID: UUID, owner: UUID, selectedKey: String?) {
        guard let watch = watches[owner], watch.request.id == requestID else { return }
        guard watch.messageOverride == nil else { return }
        guard unavailableReason(watch, selectedKey: selectedKey) == nil else {
            watch.store.cancel()
            return
        }
        watch.store.refreshSource()
        guard watch.store.result != nil, !watch.store.detailsLoading, watch.store.details == nil else { return }
        let now = Date()
        guard now.timeIntervalSince(watch.budget.lastDetails) >= 5 else {
            watch.detailsErrorOverride = "Wait a moment before requesting song details again."
            return
        }
        watch.budget.lastDetails = now; watch.detailsErrorOverride = nil
        watch.store.requestDetails()
    }

    func snapshot(owner: UUID, selectedKey: String?) -> RemoteSongIdentificationState? {
        guard let watch = watches[owner] else { return nil }
        let now = Date()
        if now.timeIntervalSince(watch.lastCredentials) >= 3 {
            watch.lastCredentials = now
            watch.store.refreshCredentials()
        }
        watch.store.refreshSource()
        if let reason = unavailableReason(watch, selectedKey: selectedKey) {
            watch.store.cancel()
            return RemoteSongIdentificationState(id: watch.request.id, receiverID: watch.request.receiverID,
                phase: .unavailable, message: reason, hasOpenAIKey: watch.store.hasOpenAIKey)
        }
        if let message = watch.messageOverride {
            return RemoteSongIdentificationState(id: watch.request.id, receiverID: watch.request.receiverID,
                phase: .failed, message: message, hasOpenAIKey: watch.store.hasOpenAIKey)
        }
        let store = watch.store
        return RemoteSongIdentificationState(id: watch.request.id, receiverID: watch.request.receiverID,
            phase: RemoteSongIdentificationPhase(rawValue: store.phase.rawValue) ?? .failed,
            message: String(store.message.prefix(512)), result: store.result, details: store.details,
            detailsLoading: store.detailsLoading,
            detailsError: store.result == nil ? nil : watch.detailsErrorOverride ?? store.detailsError,
            hasOpenAIKey: store.hasOpenAIKey)
    }

    func forget(_ owner: UUID) {
        closeWatch(owner)
        budgets.removeValue(forKey: owner)
    }

    private func closeWatch(_ owner: UUID) {
        watches.removeValue(forKey: owner)?.store.unbindSource()
    }

    func stop() {
        let current = watches.values
        watches.removeAll()
        budgets.removeAll()
        for watch in current { watch.store.unbindSource() }
    }

    /// Preserve the view token long enough to tell a still-connected phone its
    /// old result is no longer current after wake. No capture restarts on wake.
    func pause() {
        for watch in watches.values {
            watch.store.cancel()
            watch.messageOverride = "Song identification paused while the Mac slept. Identify the live song again."
            watch.detailsErrorOverride = nil
        }
    }

    private func unavailableReason(_ watch: Watch, selectedKey: String?) -> String? {
        guard watch.request.receiverID == watch.sourceKey, watch.request.receiverID == selectedKey else {
            return "The selected receiver changed. Open Song Identification again."
        }
        let current = target(watch.request.receiverID)
        if let reason = current.unavailableReason { return String(reason.prefix(512)) }
        guard let source = current.source, current.radio != nil,
              source.frequency == watch.request.frequency, source.mode == watch.request.mode else {
            return "The receiver tuning changed. Identify the song at its current tuning."
        }
        return nil
    }
}
