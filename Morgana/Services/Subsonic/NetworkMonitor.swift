import Foundation
import Combine
import Network

/// Network state: whether there's a connection and whether it's mobile data.
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var isOnline = true
    /// Mobile data, or a network iOS marks as "expensive" (another phone's hotspot).
    @Published private(set) var isCellular = false

    var onChange: (@MainActor () -> Void)?

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            // With a VPN (Tailscale) the path may show up as "other": we check what's underneath.
            let hasWired = path.availableInterfaces.contains { $0.type == .wifi || $0.type == .wiredEthernet }
            let hasCellular = path.availableInterfaces.contains { $0.type == .cellular }
            let cellular = path.isExpensive || path.usesInterfaceType(.cellular) || (hasCellular && !hasWired)
            Task { @MainActor in self?.apply(online: online, cellular: cellular) }
        }
        monitor.start(queue: DispatchQueue(label: "morgana.network"))
    }

    private func apply(online: Bool, cellular: Bool) {
        isOnline = online
        isCellular = cellular
        // Also notifies if only the network changes (another Wi-Fi), because the valid address may change.
        onChange?()
    }
}
