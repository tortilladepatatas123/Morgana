import SwiftUI

/// Alerts for playback, server, download and playlist errors.
struct ServiceAlerts: ViewModifier {
    /// Only one screen at a time should show the alerts.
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
            "Notice",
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
