import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.appAccent) var appAccent
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var userData: PlaylistStore
    @State private var showingImporter = false
    @AppStorage("home.rows") private var homeRows = false
    @AppStorage(Accent.storageKey) private var accentHex = ""

    var body: some View {
        NavigationStack {
            List {
                SourceSection()

                Section {
                    ForEach(store.folders) { folder in
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(appAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                MarqueeText(text: folder.name, color: Color.primary)
                                Text("\(store.trackCount(folderID: folder.id)) songs")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { store.removeFolders(at: $0) }

                    Button {
                        showingImporter = true
                    } label: {
                        Label("Add folder", systemImage: "folder.badge.plus")
                    }
                } header: {
                    Text("Music folders")
                } footer: {
                    Text("Local files aren't copied or sent anywhere: the app reads them directly from the folder you choose. If they're in iCloud Drive, keep them downloaded.")
                }

                Section {
                    Button {
                        store.rescan()
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isScanning || store.folders.isEmpty)

                    if store.isScanning {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(store.scanStatus)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ServerSettingsSections()

                Section("Appearance") {
                    NavigationLink {
                        TabSettingsView()
                    } label: {
                        Label("Tab bar", systemImage: "dock.rectangle")
                    }
                    Picker(selection: $homeRows) {
                        Text("Grid").tag(false)
                        Text("Rows").tag(true)
                    } label: {
                        Label("Home layout", systemImage: "rectangle.grid.1x2")
                    }
                    ColorPicker(selection: Binding(
                        get: { Accent.color(accentHex) },
                        set: { accentHex = Accent.hex($0) }
                    ), supportsOpacity: false) {
                        Label("Accent color", systemImage: "paintpalette")
                    }
                    if !accentHex.isEmpty {
                        Button("Use default color") { accentHex = "" }
                    }
                }

                Section("Library") {
                    LabeledContent("Songs", value: "\(store.tracks.count)")
                    LabeledContent("Albums", value: "\(store.albums.count)")
                    LabeledContent("Artists", value: "\(store.artists.count)")
                    LabeledContent("Genres", value: "\(store.genres.count)")
                    LabeledContent("Favorites", value: "\(store.tracks(for: userData.favorites).count)")
                    LabeledContent("Playlists", value: "\(userData.playlists.count)")
                }
            }
            .miniPlayerBottomSpacing()
            .navigationTitle("Settings")
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    store.addFolder(url)
                case .failure(let error):
                    store.errorMessage = error.localizedDescription
                }
            }
            .alert(
                "Error",
                isPresented: Binding(
                    get: { store.errorMessage != nil },
                    set: { if !$0 { store.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(store.errorMessage ?? "")
            }
        }
        .miniPlayerInset()
    }
}
