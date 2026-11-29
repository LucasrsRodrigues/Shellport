import Core
import DesignSystem
import Storage
import SwiftData
import SwiftUI

/// Primeiro uso (Figma 10a).
struct EmptyLibraryView: View {
    let onNewHost: () -> Void
    let onImport: () -> Void
    @State private var found = EmptyLibraryView.countConfigHosts()

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(DS.accent)
                .frame(width: 72, height: 72)
                .background(DS.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
            Text("Bem-vindo").font(.largeTitle)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(DS.Label.secondary)
                .frame(maxWidth: 420)
            HStack(spacing: DS.Space.m) {
                Button("Começar do zero", action: onNewHost)
                Button("Importar ~/.ssh/config…", action: onImport)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(found == 0)
            }
            HStack(spacing: DS.Space.xxxl) {
                tip("⌘N", "Novo host"); tip("⌘K", "Busca rápida"); tip("⌘,", "Ajustes")
            }
            .padding(.top, DS.Space.xxxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var message: String {
        found == 0
            ? "Nenhum host no seu ~/.ssh/config. Cadastre o primeiro servidor para começar."
            : "Encontramos \(found) \(found == 1 ? "host" : "hosts") no seu ~/.ssh/config. Importe para começar. O arquivo original não é alterado."
    }

    private func tip(_ keys: String, _ label: String) -> some View {
        HStack(spacing: DS.Space.s) { KeyCap(keys); Text(label).font(.callout).foregroundStyle(DS.Label.tertiary) }
    }

    static func countConfigHosts() -> Int {
        ConfigImporter.defaultConfigHostCount()
    }
}

/// Importação do ~/.ssh/config (Figma 10b).
struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var hosts: [HostRecord]
    @State private var candidates: [ImportCandidate] = []
    @State private var chosen: Set<String> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Importar de ~/.ssh/config").font(.title3.weight(.semibold))
                Text("\(candidates.count) hosts encontrados. Blocos com curinga (Host *) viram configuração padrão, não hosts. ProxyJump é mantido.")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
            }
            .padding(DS.Space.xxxl)

            Table(candidates, selection: .constant(Set<String>())) {
                TableColumn("") { c in
                    Toggle("", isOn: binding(for: c.alias)).labelsHidden().disabled(c.alreadyImported)
                }
                .width(24)
                TableColumn("Host") { c in
                    Text(c.alias).foregroundStyle(c.alreadyImported ? DS.Label.tertiary : DS.Label.primary)
                }
                TableColumn("HostName") { c in Text(c.port == 22 ? c.hostname : "\(c.hostname):\(c.port)").font(DS.Mono.small) }
                TableColumn("User") { c in
                    Text(c.user).font(DS.Mono.small)
                        .foregroundStyle(c.userIsDefault ? DS.Status.warning : DS.Status.unknown)
                        .help(c.userIsDefault ? "O config não define User; será usado o usuário do Mac" : "")
                }
                TableColumn("Chave") { c in Text(c.keySummary).font(DS.Mono.small).foregroundStyle(DS.Label.secondary) }
                TableColumn("Via") { c in Text(c.proxyJump.joined(separator: ", ")).font(.callout).foregroundStyle(DS.Label.secondary) }
            }
            .frame(minHeight: 220)

            if candidates.contains(where: \.userIsDefault) {
                Label("Hosts em laranja não definem User no config; o app usa o seu usuário do Mac, como o OpenSSH.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(DS.Label.secondary)
                    .padding(.horizontal, DS.Space.xxxl).padding(.top, DS.Space.l)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(DS.Status.offline).padding(.horizontal, DS.Space.xxxl).padding(.top, DS.Space.s)
            }

            HStack {
                Text("\(chosen.count) de \(candidates.count) selecionados").font(.callout).foregroundStyle(DS.Label.secondary)
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.count == 1 ? "Importar 1 host" : "Importar \(chosen.count) hosts") { importChosen() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
            .padding(DS.Space.xxxl)
        }
        .frame(width: 760, height: 480)
        .onAppear(perform: load)
    }

    private func binding(for alias: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(alias) }, set: { if $0 { chosen.insert(alias) } else { chosen.remove(alias) } })
    }

    private func load() {
        do {
            candidates = try ConfigImporter.defaultCandidates(existingAliases: Set(hosts.map(\.alias)))
            chosen = Set(candidates.filter(\.suggested).map(\.alias))
        } catch {
            self.error = "Não foi possível ler o ~/.ssh/config: \(error.localizedDescription)"
        }
    }

    private func importChosen() {
        do {
            try ConfigImporter.apply(candidates.filter { chosen.contains($0.alias) }, into: context)
            dismiss()
        } catch {
            self.error = "Falha ao importar: \(error.localizedDescription)"
        }
    }
}
