import Foundation

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skywave-log-check-\(UUID())",
                                                                             isDirectory: true)
defer { try? FileManager.default.removeItem(at: folder) }

let limit: UInt64 = 160
let log = SkywaveLog(folder: folder, maximumBytes: limit)
let secondWriter = SkywaveLog(folder: folder, maximumBytes: limit)
let message = String(repeating: "x", count: 80)

for index in 1...4 {
    // Independent writers use the same on-disk lock, even across app instances.
    let writer = index.isMultiple(of: 2) ? secondWriter : log
    writer.record(.receiver, "event-\(index)\n\(message)", level: .warning)
    writer.flush()
}

for (index, file) in ["Skywave.log", "Skywave.log.1", "Skywave.log.2"].enumerated() {
    let url = folder.appendingPathComponent(file)
    let data = try Data(contentsOf: url)
    let text = String(decoding: data, as: UTF8.self)
    precondition(text.contains("[warning] [receiver] event-\(4 - index) \(message)"))
    precondition(text.split(whereSeparator: \.isNewline).count == 1 && text.hasSuffix("\n"))
    precondition(data.count <= limit)
    let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
    precondition(permissions?.intValue == 0o600)
}

let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("Skywave.log") }
precondition(files.count == 3)
print("PASS: runtime log append, line formatting, rotation, retention, and file permissions")
