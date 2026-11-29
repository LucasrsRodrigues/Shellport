import Foundation
import SwiftData

// Metadados dos hosts. Segredos (senha, passphrase, chave privada) NUNCA ficam aqui:
// o host guarda só `secretRef`, que aponta para um item do Keychain (ver SecretVault).
//
// Compatível com CloudKit (sync na v2): sem @Attribute(.unique), todas as propriedades
// com valor padrão e relacionamentos opcionais.

@Model
public final class HostRecord {
    public var id: UUID = UUID()
    public var alias: String = ""
    public var hostname: String = ""
    public var port: Int = 22
    public var user: String = ""
    public var identityFiles: [String] = []
    public var proxyJump: [String] = []
    /// Cor do tile/card (TagColor.rawValue).
    public var colorName: String = "blue"
    /// Nome do SF Symbol do tile.
    public var iconName: String = "server.rack"
    public var isFavorite: Bool = false
    public var lastConnectedAt: Date?
    public var createdAt: Date = Date()
    /// Referência ao segredo no Keychain (nil = sem senha salva).
    public var secretRef: String?
    /// "manual" ou "ssh_config".
    public var source: String = "manual"
    /// "agent", "key" ou "password" (ver Core.AuthMode).
    public var authMode: String = "agent"
    /// Sondar online/offline e latência (v1). Dá para desligar por host (ex.: servidor com fail2ban agressivo).
    public var monitorStatus: Bool = true

    @Relationship(deleteRule: .nullify, inverse: \GroupRecord.hosts)
    public var group: GroupRecord?

    @Relationship(deleteRule: .nullify, inverse: \TagRecord.hosts)
    public var tags: [TagRecord]? = []

    public init(alias: String, hostname: String, port: Int = 22, user: String, identityFiles: [String] = [],
                proxyJump: [String] = [], colorName: String = "blue", source: String = "manual") {
        self.alias = alias
        self.hostname = hostname
        self.port = port
        self.user = user
        self.identityFiles = identityFiles
        self.proxyJump = proxyJump
        self.colorName = colorName
        self.source = source
    }

    /// "user@host" ou "user@host:porta".
    public var address: String {
        "\(user)@\(hostname)" + (port == 22 ? "" : ":\(port)")
    }
}

@Model
public final class GroupRecord {
    public var id: UUID = UUID()
    public var name: String = ""
    public var sortIndex: Int = 0
    public var colorName: String = "blue"
    public var hosts: [HostRecord]? = []

    public init(name: String, sortIndex: Int = 0, colorName: String = "blue") {
        self.name = name
        self.sortIndex = sortIndex
        self.colorName = colorName
    }
}

@Model
public final class TagRecord {
    public var id: UUID = UUID()
    public var name: String = ""
    public var colorName: String = "gray"
    public var hosts: [HostRecord]? = []

    public init(name: String, colorName: String = "gray") {
        self.name = name
        self.colorName = colorName
    }
}

/// Chave SSH guardada no Keychain do app (tela 07). Aqui só ficam dados públicos;
/// a chave privada fica no Keychain, referenciada por `secretRef`.
@Model
public final class KeyRecord {
    public var id: UUID = UUID()
    public var name: String = ""
    /// "ssh-ed25519", "ecdsa-sha2-nistp256", "ssh-rsa"…
    public var keyType: String = ""
    /// SHA256:… (como o ssh-keygen -l).
    public var fingerprint: String = ""
    /// Linha no formato authorized_keys.
    public var publicKey: String = ""
    public var hasPassphrase: Bool = false
    public var requiresUserPresence: Bool = true
    public var secretRef: String = ""
    /// Arquivo de onde veio (se importada), só informativo.
    public var originPath: String?
    /// Gerada no Secure Enclave (v2): o Keychain guarda só o blob do chip; não sai deste Mac.
    public var isSecureEnclave: Bool = false
    public var createdAt: Date = Date()

