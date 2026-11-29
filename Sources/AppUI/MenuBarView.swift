import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Ícone da barra de menus: terminal + número de sessões abertas.
/// Fica vivo enquanto o app roda, então é daqui que vem o "abrir janela" para a barra
/// de menus e para o atalho global, mesmo com todas as janelas fechadas.
struct MenuBarLabel: View {
    @Environment(AppServices.self) private var services
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let n = services.openSessionWindows.count
        // O rótulo do MenuBarExtra só pode ser Image/Text/Label: um HStack aqui deixava o
        // SwiftUI atualizando a cena sem parar (100% de CPU com o app parado).
        Label {
            Text(n > 0 ? "\(n)" : "")
        } icon: {
            Image(systemName: "apple.terminal")
        }
        .labelStyle(.titleAndIcon)
        .onAppear {
            services.registerWindowOpener { req in
                switch req {
                case .main: openWindow(id: "main")
                case .session(let id): openWindow(id: "session", value: id)
                }
            }
            services.applyGlobalShortcuts()
        }
    }
}

/// Conteúdo (Figma 19a): busca, sessões abertas, favoritos, túneis e ações.
struct MenuBarContent: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \HostRecord.alias) private var hosts: [HostRecord]
    @Query(sort: \TunnelRecord.name) private var tunnels: [TunnelRecord]
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(DS.Label.tertiary)
                TextField("Conectar em…", text: $query).textFieldStyle(.plain)
                    .onSubmit { if let h = QuickSearch.rank(query, hosts: hosts).first { connect(h) } }
            }
            .padding(.horizontal, DS.Space.m).padding(.vertical, 6)
            .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.sm))
            .padding(DS.Space.s)

            if services.lock.isLocked {
                item("App bloqueado: desbloquear…", dot: nil) { services.showMainWindow() }
            } else if !query.isEmpty {
                let found = Array(QuickSearch.rank(query, hosts: hosts).prefix(8))
                section("Hosts")
                ForEach(found) { h in item(h.alias, dot: services.status(for: h.id)) { connect(h) } }
                if found.isEmpty { Text("Nada encontrado.").foregroundStyle(DS.Label.secondary).padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s) }
            } else {
                lists
            }
            Divider().padding(.vertical, DS.Space.xs)
            item("Abrir janela principal", shortcut: "⌘0") { services.showMainWindow() }
                .keyboardShortcut("0")
            item("Novo host…", shortcut: "⌘N") {
                services.showMainWindow()
                services.pendingNewHost = true
            }
            .keyboardShortcut("n")
            item("Ajustes…", shortcut: "⌘,") {
                NSApp.activate()
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            .keyboardShortcut(",")
            item("Sair", shortcut: "⌘Q") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(.bottom, DS.Space.s)
        .frame(width: 280)
    }

    @ViewBuilder private var lists: some View {
        let open = services.openSessionWindows
        if !open.isEmpty {
            section("Sessões abertas")
            ForEach(open, id: \.rootID) { item in
                self.item(item.session.title, dot: dot(item.session.state)) { close(); services.showSession(item.rootID) }
            }
            Divider().padding(.vertical, DS.Space.xs)
        }
        let favs = Launcher.favorites(hosts)
        if !favs.isEmpty {
            section("Favoritos")
            ForEach(Array(favs.enumerated()), id: \.element.id) { i, h in
                item(h.alias, dot: services.status(for: h.id), shortcut: AppSettings.flag(AppSettings.favoriteShortcuts) ? "⌃⌥\(i + 1)" : nil) { connect(h) }
            }
        }
        let liveTunnels = tunnels.filter { t in hosts.contains { $0.id == t.hostID } }
        if !liveTunnels.isEmpty {
            Divider().padding(.vertical, DS.Space.xs)
            section("Túneis")
            ForEach(liveTunnels.prefix(6)) { t in
                let state = services.tunnels.state(t.id)
                item("\(t.name) · :\(t.listenPort)", dot: state.isOn ? .online : (state == .stopped ? .unknown : .offline),
                     shortcut: state.isOn ? "Ativo" : "Parado") { services.toggleTunnel(t) }
                    .help(state.isOn ? "Clique para desligar" : "Clique para ligar")
            }
        }
        if open.isEmpty && favs.isEmpty && liveTunnels.isEmpty {
            Text("Marque hosts como favoritos para vê-los aqui.").font(.callout).foregroundStyle(DS.Label.secondary)
                .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
        }
    }

    private func dot(_ s: Session.State) -> HostStatus {
        switch s {
        case .connected: .online
        case .connecting, .needsTrust, .needsPassword, .hostKeyChanged: .connecting
        default: .offline
        }
    }

    private func connect(_ h: HostRecord) {
        close()
        services.openSession(for: h)
    }

    private func close() {
        query = ""
        dismiss()
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(DS.Label.tertiary)
            .padding(.horizontal, DS.Space.l).padding(.top, DS.Space.xs).padding(.bottom, 2)
    }

    private func item(_ title: String, dot: HostStatus? = nil, shortcut: String? = nil, action: @escaping () -> Void) -> some View {
        MenuRow(title: title, dot: dot, shortcut: shortcut, action: action)
    }
}

/// Linha com destaque ao passar o mouse, como num menu.
private struct MenuRow: View {
    let title: String
    let dot: HostStatus?
    let shortcut: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.m) {
                if let dot { StatusDot(dot) }
                Text(title).lineLimit(1)
                Spacer()
                if let shortcut { Text(shortcut).foregroundStyle(hover ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(DS.Label.tertiary)) }
            }
            .padding(.horizontal, DS.Space.m).padding(.vertical, 4)
            .foregroundStyle(hover ? AnyShapeStyle(.white) : AnyShapeStyle(DS.Label.primary))
            .background(hover ? AnyShapeStyle(DS.accent) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DS.Space.xs)
        .onHover { hover = $0 }
    }
}
