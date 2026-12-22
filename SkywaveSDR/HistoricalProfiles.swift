import CryptoKit
import Foundation

/// A missing replacement preserves that field on each individual record.
struct HistoricalProfileEdit: Sendable {
    let antenna: String?
    let site: String?

    init(antenna: String?, site: String?) {
        func clean(_ input: String?) -> String? {
            guard let value = input?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        self.antenna = clean(antenna)
        self.site = clean(site)
    }

    func applying(to setup: DiscoverySetup?) -> DiscoverySetup {
        var result = setup ?? DiscoverySetup()
        if let antenna { result.antenna = antenna }
        if let site { result.site = site }
        return result
    }
}

struct HistoricalProfilePreview: Sendable {
    let samples, entries, windows, changes: Int
    let revised: DiscoverySetup
    let edit: HistoricalProfileEdit
    fileprivate let original: OvernightSession
    fileprivate let fingerprint: Data
}

struct HistoricalProfileResult: Sendable {
    let run: OvernightSession
    let preview: HistoricalProfilePreview
    let backup: URL
}

/// Edits only the records with a durable link to the selected run. The profile
/// on an observation is independent of the hardware antenna port and live setup.
struct HistoricalProfiles: Sendable {
    let root: URL
    let journal: SignalJournalStore
    // Serializes journal and report writes across the fleet's separate queues.
    static let writes = NSLock()
    private var fm: FileManager { .default }
    private typealias Object = [String: Any]

    private struct Change {
        let url: URL
        let before: Data?
        let after: Data
        var modified: Date?
    }

    private struct Plan {
        let run: OvernightSession
        let preview: HistoricalProfilePreview
        let files: [Change]
    }

    func preview(run: OvernightSession, edit: HistoricalProfileEdit) async throws -> HistoricalProfilePreview {
        try plan(run, edit).preview
    }

    func apply(_ preview: HistoricalProfilePreview) async throws -> HistoricalProfileResult {
        try await journal.training.correctProfile {
            try Self.writes.withLock {
                let current = try plan(preview.original, preview.edit)
                guard current.preview.fingerprint == preview.fingerprint else {
                    throw RadioError.message("Saved records changed. Review the correction again.")
                }
                guard current.preview.changes > 0 else {
                    throw RadioError.message("The selected labels already match this session.")
                }
                try Task.checkCancellation()
                let backup = try commit(current)
                return HistoricalProfileResult(run: current.run, preview: current.preview, backup: backup)
            }
        }
    }

    private func requireLocal(_ url: URL) throws {
        let base = root.standardizedFileURL
        let file = url.standardizedFileURL
        let prefix = base.path + "/"
        guard file.path.hasPrefix(prefix),
              file.resolvingSymlinksInPath().path == base.resolvingSymlinksInPath().path + "/" + file.path.dropFirst(prefix.count)
        else { throw RadioError.message("A linked file is outside the discovery library. No correction was made.") }
    }

    // Avoid decoding and re-encoding the whole record through Codable, which
    // would discard fields added by newer Skywave versions.
    private func relabel(_ object: inout Object, _ edit: HistoricalProfileEdit) throws -> Bool {
        var setup = object["setup"] as? Object ?? [:]
        guard object["setup"] == nil || (setup["site"] is String && setup["antenna"] is String) else {
            throw RadioError.message("A saved setup is unreadable. The correction was cancelled.")
        }
        let old = DiscoverySetup(site: setup["site"] as? String ?? DiscoverySetup().site,
                                 antenna: setup["antenna"] as? String ?? DiscoverySetup().antenna)
        let new = edit.applying(to: old)
        guard old != new else { return false }
        setup["site"] = new.site
        setup["antenna"] = new.antenna
        object["setup"] = setup
        return true
    }

