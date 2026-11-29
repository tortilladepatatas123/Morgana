import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "house") }
            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            AlbumsView()
                .tabItem { Label("Albums", systemImage: "square.stack") }
            ArtistsView()
                .tabItem { Label("Artists", systemImage: "music.mic") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .miniPlayerAccessory()
        .sheet(isPresented: $player.showNowPlaying) {
            NowPlayingView()
                .serviceAlerts()
                .environmentObject(player)
                .presentationDragIndicator(.visible)
        }
        .serviceAlerts(isEnabled: !player.showNowPlaying)
    }
}
