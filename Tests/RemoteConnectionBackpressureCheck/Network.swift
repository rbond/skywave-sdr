import Foundation

/// A deterministic Network.framework stand-in. The production transport source
/// imports this test module unchanged; sends wait for explicit completion.
public final class NWConnection: @unchecked Sendable {
    public enum State { case setup, ready, failed(TestError), cancelled }
    public struct TestError: LocalizedError, Sendable {
        public var errorDescription: String? { "Injected transport failure" }
    }
    public enum SendCompletion { case contentProcessed((TestError?) -> Void) }
    private let lock = NSLock()
    private var worker: DispatchQueue?
    private var sent: [Data] = []
    private var completions: [(TestError?) -> Void] = []
    private var cancelled = false
    private var handler: ((State) -> Void)?
    public var stateUpdateHandler: ((State) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }
    public init() {}
    public var sentData: [Data] { lock.withLock { sent } }
    public var isCancelled: Bool { lock.withLock { cancelled } }
    public func start(queue: DispatchQueue) {
        lock.withLock { worker = queue }
        stateUpdateHandler?(.ready)
    }
    public func send(content: Data, completion: SendCompletion) {
        lock.withLock {
            sent.append(content)
            if case .contentProcessed(let callback) = completion { completions.append(callback) }
        }
    }
    public func receive(minimumIncompleteLength: Int, maximumLength: Int,
                        completion: @escaping (Data?, Int?, Bool, TestError?) -> Void) {}
    public func cancel() { lock.withLock { cancelled = true } }

    public func pauseWorker() -> DispatchSemaphore {
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        lock.withLock { worker! }.async { entered.signal(); resume.wait() }
        precondition(entered.wait(timeout: .now() + 3) == .success, "Worker did not pause")
        return resume
    }
    public func drainWorker() { lock.withLock { worker! }.sync {} }
    public func completeSends() {
        let callbacks = lock.withLock { () -> [(TestError?) -> Void] in
            let result = completions; completions = []; return result
        }
        lock.withLock { worker! }.sync { callbacks.forEach { $0(nil) } }
    }
}
