import Foundation
import Combine
import Network

/// Estado de la red: si hay conexión y si es de datos móviles.
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var isOnline = true
    /// Datos móviles, o una red que iOS marca como «de pago» (punto de acceso de otro teléfono).
    @Published private(set) var isCellular = false

    var onChange: (@MainActor () -> Void)?

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            // Con una VPN (Tailscale) la ruta puede aparecer como «otra»: se mira qué hay debajo.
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
        // También avisa si solo cambia de red (otra Wi-Fi), porque puede cambiar la dirección válida.
        onChange?()
    }
}
