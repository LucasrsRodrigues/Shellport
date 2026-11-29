import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Gerar chave (Figma 16a) e, em seguida, instalar nos servidores (16b), na mesma folha.
struct KeyGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var created: KeyRecord?

    var body: some View {
        if let created {
            InstallKeySheet(key: created, justCreated: true) { dismiss() }
        } else {
            NewKeyForm(onCancel: { dismiss() }, onCreated: { created = $0 })
        }
    }
}

/// Folha 16a: tipo, nome, comentário, passphrase e onde guardar.
struct NewKeyForm: View {
    enum Choice: Hashable { case kind(KeyKind), secureEnclave }

    let onCancel: () -> Void
    let onCreated: (KeyRecord) -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @State private var choice: Choice = .kind(.ed25519)
    @State private var name = ""
    @State private var comment = NewKeyForm.defaultComment
    @State private var passphrase = ""
    @State private var requireTouchID = true
    @State private var saveToSSH = false
    @State private var working = false
    @State private var error: String?
    @State private var nameEdited = false

    static var defaultComment: String {
        let host = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "mac"
        return "\(NSUserName())@\(host.lowercased())"
    }

    private var kind: KeyKind? { if case .kind(let k) = choice { k } else { nil } }
    private var inChip: Bool { choice == .secureEnclave }
    private var canGenerate: Bool { kind != nil || (inChip && KeyLibrary.secureEnclaveAvailable) }
    private var advice: String {
        if let kind { return kind.advice }
        return KeyLibrary.secureEnclaveAvailable
            ? "A chave nasce no chip do Mac e nunca sai dele (ECDSA P-256). Só funciona neste Mac."
            : "Este Mac não tem Secure Enclave."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            Text("Nova chave SSH").font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: DS.Space.m, verticalSpacing: DS.Space.m) {
                GridRow {
                    label("Tipo")
                    Picker("Tipo", selection: $choice) {
                        ForEach(KeyKind.allCases, id: \.self) { Text($0.label).tag(Choice.kind($0)) }
                        Text("Secure Enclave").tag(Choice.secureEnclave)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Label(advice, systemImage: kind == .ed25519 || inChip ? "checkmark.shield" : "info.circle")
                        .font(.callout)
                        .foregroundStyle(canGenerate ? AnyShapeStyle(DS.Label.secondary) : AnyShapeStyle(DS.Status.warning))
                        .symbolRenderingMode(.palette)
                        .labelStyle(AdviceLabelStyle(tint: kind == .ed25519 || (inChip && canGenerate) ? AnyShapeStyle(DS.Status.online) : nil))
                }
                GridRow {
                    label("Nome")
                    TextField("Nome", text: Binding(get: { name }, set: { name = $0; nameEdited = true })).labelsHidden().font(DS.Mono.body)
                }
                GridRow {
                    label("Comentário")
                    TextField("Comentário", text: $comment).labelsHidden().font(DS.Mono.body)
                }
                GridRow {
                    label("Passphrase")
                    SecureField("Passphrase", text: $passphrase, prompt: Text(saveToSSH ? "opcional" : "só para a cópia em ~/.ssh"))
                        .labelsHidden().disabled(!saveToSSH || inChip)
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(inChip
                         ? "A chave do chip não tem arquivo nem passphrase: o Secure Enclave protege e o Touch ID libera cada uso."
                         : saveToSSH
                         ? "Opcional. Protege o arquivo em ~/.ssh. No Keychain a chave já fica protegida e o app não pede passphrase."
                         : "No Keychain a chave já fica protegida: você não precisa digitar passphrase.")
                        .font(.callout).foregroundStyle(DS.Label.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        switchRow("Exigir Touch ID para usar a chave", $requireTouchID)
                        switchRow("Também salvar em ~/.ssh (para outros apps)", $saveToSSH)
                            .disabled(inChip).opacity(inChip ? 0.5 : 1)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Text(kind == .rsa4096 ? "Gerando RSA 4096…" : "Gerando…").font(.callout).foregroundStyle(DS.Label.secondary)
                } else if let error {
                    Text(error).font(.callout).foregroundStyle(DS.Status.offline).lineLimit(2)
                }
                Spacer()
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Gerar chave", action: generate)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!canGenerate || working || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(DS.Space.xxl)
        .frame(width: 560)
        .background(DS.Background.window)
        .onAppear { name = KeyLibrary.suggestedName(for: .ed25519, context: context) }
        .onChange(of: choice) { _, new in
            if !nameEdited {
                if case .kind(let k) = new { name = KeyLibrary.suggestedName(for: k, context: context) }
                else { name = NewKeyForm.chipName }
            }
            if new == .secureEnclave { saveToSSH = false }
        }
        .onChange(of: saveToSSH) { _, on in if !on { passphrase = "" } }
    }

    private func label(_ s: String) -> some View { Text(s).gridColumnAlignment(.trailing) }

    private func switchRow(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: DS.Space.m) {
            Toggle(title, isOn: value).toggleStyle(.switch).labelsHidden().controlSize(.small)
            Text(title).fixedSize(horizontal: false, vertical: true).onTapGesture { value.wrappedValue.toggle() }
        }
    }

    static var chipName: String {
        (Host.current().localizedName ?? "mac").lowercased().replacingOccurrences(of: " ", with: "-") + "-se"
    }

    private func generate() {
        guard canGenerate else { return }
        error = nil
        let kind = kind
        let presence = requireTouchID
        do {
            try KeyLibrary.validateNew(name: name, alsoSaveToSSHDir: saveToSSH && !inChip, context: context)
        } catch {
            self.error = "\(error)"; return
        }
        working = true
        let comment = comment.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let g: GeneratedKey
                if let kind {
                    g = try await KeyLibrary.generate(kind, comment: comment)
                } else {
                    g = try await KeyLibrary.generateInSecureEnclave(requireUserPresence: presence, comment: comment)
                }
                let rec = try KeyLibrary.save(g, name: name, requireUserPresence: presence, alsoSaveToSSHDir: saveToSSH,
                                              passphrase: passphrase, vault: services.vault, into: context)
                working = false
                onCreated(rec)
            } catch {
                working = false
                self.error = "\(error)"
            }
        }
    }
}

