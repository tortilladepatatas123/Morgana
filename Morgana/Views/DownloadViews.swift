import SwiftUI

/// Opciones de descarga para un menú. No muestra nada con pistas locales.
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
                Label("Descargar", systemImage: "arrow.down.circle")
            }
        }
        if !existing.isEmpty {
            Button(role: .destructive) {
                downloads.remove(existing.map { $0.id })
            } label: {
                Label(remote.count == 1 ? "Quitar descarga" : "Quitar descargas", systemImage: "trash")
            }
        }
    }
}

/// Botón de la barra superior para descargar todas las pistas de una pantalla.
struct DownloadToolbarMenu: View {
    let tracks: [Track]

    var body: some View {
        if tracks.contains(where: { $0.serverID != nil }) {
            Menu {
                DownloadMenuItems(tracks: tracks)
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .accessibilityLabel("Descargas")
        }
    }
}

/// Indicador pequeño del estado de descarga de una pista.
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

/// Canciones del servidor activo disponibles sin conexión.
struct DownloadsView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var downloads: DownloadStore

    var body: some View {
        TrackListView(
            title: "Descargas",
            tracks: store.tracks.filter { downloads.records[$0.id] != nil },
            emptyText: "Todavía no hay descargas.\nMantén pulsada una canción y elige «Descargar»."
        )
    }
}
