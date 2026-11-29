import Foundation
import SSHKit
import Storage
import SwiftData

public typealias KeyKind = KeyGenerator.Kind
public typealias GeneratedKey = KeyGenerator.Generated

extension KeyKind {
    public var label: String {
        switch self {
        case .ed25519: "Ed25519"
        case .ecdsaP256: "ECDSA"
        case .rsa4096: "RSA 4096"
        }
    }

    public var advice: String {
        switch self {
        case .ed25519: "Recomendado: rápida, curta e aceita pela maioria dos servidores."
        case .ecdsaP256: "P-256: para servidores ou políticas que exigem curvas NIST."
        case .rsa4096: "Para servidores antigos que não aceitam Ed25519. Maior e mais lenta."
        }
    }
}

extension KeyLibrary {
    public enum GenerateError: Error, CustomStringConvertible, Equatable {
        case emptyName
        case nameTaken(String)
        case fileExists(String)

        public var description: String {
            switch self {
            case .emptyName: "Dê um nome à chave."
            case .nameTaken(let n): "Já existe uma chave chamada \(n)."
            case .fileExists(let p): "\(p) já existe; escolha outro nome para não sobrescrever."
            }
        }
    }

    /// Gera fora da main (RSA 4096 leva cerca de um segundo).
    public static func generate(_ kind: KeyKind, comment: String) async throws -> GeneratedKey {
        try await Task.detached { try KeyGenerator.generate(kind, comment: comment) }.value
    }

    /// Gera no Secure Enclave (P-256). Com Touch ID, o próprio chip pede a digital em cada uso.
    public static var secureEnclaveAvailable: Bool { SecureEnclaveKey.isAvailable }

    public static func generateInSecureEnclave(requireUserPresence: Bool, comment: String) async throws -> GeneratedKey {
        try await Task.detached { try SecureEnclaveKey.generate(requireUserPresence: requireUserPresence, comment: comment) }.value
    }

    /// Versão síncrona (testes e snapshots).
    public static func generateNow(_ kind: KeyKind, comment: String) throws -> GeneratedKey {
        try KeyGenerator.generate(kind, comment: comment)
    }

    /// Nome sugerido ("id_ed25519", "id_ed25519_2"…) que não colide com o Keychain nem com ~/.ssh.
    @MainActor
    public static func suggestedName(for kind: KeyKind, context: ModelContext, sshDir: URL = KeyLibrary.sshDirectory) -> String {
        let base = "id_" + (kind == .rsa4096 ? "rsa" : kind == .ecdsaP256 ? "ecdsa" : "ed25519")
        let taken = Set(((try? context.fetch(FetchDescriptor<KeyRecord>())) ?? []).map(\.name))
        var name = base, i = 2
        while taken.contains(name) || FileManager.default.fileExists(atPath: sshDir.appendingPathComponent(name).path) {
            name = "\(base)_\(i)"; i += 1
        }
        return name
    }

    public static var sshDirectory: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh") }

    /// Confere antes de gerar (a geração de RSA demora: melhor falhar antes).
    @MainActor
    public static func validateNew(name: String, alsoSaveToSSHDir: Bool, context: ModelContext, sshDir: URL = KeyLibrary.sshDirectory) throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/") else { throw GenerateError.emptyName }
        if ((try? context.fetch(FetchDescriptor<KeyRecord>())) ?? []).contains(where: { $0.name == name }) { throw GenerateError.nameTaken(name) }
        if alsoSaveToSSHDir {
            let file = sshDir.appendingPathComponent(name)
            for p in [file.path, file.path + ".pub"] where FileManager.default.fileExists(atPath: p) {
                throw GenerateError.fileExists("~/.ssh/" + (p as NSString).lastPathComponent)
            }
        }
    }

    /// Guarda uma chave recém-gerada. No Keychain vai sem cifra (o Keychain e o Touch ID já protegem,
    /// e o app não precisa pedir passphrase). A passphrase, se houver, protege só a cópia em ~/.ssh.
    @MainActor
    @discardableResult
    public static func save(_ g: KeyGenerator.Generated, name: String, requireUserPresence: Bool,
                            alsoSaveToSSHDir: Bool, passphrase: String?, vault: any SecretVault,
                            into context: ModelContext, sshDir: URL = KeyLibrary.sshDirectory) throws -> KeyRecord {
        let name = name.trimmingCharacters(in: .whitespaces)
        let inChip = SecureEnclaveKey.isSecureEnclave(g.privateKey)
        let alsoSaveToSSHDir = alsoSaveToSSHDir && !inChip // a chave do chip não existe fora dele
        try validateNew(name: name, alsoSaveToSSHDir: alsoSaveToSSHDir, context: context, sshDir: sshDir)
        var origin: String?
        if alsoSaveToSSHDir {
            let fm = FileManager.default
            try fm.createDirectory(at: sshDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = sshDir.appendingPathComponent(name)
            let text = (passphrase ?? "").isEmpty ? g.privateKey : try KeyGenerator.reencode(g, passphrase: passphrase)
            guard fm.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw KeyLibrary.ImportError.unreadable(file.path)
            }
            fm.createFile(atPath: file.path + ".pub", contents: Data((g.publicKeyLine + "\n").utf8), attributes: [.posixPermissions: 0o644])
            origin = file.path
        }
        // No chip, quem pede o Touch ID é o próprio Secure Enclave: o Keychain não pede de novo.
        let ref = try vault.store(Data(g.privateKey.utf8), label: "chave \(name)", requireUserPresence: requireUserPresence && !inChip)
        let record = KeyRecord(name: name, keyType: g.kind.sshType, fingerprint: g.fingerprint, publicKey: g.publicKeyLine,
                               hasPassphrase: false, requiresUserPresence: requireUserPresence, secretRef: ref, originPath: origin)
        record.isSecureEnclave = inChip
        context.insert(record)
        try context.save()
        return record
    }

    /// Passa a usar a chave no host: ela vira a primeira da lista; quem entrava por senha passa a "Chave".
    @MainActor
    public static func use(_ key: KeyRecord, on host: HostRecord) {
        let ref = key.identityReference
        host.identityFiles = [ref] + host.identityFiles.filter { $0 != ref }
        if host.auth == .password { host.auth = .key }
    }
}

/// Instala uma chave pública no authorized_keys (como o ssh-copy-id), usando o acesso que o host já tem.
public enum KeyInstaller {
    public static let defaultFile = "~/.ssh/authorized_keys"
    public static let alreadyMarker = "chave-ja-instalada"
    public static let installedMarker = "chave-instalada"

    /// Comando idempotente: cria ~/.ssh (700) e o arquivo (600) se faltar, não duplica a linha
    /// e não gruda na última linha se ela não terminar em quebra de linha.
    public static func command(publicKey line: String, file: String = defaultFile) -> String {
        let key = shellQuote(line.trimmingCharacters(in: .whitespacesAndNewlines))
        let f = file.hasPrefix("~/") ? "\"$HOME\"/" + shellQuote(String(file.dropFirst(2))) : shellQuote(file)
        return """
        umask 077; F=\(f); mkdir -p "$(dirname "$F")" && touch "$F" && \
        if grep -qxF \(key) "$F"; then echo \(alreadyMarker); else \
        { [ -s "$F" ] && [ "$(tail -c1 "$F")" != "" ] && echo >> "$F"; true; } && echo \(key) >> "$F" && echo \(installedMarker); fi
        """
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
