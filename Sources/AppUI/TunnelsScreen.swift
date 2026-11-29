import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Túneis (Figma 15): lista agrupada por host, com liga/desliga, e o editor ao lado.
struct TunnelsScreen: View {
    let search: String
    var initialEditing: UUID? = nil
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @Query(sort: \TunnelRecord.name) private var tunnels: [TunnelRecord]
    @Query(sort: \HostRecord.alias) private var hosts: [HostRecord]
    @State private var editing: Editing?

    enum Editing: Hashable { case new, existing(UUID) }

    private var visible: [TunnelRecord] {
        let q = search.lowercased()
        return tunnels.filter { t in
            guard let h = host(t.hostID) else { return false }
            return q.isEmpty || (t.name + " " + h.alias + " " + t.targetHost).lowercased().contains(q)
        }
    }

    private var sections: [(HostRecord, [TunnelRecord])] {
        hosts.compactMap { h in
            let items = visible.filter { $0.hostID == h.id }
            return items.isEmpty ? nil : (h, items)
        }
    }

    private func host(_ id: UUID) -> HostRecord? { hosts.first { $0.id == id } }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if tunnels.isEmpty {
                    ContentUnavailableView {
                        Label("Nenhum túnel", systemImage: "arrow.left.arrow.right")
                    } description: {
                        Text("Acesse portas do servidor no seu Mac (ex.: o banco em localhost:5433), leve uma porta do Mac para o servidor ou crie um proxy SOCKS.")
                    } actions: {
                        Button("Novo túnel") { editing = .new }.buttonStyle(.borderedProminent).disabled(hosts.isEmpty)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DS.Space.xl) {
                            ForEach(sections, id: \.0.id) { h, items in
                                VStack(alignment: .leading, spacing: DS.Space.s) {
                                    HStack(spacing: DS.Space.s) {
                                        StatusDot(services.status(for: h.id))
                                        Text(h.alias).font(.headline)
                                    }
                                    .padding(.leading, DS.Space.xxs)
                                    VStack(spacing: 0) {
                                        ForEach(Array(items.enumerated()), id: \.1.id) { i, t in
                                            if i > 0 { Divider().padding(.leading, 56) }
                                            TunnelRow(tunnel: t, hostAlias: h.alias, selected: editing == .existing(t.id))
                                                .onTapGesture { editing = .existing(t.id) }
                                                .contextMenu { menu(t) }
                                        }
                                    }
                                    .background(DS.Background.card, in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DS.separator))
                                }
                            }
                        }
                        .padding(DS.Space.xxl)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.Background.content)
            if let editing {
                Divider()
                TunnelEditor(record: record(for: editing), hosts: hosts, onClose: { self.editing = nil })
                    .frame(width: 340)
                    .id(editing)
            }
        }
        .toolbar {
            ToolbarItem {
                Button { editing = .new } label: { Label("Novo túnel", systemImage: "plus") }
                    .help("Novo túnel")
                    .disabled(hosts.isEmpty)
            }
        }
        .onAppear {
            if editing == nil, let initialEditing { editing = .existing(initialEditing) }
            // Túneis de hosts apagados não têm mais por onde passar.
            for t in tunnels where host(t.hostID) == nil { context.delete(t) }
            try? context.save()
        }
    }

    private func record(for e: Editing) -> TunnelRecord? {
        if case .existing(let id) = e { return tunnels.first { $0.id == id } }
        return nil
    }

    @ViewBuilder private func menu(_ t: TunnelRecord) -> some View {
        let on = services.tunnels.state(t.id).isOn
        Button(on ? "Desligar" : "Ligar") {
            if on { services.tunnels.stop(t.id) } else { services.startTunnel(TunnelDefinition(t)) }
        }
        Button("Editar") { editing = .existing(t.id) }
        Button("Duplicar") {
            let c = TunnelRecord(name: t.name + " (cópia)", hostID: t.hostID, kind: t.kind, listenPort: t.listenPort + 1,
                                 targetHost: t.targetHost, targetPort: t.targetPort)
            c.openWithSession = t.openWithSession; c.keepInBackground = t.keepInBackground; c.localhostOnly = t.localhostOnly
            context.insert(c)
            try? context.save()
            editing = .existing(c.id)
        }
        Divider()
        Button("Apagar", role: .destructive) {
            services.tunnels.stop(t.id)
            if editing == .existing(t.id) { editing = nil }
            context.delete(t)
            try? context.save()
        }
    }
}

extension ForwardKind {
    var label: String {
        switch self {
        case .local: "Local -L"
        case .remote: "Remoto -R"
        case .dynamic: "Dinâmico -D"
        }
    }

    var title: String {
        switch self {
        case .local: "Local"
        case .remote: "Remoto"
        case .dynamic: "Dinâmico"
        }
    }

