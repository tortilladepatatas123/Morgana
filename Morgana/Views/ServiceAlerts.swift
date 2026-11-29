import SwiftUI

/// Avisos de errores de reproducción, servidor, descargas y listas.
struct ServiceAlerts: ViewModifier {
    /// Solo una pantalla a la vez debe mostrar los avisos.
    let isEnabled: Bool

    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var userData: PlaylistStore
    @EnvironmentObject var servers: ServerStore
    @EnvironmentObject var downloads: DownloadStore

    private var message: String? {
        player.errorMessage ?? servers.errorMessage ?? userData.errorMessage ?? downloads.errorMessage
    }

    func body(content: Content) -> some View {
        content.alert(
            "Aviso",
            isPresented: Binding(
                get: { isEnabled && message != nil },
                set: { if !$0 { clear() } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func clear() {
        player.errorMessage = nil
        servers.errorMessage = nil
        userData.errorMessage = nil
        downloads.errorMessage = nil
    }
}

extension View {
    func serviceAlerts(isEnabled: Bool = true) -> some View {
        modifier(ServiceAlerts(isEnabled: isEnabled))
    }
}
