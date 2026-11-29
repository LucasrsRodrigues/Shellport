import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Editor de host no inspector (Figma 03). Edita o registro direto: salva sozinho, sem botão OK.
struct HostInspector: View {
    @Bindable var host: HostRecord
    let onConnect: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @Query(sort: \GroupRecord.sortIndex) private var groups: [GroupRecord]
    @Query(sort: \HostRecord.alias) private var allHosts: [HostRecord]
    @Query(sort: \TagRecord.name) private var allTags: [TagRecord]
    @Query(sort: \KeyRecord.name) private var keychainKeys: [KeyRecord]
    @FocusState private var focused: Field?
    @State private var password = ""
    @State private var passwordError: String?
    @State private var newTag = ""
    @State private var newGroupName = ""
    @State private var showingNewGroup = false
    @State private var keys = KeyDiscovery.privateKeys()
    let focusAlias: Bool

    enum Field: Hashable { case alias, hostname, port, user, password, tag }

    private var issues: [HostValidation.Issue] {
        HostValidation.issues(alias: host.alias, hostname: host.hostname, port: host.port, user: host.user,
                              otherAliases: Set(allHosts.filter { $0.id != host.id }.map(\.alias)))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                connection
                authentication
                jump
                organization
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Divider()
            footer
        }
        .background(DS.Background.window)
        .onAppear { if focusAlias { focused = .alias } }
        .alert("Novo grupo", isPresented: $showingNewGroup) {
            TextField("Nome", text: $newGroupName)
            Button("Criar") { createGroup() }
            Button("Cancelar", role: .cancel) { newGroupName = "" }
        }
    }

    // MARK: Seções

    private var header: some View {
        HStack(spacing: DS.Space.l) {
            HostTile(systemImage: host.iconName, color: TagColor(rawValue: host.colorName) ?? .blue, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.alias.isEmpty ? "Sem nome" : host.alias).font(.title3.weight(.semibold)).lineLimit(1)
                HStack(spacing: 5) {
                    StatusDot(services.status(for: host.id))
                    Text(host.lastConnectedAt.map { "último acesso " + CardMapper.relative.localizedString(for: $0, relativeTo: Date()) } ?? "nunca conectado")
                        .font(.subheadline).foregroundStyle(DS.Label.secondary)
                }
                if let detail = services.statusDetail(for: host.id) {
                    Text(detail).font(.subheadline).foregroundStyle(DS.Label.tertiary).lineLimit(2)
                }
            }
            Spacer()
        }
        .padding(DS.Space.xl)
    }

    private var connection: some View {
        Section("Conexão") {
            field("Nome", text: $host.alias, .alias, mono: false)
            field("Host", text: $host.hostname, .hostname, mono: true)
            TextField("Porta", value: $host.port, format: .number.grouping(.never))
                .font(DS.Mono.body).focused($focused, equals: .port)
            issue("port")
            field("Usuário", text: $host.user, .user, mono: true)
            Toggle("Verificar status (online e latência)", isOn: $host.monitorStatus)
                .help("Desligue em servidores com fail2ban agressivo: cada verificação aparece no log do sshd.")
        }
    }

    private var authentication: some View {
        Section("Autenticação") {
            Picker("Método", selection: $host.auth) {
                ForEach([AuthMode.password, .key, .agent], id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            switch host.auth {
            case .agent:
                Text("Usa as chaves do ssh-agent (1Password, Secretive, ssh-add) e as padrão do ~/.ssh.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            case .key:
                Picker("Chave", selection: Binding(
                    get: { host.identityFiles.first ?? "" },
                    set: { host.identityFiles = $0.isEmpty ? [] : [$0] }
                )) {
                    Text("Escolha…").tag("")
                    if !keychainKeys.isEmpty {
                        Section("No Keychain do app") {
                            ForEach(keychainKeys) { k in Text("\(k.name)  ·  \(k.keyType)").tag(k.identityReference) }
                        }
                    }
                    Section("Arquivos em ~/.ssh") {
                        ForEach(keys) { k in Text("\(k.name)  ·  \(k.type)").tag(k.path) }
                    }
                    if let f = host.identityFiles.first, !f.hasPrefix("keychain:"), !keys.contains(where: { $0.path == f }) {
                        Text((f as NSString).lastPathComponent).tag(f)
                    }
                }
                Text("Só essa chave é oferecida (do agent, se ele tiver, ou do arquivo).")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            case .password:
                if host.secretRef != nil {
                    LabeledContent("Senha") {
                        HStack {
                            Label("No Keychain", systemImage: "checkmark.seal.fill").foregroundStyle(DS.Status.online)
                            Spacer()
                            Button("Remover", role: .destructive) { removePassword() }
                        }
                    }
                } else {
                    SecureField("Senha", text: $password)
                        .focused($focused, equals: .password)
                        .onSubmit(savePassword)
                    Button("Salvar no Keychain", action: savePassword).disabled(password.isEmpty)
                }
                if let passwordError { Text(passwordError).font(.callout).foregroundStyle(DS.Status.offline) }
                Text("A senha fica no Keychain e pede Touch ID para usar. Nada vai para o banco do app.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
        }
    }

    private var jump: some View {
        Section("Jump host") {
            Picker("Via", selection: Binding(
                get: { host.proxyJump.first ?? "" },
                set: { host.proxyJump = $0.isEmpty ? [] : [$0] }
            )) {
                Text("Direto").tag("")
                ForEach(allHosts.filter { $0.id != host.id }) { h in Text("\(h.alias) — \(h.address)").tag(h.alias) }
                if let j = host.proxyJump.first, !allHosts.contains(where: { $0.alias == j }) {
                    Text("\(j) (do ~/.ssh/config)").tag(j)
                }
            }
        }
    }

    private var organization: some View {
        Section("Organização") {
            Picker("Grupo", selection: Binding(
                get: { host.group?.id },
                set: { id in host.group = groups.first { $0.id == id } }
            )) {
                Text("Sem grupo").tag(UUID?.none)
                ForEach(groups) { g in Text(g.name).tag(Optional(g.id)) }
            }
            Button("Novo grupo…") { showingNewGroup = true }

            LabeledContent("Tags") {
                FlowTags(tags: (host.tags ?? []).sorted { $0.name < $1.name }) { tag in
                    host.tags?.removeAll { $0.id == tag.id }
                }
            }
            TextField("Adicionar tag", text: $newTag)
                .focused($focused, equals: .tag)
                .onSubmit(addTag)

            LabeledContent("Cor") {
                HStack(spacing: DS.Space.s) {
                    ForEach(TagColor.allCases, id: \.self) { c in
                        Button { host.colorName = c.rawValue } label: {
                            Circle().fill(c.color).frame(width: 16, height: 16)
                                .overlay { if host.colorName == c.rawValue { Circle().strokeBorder(DS.Label.primary, lineWidth: 2).padding(-3) } }
                        }
                        .buttonStyle(.plain)
                        .help(c.displayName)
                        .accessibilityLabel(c.displayName)
                    }
                }
            }

            Toggle("Favorito", isOn: $host.isFavorite)
        }
    }

    private var footer: some View {
        HStack(spacing: DS.Space.m) {
            if issues.isEmpty {
                Label("Salvo automaticamente", systemImage: "checkmark.shield").foregroundStyle(DS.Label.secondary)
            } else {
                Label("Rascunho salvo · \(issues.count) pendência\(issues.count > 1 ? "s" : "")", systemImage: "exclamationmark.circle")
                    .foregroundStyle(DS.Status.warning)
            }
            Spacer()
            Button("Conectar", action: onConnect)
                .buttonStyle(.borderedProminent)
                .disabled(!issues.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
        }
        .font(.subheadline)
        .padding(.horizontal, DS.Space.xl).padding(.vertical, 10)
    }

    // MARK: Peças

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, _ f: Field, mono: Bool) -> some View {
        TextField(label, text: text)
            .font(mono ? DS.Mono.body : .body)
            .focused($focused, equals: f)
            .autocorrectionDisabled()
        issue(String(describing: f))
    }

    @ViewBuilder
    private func issue(_ field: String) -> some View {
        if let i = issues.first(where: { $0.field == field }) {
            Text(i.message).font(.callout).foregroundStyle(DS.Status.offline)
        }
    }

    // MARK: Ações

    private func savePassword() {
        guard !password.isEmpty else { return }
        do {
            let vault = KeychainVault()
            let ref = try vault.store(Data(password.utf8), label: host.alias, requireUserPresence: true)
            if let old = host.secretRef { try? vault.delete(ref: old) }
            host.secretRef = ref
            password = ""
            passwordError = nil
        } catch {
            passwordError = "\(error)"
        }
    }

    private func removePassword() {
        if let ref = host.secretRef { try? KeychainVault().delete(ref: ref) }
        host.secretRef = nil
    }

    private func addTag() {
        let name = newTag.trimmingCharacters(in: .whitespaces).lowercased()
        newTag = ""
        guard !name.isEmpty, !(host.tags ?? []).contains(where: { $0.name == name }) else { return }
        let tag = allTags.first { $0.name == name } ?? {
            let t = TagRecord(name: name, colorName: host.colorName)
            context.insert(t)
            return t
        }()
        host.tags = (host.tags ?? []) + [tag]
        focused = .tag
    }

    private func createGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespaces)
        newGroupName = ""
        guard !name.isEmpty else { return }
        let g = groups.first { $0.name == name } ?? {
            let g = GroupRecord(name: name, sortIndex: (groups.map(\.sortIndex).max() ?? 0) + 1, colorName: host.colorName)
            context.insert(g)
            return g
        }()
        host.group = g
    }
}

/// Tags em linha com botão de remover.
private struct FlowTags: View {
    let tags: [TagRecord]
    let remove: (TagRecord) -> Void

    var body: some View {
        if tags.isEmpty {
            Text("nenhuma").foregroundStyle(DS.Label.tertiary)
        } else {
            HStack(spacing: DS.Space.xs) {
                ForEach(tags) { t in
                    HStack(spacing: 2) {
                        TagChip(t.name, color: TagColor(rawValue: t.colorName) ?? .gray)
                        Button { remove(t) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DS.Label.tertiary) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("remover tag \(t.name)")
                    }
                }
            }
        }
    }
}
