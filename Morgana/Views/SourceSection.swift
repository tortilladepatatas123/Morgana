import SwiftUI

/// Music source picker (local or a server), in Settings.
/// Doesn't appear if no server is configured.
struct SourceSection: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var servers: ServerStore

    var body: some View {
        if !servers.servers.isEmpty {
            Section("Music source") {
                Picker(
                    "Music source",
                    selection: Binding(get: { store.activeSource }, set: { store.setSource($0) })
                ) {
                    Label("Local", systemImage: "iphone").tag(UUID?.none)
                    ForEach(servers.servers) { server in
                        Label(server.name, systemImage: "server.rack").tag(UUID?.some(server.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }
}
