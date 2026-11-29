import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Tela de Hosts (Figma 01 em grade, 09 em lista) com o editor no inspector (03).
struct HostsScreen: View {
    @Bindable var model: LibraryModel
    let actions: LibraryActions
    @Query private var allHosts: [HostRecord]
    @Query(sort: \GroupRecord.sortIndex) private var groups: [GroupRecord]
    @Query(sort: \TagRecord.name) private var tags: [TagRecord]
    @AppStorage("hostsViewMode") private var viewMode = "grid"
    @Query private var tunnels: [TunnelRecord]
    @Environment(AppServices.self) private var services

    private var filtered: [HostRecord] {
        HostQuery.apply(model.filter ?? .all, search: model.search, to: allHosts)
    }

    private var inspected: HostRecord? {
        guard model.selection.count == 1, let id = model.selection.first else { return nil }
        return allHosts.first { $0.id == id }
    }

    var body: some View {
        Group {
            if model.filter == .keys {
                KeysScreen()
            } else if model.filter == .snippets {
                SnippetsScreen(search: model.search)
            } else if model.filter == .tunnels {
                TunnelsScreen(search: model.search)
            } else if allHosts.isEmpty {
                EmptyLibraryView(onNewHost: actions.newHost) { model.showingImport = true }
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: model.search)
            } else if viewMode == "list" {
                HostTable(hosts: filtered, selection: $model.selection, connect: actions.connect)
            } else {
                HostGrid(sections: HostQuery.sections(filtered), selection: $model.selection, connect: actions.connect)
            }
        }
        .background(DS.Background.content)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .searchable(text: $model.search, placement: .toolbar, prompt: "Filtrar hosts")
        .inspector(isPresented: Binding(get: { model.showingInspector && model.filter != .keys && model.filter != .snippets && model.filter != .tunnels },
                                        set: { model.showingInspector = $0 })) {
            Group {
                if let host = inspected {
                    HostInspector(host: host, onConnect: { actions.connect(host) }, focusAlias: model.focusNewAlias)
                        .id(host.id)
                        .onDisappear { model.focusNewAlias = false }
                } else {
                    ContentUnavailableView("Selecione um host", systemImage: "sidebar.right",
                                           description: Text(model.selection.isEmpty ? "Clique num card para editar." : "Selecione só um host para editar."))
                }
            }
            .inspectorColumnWidth(min: 300, ideal: 340, max: 440)
        }
        .toolbar {
            ToolbarItem {
                Picker("Visualização", selection: $viewMode) {
                    Label("Grade", systemImage: "square.grid.2x2").tag("grid")
                    Label("Lista", systemImage: "list.bullet").tag("list")
                }
                .pickerStyle(.segmented)
                .help("Grade ou lista")
            }
            ToolbarItem {
                Menu {
                    Button("Novo host", action: actions.newHost)
                    Button("Importar ~/.ssh/config…") { model.showingImport = true }
                } label: {
                    Label("Novo host", systemImage: "plus")
                } primaryAction: {
                    actions.newHost()
                }
                .help("Novo host (⌘N)")
            }
            ToolbarItem {
                Button { model.showingInspector.toggle() } label: {
                    Label("Editor", systemImage: "sidebar.right")
                }
                .help("Mostrar/ocultar o editor (⌘I)")
            }
        }
    }

    private var title: String {
        switch model.filter ?? .all {
        case .all: "Todos os hosts"
        case .favorites: "Favoritos"
        case .recents: "Recentes"
        case .group(let id): groups.first { $0.id == id }?.name ?? "Grupo"
        case .tag(let id): tags.first { $0.id == id }?.name ?? "Tag"
        case .keys: "Chaves SSH"
        case .snippets: "Snippets"
        case .tunnels: "Túneis"
        }
    }

    private var subtitle: String {
        if model.filter == .keys { return "no Keychain do Mac" }
        if model.filter == .snippets { return "comandos salvos" }
        if model.filter == .tunnels {
            let saved = tunnels.filter { t in allHosts.contains { $0.id == t.hostID } }
            let on = saved.filter { services.tunnels.state($0.id).isOn }.count
            return "\(on) \(on == 1 ? "ativo" : "ativos") · \(saved.count) \(saved.count == 1 ? "salvo" : "salvos")"
        }
        let n = filtered.count
        return n == 1 ? "1 host" : "\(n) hosts"
    }
}

/// Grade de cards agrupada por seção (grupo).
struct HostGrid: View {
    let sections: [(title: String, hosts: [HostRecord])]
    @Binding var selection: Set<UUID>
    let connect: (HostRecord) -> Void
    @Environment(AppServices.self) private var services

    private let columns = [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: DS.Space.xl)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Space.xxxl) {
                ForEach(sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: DS.Space.s) {
                            Text(section.title).font(.headline)
                            Text("\(section.hosts.count)").font(.callout).foregroundStyle(DS.Label.tertiary)
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: DS.Space.xl) {
                            ForEach(section.hosts) { host in
                                HostCard(CardMapper.model(for: host, status: services.status(for: host.id), latency: services.latency(for: host.id)), isSelected: selection.contains(host.id))
                                    .onTapGesture(count: 2) { selection = [host.id]; connect(host) }
                                    .onTapGesture { select(host.id) }
                                    .contextMenu { HostContextMenu(host: host) { connect(host) } }
                            }
                        }
                    }
                }
            }
            .padding(DS.Space.xxl)
        }
        .onTapGesture { selection.removeAll() }
    }

    private func select(_ id: UUID) {
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
    }
}

struct HostContextMenu: View {
    @Bindable var host: HostRecord
    let connect: () -> Void
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Button("Conectar", action: connect)
        Button("Editar") { model.selection = [host.id]; model.showingInspector = true }
        Divider()
        Button(host.isFavorite ? "Remover dos favoritos" : "Adicionar aos favoritos") { host.isFavorite.toggle() }
        Button("Copiar endereço") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("ssh " + (host.port == 22 ? host.address : "-p \(host.port) \(host.user)@\(host.hostname)"), forType: .string)
        }
        Divider()
        Button("Apagar…", role: .destructive) { model.pendingDelete = [host.id] }
    }
}

/// Converte o registro do banco no modelo de exibição do card.
@MainActor
enum CardMapper {
    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    static func model(for host: HostRecord, status: HostStatus = .unknown, latency: String? = nil, now: Date = Date()) -> HostCardModel {
        let color = TagColor(rawValue: host.colorName) ?? .blue
        let firstTag = host.tags?.sorted { $0.name < $1.name }.first
        return HostCardModel(
            id: host.id,
            name: host.alias,
            address: host.address,
            tag: firstTag.map { ($0.name, TagColor(rawValue: $0.colorName) ?? .gray) },
            color: color,
            systemImage: host.iconName,
            status: status,
            latency: latency,
            lastAccess: host.lastConnectedAt.map { relative.localizedString(for: $0, relativeTo: now) } ?? "nunca",
            isFavorite: host.isFavorite
        )
    }
}
