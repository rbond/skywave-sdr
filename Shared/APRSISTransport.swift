import Foundation
import Network

enum APRSISTransportEvent: Sendable {
    case ready
    case bytes(Data)
    case closed(String?)
}

/// The only outbound operations are a fixed receive-only login and a typed
/// subscription. Even the transport interface cannot accept an APRS data packet.
@MainActor protocol APRSISTransport: AnyObject {
    var onEvent: ((APRSISTransportEvent) -> Void)? { get set }
    func start(host: String, port: UInt16)
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void)
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void)
    func cancel()
}

@MainActor final class APRSISNativeTransport: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    private var connection: NWConnection?
    private var generation = UUID()
    private var ready = false
    private let queue = DispatchQueue(label: "skywave.aprs-is.transport", qos: .utility)

    func start(host: String, port: UInt16) {
        cancel()
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            onEvent?(.closed("The APRS-IS server port is invalid.")); return
        }
        let token = UUID(); generation = token
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                Task { @MainActor in self?.didBecomeReady(token: token) }
            case .waiting(let error), .failed(let error):
                let reason = error.localizedDescription
                Task { @MainActor in self?.finish(reason, token: token) }
            case .cancelled:
                Task { @MainActor in self?.finish(nil, token: token) }
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { writeControl(try configuration.loginLine(version: version), completion: completion) }
        catch { completion(error.localizedDescription) }
    }

    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { writeControl(try subscription.controlLine(), completion: completion) }
        catch { completion(error.localizedDescription) }
    }

    private func writeControl(_ text: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        guard ready, let connection else { completion("The APRS-IS TCP connection is not open."); return }
        let token = generation
        connection.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
            let reason = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                completion(reason)
            }
        })
    }

    func cancel() {
        generation = UUID(); ready = false
        let previous = connection; connection = nil
        previous?.stateUpdateHandler = nil; previous?.cancel()
    }

    private func didBecomeReady(token: UUID) {
        guard generation == token, connection != nil, !ready else { return }
        ready = true; onEvent?(.ready)
        receive(token: token)
    }

    private func receive(token: UUID) {
        guard generation == token, let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            let reason = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if let data, !data.isEmpty { self.onEvent?(.bytes(data)) }
                guard self.generation == token else { return }
                if complete || reason != nil { self.finish(reason, token: token) }
                else { self.receive(token: token) }
            }
        }
    }

    private func finish(_ reason: String?, token: UUID) {
        guard generation == token, connection != nil else { return }
        cancel()
        onEvent?(.closed(reason))
    }
}
