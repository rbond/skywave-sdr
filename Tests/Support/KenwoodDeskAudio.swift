import Foundation
final class FakeDeskAudio: KenwoodAudioInput, @unchecked Sendable {
 let lock = NSLock()
 var started = false, stopped = false, deviceID = ""
 var shouldFail = false
 var deliverInitialSamples = true
 private var receiver: (@Sendable ([Float]) -> Void)?
 func emit(_ samples: [Float]) { lock.withLock { receiver }?(samples) }
 func start(device: KenwoodAudioDevice, receive: @escaping @Sendable ([Float]) -> Void) throws {
  if shouldFail { throw KenwoodControlError.message("Test audio unavailable") }
  lock.withLock { started = true; deviceID = device.id; receiver = receive }
  if deliverInitialSamples { receive((0..<2048).map { sin(2 * .pi * 1000 * Float($0) / 48000) * 0.3 }) }
 }
 func stop() { lock.withLock { stopped = true; receiver = nil } }
}
