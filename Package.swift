// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "SkywaveSDR", platforms: [.macOS(.v14)], products: [.executable(name: "skywave-probe", targets: ["SkywaveProbe"])], targets: [.executableTarget(name: "SkywaveProbe")])
