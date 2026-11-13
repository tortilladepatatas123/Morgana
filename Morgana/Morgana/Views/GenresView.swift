import SwiftUI

struct GenresView: View {
    @EnvironmentObject var store: LibraryStore

    var body: some View {
        Group {
            if store.genres.isEmpty {
                Text("No genres yet.\nThey're read from the GENRE tag of your FLAC files.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.genres) { genre in
                    NavigationLink {
                        TrackListView(title: genre.name, tracks: genre.tracks)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "guitars")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(genre.name).lineLimit(1)
                                Text("\(genre.tracks.count) songs")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Genres")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerBottomSpacing()
    }
}
