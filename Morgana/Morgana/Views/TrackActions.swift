import SwiftUI

/// Context menu (press and hold) and swipe gesture for favorites and playlists.
struct TrackActionsModifier: ViewModifier {
    let track: Track
    let swipe: Bool

    @EnvironmentObject var userData: PlaylistStore
    @State private var showAddToPlaylist = false

    private var isFavorite: Bool { userData.isFavorite(track.id) }

    func body(content: Content) -> some View {
        let base = content
            .contextMenu {
                Button {
                    userData.toggleFavorite(track.id)
                } label: {
                    Label(
                        isFavorite ? "Remove from favorites" : "Add to favorites",
                        systemImage: isFavorite ? "star.slash" : "star"
                    )
                }
                Button {
                    showAddToPlaylist = true
                } label: {
                    Label("Add to a playlist…", systemImage: "text.badge.plus")
                }
            }
            .sheet(isPresented: $showAddToPlaylist) {
                AddToPlaylistSheet(trackIDs: [track.id])
            }

        if swipe {
            base.swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    userData.toggleFavorite(track.id)
                } label: {
                    Label(isFavorite ? "Remove" : "Favorite", systemImage: isFavorite ? "star.slash" : "star.fill")
                }
                .tint(.yellow)
            }
        } else {
            base
        }
    }
}

extension View {
    /// - Parameter swipe: `false` on screens with their own swipe gesture (e.g. editing a playlist).
    func trackActions(_ track: Track, swipe: Bool = true) -> some View {
        modifier(TrackActionsModifier(track: track, swipe: swipe))
    }
}

/// Sheet to type a name (create or rename a playlist).
struct PlaylistNameSheet: View {
    let title: String
    let confirmTitle: String
    var initialName = ""
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Playlist name", text: $name)
                    .submitLabel(.done)
                    .onSubmit(submit)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: submit)
                        .disabled(!isValid)
                }
            }
            .onAppear { name = initialName }
        }
        .presentationDetents([.height(220)])
    }

    private func submit() {
        guard isValid else { return }
        onSubmit(name)
        dismiss()
    }
}

/// Sheet to choose which playlist to add one or more tracks to, or create a new one.
struct AddToPlaylistSheet: View {
    let trackIDs: [UUID]

    @EnvironmentObject var userData: PlaylistStore
    @Environment(\.dismiss) private var dismiss
    @State private var showNew = false

    var body: some View {
        NavigationStack {
            List {
                Button {
                    showNew = true
                } label: {
                    Label("New playlist", systemImage: "plus")
                }

                Button {
                    userData.addFavorites(trackIDs)
                    dismiss()
                } label: {
                    Label("Favorites", systemImage: "star")
                }

                ForEach(userData.playlists) { playlist in
                    Button {
                        userData.add(trackIDs, to: playlist.id)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "music.note.list")
                                .foregroundStyle(.secondary)
                            Text(playlist.name)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            if trackIDs.allSatisfy({ playlist.trackIDs.contains($0) }) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add to a playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(isPresented: $showNew) {
                PlaylistNameSheet(title: "New playlist", confirmTitle: "Create") { name in
                    userData.createPlaylist(name: name, trackIDs: trackIDs)
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
