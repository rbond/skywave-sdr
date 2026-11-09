import Foundation

extension Bundle {
    var skywaveDecoderTools: URL? {
        if let bundled = resourceURL?.appendingPathComponent("DecoderTools", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        guard let projectPath = object(forInfoDictionaryKey: "SkywaveDeveloperToolsPath") as? String,
              !projectPath.isEmpty else { return nil }
        return URL(fileURLWithPath: projectPath, isDirectory: true)
    }
}