    var tint: TagColor {
        switch self {
        case .local: .blue
        case .remote: .purple
        case .dynamic: .teal
        }
    }

    var explanation: String {
        switch self {
        case .local: "Traz uma porta do servidor para o seu Mac. Ex.: acessar o banco de produção em localhost."
        case .remote: "Leva uma porta do seu Mac para o servidor. Ex.: receber um webhook no app que roda no seu Mac."
        case .dynamic: "Cria um proxy SOCKS5 no Mac: apps configurados com ele saem pela rede do servidor."
        }
    }
}

/// Linha da lista (componente "Tunnel Row").
struct TunnelRow: View {
    let tunnel: TunnelRecord
    let hostAlias: String
    let selected: Bool
    @Environment(AppServices.self) private var services

    private var def: TunnelDefinition { TunnelDefinition(tunnel) }
    private var state: TunnelManager.State { services.tunnels.state(tunnel.id) }

    var body: some View {
        HStack(spacing: DS.Space.l) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(def.kind.tint.color)
                .frame(width: 32, height: 32)
                .background(def.kind.tint.soft, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(tunnel.name).font(.body.weight(.medium)).lineLimit(1)
                Text(def.summary(hostAlias: hostAlias))
                    .font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1)
            }
            Spacer(minLength: DS.Space.l)
            TagChip(def.kind.label, color: def.kind.tint)
            statusText
                .font(.callout)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 110, maxWidth: 220, alignment: .trailing)
                .help(services.tunnels.lastIssue[tunnel.id] ?? "")
            Toggle("Ligado", isOn: Binding(
                get: { state.isOn },
                set: { on in on ? services.startTunnel(def) : services.tunnels.stop(tunnel.id) }
            ))
            .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
        .background(selected ? AnyShapeStyle(DS.accent.opacity(0.08)) : AnyShapeStyle(.clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var statusText: some View {
        switch state {
        case .stopped: Text("Parado").foregroundStyle(DS.Label.tertiary)
        case .starting: Text("Conectando…").foregroundStyle(DS.Status.warning)
        case .active(let n):
            Text("Ativo · \(n == 1 ? "1 conexão" : "\(n) conexões")").foregroundStyle(DS.Status.online)
        case .failed(let m): Text(m).foregroundStyle(DS.Status.offline)
        }
    }
}

/// Editor (lado direito do Figma 15). Rascunho próprio: só grava em "Salvar".
struct TunnelEditor: View {
    let record: TunnelRecord?
    let hosts: [HostRecord]
    let onClose: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @State private var draft: TunnelDefinition
    @State private var destination: String

    init(record: TunnelRecord?, hosts: [HostRecord], onClose: @escaping () -> Void) {
        self.record = record
        self.hosts = hosts
        self.onClose = onClose
        let d = record.map(TunnelDefinition.init)
            ?? TunnelDefinition(name: "", hostID: hosts.first?.id ?? UUID(), kind: .local, listenPort: 5433, targetHost: "localhost", targetPort: 5432)
        _draft = State(initialValue: d)
        _destination = State(initialValue: d.kind == .dynamic ? "" : "\(d.targetHost.contains(":") ? "[\(d.targetHost)]" : d.targetHost):\(d.targetPort)")
    }

    private var host: HostRecord? { hosts.first { $0.id == draft.hostID } }

    /// Rascunho com o destino digitado já separado em host e porta.
    private var resolved: TunnelDefinition {
        var d = draft
        if d.kind != .dynamic {
            if let p = TunnelDefinition.parseDestination(destination) { d.targetHost = p.host; d.targetPort = p.port } else { d.targetHost = ""; d.targetPort = 0 }
        } else {
            d.targetHost = ""; d.targetPort = 0
        }
        return d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    Text(record == nil ? "Novo túnel" : "Editar túnel").font(.title3.weight(.semibold))
                    Picker("Tipo", selection: $draft.kind) {
                        ForEach(ForwardKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    Text(draft.kind.explanation).font(.callout).foregroundStyle(DS.Label.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    TunnelDiagram(tunnel: resolved, host: host)
                    fields
                    toggles
                }
                .padding(DS.Space.xl)
            }
            Divider()
            footer
        }
        .background(DS.Background.window)
    }

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: DS.Space.m, verticalSpacing: DS.Space.m) {
            GridRow {
                label("Nome")
                TextField("Nome", text: $draft.name, prompt: Text("Ex.: Postgres de produção")).labelsHidden()
            }
            GridRow {
                label("Via host")
                Picker("Via host", selection: $draft.hostID) {
                    ForEach(hosts) { Text($0.alias).tag($0.id) }
                }
                .labelsHidden()
            }
            GridRow {
                label(draft.kind == .remote ? "Porta no servidor" : "Porta local")
                TextField("Porta", value: $draft.listenPort, format: .number.grouping(.never)).labelsHidden()
                    .font(DS.Mono.body)
            }
            if draft.kind != .dynamic {
                GridRow {
                    label("Destino")
                    TextField("Destino", text: $destination, prompt: Text(draft.kind == .remote ? "localhost:3000" : "10.0.2.10:5432"))
                        .labelsHidden().font(DS.Mono.body)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(DS.Label.primary).gridColumnAlignment(.trailing)
    }

    private var toggles: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            switchRow("Abrir ao conectar no host", $draft.openWithSession)
            switchRow("Manter ativo em segundo plano", $draft.keepInBackground)
                .help("Continua ligado depois que a última sessão do host fecha.")
            switchRow("Só aceitar conexões de localhost", $draft.localhostOnly)
            if !draft.localhostOnly {
                Label(draft.kind == .remote
                      ? "Aberto para a rede do servidor: precisa de GatewayPorts no sshd."
                      : "Qualquer máquina da sua rede vai poder usar este túnel.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(DS.Status.warning)
            }
        }
        .padding(.top, DS.Space.xs)
    }

    /// Interruptor à esquerda do texto, como no Figma.
    private func switchRow(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: DS.Space.m) {
            Toggle(title, isOn: value).toggleStyle(.switch).labelsHidden().controlSize(.small)
            Text(title).onTapGesture { value.wrappedValue.toggle() }
        }
    }

    private var footer: some View {
        let problems = resolved.problems
        return HStack(spacing: DS.Space.m) {
            if let record {
                Button("Apagar", role: .destructive) {
                    services.tunnels.stop(record.id)
                    context.delete(record)
                    try? context.save()
                    onClose()
                }
            } else if let p = problems.first {
                Text(p).font(.callout).foregroundStyle(DS.Label.secondary).lineLimit(2)
            }
            Spacer()
            Button("Cancelar", action: onClose).keyboardShortcut(.cancelAction)
            Button(record == nil ? "Salvar e ativar" : "Salvar", action: save)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty)
                .help(problems.joined(separator: "\n"))
        }
        .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.l)
    }

    private func save() {
        let d = resolved
        let r = record ?? TunnelRecord(name: d.name, hostID: d.hostID, kind: d.kind.rawValue, listenPort: d.listenPort)
        let changed = record.map { TunnelDefinition($0) != d } ?? true
        r.name = d.name.trimmingCharacters(in: .whitespaces)
        r.hostID = d.hostID
        r.kind = d.kind.rawValue
        r.listenPort = d.listenPort
        r.targetHost = d.targetHost.trimmingCharacters(in: .whitespaces)
        r.targetPort = d.targetPort
        r.openWithSession = d.openWithSession
        r.keepInBackground = d.keepInBackground
        r.localhostOnly = d.localhostOnly
        if record == nil { context.insert(r) }
        try? context.save()
        let wasOn = services.tunnels.state(r.id).isOn
        if record == nil {
            services.startTunnel(TunnelDefinition(r))
        } else if wasOn && changed {
            // Reinicia com a configuração nova.
            services.tunnels.stop(r.id)
            services.startTunnel(TunnelDefinition(r))
        }
        onClose()
    }
}