    public init(name: String, keyType: String, fingerprint: String, publicKey: String, hasPassphrase: Bool,
                requiresUserPresence: Bool, secretRef: String, originPath: String?) {
        self.name = name; self.keyType = keyType; self.fingerprint = fingerprint; self.publicKey = publicKey
        self.hasPassphrase = hasPassphrase; self.requiresUserPresence = requiresUserPresence
        self.secretRef = secretRef; self.originPath = originPath
    }

    /// Valor usado em HostRecord.identityFiles para apontar para esta chave.
    public var identityReference: String { "keychain:\(id.uuidString)" }
}

/// Comando salvo (v1, tela 12). `{{nome}}` no comando vira variável pedida na hora de executar.
@Model
public final class SnippetRecord {
    public var id: UUID = UUID()
    public var name: String = ""
    public var command: String = ""
    /// Pasta na biblioteca ("Deploy", "Diagnóstico"…). Vazio = sem pasta.
    public var folder: String = ""
    /// Valores padrão das variáveis, como "nome=valor" (formato simples, compatível com CloudKit).
    public var variableDefaults: [String] = []
    public var requiresConfirmation: Bool = false
    /// Rodar em host de produção sem pedir confirmação extra.
    public var allowProductionWithoutWarning: Bool = false
    public var lastUsedAt: Date?
    public var createdAt: Date = Date()

    public init(name: String, command: String, folder: String = "") {
        self.name = name; self.command = command; self.folder = folder
    }

    public var defaults: [String: String] {
        get {
            Dictionary(variableDefaults.compactMap { pair in
                guard let i = pair.firstIndex(of: "=") else { return nil }
                return (String(pair[..<i]), String(pair[pair.index(after: i)...]))
            }, uniquingKeysWith: { a, _ in a })
        }
        set { variableDefaults = newValue.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } }
    }
}

/// Túnel salvo (Figma 15). O host fica por id: apagar o host esconde o túnel (e a tela limpa os órfãos).
@Model
public final class TunnelRecord {
    public var id: UUID = UUID()
    public var name: String = ""
    public var hostID: UUID = UUID()
    /// "local", "remote" ou "dynamic" (ForwardKind).
    public var kind: String = "local"
    /// Porta que escuta: no Mac (local/dinâmico) ou no servidor (remoto).
    public var listenPort: Int = 0
    /// Destino: visto pelo servidor (local) ou pelo Mac (remoto). Vazio no dinâmico.
    public var targetHost: String = ""
    public var targetPort: Int = 0
    /// Liga junto com a primeira sessão aberta nesse host.
    public var openWithSession: Bool = true
    /// Continua ligado depois que a última sessão do host fecha.
    public var keepInBackground: Bool = false
    /// Escuta só em 127.0.0.1 (no remoto: só no localhost do servidor).
    public var localhostOnly: Bool = true
    public var createdAt: Date = Date()

    public init(name: String, hostID: UUID, kind: String, listenPort: Int, targetHost: String = "", targetPort: Int = 0) {
        self.name = name; self.hostID = hostID; self.kind = kind
        self.listenPort = listenPort; self.targetHost = targetHost; self.targetPort = targetPort
    }
}

public enum LibraryStore {
    public static let schema = Schema([HostRecord.self, GroupRecord.self, TagRecord.self, KeyRecord.self, SnippetRecord.self, TunnelRecord.self])

    /// Banco em ~/Library/Application Support/Shellport/Library.store (ou em memória, para testes e previews).
    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        if inMemory {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        let base = URL.applicationSupportDirectory
        let dir = base.appendingPathComponent("Shellport", isDirectory: true)
        // O app se chamava "SSH Client": leva a biblioteca antiga para a pasta nova uma vez.
        let old = base.appendingPathComponent("SSH Client", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.appendingPathComponent("Library.store").path) {
            try? fm.moveItem(at: old, to: dir)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = ModelConfiguration(schema: schema, url: dir.appendingPathComponent("Library.store"), cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: config)
    }
}
