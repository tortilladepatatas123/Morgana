import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var userData: PlaylistStore
    @EnvironmentObject var downloads: DownloadStore
    @AppStorage("home.rows") private var showRows = false

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: showRows ? 1 : 2)
    }

    var body: some View {
        NavigationStack {
            quickAccess
                .miniPlayerBottomSpacing()
                .navigationTitle("Home")
                .sourceMenu()
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.3)) { showRows.toggle() }
                        } label: {
                            Image(systemName: showRows ? "square.grid.2x2" : "rectangle.grid.1x2")
                        }
                        .accessibilityLabel(showRows ? "Show as grid" : "Show as rows")
                    }
                }
        }
        .id(store.activeSource)
        .miniPlayerInset()
    }

    private var quickAccess: some View {
        ScrollView {
            VStack(spacing: 20) {
                LazyVGrid(columns: columns, spacing: 12) {
                    NavigationLink {
                        TrackListView(title: "Songs", tracks: store.tracks)
                    } label: {
                        HomeCard(isRow: showRows, title: "Songs", systemImage: "music.note", tint: .pink, subtitle: "\(store.tracks.count)")
                    }

                    NavigationLink {
                        FavoritesView()
                    } label: {
                        HomeCard(
                            isRow: showRows,
                            title: "Favorites",
                            systemImage: "star.fill",
                            tint: .yellow,
                            subtitle: "\(store.tracks(for: userData.favorites).count)"
                        )
                    }

                    NavigationLink {
                        GenresView()
                    } label: {
                        HomeCard(isRow: showRows, title: "Genres", systemImage: "guitars", tint: .purple, subtitle: "\(store.genres.count)")
                    }

                    NavigationLink {
                        PlaylistsView()
                    } label: {
                        HomeCard(
                            isRow: showRows,
                            title: "Playlists",
                            systemImage: "music.note.list",
                            tint: .blue,
                            subtitle: "\(userData.playlists.count)"
                        )
                    }

                    if store.activeSource != nil {
                        NavigationLink {
                            DownloadsView()
                        } label: {
                            HomeCard(
                                isRow: showRows,
                                title: "Downloads",
                                systemImage: "arrow.down.circle.fill",
                                tint: .green,
                                subtitle: "\(store.tracks.filter { downloads.records[$0.id] != nil }.count)"
                            )
                        }
                    }
                }
                .buttonStyle(.plain)

                if store.tracks.isEmpty {
                    EmptyLibraryView()
                        .frame(minHeight: 260)
                }
            }
            .padding(16)
        }
    }
}

private struct HomeCard: View {
    var isRow = false
    let title: String
    let systemImage: String
    let tint: Color
    let subtitle: String

    var body: some View {
        Group {
            if isRow {
                HStack(spacing: 14) {
                    icon.frame(width: 32)
                    Text(title)
                        .font(.headline)
                    Spacer()
                    count
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    icon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                        count
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.title2)
            .foregroundStyle(tint)
    }

    private var count: some View {
        Text(subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