    private func plan(_ original: OvernightSession, _ edit: HistoricalProfileEdit) throws -> Plan {
        let replacements = [edit.antenna, edit.site].compactMap { $0 }
        guard !replacements.isEmpty, replacements.allSatisfy({
            $0.count <= 60 && $0.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        }) else { throw RadioError.message("Enter a single-line antenna or location name up to 60 characters long.") }
        let reports = DiscoveryReports(root: root)
        let decoder = JSONDecoder()
        let id = original.id
        let invalid = RadioError.message("A saved record could not be verified. Check the discovery library before editing.")
        var archive = [OvernightSession]()
        var selected: (URL, Data, OvernightSession)?
        for url in try reports.archiveFiles() {
            try Task.checkCancellation()
            try requireLocal(url)
            let bytes = try Data(contentsOf: url)
            let run = try decoder.decode(OvernightSession.self, from: bytes)
            guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) == run.id else { throw invalid }
            if run.id == id {
                guard selected == nil else { throw invalid }
                selected = (url, bytes, run)
            } else if run.completion != nil { archive.append(run) }
        }
        guard let (reportURL, raw, archived) = selected, archived.completion != nil, original.completion != nil,
              archived.receiverGroup == original.receiverGroup, archived.start == original.start,
              archived.setup == original.setup else {
            throw RadioError.message("This session has changed or is unfinished. Refresh the report and try again.")
        }
        let linked = Set(archived.discoveryIDs ?? [])
        guard !archive.contains(where: { !linked.isDisjoint(with: $0.discoveryIDs ?? []) }) else {
            throw RadioError.message("A journal entry belongs to more than one session. No correction was made.")
        }
        var run = archived
        let revised = edit.applying(to: archived.setup)
        var files = [Change]()
        var samples = 0, entries = 0, windows = 0
        var digest = SHA256()
        func record(_ url: URL, _ bytes: Data) {
            digest.update(data: Data(url.path.utf8))
            digest.update(data: Data(SHA256.hash(data: bytes)))
        }
        func json(_ bytes: Data) throws -> Object {
            guard let object = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw invalid }
            return object
        }
        func directory(_ url: URL) throws -> [URL] {
            try requireLocal(url)
            guard fm.fileExists(atPath: url.path) else { return [] }
            return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }

