import SwiftUI

@main
struct MorganaApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var player = PlayerManager()
    @StateObject private var userData = PlaylistStore()
    @StateObject private var servers = ServerStore()
    @StateObject private var network = NetworkMonitor()
    @StateObject private var downloads = DownloadStore()

    @Environment(\.scenePhase) private var scenePhase
    @State private var isWired = false

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(userData)
                .environmentObject(servers)
                .environmentObject(network)
                .environmentObject(downloads)
                .onAppear {
                    guard !isWired else { return }
                    isWired = true
                    AppWiring.connect(
                        library: store, player: player, userData: userData,
                        servers: servers, network: network, downloads: downloads
                    )
                }
                .onChange(of: store.activeSource) { source in
                    userData.activeSource = source
                    if let source { servers.syncIfStale(source) }
                }
                .onChange(of: scenePhase) { phase in
                    guard phase == .active, isWired else { return }
                    servers.networkChanged()
                    downloads.pump()
                }
        }
    }
}
