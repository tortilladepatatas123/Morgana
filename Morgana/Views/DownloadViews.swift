import SwiftUI

/// Download options for a menu. Shows nothing for local tracks.
struct DownloadMenuItems: View {
    let tracks: [Track]

    @EnvironmentObject var downloads: DownloadStore

    var body: some View {
        let remote = tracks.filter { $0.serverID != nil }
        let missing = remote.filter { downloads.state($0.id) == .missing }
        let existing = remote.filter { downloads.state($0.id) != .missing }

        if !missing.isEmpty {
            Button {
                downloads.download(missing)
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
        if !existing.isEmpty {
            Button(role: .destructive) {
                downloads.remove(existing.map { $0.id })
            } label: {
                Label(remote.count == 1 ? "Remove download" : "Remove downloads", systemImage: "trash")
            }
        }
    }
}

/// Top bar button to download all the tracks on a screen.
struct DownloadToolbarMenu: View {
    let tracks: [Track]

    var body: some View {
        if tracks.contains(where: { $0.serverID != nil }) {
            Menu {
                DownloadMenuItems(tracks: tracks)
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .accessibilityLabel("Downloads")
        }
    }
}

/// Small indicator of a track's download state.
struct DownloadBadge: View {
    let trackID: UUID

    @EnvironmentObject var downloads: DownloadStore

    var body: some View {
        switch downloads.state(trackID) {
        case .missing:
            EmptyView()
        case .queued:
            icon("clock")
        case .downloading:
            ProgressView().controlSize(.mini)
        case .done:
            icon("arrow.down.circle.fill")
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

/// Songs from the active server available offline.
struct DownloadsView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var downloads: DownloadStore

    var body: some View {
        TrackListView(
            title: "Downloads",
            tracks: store.tracks.filter { downloads.records[$0.id] != nil },
            emptyText: "No downloads yet.\nPress and hold a song and choose “Download”."
        )
    }
}
