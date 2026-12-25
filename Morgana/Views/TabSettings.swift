import SwiftUI

/// Screens that can be in the tab bar, in the order they're shown.
enum AppTab: String, CaseIterable, Identifiable {
    case home, search, songs, albums, artists, favorites, genres, playlists, settings

    var id: String { rawValue }

    static let storageKey = "tabs.visible"
    static let defaultValue = "home,search,albums,artists,settings"
    /// More than five and iOS moves them into a "More" tab.
    static let limit = 5

    /// Settings can't be removed: it's the only way to bring the others back.
    var isFixed: Bool { self == .settings }

    static func decode(_ value: String) -> [AppTab] {
        let names = Set(value.split(separator: ",").map(String.init))
        return allCases.filter { $0.isFixed || names.contains($0.rawValue) }
    }

    static func encode(_ tabs: [AppTab]) -> String {
        tabs.map(\.rawValue).joined(separator: ",")
    }

    var title: String {
        rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .songs: return "music.note"
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .favorites: return "star"
        case .genres: return "guitars"
        case .playlists: return "music.note.list"
        case .settings: return "gearshape"
        }
    }
}

struct TabSettingsView: View {
    @AppStorage(AppTab.storageKey) private var savedTabs = AppTab.defaultValue

    var body: some View {
        let visible = AppTab.decode(savedTabs)

        List {
            Section {
                ForEach(AppTab.allCases) { tab in
                    let isOn = visible.contains(tab)
                    Toggle(isOn: Binding(
                        get: { isOn },
                        set: { set(tab, visible: $0) }
                    )) {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                    .disabled(tab.isFixed || (!isOn && visible.count >= AppTab.limit))
                }
            } footer: {
                Text("Up to \(AppTab.limit) tabs. To add another one, turn one off first. Settings is always shown.")
            }
        }
        .navigationTitle("Tab bar")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerBottomSpacing()
    }

    private func set(_ tab: AppTab, visible: Bool) {
        var tabs = AppTab.decode(savedTabs).filter { $0 != tab }
        if visible { tabs.append(tab) }
        savedTabs = AppTab.encode(AppTab.allCases.filter { tabs.contains($0) })
    }
}
