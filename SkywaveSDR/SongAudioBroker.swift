import Foundation

/// Mac and paired-phone requests share the receiver's single PCM observer.
/// Closing one surface removes only its own consumer; radio ownership and the
/// independent remote-audio relay are never touched here.
@MainActor
final class SongAudioBroker {
    static let shared = SongAudioBroker()
    private var entries: [ObjectIdentifier: Entry] = [:]

    @discardableResult
    func add(radio: any ScanRadio, id: UUID, receive: @escaping @Sendable (SongAudioFrame) -> Void) -> Bool {
        let key = ObjectIdentifier(radio as AnyObject)
        guard entries.values.reduce(0, { $0 + $1.count }) < 8 else { return false }
        if let entry = entries[key] {
            guard entry.count < 4 else { return false }
            entry.add(id: id, receive: receive)
        } else {
            let entry = Entry(radio: radio)
            entry.add(id: id, receive: receive)
            entries[key] = entry
            radio.setSongAudioTap { [weak entry] frame in entry?.deliver(frame) }
        }
        return true
    }

    func remove(radio: any ScanRadio, id: UUID) {
        let key = ObjectIdentifier(radio as AnyObject)
        guard let entry = entries[key] else { return }
        entry.remove(id: id)
        if entry.count == 0 {
            entry.radio.setSongAudioTap(nil)
            entries[key] = nil
        }
    }

    private final class Entry: @unchecked Sendable {
        let radio: any ScanRadio
        private let lock = NSLock()
        private var consumers: [UUID: @Sendable (SongAudioFrame) -> Void] = [:]
        init(radio: any ScanRadio) { self.radio = radio }
        var count: Int { lock.withLock { consumers.count } }
        func add(id: UUID, receive: @escaping @Sendable (SongAudioFrame) -> Void) {
            lock.withLock { consumers[id] = receive }
        }
        func remove(id: UUID) { lock.withLock { _ = consumers.removeValue(forKey: id) } }
        func deliver(_ frame: SongAudioFrame) {
            let callbacks = lock.withLock { Array(consumers.values) }
            for receive in callbacks { receive(frame) }
        }
    }
}
