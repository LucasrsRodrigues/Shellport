import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Busca rápida ⌘K (Figma 02): achar e conectar sem mouse.
struct QuickSearchPalette: View {
    @Query private var hosts: [HostRecord]
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool
    let onConnect: (HostRecord) -> Void
    let onNewHost: () -> Void
    let onImport: () -> Void
    let onClose: () -> Void

    private var results: [HostRecord] { Array(QuickSearch.rank(query, hosts: hosts).prefix(8)) }

    private enum Item { case host(HostRecord), newHost, importConfig }
    private var items: [Item] { results.map(Item.host) + [.newHost, .importConfig] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.l) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(DS.Label.secondary)
                TextField("Buscar hosts e ações", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit(activate)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.escape) { onClose(); return .handled }
                    .onChange(of: query) { highlighted = 0 }
                Text(results.isEmpty ? "nenhum host" : "\(results.count) \(results.count == 1 ? "host" : "hosts")")
                    .font(.callout).foregroundStyle(DS.Label.tertiary)
            }
            .padding(.horizontal, 18).padding(.vertical, DS.Space.xl)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !results.isEmpty {
                        header(query.isEmpty ? "Recentes" : "Hosts")
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, h in
                            row(index: i, icon: h.iconName, color: TagColor(rawValue: h.colorName) ?? .blue,
                                title: h.alias, subtitle: subtitle(h), hint: i == highlighted ? "↩ Conectar" : (i < 9 ? "⌘\(i + 1)" : ""))
                                .onTapGesture { onConnect(h) }
                        }
                    }
                    header("Ações")
                    row(index: results.count, icon: "plus", color: nil, title: "Novo host…", subtitle: "Cadastrar servidor", hint: "⌘N")
                        .onTapGesture(perform: onNewHost)
                    row(index: results.count + 1, icon: "square.and.arrow.down", color: nil, title: "Importar ~/.ssh/config…", subtitle: "Trazer hosts do OpenSSH", hint: "")
                        .onTapGesture(perform: onImport)
                }
                .padding(DS.Space.m)
            }
            .frame(maxHeight: 380)
            Divider()
            HStack(spacing: 18) {
                Text("↑↓  navegar"); Text("↩  abrir"); Text("esc  fechar")
            }
            .font(.subheadline).foregroundStyle(DS.Label.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 9)
            .background(DS.Background.toolbar)
        }
        .frame(width: 600)
        .background(DS.Background.elevated, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DS.separator))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
        .onAppear { focused = true }
        // ⌘1…⌘9 conectam direto.
        .background {
            ForEach(0..<min(9, results.count), id: \.self) { i in
                Button("") { onConnect(results[i]) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command).hidden()
            }
        }
    }

    private func subtitle(_ h: HostRecord) -> String {
        ([h.address] + [h.group?.name].compactMap { $0 }).joined(separator: " · ")
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(DS.Label.tertiary)
            .padding(.horizontal, 10).padding(.top, DS.Space.s).padding(.bottom, DS.Space.xs)
    }

    private func row(index: Int, icon: String, color: TagColor?, title: String, subtitle: String, hint: String) -> some View {
        let hi = index == highlighted
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hi ? AnyShapeStyle(.white) : (color.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(DS.Label.secondary)))
                .frame(width: 28, height: 28)
                .background(hi ? AnyShapeStyle(.white.opacity(0.2)) : (color.map { AnyShapeStyle($0.soft) } ?? AnyShapeStyle(DS.Fill.control)), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.callout).opacity(hi ? 0.85 : 1).foregroundStyle(hi ? AnyShapeStyle(.white) : AnyShapeStyle(DS.Label.secondary))
            }
            Spacer()
            Text(hint).font(.callout).foregroundStyle(hi ? AnyShapeStyle(.white) : AnyShapeStyle(DS.Label.tertiary))
        }
        .foregroundStyle(hi ? AnyShapeStyle(.white) : AnyShapeStyle(DS.Label.primary))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(hi ? AnyShapeStyle(DS.accent) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: DS.Radius.md))
        .contentShape(Rectangle())
        .onHover { if $0 { highlighted = index } }
    }

    private func move(_ delta: Int) {
        highlighted = (highlighted + delta + items.count) % items.count
    }

    private func activate() {
        guard items.indices.contains(highlighted) else { return }
        switch items[highlighted] {
        case .host(let h): onConnect(h)
        case .newHost: onNewHost()
        case .importConfig: onImport()
        }
    }
}
