import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Executar um snippet em vários hosts (Figma 13): escolhe hosts e valores, roda e mostra cada resultado.
struct RunSnippetSheet: View {
    let snippet: SnippetRecord
    var initialRun: BatchRun? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(AppServices.self) private var services
    @Query(sort: \HostRecord.alias) private var hosts: [HostRecord]
    @Query(sort: \GroupRecord.sortIndex) private var groups: [GroupRecord]
    @State private var chosen: Set<UUID> = []
    @State private var values: [String: String] = [:]
    @State private var mode: BatchRun.Mode = .parallel
    @State private var run: BatchRun?
    @State private var confirming = false

    private var variables: [String] { SnippetTemplate.variables(in: snippet.command) }
    private var rendered: (text: String, missing: [String]) { SnippetTemplate.render(snippet.command, values: values) }
    private var chosenHosts: [HostRecord] { hosts.filter { chosen.contains($0.id) } }
    private var productionTargets: [HostRecord] { chosenHosts.filter(ProductionCheck.isProduction) }

    var body: some View {
        HStack(spacing: 0) {
            targets.frame(width: 260)
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                if let run { ResultsGrid(run: run) } else { form }
                Divider()
                footer
            }
        }
        .frame(width: 960, height: 600)
        .onAppear {
            values = snippet.defaults
            if let initialRun { run = initialRun; chosen = Set(initialRun.results.map(\.id)) }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming) {
            Button("Executar em \(chosen.count) \(chosen.count == 1 ? "host" : "hosts")", role: .destructive, action: start)
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: Hosts

    private var targets: some View {
        List {
            ForEach(groupedHosts, id: \.0) { title, items in
                Section {
                    ForEach(items) { h in
                        Toggle(isOn: binding(h.id)) {
                            HStack(spacing: DS.Space.s) {
                                StatusDot(services.status(for: h.id))
                                Text(h.alias)
                                if ProductionCheck.isProduction(h) { TagChip("prod", color: .pink) }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                } header: {
                    Toggle(title, isOn: groupBinding(items)).toggleStyle(.checkbox).font(.headline)
                }
            }
        }
        .listStyle(.sidebar)
        .disabled(run?.isRunning == true)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("Modo").font(.subheadline.weight(.semibold)).foregroundStyle(DS.Label.secondary)
                Picker("Modo", selection: $mode) {
                    Text("Em paralelo").tag(BatchRun.Mode.parallel)
                    Text("Um por vez").tag(BatchRun.Mode.sequential)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            .padding(DS.Space.l)
            .background(DS.Background.sidebar)
        }
    }

    private var groupedHosts: [(String, [HostRecord])] {
        var out: [(String, [HostRecord])] = groups.map { g in (g.name, hosts.filter { $0.group?.id == g.id }) }.filter { !$0.1.isEmpty }
        let loose = hosts.filter { $0.group == nil }
        if !loose.isEmpty { out.append(("Sem grupo", loose)) }
        return out
    }

    private func binding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) }, set: { if $0 { chosen.insert(id) } else { chosen.remove(id) } })
    }

    private func groupBinding(_ items: [HostRecord]) -> Binding<Bool> {
        Binding(get: { !items.isEmpty && items.allSatisfy { chosen.contains($0.id) } },
                set: { on in for h in items { if on { chosen.insert(h.id) } else { chosen.remove(h.id) } } })
    }

