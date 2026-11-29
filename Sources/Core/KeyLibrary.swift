import Foundation
import SSHKit
import Storage
import SwiftData

/// Chaves do app (tela 07): importar do ~/.ssh para o Keychain e apagar.
public enum KeyLibrary {
    public enum ImportError: Error, CustomStringConvertible, Equatable {
        case unreadable(String)
        case notOpenSSH(String)
        case alreadyImported(String)

        public var description: String {
            switch self {
            case .unreadable(let p): "Não foi possível ler \(p)."
            case .notOpenSSH(let p): "\((p as NSString).lastPathComponent) não está no formato OpenSSH. Converta com: ssh-keygen -p -f \(p)"
            case .alreadyImported(let n): "Essa chave já está no Keychain como \(n)."
            }
        }
    }

    /// Copia a chave privada para o Keychain (o arquivo em ~/.ssh continua lá) e cria o registro público.
    @MainActor
    @discardableResult
    public static func importKey(at path: String, requireUserPresence: Bool, vault: any SecretVault, into context: ModelContext) throws -> KeyRecord {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw ImportError.unreadable(path) }
        guard let info = KeyLoader.inspect(text: text) else { throw ImportError.notOpenSSH(path) }
        let fingerprint = info.fingerprint
        if let existing = try context.fetch(FetchDescriptor<KeyRecord>(predicate: #Predicate { $0.fingerprint == fingerprint })).first {
            throw ImportError.alreadyImported(existing.name)
        }
        let name = (path as NSString).lastPathComponent
        let comment = (try? String(contentsOfFile: path + ".pub", encoding: .utf8))?
            .split(separator: " ").dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ref = try vault.store(Data(text.utf8), label: "chave \(name)", requireUserPresence: requireUserPresence)
        let record = KeyRecord(name: name, keyType: info.type, fingerprint: fingerprint,
                               publicKey: info.openSSHPublicKey(comment: comment), hasPassphrase: info.encrypted,
                               requiresUserPresence: requireUserPresence, secretRef: ref, originPath: path)
        context.insert(record)
        try context.save()
        return record
    }

    /// Apaga do Keychain e do banco, e tira a referência dos hosts que usavam a chave.
    @MainActor
    public static func delete(_ key: KeyRecord, vault: any SecretVault, context: ModelContext) throws {
        try vault.delete(ref: key.secretRef)
        let ref = key.identityReference
        for host in try context.fetch(FetchDescriptor<HostRecord>()) where host.identityFiles.contains(ref) {
            host.identityFiles.removeAll { $0 == ref }
        }
        context.delete(key)
        try context.save()
    }

    /// Quantos hosts usam a chave (pelo Keychain ou pelo arquivo de origem).
    @MainActor
    public static func usage(of key: KeyRecord, hosts: [HostRecord]) -> Int {
        hosts.filter { h in h.identityFiles.contains(key.identityReference) || (key.originPath.map { h.identityFiles.contains($0) } ?? false) }.count
    }

    /// Chaves do ~/.ssh que ainda não estão no Keychain (comparando o fingerprint).
    public static func notImported(_ files: [KeyDiscovery.KeyFile], imported: Set<String>) -> [KeyDiscovery.KeyFile] {
        files.filter { f in
            guard let text = try? String(contentsOfFile: f.path, encoding: .utf8), let info = KeyLoader.inspect(text: text) else { return true }
            return !imported.contains(info.fingerprint)
        }
    }
}

/// Exporta hosts no formato do ~/.ssh/config (Ajustes → Segurança). Nada fica preso ao app.
public enum ConfigExporter {
    @MainActor
    public static func render(_ hosts: [HostRecord], keys: [KeyRecord] = [], now: Date = Date()) -> String {
        var out = "# Exportado pelo Shellport em \(now.formatted(.iso8601))\n"
        out += "# Para usar: inclua no ~/.ssh/config com a linha  Include ~/.ssh/config-sshclient\n"
        let byGroup = Dictionary(grouping: hosts.sorted { $0.alias < $1.alias }) { $0.group?.name ?? "" }
        for group in byGroup.keys.sorted() {
            out += "\n" + (group.isEmpty ? "" : "# \(group)\n")
            for h in byGroup[group] ?? [] {
                out += "Host \(h.alias)\n"
                out += "    HostName \(h.hostname)\n"
                out += "    User \(h.user)\n"
                if h.port != 22 { out += "    Port \(h.port)\n" }
                for id in h.identityFiles {
                    if id.hasPrefix("keychain:") {
                        let name = keys.first { $0.identityReference == id }?.name ?? "chave"
                        out += "    # IdentityFile: \(name) está no Keychain do Shellport (use pelo ssh-agent ou exporte a chave)\n"
                    } else {
                        out += "    IdentityFile \((id as NSString).abbreviatingWithTildeInPath)\n"
                    }
                }
                if h.auth == .key, !h.identityFiles.isEmpty { out += "    IdentitiesOnly yes\n" }
                if !h.proxyJump.isEmpty { out += "    ProxyJump \(h.proxyJump.joined(separator: ","))\n" }
            }
        }
        return out
    }
}
