import SwiftUI

/// Secciones de Ajustes relacionadas con los servidores.
struct ServerSettingsSections: View {
    @EnvironmentObject var servers: ServerStore
    @EnvironmentObject var downloads: DownloadStore

    @AppStorage(Preferences.wifiQuality) private var wifiQuality = 0
    @AppStorage(Preferences.cellularQuality) private var cellularQuality = 0
    @AppStorage(Preferences.downloadQuality) private var downloadQuality = 0
    @AppStorage(Preferences.cellularDownloads) private var cellularDownloads = false
    @AppStorage(Preferences.scrobble) private var scrobble = true

    @State private var showAdd = false
    @State private var confirmRemoveDownloads = false

    var body: some View {
        serverSection
        if !servers.servers.isEmpty {
            qualitySection
            downloadSection
            scrobbleSection
        }
    }

    private var serverSection: some View {
        Section {
            ForEach(servers.servers) { server in
                NavigationLink {
                    ServerDetailView(serverID: server.id)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .foregroundStyle(Color.accentColor)
                        MarqueeText(text: server.name, color: Color.primary)
                        if servers.syncStatus[server.id] != nil { ProgressView() }
                    }
                }
            }
            Button {
                showAdd = true
            } label: {
                Label("Añadir servidor", systemImage: "plus")
            }
            .sheet(isPresented: $showAdd) {
                ServerEditView(existing: nil)
            }
        } header: {
            Text("Servidores Subsonic")
        } footer: {
            Text("Navidrome y otros servidores compatibles. Cambia entre la música local y la de un servidor con el botón de arriba a la izquierda.")
        }
    }

    private var qualitySection: some View {
        Section {
            qualityPicker("Con Wi‑Fi", selection: $wifiQuality)
            qualityPicker("Con datos móviles", selection: $cellularQuality)
        } header: {
            Text("Calidad en streaming")
        } footer: {
            Text("Se aplica a partir de la siguiente canción. Con «Original» suena al instante; con Opus, AAC o MP3 el servidor la convierte (debe tener ese formato activado) y cada canción se descarga antes de sonar.")
        }
    }

    private var downloadSection: some View {
        Section {
            qualityPicker("Calidad de descarga", selection: $downloadQuality)
            Toggle("Descargar con datos móviles", isOn: $cellularDownloads)
                .onChange(of: cellularDownloads) { _ in downloads.pump() }
            LabeledContent("Canciones descargadas", value: "\(downloads.records.count)")
            LabeledContent(
                "Espacio usado",
                value: ByteCountFormatter.string(fromByteCount: Int64(downloads.totalSize), countStyle: .file)
            )
            if !downloads.pending.isEmpty {
                LabeledContent(
                    downloads.isWaitingForWiFi ? "Esperando a Wi‑Fi" : "En cola",
                    value: "\(downloads.pending.count)"
                )
            }
            Button("Borrar todas las descargas", role: .destructive) {
                confirmRemoveDownloads = true
            }
            .disabled(downloads.records.isEmpty && downloads.pending.isEmpty)
            .confirmationDialog(
                "¿Borrar todas las descargas?",
                isPresented: $confirmRemoveDownloads,
                titleVisibility: .visible
            ) {
                Button("Borrar", role: .destructive) { downloads.removeAll() }
                Button("Cancelar", role: .cancel) {}
            }
        } header: {
            Text("Descargas")
        } footer: {
            Text("Mantén la app abierta (o reproduciendo música) mientras se descarga.")
        }
    }

    private var scrobbleSection: some View {
        Section {
            Toggle("Enviar escuchas al servidor", isOn: $scrobble)
        } footer: {
            Text("Scrobble: el servidor cuenta las reproducciones y, si lo tiene configurado, las reenvía a Last.fm o ListenBrainz.")
        }
    }

    private func qualityPicker(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(AudioQuality.allCases) { quality in
                Text(quality.title).tag(quality.rawValue)
            }
        }
    }
}

struct ServerDetailView: View {
    let serverID: UUID

    @EnvironmentObject var servers: ServerStore
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var userData: PlaylistStore
    @EnvironmentObject var downloads: DownloadStore
    @Environment(\.dismiss) private var dismiss