    // MARK: Cabeçalho, variáveis e rodapé

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(snippet.name).font(.title3.weight(.semibold))
                Spacer()
                if let run {
                    Text("\(run.successCount) ok").foregroundStyle(DS.Status.online)
                    Text("\(run.failureCount) erro\(run.failureCount == 1 ? "" : "s")").foregroundStyle(run.failureCount > 0 ? AnyShapeStyle(DS.Status.offline) : AnyShapeStyle(DS.Label.tertiary))
                }
            }
            .font(.callout)
            HStack(alignment: .top) {
                Text("$ " + (run?.command ?? rendered.text))
                    .font(DS.Mono.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.m)
                    .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.md))
            }
        }
        .padding(DS.Space.xxl)
    }

    private var form: some View {
        Form {
            if !variables.isEmpty {
                Section("Variáveis") {
                    ForEach(variables, id: \.self) { v in
                        TextField(v, text: Binding(get: { values[v] ?? "" }, set: { values[v] = $0 }), prompt: Text("valor de \(v)"))
                            .font(DS.Mono.body)
                    }
                }
            }
            Section {
                if chosen.isEmpty {
                    Text("Escolha os hosts à esquerda.").foregroundStyle(DS.Label.secondary)
                } else {
                    Text("\(chosen.count) \(chosen.count == 1 ? "host" : "hosts"): \(chosenHosts.map(\.alias).joined(separator: ", "))")
                        .foregroundStyle(DS.Label.secondary)
                }
                if !productionTargets.isEmpty && !snippet.allowProductionWithoutWarning {
                    Label("Inclui hosts de produção: vai pedir confirmação.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DS.Status.warning)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(DS.Background.content)
    }

    private var footer: some View {
        HStack(spacing: DS.Space.m) {
            if let run {
                Button {
                    let all = run.results.map { "== \($0.alias) ==\n\($0.output)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(all, forType: .string)
                } label: { Label("Copiar saída de todos", systemImage: "doc.on.doc") }
                .buttonStyle(.borderless)
                Spacer()
                if run.isRunning {
                    Button("Cancelar") { run.cancel() }
                } else {
                    Button("Repetir nos com erro") { run.retryFailures() }.disabled(run.failureCount == 0)
                }
                Button("Concluir") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else {
                if !rendered.missing.isEmpty {
                    Text("Falta valor para: \(rendered.missing.joined(separator: ", "))").font(.callout).foregroundStyle(DS.Status.warning)
                }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.count <= 1 ? "Executar" : "Executar em \(chosen.count) hosts", action: askOrStart)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || !rendered.missing.isEmpty)
            }
        }
        .padding(.horizontal, DS.Space.xxl).padding(.vertical, DS.Space.l)
    }

    // MARK: Executar

    private var confirmTitle: String { "Executar “\(snippet.name)”?" }

    private var confirmMessage: String {
        var lines = ["$ \(rendered.text)"]
        if !productionTargets.isEmpty { lines.append("Hosts de produção: " + productionTargets.map(\.alias).joined(separator: ", ")) }
        return lines.joined(separator: "\n\n")
    }

    private func askOrStart() {
        if snippet.requiresConfirmation || (!productionTargets.isEmpty && !snippet.allowProductionWithoutWarning) {
            confirming = true
        } else {
            start()
        }
    }

    private func start() {
        run = services.run(snippet, on: chosenHosts, command: rendered.text, mode: mode)
    }
}

/// Resultados por host (componente "Run Result").
private struct ResultsGrid: View {
    let run: BatchRun

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: DS.Space.l)], spacing: DS.Space.l) {
                ForEach(run.results) { r in ResultCard(result: r) }
            }
            .padding(DS.Space.xxl)
        }
        .background(DS.Background.content)
    }
}

private struct ResultCard: View {
    let result: BatchRun.HostResult

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.m) {
                icon
                Text(result.alias).font(.body.weight(.medium))
                Spacer()
                Text(status).font(.subheadline).foregroundStyle(color)
            }
            if !result.output.isEmpty || result.state == .running {
                ScrollView {
                    Text(result.output.isEmpty ? "…" : result.output + (result.truncated ? "\n[saída cortada em 256 KB]" : ""))
                        .font(DS.Mono.small).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(DS.Space.m)
                .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.sm))
            }
        }
        .padding(DS.Space.l)
        .background(DS.Background.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(result.isFailure ? AnyShapeStyle(DS.Status.offline) : AnyShapeStyle(DS.separator)))
    }

    @ViewBuilder private var icon: some View {
        switch result.state {
        case .running: ProgressView().controlSize(.small)
        case .success: Image(systemName: "checkmark.shield").foregroundStyle(DS.Status.online)
        case .failed, .error: Image(systemName: "exclamationmark.shield").foregroundStyle(DS.Status.offline)
        case .waiting, .cancelled: Image(systemName: "clock").foregroundStyle(DS.Label.tertiary)
        }
    }

    private var status: String {
        let t = result.duration.map { String(format: " · %.1f s", Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) } ?? ""
        switch result.state {
        case .waiting: return "na fila"
        case .running: return "executando…"
        case .success: return "exit 0" + t
        case .failed(let code): return "exit \(code.map(String.init) ?? "?")" + t
        case .error(let m): return m
        case .cancelled: return "cancelado"
        }
    }

    private var color: AnyShapeStyle {
        switch result.state {
        case .success: AnyShapeStyle(DS.Label.secondary)
        case .running: AnyShapeStyle(DS.Status.warning)
        case .failed, .error: AnyShapeStyle(DS.Status.offline)
        default: AnyShapeStyle(DS.Label.tertiary)
        }
    }
}
