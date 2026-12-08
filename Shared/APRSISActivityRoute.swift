import Combine
import Foundation

/// A notification opens retained Internet station details. It never connects a
/// feed, changes a subscription, or chooses an RF message/transmit destination.
@MainActor final class APRSISActivityRoute: ObservableObject {
    static let shared = APRSISActivityRoute()
    @Published private(set) var event: UUID?
    private(set) var source = ""

    func open(_ source: String) {
        guard let call = try? APRSISCallsign.normalized(source) else { return }
        self.source = call
        event = UUID()
    }

    func clear() { event = nil }
}
