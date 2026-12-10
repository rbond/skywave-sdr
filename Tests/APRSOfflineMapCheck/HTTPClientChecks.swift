import Foundation

/// Exercises the real URLSession transport without opening a network socket.
private final class OfflineHTTPFixture: URLProtocol, @unchecked Sendable {
    final class References: @unchecked Sendable {
        weak var task: URLSessionTask?
        weak var delegate: (any URLSessionTaskDelegate)?
        init(_ task: URLSessionTask?) { self.task = task; delegate = task?.delegate }
    }
    struct Observation: Sendable {
        let url: URL
        let taskID: Int
        let userAgent: String?
        let encoding: String?
        let hadDelegate: Bool
        let references: References
    }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Observation] = []
        func append(_ value: Observation) { lock.withLock { values.append(value) } }
        var observations: [Observation] { lock.withLock { values } }
    }
    static let state = State()
    private let lock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canInit(with task: URLSessionTask) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.state.append(.init(url: request.url!, taskID: task?.taskIdentifier ?? -1,
            userAgent: request.value(forHTTPHeaderField: "User-Agent"),
            encoding: request.value(forHTTPHeaderField: "Accept-Encoding"),
            hadDelegate: task?.delegate != nil, references: .init(task)))
        if request.url!.path.hasPrefix("/held") {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { [self] in respond() }
        } else { respond() }
    }
    override func stopLoading() { lock.withLock { stopped = true } }

    private func respond() {
        guard !lock.withLock({ stopped }) else { return }
        let url = request.url!, path = url.path
        if path == "/redirect-out" || path == "/redirect-in" {
            let target = URL(string: path == "/redirect-out"
                ? "https://example.com/refused" : "https://tiles.openfreemap.org/redirected")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        let headers = ["Content-Type": path == "/html" ? "text/html" : "application/octet-stream"]
            .merging(path == "/oversize-header" ? ["Content-Length": "20"] : [:]) { $1 }
        let response = HTTPURLResponse(url: url, statusCode: path == "/unavailable" ? 503 : 200,
            httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("tile".utf8))
        if path == "/oversize-stream" { client?.urlProtocol(self, didLoad: Data("more".utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor func checkOfflineHTTPClient(_ check: (Bool, String) -> Void) async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OfflineHTTPFixture.self]
    let client = APRSOfflineHTTPClient(configuration: configuration)
    func url(_ path: String) -> URL { URL(string: "https://tiles.openfreemap.org" + path)! }
    let first = try await client.data(from: url("/first"), maximumBytes: 4)
    let second = try await client.data(from: url("/second"), maximumBytes: 4)
    check(first == Data("tile".utf8) && second == first, "Sequential real transport requests retain their exact response bytes")
    let sequential = OfflineHTTPFixture.state.observations
    check(sequential.count == 2 && sequential[0].taskID >= 0 && sequential[0].taskID != sequential[1].taskID,
          "A client reuses one URLSession instead of creating a fresh task-one session for each tile")
    check(sequential.allSatisfy(\.hadDelegate), "Each live request has its own retained task delegate before completion")
    check(sequential.allSatisfy { $0.userAgent == APRSOfflineProvider.userAgent && $0.encoding == "identity" },
          "Reused sessions retain the app User-Agent and identity encoding on every request")

    let cancelled = Task { try await client.data(from: url("/held-cancel"), maximumBytes: 4) }
    let survivor = Task { try await client.data(from: url("/held-survive"), maximumBytes: 4) }
    let startDeadline = ContinuousClock.now.advanced(by: .seconds(2))
    while OfflineHTTPFixture.state.observations.filter({ $0.url.path.hasPrefix("/held") }).count < 2,
          ContinuousClock.now < startDeadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    check(OfflineHTTPFixture.state.observations.filter { $0.url.path.hasPrefix("/held") }.count == 2,
          "Separate request delegates can have concurrent transfers in the same session")
    cancelled.cancel()
    do { _ = try await cancelled.value; check(false, "A cancelled request must fail") }
    catch is CancellationError { check(true, "Cancellation completes the cancelled request exactly once") }
    let survivingBytes = try await survivor.value
    check(survivingBytes == Data("tile".utf8), "Cancelling one request keeps its concurrent sibling alive")
    let afterCancellation = try await client.data(from: url("/after-cancellation"), maximumBytes: 4)
    check(afterCancellation == first, "The session remains usable after cancelling one task")

    let sizeFailureSurvivor = Task { try await client.data(from: url("/held-size-survive"), maximumBytes: 4) }
    let siblingDeadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !OfflineHTTPFixture.state.observations.contains(where: { $0.url.path == "/held-size-survive" }),
          ContinuousClock.now < siblingDeadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    check(OfflineHTTPFixture.state.observations.contains { $0.url.path == "/held-size-survive" },
          "A valid sibling is active when another request exceeds its streaming size bound")
    do {
        _ = try await client.data(from: url("/oversize-stream"), maximumBytes: 4)
        check(false, "Streaming beyond the size bound must fail")
    } catch { check(true, "Streaming data is bounded without trusting Content-Length") }
    let sizeFailureSurvivingBytes = try await sizeFailureSurvivor.value
    check(sizeFailureSurvivingBytes == first, "An oversized stream cancels only its own task while its valid sibling completes")

    for path in ["/oversize-header", "/html", "/unavailable", "/redirect-out"] {
        do {
            _ = try await client.data(from: url(path), maximumBytes: 4)
            check(false, "Transport should reject " + path)
        } catch {
            check(error is APRSOfflineMapError, "Real transport explicitly refuses " + path + " instead of waiting for a timeout")
        }
    }
    check(!OfflineHTTPFixture.state.observations.contains { $0.url.host != "tiles.openfreemap.org" },
          "Cross-host redirects never start another request")
    let redirected = try await client.data(from: url("/redirect-in"), maximumBytes: 4)
    check(redirected == first, "A permitted same-provider redirect still completes")
    let beforeInvalid = OfflineHTTPFixture.state.observations.count
    do {
        _ = try await client.data(from: URL(string: "https://example.com/invalid")!, maximumBytes: 4)
        check(false, "An invalid initial host must fail")
    } catch { check(OfflineHTTPFixture.state.observations.count == beforeInvalid, "An invalid initial URL is refused before any request") }

    let cancelledBeforeStart = Task { try await client.data(from: url("/pre-cancelled"), maximumBytes: 4) }
    cancelledBeforeStart.cancel()
    do { _ = try await cancelledBeforeStart.value; check(false, "A pre-cancelled request must fail") }
    catch is CancellationError {
        check(!OfflineHTTPFixture.state.observations.contains { $0.url.path == "/pre-cancelled" },
              "Cancellation before request setup never starts a URLSession task")
    }
    let releaseDeadline = ContinuousClock.now.advanced(by: .seconds(2))
    while OfflineHTTPFixture.state.observations.contains(where: { $0.references.delegate != nil }),
          ContinuousClock.now < releaseDeadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    check(OfflineHTTPFixture.state.observations.allSatisfy { $0.references.delegate == nil },
          "Completed, refused and cancelled requests release their task delegates while the shared session stays alive")
}
