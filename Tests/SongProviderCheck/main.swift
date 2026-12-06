import Foundation

final class SongURLProtocol: URLProtocol, @unchecked Sendable {
    // This harness sends one awaited request at a time. URLProtocol callbacks
    // and the awaiting caller never mutate fixture state concurrently.
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        Self.requests.append((request, data))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type":"application/json"] )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class SongCallbackBox: @unchecked Sendable {
    let lock = NSLock()
    var callbacks: [(UUID, Result<SongMatch, SongRecognitionError>)] = []
    let signal = DispatchSemaphore(value: 0)
    func receive(_ id: UUID, _ result: Result<SongMatch, SongRecognitionError>) {
        lock.lock(); callbacks.append((id, result)); lock.unlock(); signal.signal()
    }
    func snapshot() -> [(UUID, Result<SongMatch, SongRecognitionError>)] {
        lock.lock(); defer { lock.unlock() }; return callbacks
    }
}

@main struct SongProvidersCheck {
    static func main() async throws {
        let context = SongSourceContext(receiverID: "rtl:test", receiverName: "Test SDR",
            frequency: 101_100_000, mode: "Broadcast FM", program: 1, tuneEpoch: 23)
        let match = SongMatch(id: "song:test", title: "Dreams", artist: "Fleetwood Mac", genres: ["Rock"])
        let result = SongIdentificationResult(requestID: UUID(), source: context, match: match)
        let encoded = try JSONEncoder().encode(result)
        let decoded = try JSONDecoder().decode(SongIdentificationResult.self, from: encoded)
        precondition(decoded == result)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SongURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = OpenAISongDetailsClient(session: session)
        let key = "sk-test-provider-check-never-real"
        SongURLProtocol.body = Data(#"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"A concise introduction."}]}]}"#.utf8)
        let details = try await client.details(for: match, key: key)
        precondition(details == "A concise introduction.")
        let captured = SongURLProtocol.requests.last!
        let request = captured.request
        let body = try JSONSerialization.jsonObject(with: captured.body) as! [String: Any]
        precondition(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)")
        precondition(body["store"] as? Bool == false)
        precondition(body["model"] as? String == "gpt-6.1-terra")
        precondition(body["max_output_tokens"] as? Int == 600)
        let metadata = try JSONSerialization.jsonObject(with: Data((body["input"] as! String).utf8)) as! [String: Any]
        precondition(Set(metadata.keys) == Set(["title", "artist"]))
        precondition(!String(data: captured.body, encoding: .utf8)!.contains(key))

        try await client.testConnection(key: key)
        let testBody = try JSONSerialization.jsonObject(with: SongURLProtocol.requests.last!.body) as! [String: Any]
        precondition(testBody["max_output_tokens"] as? Int == 32)
        precondition(testBody["input"] as? String == "Reply with exactly OK.")

        for status in [401, 403, 404, 429, 503, 302] {
            SongURLProtocol.status = status
            SongURLProtocol.body = Data("SECRET BODY \(key)".utf8)
            let count = SongURLProtocol.requests.count
            do { _ = try await client.details(for: match, key: key); preconditionFailure("HTTP error accepted") }
            catch let error as OpenAISongDetailsError {
                precondition(!error.localizedDescription.contains(key))
                precondition(!error.localizedDescription.contains("SECRET BODY"))
            }
            precondition(SongURLProtocol.requests.count == count + 1, "unexpected retry")
        }
        SongURLProtocol.status = 200
        for body in [#"{"status":"incomplete","output":[]}"#, #"{"status":"completed","output":[]}"#, "bad json", String(repeating: "x", count: 131_073)] {
            SongURLProtocol.body = Data(body.utf8)
            do { _ = try await client.details(for: match, key: key); preconditionFailure("invalid output accepted") }
            catch is OpenAISongDetailsError {}
        }
        let count = SongURLProtocol.requests.count
        do { _ = try await client.details(for: match, key: "key\nheader"); preconditionFailure("invalid key accepted") }
        catch is SongCredentialError {}
        precondition(SongURLProtocol.requests.count == count)

        let recognizer = ShazamSongRecognizer()
        let callbacks = SongCallbackBox()
        let stale = UUID(), current = UUID()
        recognizer.start(requestID: stale) { id, result in callbacks.receive(id, result) }
        recognizer.cancel(requestID: stale)
        recognizer.append(samples: [0, 0], sampleRate: 12_000, requestID: stale)
        recognizer.start(requestID: current) { id, result in callbacks.receive(id, result) }
        recognizer.append(samples: [.nan, 0], sampleRate: 48_000, requestID: current)
        precondition(callbacks.signal.wait(timeout: .now() + 5) == .success)
        let received = callbacks.snapshot()
        precondition(received.count == 1 && received[0].0 == current)
        guard case .failure(.invalidAudio) = received[0].1 else { preconditionFailure("bad PCM accepted") }
        recognizer.cancel(requestID: current)
        print("PASS: model round-trip; metadata-only nonstored bounded API request; nested response parsing; explicit connection test; sanitized HTTP failures/no retries; malformed/oversized responses; key validation; cancelled-request suppression and invalid-PCM recognition.")
    }
}
