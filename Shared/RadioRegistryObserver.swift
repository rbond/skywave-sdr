import Combine
import Foundation

@MainActor final class RadioRegistryObserver: ObservableObject {
    let registry: RadioRegistry
    @Published private(set) var revision = 0
    private var observation: AnyCancellable?
    var radios: [PhysicalRadio] { registry.inventory.radios.filter { !$0.endpoints.isEmpty } }
    init(registry: RadioRegistry = .shared) {
        self.registry = registry
        observation = NotificationCenter.default.publisher(for: RadioRegistry.changed, object: registry)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.revision &+= 1 }
    }
}
