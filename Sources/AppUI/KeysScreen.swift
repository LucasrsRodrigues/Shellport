import AppKit
import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Cofre de chaves (Figma 07): chaves no Keychain do app e chaves encontradas em ~/.ssh para importar.
struct KeysScreen: View {
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @Query private var hosts: [HostRecord]
    @State private var found: [KeyDiscovery.KeyFile] = []
    @State private var requirePresence = true
    @State private var message: String?
    @State private var confirmDelete: KeyRecord?
    @State private var generating = false
    @State private var installing: KeyRecord?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.xxxl) {
                banner
                if !chipKeys.isEmpty {
                    section("Secure Enclave", count: chipKeys.count, highlighted: true) {
                        ForEach(Array(chipKeys.enumerated()), id: \.element.id) { i, k in
                            chipRow(k).overlay(alignment: .bottom) { if i < chipKeys.count - 1 { Divider() } }
                        }
                    }
                }
                section("No Keychain", count: keychainKeys.count) {
                    if keychainKeys.isEmpty {
                        Text("Nenhuma chave ainda. Gere uma nova ou importe uma das chaves do ~/.ssh abaixo.")
                            .foregroundStyle(DS.Label.secondary).padding(DS.Space.xl)
                    }
                    ForEach(Array(keychainKeys.enumerated()), id: \.element.id) { i, k in
                        keyRow(k).overlay(alignment: .bottom) { if i < keychainKeys.count - 1 { Divider() } }
                    }
                }
                if !found.isEmpty {
                    section("Encontradas em ~/.ssh", count: found.count) {
                        ForEach(Array(found.enumerated()), id: \.element.id) { i, f in
                            fileRow(f).overlay(alignment: .bottom) { if i < found.count - 1 { Divider() } }
                        }
                    }
                    Toggle("Exigir Touch ID para usar as chaves importadas", isOn: $requirePresence)
                }
                if let message {
                    Text(message).font(.callout).foregroundStyle(DS.Status.offline)
                }
            }
            .padding(DS.Space.xxl)
        }
        .toolbar {
            ToolbarItem {
                Button("Importar arquivo…", action: chooseFile).help("Importar uma chave privada OpenSSH")
            }
            ToolbarItem {
                Button("Gerar chave") { generating = true }.buttonStyle(.borderedProminent).help("Gerar uma chave nova no Keychain")
            }
        }
        .onAppear(perform: refreshFound)
        .sheet(isPresented: $generating, onDismiss: refreshFound) { KeyGeneratorSheet() }
        .sheet(item: $installing) { k in InstallKeySheet(key: k) { installing = nil } }
        .confirmationDialog("Apagar \(confirmDelete?.name ?? "")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Apagar do Keychain", role: .destructive) {
                if let k = confirmDelete { delete(k) }
                confirmDelete = nil
            }
        } message: {
            Text(confirmDelete?.isSecureEnclave == true
                 ? "A chave do Secure Enclave deixa de existir: não há cópia em lugar nenhum. Servidores que só aceitam ela vão recusar o acesso."
                 : "A chave privada sai do Keychain do app e dos hosts que a usam. Se ela veio de um arquivo em ~/.ssh, o arquivo continua lá.")
        }
    }

    // MARK: Peças

    private var banner: some View {
        HStack(spacing: DS.Space.l) {
            Image(systemName: "checkmark.shield").font(.title2).foregroundStyle(DS.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Chaves privadas ficam só no Keychain do macOS").font(.body.weight(.medium))
                Text("O app guarda apenas o nome, o tipo e o fingerprint. Com Touch ID, cada uso da chave pede sua digital.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(DS.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private var chipKeys: [KeyRecord] { keys.filter(\.isSecureEnclave) }
    private var keychainKeys: [KeyRecord] { keys.filter { !$0.isSecureEnclave } }

    /// Linha de chave do chip (Figma 17): o que ela garante e a limitação.
    private func chipRow(_ k: KeyRecord) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.l) {
                HostTile(systemImage: "lock", color: .teal, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(k.name).font(.body.weight(.medium))
                    Text("ECDSA P-256 · \(k.fingerprint) · nunca sai do chip")
                        .font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                if k.requiresUserPresence { touchIDPill }
                let n = KeyLibrary.usage(of: k, hosts: hosts)
                Text(n == 1 ? "1 host" : "\(n) hosts").font(.callout).foregroundStyle(DS.Label.tertiary)
                rowMenu(k)
            }
            HStack(spacing: DS.Space.xl) {
                Label("Não pode ser copiada nem exportada", systemImage: "checkmark").foregroundStyle(DS.Label.secondary)
                if k.requiresUserPresence {
                    Label("Cada uso pede Touch ID", systemImage: "checkmark").foregroundStyle(DS.Label.secondary)
                }
                Label("Só funciona neste Mac", systemImage: "xmark").foregroundStyle(DS.Status.warning)
            }
            .font(.footnote)
            .padding(.leading, 44)
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
        .contextMenu {
            Button("Copiar chave pública") { copy(k.publicKey) }
            Button("Instalar em servidores…") { installing = k }
            Button("Apagar…", role: .destructive) { confirmDelete = k }
        }
    }

    private var touchIDPill: some View {
        Label("Touch ID", systemImage: "touchid").font(.subheadline).foregroundStyle(DS.Label.secondary)
            .padding(.horizontal, DS.Space.s).padding(.vertical, 2)
            .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.xs))
    }

    private func rowMenu(_ k: KeyRecord) -> some View {
        Menu {
            Button("Copiar chave pública") { copy(k.publicKey) }
            Button("Copiar fingerprint") { copy(k.fingerprint) }
            Button("Instalar em servidores…") { installing = k }
            Divider()
            Button("Apagar…", role: .destructive) { confirmDelete = k }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func section<Content: View>(_ title: String, count: Int, highlighted: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(.headline)
                Text("\(count)").font(.callout).foregroundStyle(DS.Label.tertiary)
            }
            VStack(spacing: 0) { content() }
                .background(DS.Background.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(highlighted ? AnyShapeStyle(TagColor.teal.color) : AnyShapeStyle(DS.separator)))
        }
    }

    private func keyRow(_ k: KeyRecord) -> some View {
        HStack(spacing: DS.Space.l) {
            HostTile(systemImage: "key", color: tint(k.keyType), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(k.name).font(.body.weight(.medium))
                Text("\(typeLabel(k.keyType)) · \(k.fingerprint)" + (k.hasPassphrase ? " · com passphrase" : ""))
                    .font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            if k.requiresUserPresence {
                Label("Touch ID", systemImage: "touchid").font(.subheadline).foregroundStyle(DS.Label.secondary)
                    .padding(.horizontal, DS.Space.s).padding(.vertical, 2)
                    .background(DS.Fill.control, in: RoundedRectangle(cornerRadius: DS.Radius.xs))
            }
            let n = KeyLibrary.usage(of: k, hosts: hosts)
            Text(n == 1 ? "1 host" : "\(n) hosts").font(.callout).foregroundStyle(DS.Label.tertiary)
            Menu {
                Button("Copiar chave pública") { copy(k.publicKey) }
                Button("Copiar fingerprint") { copy(k.fingerprint) }
                Button("Instalar em servidores…") { installing = k }
                Divider()
                Button("Apagar…", role: .destructive) { confirmDelete = k }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
        .contextMenu {
            Button("Copiar chave pública") { copy(k.publicKey) }
            Button("Instalar em servidores…") { installing = k }
            Button("Apagar…", role: .destructive) { confirmDelete = k }
        }
    }

    private func fileRow(_ f: KeyDiscovery.KeyFile) -> some View {
        HStack(spacing: DS.Space.l) {
            HostTile(systemImage: "key", color: .gray, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(.body.weight(.medium))
                Text("\(typeLabel(f.type)) · \((f.path as NSString).abbreviatingWithTildeInPath) · não importada")
                    .font(DS.Mono.small).foregroundStyle(DS.Label.secondary).lineLimit(1)
            }
            Spacer()
            Button("Importar para o Keychain") { importFile(f.path) }
                .disabled(f.type.hasPrefix("pem"))
                .help(f.type.hasPrefix("pem") ? "Formato PEM antigo: converta com ssh-keygen -p -f \(f.path)" : "")
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, 10)
    }

    // MARK: Ações

    private func refreshFound() {
        found = KeyLibrary.notImported(KeyDiscovery.privateKeys(), imported: Set(keys.map(\.fingerprint)))
    }

    private func importFile(_ path: String) {
        do {
            try KeyLibrary.importKey(at: path, requireUserPresence: requirePresence, vault: services.vault, into: context)
            message = nil
        } catch {
            message = "\(error)"
        }
        refreshFound()
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.showsHiddenFiles = true
        panel.prompt = "Importar"
        if panel.runModal() == .OK, let url = panel.url { importFile(url.path) }
    }

    private func delete(_ k: KeyRecord) {
        do { try KeyLibrary.delete(k, vault: services.vault, context: context) } catch { message = "\(error)" }
        refreshFound()
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func typeLabel(_ t: String) -> String {
        switch t {
        case "ssh-ed25519": "ED25519"
        case "ssh-rsa": "RSA"
        case let s where s.hasPrefix("ecdsa"): "ECDSA"
        default: t.uppercased()
        }
    }

    private func tint(_ t: String) -> TagColor {
        switch t {
        case "ssh-ed25519": .orange
        case "ssh-rsa": .purple
        default: .teal
        }
    }
}