/// Folha 16b: chave pública para copiar e instalação no authorized_keys dos hosts (como o ssh-copy-id).
struct InstallKeySheet: View {
    let key: KeyRecord
    var justCreated = false
    var preset: [UUID: BatchRun] = [:]
    let onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @Query(sort: \HostRecord.alias) private var hosts: [HostRecord]
    @State private var runs: [(host: UUID, run: BatchRun)] = []
    @State private var useFromNow = true
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(alignment: .top, spacing: DS.Space.l) {
                Image(systemName: "checkmark.shield").font(.system(size: 26)).foregroundStyle(DS.Status.online)
                VStack(alignment: .leading, spacing: 2) {
                    Text(justCreated ? "\(key.name) criada" : "Instalar \(key.name)").font(.title3.weight(.semibold))
                    Text("Guardada no Keychain · \(typeLabel) · \(shortFingerprint)")
                        .font(.callout).foregroundStyle(DS.Label.secondary)
                }
            }
            Text("Chave pública").font(.subheadline.weight(.semibold)).foregroundStyle(DS.Label.secondary)
            HStack(alignment: .center, spacing: DS.Space.l) {
                Text(key.publicKey).font(DS.Mono.small).textSelection(.enabled).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Copiada" : "Copiar") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(key.publicKey, forType: .string)
                    copied = true
                }
            }
            .padding(DS.Space.l)
            .background(DS.Background.card, in: RoundedRectangle(cornerRadius: DS.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md).strokeBorder(DS.separator))
            Divider()
            Text("Instalar no servidor").font(.headline)
            Text("Adiciona a chave em ~/.ssh/authorized_keys do host usando o acesso que você já tem (como o ssh-copy-id).")
                .font(.callout).foregroundStyle(DS.Label.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: DS.Space.s) {
                ForEach(runs, id: \.run.id) { item in
                    if let h = hosts.first(where: { $0.id == item.host }) { InstallRow(host: h, run: item.run) }
                }
            }
            Menu {
                ForEach(available) { h in Button(h.alias) { install(on: h) } }
            } label: {
                Label("Adicionar host…", systemImage: "server.rack")
            }
            .disabled(available.isEmpty)
            HStack(spacing: DS.Space.m) {
                Toggle("Usar esta chave nesses hosts a partir de agora", isOn: $useFromNow).toggleStyle(.switch).labelsHidden().controlSize(.small)
                Text("Usar esta chave nesses hosts a partir de agora").onTapGesture { useFromNow.toggle() }
            }
            HStack {
                Spacer()
                Button("Concluir", action: finish).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.xxl)
        .frame(width: 560)
        .background(DS.Background.window)
        .onAppear {
            if runs.isEmpty { runs = preset.map { ($0.key, $0.value) }.sorted { a, b in alias(a.host) < alias(b.host) } }
        }
    }

    private var available: [HostRecord] { hosts.filter { h in !runs.contains { $0.host == h.id } } }
    private func alias(_ id: UUID) -> String { hosts.first { $0.id == id }?.alias ?? "" }

    private var typeLabel: String {
        switch key.keyType {
        case "ssh-ed25519": "ED25519"
        case "ssh-rsa": "RSA"
        case let t where t.hasPrefix("ecdsa"): "ECDSA"
        default: key.keyType
        }
    }

    private var shortFingerprint: String {
        let f = key.fingerprint
        guard f.count > 20 else { return f }
        return String(f.prefix(13)) + "…" + String(f.suffix(4))
    }

    private func install(on h: HostRecord) {
        runs.append((h.id, services.installKey(key, on: h)))
    }

    private func finish() {
        if useFromNow {
            for item in runs where item.run.results.first?.state == .success {
                if let h = hosts.first(where: { $0.id == item.host }) { KeyLibrary.use(key, on: h) }
            }
            try? context.save()
        }
        onDone()
    }
}

