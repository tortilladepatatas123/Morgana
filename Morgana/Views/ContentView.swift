import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            SongsView()
                .tabItem { Label("Songs", systemImage: "music.note") }
            AlbumsView()
                .tabItem { Label("Albums", systemImage: "square.stack") }
            ArtistsView()
                .tabItem { Label("Artists", systemImage: "music.mic") }
            FoldersView()
                .tabItem { Label("Folders", systemImage: "folder") }
        }
    }
}
