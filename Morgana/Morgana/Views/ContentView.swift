import SwiftUI

struct ContentView: View {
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
    }
}
