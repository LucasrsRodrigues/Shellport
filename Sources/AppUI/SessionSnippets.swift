import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Snippets dentro da sessão (Figma 14): ⌃S busca, preenche variáveis e insere/executa no terminal.
struct SessionSnippetPalette: View {
    let session: Session
    @Bindable var layout: PaneLayout
    @Environment(AppServices.self) private var services
    @Environment(\.modelContext) private var context
    @Query(sort: \SnippetRecord.name) private var snippets: [SnippetRecord]
    @Query private var hosts: [HostRecord]
    @State private var query = ""
    @State private var highlighted = 0
    @State private var values: [String: String] = [:]
    @State private var confirming: (text: String, allPanes: Bool)?
    @FocusState private var focus: Field?
    enum Field: Hashable { case search, variable(String) }

    private var results: [SnippetRecord] {
        let q = query.lowercased()
        let list = q.isEmpty ? snippets.sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
                             : snippets.filter { ($0.name + " " + $0.command + " " + $0.folder).lowercased().contains(q) }
        return Array(list.prefix(6))
    }

    private var current: SnippetRecord? { results.indices.contains(highlighted) ? results[highlighted] : nil }
    private var variables: [String] { current.map { SnippetTemplate.variables(in: $0.command) } ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "magnifyingglass").foregroundStyle(DS.Label.tertiary)
                TextField("Buscar snippets", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onChange(of: query) { highlighted = 0; loadDefaults() }
                    .onSubmit { submit(execute: false, allPanes: false) }
            }
            .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
            Divider()
            if results.isEmpty {
                Text(snippets.isEmpty ? "Nenhum snippet ainda. Selecione um comando no terminal e use ⌥⌘S." : "Nada encontrado.")
                    .font(.callout).foregroundStyle(DS.Label.secondary).padding(DS.Space.l)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { i, s in
                        row(s, highlighted: i == highlighted)
                            .onTapGesture { highlighted = i; loadDefaults() }
                    }
                }
                .padding(DS.Space.s)
            }
            if !variables.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(variables, id: \.self) { v in
                        HStack(spacing: DS.Space.m) {
                            TagChip(v, color: .purple)
                            TextField(v, text: Binding(get: { values[v] ?? "" }, set: { values[v] = $0 }))
                                .textFieldStyle(.roundedBorder).font(DS.Mono.small)
                                .focused($focus, equals: .variable(v))
                                .onSubmit { submit(execute: false, allPanes: false) }
                        }
                    }
                }
                .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
                .background(DS.Background.toolbar)
            }
            Divider()
            HStack(spacing: 14) {
                Text("↩ inserir no prompt"); Text("⌘↩ executar"); Text("⌥↩ executar em todos os painéis"); Spacer(); Text("esc fechar")
            }
            .font(.subheadline).foregroundStyle(DS.Label.secondary)
            .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
            .background(DS.Background.toolbar)
        }
        .frame(width: 520)
        .background(DS.Background.elevated, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.separator))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 10)
        .onAppear { focus = .search; loadDefaults() }
        .onKeyPress(.escape) { close(); return .handled }
        .background {
            Button("") { submit(execute: true, allPanes: false) }.keyboardShortcut(.return, modifiers: .command).hidden()
            Button("") { submit(execute: true, allPanes: true) }.keyboardShortcut(.return, modifiers: .option).hidden()
        }
        .confirmationDialog("Executar “\(current?.name ?? "")”?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button("Executar", role: .destructive) {
                if let c = confirming { send(c.text, execute: true, allPanes: c.allPanes) }
                confirming = nil
            }
        } message: {
            Text("$ \(confirming?.text ?? "")\n\nEm \(session.spec.alias)\(isProduction ? " (produção)" : "").")
        }
    }

    private func row(_ s: SnippetRecord, highlighted hi: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hi ? AnyShapeStyle(.white) : AnyShapeStyle(DS.accent))
                .frame(width: 24, height: 24)
                .background(hi ? AnyShapeStyle(.white.opacity(0.2)) : AnyShapeStyle(DS.accent.opacity(0.12)), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name).font(.body.weight(.medium))
                Text(s.command.split(separator: "\n").first.map(String.init) ?? "").font(DS.Mono.small).opacity(0.85).lineLimit(1)
            }
            Spacer()
        }
        .foregroundStyle(hi ? AnyShapeStyle(.white) : AnyShapeStyle(DS.Label.primary))
        .padding(.horizontal, DS.Space.m).padding(.vertical, 6)
        .background(hi ? AnyShapeStyle(DS.accent) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: DS.Radius.md))
        .contentShape(Rectangle())
    }

    private var isProduction: Bool {
        hosts.first { $0.id == session.spec.hostID }.map(ProductionCheck.isProduction) ?? false
    }

    private func move(_ d: Int) {
        guard !results.isEmpty else { return }
        highlighted = (highlighted + d + results.count) % results.count
        loadDefaults()
    }

    private func loadDefaults() { values = current?.defaults ?? [:] }

    private func submit(execute: Bool, allPanes: Bool) {
        guard let s = current else { return }
        let r = SnippetTemplate.render(s.command, values: values)
        guard r.missing.isEmpty else {
            if let first = r.missing.first { focus = .variable(first) }
            return
        }
        if execute, s.requiresConfirmation || (isProduction && !s.allowProductionWithoutWarning) {
            confirming = (r.text, allPanes)
            return
        }
        send(r.text, execute: execute, allPanes: allPanes)
    }

    private func send(_ text: String, execute: Bool, allPanes: Bool) {
        let payload = Data((execute ? text + "\n" : text).utf8)
        let targets = allPanes ? layout.panes.compactMap { services.sessions.session($0) } : [session]
        for t in targets where t.state == .connected { t.send(payload) }
        current?.lastUsedAt = Date()
        try? context.save()
        close()
    }

    private func close() {
        layout.showingSnippets = false
        if let s = services.sessions.session(layout.active) { services.terminal(for: s).focus() }
    }
}

/// "Salvar seleção como snippet" (⌥⌘S).
struct SaveSnippetSheet: View {
    let command: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var name = ""
    @State private var folder = ""
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            Text("Salvar como snippet").font(.title3.weight(.semibold))
            Form {
                TextField("Nome", text: $name, prompt: Text("Ex.: Reiniciar serviço"))
                TextField("Pasta", text: $folder, prompt: Text("opcional"))
                TextEditor(text: $text).font(DS.Mono.body).frame(height: 90)
            }
            .formStyle(.columns)
            Text("Troque partes que mudam por {{nome}} para virar variável.").font(.callout).foregroundStyle(DS.Label.secondary)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salvar") {
                    let s = SnippetRecord(name: name.isEmpty ? "Novo snippet" : name, command: text, folder: folder)
                    context.insert(s)
                    try? context.save()
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(DS.Space.xxxl)
        .frame(width: 480)
        .onAppear { text = command }
    }
}
