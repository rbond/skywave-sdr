import Foundation

@main
struct EmergencyFrequencyCheck {
    @MainActor
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Emcom/frequencies.json")
        let store = EmergencyFrequencyStore(url: url)
        precondition(store.loadError == nil)
        precondition(store.entries(for: .emergency).count == 25)
        precondition(store.entries(for: .listening).count == 11)
        precondition(store.entries(for: .hf).count == 5)

        for chart in EmergencyFrequencyChart.allCases {
            let entry = EmergencyFrequencyEntry(" 145.500 MHz \n", " Local calling \n")
            let count = store.entries(for: chart).count
            try store.save(entry, in: chart)
            let saved = store.entries(for: chart).last!
            precondition(saved.id == entry.id && saved.frequency == "145.500 MHz" && saved.usage == "Local calling")
            var changed = saved
            changed.frequency = "145.550 MHz"
            changed.usage = "Updated local plan"
            try store.save(changed, in: chart)
            precondition(store.entries(for: chart).count == count + 1)
            precondition(store.entries(for: chart).last == changed)
            let reopened = EmergencyFrequencyStore(url: url)
            precondition(reopened.loadError == nil && reopened.entries(for: chart) == store.entries(for: chart))
            try store.delete(changed, from: chart)
            precondition(store.entries(for: chart).count == count)
        }

        let duplicateFrequency = EmergencyFrequencyEntry(store.entries(for: .emergency)[0].frequency, "Different use")
        try store.save(duplicateFrequency, in: .emergency)
        precondition(store.entries(for: .emergency).count == 26)
        try store.delete(duplicateFrequency, from: .emergency)
        precondition(store.entries(for: .emergency).count == 25)

        let before = try Data(contentsOf: url)
        do {
            try store.save(EmergencyFrequencyEntry(" \n", "Description"), in: .hf)
            preconditionFailure("Blank frequencies must be rejected")
        } catch EmergencyFrequencyStore.StoreError.requiredFields { }
        do {
            try store.save(EmergencyFrequencyEntry("14 MHz", " \n"), in: .hf)
            preconditionFailure("Blank descriptions must be rejected")
        } catch EmergencyFrequencyStore.StoreError.requiredFields { }
        let afterValidation = try Data(contentsOf: url)
        precondition(afterValidation == before)

        for entry in store.entries(for: .hf) { try store.delete(entry, from: .hf) }
        let emptied = EmergencyFrequencyStore(url: url)
        precondition(emptied.loadError == nil && emptied.entries(for: .hf).isEmpty)
        precondition(emptied.entries(for: .emergency) == store.entries(for: .emergency))

        let corruptURL = root.appendingPathComponent("corrupt.json")
        let corruptData = Data("invalid saved data".utf8)
        try corruptData.write(to: corruptURL)
        let corrupt = EmergencyFrequencyStore(url: corruptURL)
        precondition(corrupt.loadError != nil)
        do {
            try corrupt.save(EmergencyFrequencyEntry("14 MHz", "Test"), in: .hf)
            preconditionFailure("An unreadable file must not be overwritten")
        } catch EmergencyFrequencyStore.StoreError.unreadable { }
        let afterFailedLoad = try Data(contentsOf: corruptURL)
        precondition(afterFailedLoad == corruptData)
        try before.write(to: corruptURL)
        corrupt.reload()
        precondition(corrupt.loadError == nil && corrupt.entries(for: .hf).count == 5)

        let blockedParent = root.appendingPathComponent("not-a-directory")
        try Data().write(to: blockedParent)
        let blocked = EmergencyFrequencyStore(url: blockedParent.appendingPathComponent("frequencies.json"))
        let unchanged = blocked.entries(for: .hf)
        do {
            try blocked.save(EmergencyFrequencyEntry("14 MHz", "Test"), in: .hf)
            preconditionFailure("Writing below a regular file must fail")
        } catch { }
        precondition(blocked.entries(for: .hf) == unchanged)

        print("PASS: per-chart create/update/delete, stable identity, persistence, empty charts, validation, load recovery, and failed-save protection")
    }
}
