import SwiftUI

/// Server-related sections of Settings.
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
                Label("Add server", systemImage: "plus")
            }
            .sheet(isPresented: $showAdd) {
                ServerEditView(existing: nil)
            }
        } header: {
            Text("Subsonic servers")
        } footer: {
            Text("Navidrome and other compatible servers. Switch between local music and a server's with the button at the top left.")
        }
    }

    private var qualitySection: some View {
        Section {
            qualityPicker("On Wi‑Fi", selection: $wifiQuality)
            qualityPicker("On mobile data", selection: $cellularQuality)
        } header: {
            Text("Streaming quality")
        } footer: {
            Text("Applies from the next song. With “Original” it plays instantly; with Opus, AAC or MP3 the server converts it (that format must be enabled) and each song is downloaded before playing.")
        }
    }

    private var downloadSection: some View {
        Section {
            qualityPicker("Download quality", selection: $downloadQuality)
            Toggle("Download over mobile data", isOn: $cellularDownloads)
                .onChange(of: cellularDownloads) { _ in downloads.pump() }
            LabeledContent("Downloaded songs", value: "\(downloads.records.count)")
            LabeledContent(
                "Space used",
                value: ByteCountFormatter.string(fromByteCount: Int64(downloads.totalSize), countStyle: .file)
            )
            if !downloads.pending.isEmpty {
                LabeledContent(
                    downloads.isWaitingForWiFi ? "Waiting for Wi‑Fi" : "Queued",
                    value: "\(downloads.pending.count)"
                )
            }
            Button("Delete all downloads", role: .destructive) {
                confirmRemoveDownloads = true
            }
            .disabled(downloads.records.isEmpty && downloads.pending.isEmpty)
            .confirmationDialog(
                "Delete all downloads?",
                isPresented: $confirmRemoveDownloads,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { downloads.removeAll() }
                Button("Cancel", role: .cancel) {}
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text("Keep the app open (or playing music) while downloading.")
        }
    }

    private var scrobbleSection: some View {
        Section {
            Toggle("Send plays to the server", isOn: $scrobble)
        } footer: {
            Text("Scrobble: the server counts plays and, if configured, forwards them to Last.fm or ListenBrainz.")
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
        .navigationTitle(servers.server(serverID)?.name ?? "Server")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerBottomSpacing()
    }

    private func info(_ server: SubsonicServer) -> some View {
        Section {
            LabeledContent("Address in use") {
                MarqueeText(
                    text: servers.activeURLs[serverID]?.absoluteString ?? "Not checked",
                    color: Color.secondary,
                    alignment: .trailing
                )
            }
            LabeledContent(
                "Last sync",
                value: server.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never"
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
                Label("Sync now", systemImage: "arrow.clockwise")
            }
            .disabled(servers.syncStatus[serverID] != nil)

            Button {
                showEdit = true
            } label: {
                Label("Edit connection", systemImage: "pencil")
            }
            .sheet(isPresented: $showEdit) {
                ServerEditView(existing: server)
            }

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Remove server", systemImage: "trash")
            }
            .confirmationDialog("Remove “\(server.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Remove server", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its library and downloads are deleted from the iPhone. Nothing on the server is touched.")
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

/// Form to add or edit a server. Only saves if the connection works.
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
            .navigationTitle(existing == nil ? "New server" : "Edit server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isTesting {
                        ProgressView()
                    } else {
                        Button("Save", action: submit)
                            .disabled(!isValid)
                    }
                }
            }
            .onAppear(perform: fill)
        }
    }

    private var addressSection: some View {
        Section {
            TextField("Name (optional)", text: $name)
            urlField("Primary address", text: $primaryURL)
            urlField("Alternative address (optional)", text: $alternateURL)
        } header: {
            Text("Server")
        } footer: {
            Text("Example: https://music.mydomain.com as primary and http://100.64.0.1:4533 (Tailscale or local network) as alternative. The primary one is used if it responds. With HTTP without Tailscale, data travels unencrypted.")
        }
    }

    private var accountSection: some View {
        Section("Account") {
            Picker("Sign-in", selection: $authMode) {
                ForEach(SubsonicAuthMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if authMode != .apiKey {
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            SecureField(authMode == .apiKey ? "API key" : "Password", text: $secret)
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
            failure = "The alternative address is not valid."
            return
        }
        let host = ServerStore.normalize(primaryURL)?.host ?? "Server"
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
