import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Barra lateral (Figma 01, componente "App Sidebar"): biblioteca, grupos, tags e cofre.
struct SidebarView: View {
    @Bindable var model: LibraryModel
    @Query(sort: \GroupRecord.sortIndex) private var groups: [GroupRecord]
    @Query(sort: \TagRecord.name) private var tags: [TagRecord]
    @Query private var hosts: [HostRecord]
    @Query private var keys: [KeyRecord]
    @Query private var snippets: [SnippetRecord]
    @Query private var tunnels: [TunnelRecord]

    var body: some View {
        List(selection: $model.filter) {
            Section {
                row("Todos os hosts", "server.rack", count: hosts.count).tag(LibraryFilter.all)
                row("Favoritos", "star", count: hosts.filter(\.isFavorite).count).tag(LibraryFilter.favorites)
                row("Recentes", "clock", count: HostQuery.apply(.recents, search: "", to: hosts).count).tag(LibraryFilter.recents)
            }
            if !groups.isEmpty {
                Section("Grupos") {
                    ForEach(groups) { g in
                        row(g.name, "folder", count: g.hosts?.count ?? 0).tag(LibraryFilter.group(g.id))
                    }
                }
            }
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags) { t in
                        Label {
                            Text(t.name)
                        } icon: {
                            Image(systemName: "tag").foregroundStyle((TagColor(rawValue: t.colorName) ?? .gray).color)
                        }
                        .badge(t.hosts?.count ?? 0)
                        .tag(LibraryFilter.tag(t.id))
                    }
                }
            }
            Section("Cofre") {
                Label("Chaves SSH", systemImage: "key").badge(keys.count).tag(LibraryFilter.keys)
                Label("Snippets", systemImage: "chevron.left.forwardslash.chevron.right").badge(snippets.count).tag(LibraryFilter.snippets)
                Label("Túneis", systemImage: "arrow.left.arrow.right").badge(tunnels.filter { id in hosts.contains { $0.id == id.hostID } }.count).tag(LibraryFilter.tunnels)
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ icon: String, count: Int) -> some View {
        Label(title, systemImage: icon).badge(count)
    }
}
