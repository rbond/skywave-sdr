import Foundation
import Darwin

// Resolve the C driver dynamically so the app can report missing drivers cleanly.
let path = ProcessInfo.processInfo.environment["SKYWAVE_RTL_LIBRARY"] ?? "/opt/homebrew/lib/librtlsdr.dylib"
guard let library = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
    fputs("Cannot load RTL-SDR driver: \(String(cString: dlerror()))\n", stderr)
    exit(1)
}
func symbol<T>(_ name: String, as type: T.Type) -> T {
    guard let pointer = dlsym(library, name) else {
        fputs("Missing driver function: \(name)\n", stderr)
        exit(1)
    }
    return unsafeBitCast(pointer, to: type)
}
let count = symbol("rtlsdr_get_device_count", as: (@convention(c) () -> UInt32).self)
let name = symbol("rtlsdr_get_device_name", as: (@convention(c) (UInt32) -> UnsafePointer<CChar>?).self)
let total = count()
print("RTL-SDR receivers found: \(total)")
for index in 0..<total {
    print("\(index): \(name(index).map { String(cString: $0) } ?? "Unknown")")
}
guard total > 0 else { exit(2) }
let open = symbol("rtlsdr_open", as: (@convention(c) (UnsafeMutablePointer<OpaquePointer?>, UInt32) -> Int32).self)
let close = symbol("rtlsdr_close", as: (@convention(c) (OpaquePointer) -> Int32).self)
var device: OpaquePointer?
let result = open(&device, 0)
guard result == 0, let device else {
    fputs("Cannot open receiver (\(result)). Stop reception in SDR++ and retry.\n", stderr)
    exit(3)
}
defer { _ = close(device) }
print("Receiver opened successfully.")