        record(reportURL, raw)
        var header = try json(raw)
        if try relabel(&header, edit) {
            run.setup = revised
            // OvernightArchive.latest uses the original checkpoint time.
            let modified = try reportURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            files.append(Change(url: reportURL, before: raw, after: try JSONSerialization.data(withJSONObject: header), modified: modified))
        }
        for key in linked.sorted(by: { $0.uuidString < $1.uuidString }) {
            try Task.checkCancellation()
            let url = journal.folder.appending(path: key.uuidString + "/entry.json")
            guard fm.fileExists(atPath: url.path) else { continue } // Deleted journal entries stay deleted.
            try requireLocal(url)
            let bytes = try Data(contentsOf: url)
            var entry = try json(bytes)
            guard entry["id"] as? String == key.uuidString else { throw invalid }
            entries += 1
            record(url, bytes)
            if try relabel(&entry, edit) {
                files.append(Change(url: url, before: bytes, after: try JSONSerialization.data(withJSONObject: entry)))
            }
        }
        for folder in try directory(journal.training.root) {
            try Task.checkCancellation()
            guard let key = UUID(uuidString: folder.lastPathComponent) else { continue }
            let url = folder.appendingPathComponent("Sample.json")
            try requireLocal(url)
            let bytes = try Data(contentsOf: url)
            var sample = try json(bytes)
            guard sample["runID"] as? String == id.uuidString else { continue }
            guard var entry = sample["entry"] as? Object, entry["id"] as? String == key.uuidString else { throw invalid }
            samples += 1
            record(url, bytes)
            if try relabel(&entry, edit) {
                sample["entry"] = entry
                files.append(Change(url: url, before: bytes, after: try JSONSerialization.data(withJSONObject: sample)))
            }
        }
        func correctWindow(_ window: inout Object, key: String) throws -> Bool {
            guard var band = window["band"] as? Object else { throw invalid }
            guard band["session"] as? String == id.uuidString else { return false }
            guard var source = band["source"] as? Object, window["id"] as? String == key,
                  run.receiverKey == nil || source["key"] as? String == run.receiverKey else { throw invalid }
            windows += 1
            guard try relabel(&source, edit) else { return false }
            band["source"] = source
            window["band"] = band
            return true
        }
        for url in try directory(root.appendingPathComponent("ReceptionHistory")) where url.pathExtension == "plist" {
            try Task.checkCancellation()
            guard let key = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            try requireLocal(url)
            let bytes = try Data(contentsOf: url)
            guard var window = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? Object else { throw invalid }
            let before = windows
            if try correctWindow(&window, key: key.uuidString) {
                let data = try PropertyListSerialization.data(fromPropertyList: window, format: .binary, options: 0)
                files.append(Change(url: url, before: bytes, after: data))
            }
            if windows > before { record(url, bytes) }
        }
        // Older checks move into per-UTC-day calendar files. Correct only
        // this run's windows and include those files in the same transaction.
        for url in try directory(DiscoveryCalendarArchive(root: root).folder) where url.pathExtension == "plist" {
            guard let day = Int(url.deletingPathExtension().lastPathComponent),
                  day >= Int(run.start.timeIntervalSince1970 / 86400),
                  day <= Int(run.through.timeIntervalSince1970 / 86400) else { continue }
            try Task.checkCancellation()
            try requireLocal(url)
            let bytes = try Data(contentsOf: url)
            guard var rows = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Object] else { throw invalid }
            let before = windows
            var changed = false
            for (key, var window) in rows {
                guard try correctWindow(&window, key: key) else { continue }
                rows[key] = window
                changed = true
            }
            if windows > before { record(url, bytes) }
            if changed {
                let data = try PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0)
                files.append(Change(url: url, before: bytes, after: data))
            }
        }
        let preview = HistoricalProfilePreview(samples: samples, entries: entries, windows: windows, changes: files.count,
            revised: revised, edit: edit, original: original, fingerprint: Data(digest.finalize()))
        guard !files.isEmpty else { return Plan(run: run, preview: preview, files: []) }
        let combined = DiscoverySummary(archive + [run], morning: run.morning)
        for (url, text) in [(reportURL.deletingPathExtension().appendingPathExtension("txt"), run.summary),
                            (reports.folder.appendingPathComponent(run.morning + ".txt"), combined.text)] {
            try requireLocal(url)
            let before = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            if before != Data(text.utf8) { files.append(Change(url: url, before: before, after: Data(text.utf8))) }
        }
        return Plan(run: run, preview: preview, files: files)
    }

    /// Back up all changed metadata first. Each replacement is atomic. On an
    /// error, restore prior bytes in reverse order without overwriting new edits.
    private func commit(_ plan: Plan) throws -> URL {
        let backup = root.appending(path: "Profile Backups/" + plan.run.id.uuidString + "-" + UUID().uuidString)
        try requireLocal(backup)
        func check(_ file: Change, expected: Data?) throws {
            let data = fm.fileExists(atPath: file.url.path) ? try Data(contentsOf: file.url) : nil
            guard data == expected else { throw RadioError.message("Files changed during correction. Refresh the report and try again.") }
        }
        func restoreDate(_ file: Change) throws {
            if let date = file.modified { try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.url.path) }
        }
        for file in plan.files {
            try Task.checkCancellation()
            try check(file, expected: file.before)
            guard let before = file.before else { continue }
            let relative = file.url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)
            let copy = backup.appendingPathComponent(String(relative))
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try before.write(to: copy, options: .withoutOverwriting)
        }
        var completed = [Change]()
        do {
            for file in plan.files {
                try Task.checkCancellation()
                try check(file, expected: file.before)
                if file.before == nil { try fm.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true) }
                try file.after.write(to: file.url, options: .atomic)
                completed.append(file)
                try restoreDate(file)
                try check(file, expected: file.after)
            }
        } catch {
            var failed = false
            for file in completed.reversed() {
                do {
                    try check(file, expected: file.after)
                    if let before = file.before {
                        try before.write(to: file.url, options: .atomic)
                        try restoreDate(file)
                    } else { try fm.removeItem(at: file.url) }
                } catch { failed = true }
            }
            if failed { throw RadioError.message("Some files could not be restored. Original metadata is in " + backup.path) }
            throw error
        }
        return backup
    }
}