    @State private var showEdit = false
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let server = servers.server(serverID) {
                info(server)
                actions(server)
            }
        }
        .navigationTitle(servers.server(serverID)?.name ?? "Servidor")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerBottomSpacing()
    }

    private func info(_ server: SubsonicServer) -> some View {
        Section {
            LabeledContent("Dirección en uso") {
                MarqueeText(
                    text: servers.activeURLs[serverID]?.absoluteString ?? "Sin comprobar",
                    color: Color.secondary,
                    alignment: .trailing
                )
            }
            LabeledContent(
                "Última sincronización",
                value: server.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Nunca"
            )
            if let status = servers.syncStatus[serverID] {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(status).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func actions(_ server: SubsonicServer) -> some View {
        Section {
            Button {
                servers.sync(serverID)
            } label: {
                Label("Sincronizar ahora", systemImage: "arrow.clockwise")
            }
            .disabled(servers.syncStatus[serverID] != nil)

            Button {
                showEdit = true
            } label: {
                Label("Editar conexión", systemImage: "pencil")
            }
            .sheet(isPresented: $showEdit) {
                ServerEditView(existing: server)
            }

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Eliminar servidor", systemImage: "trash")
            }
            .confirmationDialog("¿Eliminar «\(server.name)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Eliminar servidor", role: .destructive, action: delete)
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se borran del iPhone su biblioteca y sus descargas. En el servidor no se toca nada.")
            }
        }
    }

    private func delete() {
        if player.usesServer(serverID) { player.stop() }
        dismiss()
        downloads.removeServer(serverID)
        servers.remove(serverID)
        userData.removeServer(serverID)
        store.removeRemote(serverID: serverID)
    }
}

/// Formulario para añadir o editar un servidor. Solo guarda si la conexión funciona.
struct ServerEditView: View {
    let existing: SubsonicServer?

    @EnvironmentObject var servers: ServerStore
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var primaryURL = ""
    @State private var alternateURL = ""
    @State private var username = ""
    @State private var secret = ""
    @State private var authMode = SubsonicAuthMode.token
    @State private var isTesting = false
    @State private var failure: String?
    @State private var isLoaded = false

    private var isValid: Bool {
        ServerStore.normalize(primaryURL) != nil && !secret.isEmpty
            && (authMode == .apiKey || !username.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                addressSection
                accountSection
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(existing == nil ? "Nuevo servidor" : "Editar servidor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isTesting {
                        ProgressView()
                    } else {
                        Button("Guardar", action: submit)
                            .disabled(!isValid)
                    }
                }
            }
            .onAppear(perform: fill)
        }
    }

    private var addressSection: some View {
        Section {
            TextField("Nombre (opcional)", text: $name)
            urlField("Dirección principal", text: $primaryURL)
            urlField("Dirección alternativa (opcional)", text: $alternateURL)
        } header: {
            Text("Servidor")
        } footer: {
            Text("Ejemplo: https://musica.midominio.com como principal y http://100.64.0.1:4533 (Tailscale o red local) como alternativa. Se usa la principal si responde. Con HTTP sin Tailscale, los datos viajan sin cifrar.")
        }
    }

    private var accountSection: some View {
        Section("Cuenta") {
            Picker("Acceso", selection: $authMode) {
                ForEach(SubsonicAuthMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if authMode != .apiKey {
                TextField("Usuario", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            SecureField(authMode == .apiKey ? "Clave de API" : "Contraseña", text: $secret)
        }
    }

    private func urlField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func fill() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let existing else { return }
        name = existing.name
        primaryURL = existing.primaryURL
        alternateURL = existing.alternateURL
        username = existing.username
        authMode = existing.authMode
        secret = servers.secret(for: existing.id)
    }

    private func submit() {
        let alternate = alternateURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alternate.isEmpty, ServerStore.normalize(alternate) == nil {
            failure = "La dirección alternativa no es válida."
            return
        }
        let host = ServerStore.normalize(primaryURL)?.host ?? "Servidor"
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = SubsonicServer(
            id: existing?.id ?? UUID(),
            name: cleanName.isEmpty ? host : cleanName,
            primaryURL: primaryURL,
            alternateURL: alternate,
            username: username,
            authMode: authMode,
            lastSync: existing?.lastSync
        )
        failure = nil
        isTesting = true
        let password = secret
        Task {
            defer { isTesting = false }
            do {
                let url = try await servers.test(server, secret: password)
                servers.save(server, secret: password, workingURL: url)
                if existing == nil { store.setSource(server.id) }
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
