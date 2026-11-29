import SwiftUI

/// Selector del origen de la música (local o un servidor) en la barra de navegación.
/// No aparece si no hay ningún servidor configurado.
private struct SourceMenuModifier: ViewModifier {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var servers: ServerStore

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if !servers.servers.isEmpty {
                    menu
                }
            }
        }
    }

    private var menu: some View {
        Menu {
            Picker(
                "Origen",
                selection: Binding(get: { store.activeSource }, set: { store.setSource($0) })
            ) {
                Label("Local", systemImage: "iphone").tag(UUID?.none)
                ForEach(servers.servers) { server in
                    Label(server.name, systemImage: "server.rack").tag(UUID?.some(server.id))
                }
            }
        } label: {
            Image(systemName: store.activeSource == nil ? "iphone" : "server.rack")
        }
        .accessibilityLabel("Origen de la música")
    }
}

extension View {
    func sourceMenu() -> some View {
        modifier(SourceMenuModifier())
    }
}
