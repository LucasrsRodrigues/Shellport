import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Biblioteca de snippets (Figma 12): lista por pasta e editor ao lado.
struct SnippetsScreen: View {
    let search: String
    var initialSelection: UUID? = nil
    @Environment(\.modelContext) private var context
    @Query(sort: \SnippetRecord.name) private var snippets: [SnippetRecord]
    @State private var selection: UUID?
    @State private var running: SnippetRecord?

    private var filtered: [SnippetRecord] {
        let q = search.lowercased()
        return q.isEmpty ? snippets : snippets.filter { ($0.name + " " + $0.command + " " + $0.folder).lowercased().contains(q) }
    }

    private var folders: [(String, [SnippetRecord])] {
        Dictionary(grouping: filtered) { $0.folder }
            .sorted { ($0.key.isEmpty ? "\u{FFFF}" : $0.key) < ($1.key.isEmpty ? "\u{FFFF}" : $1.key) }
            .map { ($0.key.isEmpty ? "Sem pasta" : $0.key, $0.value) }
    }

    private var selected: SnippetRecord? { snippets.first { $0.id == selection } }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if snippets.isEmpty {
                    ContentUnavailableView {
                        Label("Nenhum snippet", systemImage: "chevron.left.forwardslash.chevron.right")
                    } description: {
                        Text("Guarde comandos que você repete. Use {{nome}} para partes que mudam a cada vez.")
                    } actions: {
                        Button("Novo snippet", action: newSnippet).buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DS.Space.xl) {
                            ForEach(folders, id: \.0) { folder, items in
                                VStack(alignment: .leading, spacing: DS.Space.xs) {
                                    HStack(spacing: DS.Space.s) {
                                        Text(folder).font(.headline)
                                        Text("\(items.count)").font(.callout).foregroundStyle(DS.Label.tertiary)
                                    }
                                    .padding(.leading, DS.Space.xs)
                                    ForEach(items) { s in
                                        SnippetRow(snippet: s, selected: s.id == selection)
                                            .onTapGesture { selection = s.id }
                                            .onTapGesture(count: 2) { selection = s.id; running = s }
                                            .contextMenu {
                                                Button("Executar em…") { running = s }
                                                Button("Duplicar") { duplicate(s) }
                                                Divider()
                                                Button("Apagar", role: .destructive) { delete(s) }
                                            }
                                    }
                                }
                            }
                        }
                        .padding(DS.Space.xxl)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            if let selected {
                Divider()
                SnippetEditor(snippet: selected, onRun: { running = selected })
                    .frame(width: 360)
                    .id(selected.id)
            }
        }
        .toolbar {
            ToolbarItem {
                Button("Executar em…") { running = selected }.disabled(selected == nil)
            }
            ToolbarItem {
                Button(action: newSnippet) { Label("Novo snippet", systemImage: "plus") }.help("Novo snippet")
            }
        }
        .sheet(item: $running) { s in RunSnippetSheet(snippet: s) }
        .onAppear { if selection == nil { selection = initialSelection } }
    }

    private func newSnippet() {
        let s = SnippetRecord(name: "Novo snippet", command: "", folder: selected?.folder ?? "")
        context.insert(s)
        try? context.save()
        selection = s.id
    }

    private func duplicate(_ s: SnippetRecord) {
        let c = SnippetRecord(name: s.name + " (cópia)", command: s.command, folder: s.folder)
        c.variableDefaults = s.variableDefaults
        c.requiresConfirmation = s.requiresConfirmation
        context.insert(c)
        try? context.save()
        selection = c.id
    }

    private func delete(_ s: SnippetRecord) {
        if selection == s.id { selection = nil }
        context.delete(s)
        try? context.save()
    }
}

/// Linha da biblioteca (componente "Snippet Row").
struct SnippetRow: View {
    let snippet: SnippetRecord
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DS.accent)
                .frame(width: 28, height: 28)
                .background(DS.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(snippet.name).font(.body.weight(.medium)).lineLimit(1)
                Text(snippet.command.split(separator: "\n").first.map(String.init) ?? "")
                    .font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer()
            if snippet.command.contains("sudo") { TagChip("sudo", color: .orange) }
            if let used = snippet.lastUsedAt {
                Text("usado " + CardMapper.relative.localizedString(for: used, relativeTo: Date()))
                    .font(.footnote).foregroundStyle(DS.Label.tertiary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, DS.Space.m)
        .background(selected ? AnyShapeStyle(DS.accent.opacity(0.12)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: DS.Radius.md))
        .overlay { if selected { RoundedRectangle(cornerRadius: DS.Radius.md).strokeBorder(DS.accent) } }
        .contentShape(Rectangle())
    }
}

/// Editor do snippet (lado direito do Figma 12). Salva sozinho.
struct SnippetEditor: View {
    @Bindable var snippet: SnippetRecord
    let onRun: () -> Void

    private var variables: [String] { SnippetTemplate.variables(in: snippet.command) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Nome", text: $snippet.name).font(.title3.weight(.semibold))
                    TextField("Pasta", text: $snippet.folder, prompt: Text("Ex.: Deploy"))
                }
                Section {
                    TextEditor(text: $snippet.command)
                        .font(DS.Mono.body)
                        .frame(minHeight: 110)
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                } header: {
                    Text("Comando")
                } footer: {
                    Text("Use {{nome}} para variáveis. Elas são pedidas na hora de executar.").font(.callout)
                }
                if !variables.isEmpty {
                    Section("Variáveis e valores padrão") {
                        ForEach(variables, id: \.self) { v in
                            TextField(v, text: Binding(
                                get: { snippet.defaults[v] ?? "" },
                                set: { var d = snippet.defaults; d[v] = $0.isEmpty ? nil : $0; snippet.defaults = d }
                            ), prompt: Text("sem padrão"))
                            .font(DS.Mono.body)
                        }
                    }
                }
                Section("Segurança") {
                    Toggle("Pedir confirmação antes de executar", isOn: $snippet.requiresConfirmation)
                    Toggle("Permitir em hosts de produção sem aviso", isOn: $snippet.allowProductionWithoutWarning)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Divider()
            HStack {
                Label("Salvo", systemImage: "checkmark.shield").font(.subheadline).foregroundStyle(DS.Label.secondary)
                Spacer()
                Button("Executar em…", action: onRun)
                    .buttonStyle(.borderedProminent)
                    .disabled(snippet.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, DS.Space.xl).padding(.vertical, 10)
        }
        .background(DS.Background.window)
    }
}
