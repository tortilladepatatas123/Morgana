import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var store: LibraryStore
    @AppStorage(AppTab.storageKey) private var savedTabs = AppTab.defaultValue
    @State private var selection = AppTab.home
    @AppStorage(Accent.storageKey) private var accentHex = ""

    var body: some View {
        TabView(selection: $selection) {
            ForEach(AppTab.decode(savedTabs)) { tab in
                page(tab)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .miniPlayerAccessory()
        .sheet(isPresented: $player.showNowPlaying) {
            NowPlayingView()
                .serviceAlerts()
                .environmentObject(player)
                .presentationDragIndicator(.visible)
        }
        .serviceAlerts(isEnabled: !player.showNowPlaying)
        // Outermost, so it also reaches the sheets and alerts above.
        .environment(\.appAccent, Accent.color(accentHex))
        .tint(Accent.color(accentHex))
        .onAppear { Accent.applyToWindows(accentHex) }
        .onChange(of: accentHex) { Accent.applyToWindows($0) }
    }

    @ViewBuilder
    private func page(_ tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView()
        case .search: SearchView()
        case .albums: AlbumsView()
        case .artists: ArtistsView()
        case .songs: tabStack { TrackListView(title: "Songs", tracks: store.tracks) }
        case .favorites: tabStack { FavoritesView() }
        case .genres: tabStack { GenresView() }
        case .playlists: tabStack { PlaylistsView() }
        case .settings: SettingsView()
        }
    }

    /// Screens that are normally opened from Home need their own navigation when they're a tab.
    private func tabStack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
        }
        .id(store.activeSource)
        .miniPlayerInset()
    }
}
