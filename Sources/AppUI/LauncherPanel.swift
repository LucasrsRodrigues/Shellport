import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Painel flutuante do ⌃⌥Espaço (Figma 19b). Aparece por cima de qualquer app sem trazer
/// a janela do Shellport para a frente; some ao perder o foco ou com esc.
@MainActor
final class LauncherPanelController {
    static let shared = LauncherPanelController()
    private var panel: LauncherPanel?

    func toggle(services: AppServices) {
        if let panel, panel.isVisible { close(); return }
        guard !services.lock.isLocked else { services.showMainWindow(); return } // bloqueado: mostra a tela de desbloqueio
        let p = panel ?? makePanel()
        panel = p
        p.contentView = NSHostingView(rootView: LauncherView(onClose: { [weak self] in self?.close() })
            .environment(services)
            .modelContainer(services.container))
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            p.setFrameTopLeftPoint(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - f.height * 0.22))
        }
        p.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.orderOut(nil) }

    private func makePanel() -> LauncherPanel {
        let p = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 380),
                              styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: true)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
        p.onResignKey = { [weak self] in self?.close() }
        return p
    }
}

final class LauncherPanel: NSPanel {
    var onResignKey: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
    override func cancelOperation(_ sender: Any?) { onResignKey?() }
}

/// Conteúdo da busca: hosts e ações, com ↑↓, ↩ conectar e ⌘↩ nova janela.
struct LauncherView: View {
    let onClose: () -> Void
    var initialQuery = ""
    @Environment(AppServices.self) private var services
    @Query(sort: \HostRecord.alias) private var hosts: [HostRecord]
    @Query private var tunnels: [TunnelRecord]
    @Query private var snippets: [SnippetRecord]
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var results: Launcher.Results { Launcher.search(query, hosts: hosts, tunnels: tunnels, snippets: snippets) }

    private enum Row { case host(HostRecord), action(Launcher.Action) }

    private var rows: [Row] {
        let r = results
        return r.hosts.compactMap { id in hosts.first { $0.id == id }.map(Row.host) } + r.actions.map(Row.action)
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(DS.Label.secondary)
                TextField("Conectar em…", text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit { activate(rows, newWindow: NSEvent.modifierFlags.contains(.command)) }
                if !query.isEmpty {
                    Text(rows.count == 1 ? "1 resultado" : "\(rows.count) resultados").font(.callout).foregroundStyle(DS.Label.tertiary)
                }
            }
            .padding(.horizontal, DS.Space.xl).padding(.vertical, 14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        let hostCount = results.hosts.count
                        if hostCount > 0 { header("Hosts") }
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                            if i == hostCount { header("Ações") }
                            rowView(row, selected: i == selected)
                                .id(i)
                                .onTapGesture { selected = i; activate(rows, newWindow: false) }
                        }
                        if rows.isEmpty {
                            Text(hosts.isEmpty ? "Nenhum host cadastrado." : "Nada encontrado para “\(query)”.")
                                .foregroundStyle(DS.Label.secondary).padding(DS.Space.xl)
                        }
                    }
                    .padding(DS.Space.s)
                }
                .onChange(of: selected) { _, i in proxy.scrollTo(i) }
            }
            Divider()
            HStack(spacing: DS.Space.xl) {
                hint("⌃⌥Espaço", "de qualquer app")
                hint("↩", "conectar")
                hint("⌘↩", "nova janela")
                hint("esc", "fechar")
                Spacer()
            }
            .font(.footnote).foregroundStyle(DS.Label.secondary)
            .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.m)
        }
        .frame(width: 600, height: 380)
        .background(.regularMaterial)
        .onAppear { focused = true; selected = 0; if query.isEmpty { query = initialQuery } }
        .onChange(of: query) { selected = 0 }
        .onKeyPress(.downArrow) { selected = min(selected + 1, max(rows.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
    }

    private func header(_ s: String) -> some View {
        Text(s).font(.subheadline.weight(.semibold)).foregroundStyle(DS.Label.tertiary)
            .padding(.horizontal, DS.Space.m).padding(.top, DS.Space.s)
    }

    private func hint(_ key: String, _ what: String) -> some View {
        HStack(spacing: DS.Space.xs) { Text(key).fontWeight(.medium); Text(what) }
    }

    @ViewBuilder private func rowView(_ row: Row, selected: Bool) -> some View {
        HStack(spacing: DS.Space.l) {
            switch row {
            case .host(let h):
                HostTile(systemImage: h.iconName, color: TagColor(rawValue: h.colorName) ?? .blue, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(h.alias).font(.body.weight(.medium))
                    Text(hostDetail(h)).font(.callout).foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(DS.Label.secondary))
                }
                Spacer()
                if selected { Text("↩ Abrir terminal").font(.callout) }
            case .action(let a):
                actionView(a, selected: selected)
            }
        }
        .padding(.horizontal, DS.Space.m).padding(.vertical, 6)
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(DS.Label.primary))
        .background(selected ? AnyShapeStyle(DS.accent) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: DS.Radius.md))
        .contentShape(Rectangle())
    }

    @ViewBuilder private func actionView(_ a: Launcher.Action, selected: Bool) -> some View {
        switch a {
        case .tunnel(let id):
            if let t = tunnels.first(where: { $0.id == id }) {
                let on = services.tunnels.state(id).isOn
                actionIcon("arrow.left.arrow.right", selected)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(on ? "Desligar" : "Ativar") túnel “\(t.name)”").font(.body.weight(.medium))
                    Text(TunnelDefinition(t).summary(hostAlias: hosts.first { $0.id == t.hostID }?.alias ?? ""))
                        .font(.callout).foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(DS.Label.secondary))
                }
                Spacer()
            }
        case .snippet(let sid, let hid):
            if let s = snippets.first(where: { $0.id == sid }), let h = hosts.first(where: { $0.id == hid }) {
                actionIcon("chevron.left.forwardslash.chevron.right", selected)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Snippet: \(s.name) em \(h.alias)").font(.body.weight(.medium))
                    Text(SnippetTemplate.render(s.command, values: s.defaults).text.split(separator: "\n").first.map(String.init) ?? "")
                        .font(.callout).lineLimit(1)
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(DS.Label.secondary))
                }
                Spacer()
                if !Launcher.runsImmediately(s, on: h) {
                    Text("só no prompt").font(.footnote)
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(DS.Status.warning))
                        .help("Pede confirmação ou é produção: o comando vai para o prompt sem Enter.")
                }
            }
        }
    }

    private func actionIcon(_ name: String, _ selected: Bool) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .semibold))
            .frame(width: 28, height: 28)
            .background(selected ? AnyShapeStyle(.white.opacity(0.2)) : AnyShapeStyle(DS.Fill.control), in: RoundedRectangle(cornerRadius: 7))
    }

    private func hostDetail(_ h: HostRecord) -> String {
        var parts = ["\(h.user)@\(h.hostname)"]
        if let g = h.group?.name { parts.append(g.lowercased()) }
        switch services.status(for: h.id) {
        case .offline: parts.append("offline")
        default: if let l = services.latency(for: h.id) { parts.append(l) }
        }
        return parts.joined(separator: " · ")
    }

    private func activate(_ rows: [Row], newWindow: Bool) {
        guard rows.indices.contains(selected) else { return }
        onClose()
        switch rows[selected] {
        case .host(let h): services.openSession(for: h, newWindow: newWindow)
        case .action(.tunnel(let id)):
            if let t = tunnels.first(where: { $0.id == id }) { services.toggleTunnel(t) }
        case .action(.snippet(let sid, let hid)): services.runSnippet(sid, on: hid)
        }
    }
}