private struct InstallRow: View {
    let host: HostRecord
    let run: BatchRun
    @Environment(AppServices.self) private var services

    private var result: BatchRun.HostResult? { run.results.first }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            StatusDot(services.status(for: host.id))
            Text(host.alias)
            Spacer()
            status
            if result?.isFailure == true, !run.isRunning {
                Button("Tentar de novo") { run.retryFailures() }.buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.m)
        .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.sm))
    }

    @ViewBuilder private var status: some View {
        switch result?.state {
        case .success:
            if result?.output.contains(KeyInstaller.alreadyMarker) == true {
                Label("Já estava instalada", systemImage: "checkmark").foregroundStyle(DS.Status.online)
            } else {
                Label("Instalada", systemImage: "checkmark").foregroundStyle(DS.Status.online)
            }
        case .failed(let code):
            Text("falhou (exit \(code.map(String.init) ?? "?"))").foregroundStyle(DS.Status.offline)
                .help(result?.output ?? "")
        case .error(let m):
            Text(isOffline ? "Host offline" : m).foregroundStyle(DS.Status.offline).lineLimit(1).truncationMode(.tail)
                .help(m)
        case .cancelled:
            Text("Cancelada").foregroundStyle(DS.Label.tertiary)
        default:
            Text("Instalando…").foregroundStyle(DS.Status.warning)
        }
    }

    private var isOffline: Bool {
        if case .offline = services.status(for: host.id) { return true }
        return false
    }
}

/// Ícone colorido (verde no recomendado) e texto secundário.
private struct AdviceLabelStyle: LabelStyle {
    let tint: AnyShapeStyle?
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            if let tint { configuration.icon.foregroundStyle(tint) } else { configuration.icon }
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}