/// Caminho do túnel em três caixas (Figma 15): quem escuta → servidor SSH → destino.
struct TunnelDiagram: View {
    let tunnel: TunnelDefinition
    let host: HostRecord?

    var body: some View {
        HStack(spacing: DS.Space.s) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { i, n in
                if i > 0 { Image(systemName: "arrow.right").font(.caption).foregroundStyle(DS.Label.tertiary) }
                VStack(spacing: 2) {
                    Image(systemName: n.icon).foregroundStyle(DS.accent)
                    Text(n.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
                    Text(n.detail).font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, DS.Space.l).padding(.horizontal, DS.Space.m)
        .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.md))
    }

    private var nodes: [(icon: String, title: String, detail: String)] {
        let alias = host?.alias ?? "servidor"
        let ssh = "SSH :\(host?.port ?? 22)"
        let target = tunnel.targetHost.isEmpty ? "destino" : tunnel.targetHost
        switch tunnel.kind {
        case .local:
            return [("laptopcomputer", "Seu Mac", ":\(tunnel.listenPort)"), ("server.rack", alias, ssh), ("server.rack", target, ":\(tunnel.targetPort)")]
        case .remote:
            return [("server.rack", alias, ":\(tunnel.listenPort)"), ("laptopcomputer", "Seu Mac", "SSH"), ("laptopcomputer", target, ":\(tunnel.targetPort)")]
        case .dynamic:
            return [("laptopcomputer", "Seu Mac", "SOCKS5 :\(tunnel.listenPort)"), ("server.rack", alias, ssh), ("globe", "qualquer destino", "pelo servidor")]
        }
    }
}
